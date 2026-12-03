"""The recipe (E2 in experiments/fine-tuning): LoRA on the encoder attention + full decoder/joint, from Oriloq, one cross-validation fold per call.

- Model: cache/formatted/oriloq-hf (transformers ParakeetForTDT, Oriloq weights). Preprocessor and tokenizer unchanged.
- Trained: LoRA r16/alpha32/dropout 0.1 on q/k/v/o of the 24 encoder attention blocks (as Oriloq), plus the full
  decoder (embedding, LSTM, projector), encoder_projector and joint head (the NeMo "decoder + joint", about 18 M).
  BatchNorm stays in eval mode (tiny batches would wreck its statistics). Layerdrop 0, SpecAugment as NeMo.
- 6-bit export simulated (README "6-bit compression simulated during training"): the frozen encoder weights of 2,048
  elements or more are palettized once at start (64-entry k-means LUT per tensor, as build_model_dir.py), so the
  model adapts to the base it will ship with. The LoRA-merged q/k/v/o weights are palettized with a straight-through
  estimator during the last --qat-frac of the steps, centroids refreshed every --qat-refresh steps.
  Every evaluation (dev and test) palettizes the merged weights: the scores are those of the simulated 6-bit model.
- Split: train on the segments of the other folds, minus 10% of their days held out as dev (checkpoint selection).
  The test fold is never used to choose anything. Test = the whole spliced dictations of the fold, one pass.
Output: output/<name>/fold<k>/{log.jsonl, oof.json, summary.json}. Only foldall/ keeps its weights
(trainable.safetensors, the adapter) and gets trained_on.json, the ids of the dictations the final model learned from:
a fold model is only there to score its fold, and its oof.json holds that score.
    ara fit --fold 0 --name ara-2 [--max-steps N] [--pilot]
    --fold all trains on 100% (final model, fixed --max-steps, no dev, no test).
    --max-steps 0 only evaluates: the base model, 6-bit-simulated, on the same files.
"""

import argparse
import gc
import json
import math
import random
import time
from pathlib import Path
from typing import Any

import jiwer
import numpy as np
import psutil
import torch
import torch.nn.functional as F
from safetensors.torch import load_file, save_file
from torch import nn

from .asr import SR, device, load_audio, load_model, manifest, transcribe
from .paths import BASE_HF, FOLDS, OUTPUT, SEGMENTS, WAVS
from .tdt import tdt_loss

LORA_TARGETS = ("q_proj", "k_proj", "v_proj", "o_proj")
PAL_THRESHOLD = 2048
PAL_BITS = 6


# ---------- 6-bit palettization (1-D k-means per tensor) ----------


@torch.no_grad()
def kmeans_lut(
    w: torch.Tensor,
    k: int = 2**PAL_BITS,
    iters: int = 15,
    init: torch.Tensor | None = None,
) -> torch.Tensor:
    """Sorted centroids of a 1-D k-means over the values of w (quantile init, Lloyd iterations)."""
    x = w.detach().flatten().float()
    if init is None:
        sample = (
            x[torch.randperm(x.numel(), device=x.device)[:200_000]]
            if x.numel() > 200_000
            else x
        )
        c = torch.quantile(sample, torch.linspace(0, 1, k + 2, device=x.device)[1:-1])
    else:
        c = init.clone()
    for _ in range(iters):
        idx = torch.bucketize(x, (c[1:] + c[:-1]) / 2)
        sums = torch.zeros(k, device=x.device).index_add_(0, idx, x)
        cnt = torch.zeros(k, device=x.device).index_add_(0, idx, torch.ones_like(x))
        c = torch.where(cnt > 0, sums / cnt.clamp(min=1), c).sort().values
    return c


def palettize(w: torch.Tensor, lut: torch.Tensor) -> torch.Tensor:
    idx = torch.bucketize(w.detach(), (lut[1:] + lut[:-1]) / 2)
    return lut[idx].to(w.dtype)


# ---------- LoRA with the 6-bit simulation on the merged weight ----------


class LoRALinear(nn.Module):
    def __init__(self, base: nn.Linear, r: int, alpha: float, dropout: float):
        super().__init__()
        self.base = base
        self.scale = alpha / r
        self.lora_A = nn.Parameter(
            torch.empty(r, base.in_features, device=base.weight.device)
        )
        self.lora_B = nn.Parameter(
            torch.zeros(base.out_features, r, device=base.weight.device)
        )
        nn.init.kaiming_uniform_(self.lora_A, a=math.sqrt(5))
        self.dropout = nn.Dropout(dropout)
        self.qat = False  # straight-through palettization of the merged weight
        self.lut: torch.Tensor | None = None

    def merged(self) -> torch.Tensor:
        return self.base.weight + self.scale * (self.lora_B @ self.lora_A)

    def refresh_lut(self) -> None:
        self.lut = kmeans_lut(self.merged(), init=self.lut)

    def forward(self, x):
        if self.qat or not self.training:
            w = self.merged()
            if self.lut is None:
                self.refresh_lut()
            w = w + (palettize(w, self.lut) - w).detach()
            return F.linear(x, w, self.base.bias)
        return self.base(x) + self.scale * F.linear(
            F.linear(self.dropout(x), self.lora_A), self.lora_B
        )


def setup_model(model, r: int, alpha: float, dropout: float) -> list[LoRALinear]:
    for p in model.parameters():
        p.requires_grad_(False)
    loras = []
    for layer in model.encoder.layers:
        for name in LORA_TARGETS:
            lora = LoRALinear(getattr(layer.self_attn, name), r, alpha, dropout)
            setattr(layer.self_attn, name, lora)
            loras.append(lora)
    targets = {id(l.base.weight) for l in loras}
    n = 0
    with torch.no_grad():
        for name, p in model.encoder.named_parameters():
            if (
                p.numel() >= PAL_THRESHOLD
                and id(p) not in targets
                and name.endswith("weight")
            ):
                p.copy_(palettize(p, kmeans_lut(p)))
                n += 1
    print(
        f"palettized {n} frozen encoder tensors in place; {len(loras)} LoRA targets palettized when merged"
    )
    for module in (model.decoder, model.joint, model.encoder_projector):
        for p in module.parameters():
            p.requires_grad_(True)
    return loras


def set_train(model, train: bool) -> None:
    model.train(train)
    for m in model.modules():
        if isinstance(m, nn.BatchNorm1d | nn.BatchNorm2d):
            m.eval()


def trainable_state(model) -> dict[str, torch.Tensor]:
    return {
        n: p.detach().cpu().clone()
        for n, p in model.named_parameters()
        if p.requires_grad
    }


def invalidate_luts(loras) -> None:
    for l in loras:
        l.lut = None


# ---------- data ----------


def split(fold: str, dev_frac: float, seed: int):
    segs = json.loads(SEGMENTS.read_text())
    rows = manifest()
    if fold == "all":
        return segs, [], []
    k = int(fold)
    train_days = sorted({s["id"][:8] for s in segs if s["fold"] != k})
    rng = random.Random(seed)
    dev_days = set(rng.sample(train_days, max(1, round(dev_frac * len(train_days)))))
    train = [s for s in segs if s["fold"] != k and s["id"][:8] not in dev_days]
    dev = [s for s in segs if s["fold"] != k and s["id"][:8] in dev_days]
    folds = json.loads(FOLDS.read_text())
    test = [r for r in rows if folds[r["id"]] == k]
    return train, dev, test


def seg_audio(s) -> np.ndarray:
    return load_audio(WAVS / f"{s['id']}.wav", s["start"], s["end"])


def batches(segs, batch_seconds: float, rng: random.Random):
    """Duration-bucketed micro-batches of at most batch_seconds of audio (padding included), shuffled."""
    order = sorted(segs, key=lambda s: s["end"] - s["start"] + rng.random() * 0.5)
    out, cur = [], []
    for s in order:
        d = s["end"] - s["start"]
        if cur and d * (len(cur) + 1) > batch_seconds:
            out.append(cur)
            cur = []
        cur.append(s)
    if cur:
        out.append(cur)
    rng.shuffle(out)
    return out


def spec_augment(
    feats: torch.Tensor, lengths: torch.Tensor, rng: random.Random
) -> torch.Tensor:
    """NeMo v3 SpecAugment: 2 frequency masks up to 27 bins, 10 time masks up to 5% of the length each."""
    feats = feats.clone()
    n_mels = feats.shape[-1]
    for b in range(feats.shape[0]):
        L = int(lengths[b])
        for _ in range(2):
            w = rng.randint(0, 27)
            f0 = rng.randint(0, n_mels - w)
            feats[b, :, f0 : f0 + w] = 0.0
        tw = max(1, int(0.05 * L))
        for _ in range(10):
            w = rng.randint(0, tw)
            t0 = rng.randint(0, max(0, L - w))
            feats[b, t0 : t0 + w, :] = 0.0
    return feats


def encode_batch(processor, segs, dev):
    inputs = processor(
        [seg_audio(s) for s in segs], sampling_rate=SR, return_tensors="pt"
    )
    labels = [
        processor.tokenizer(s["text"], add_special_tokens=False).input_ids for s in segs
    ]
    U = max(len(x) for x in labels)
    pad = processor.tokenizer.pad_token_id
    lab = torch.full((len(segs), U), pad, dtype=torch.long)
    for i, x in enumerate(labels):
        lab[i, : len(x)] = torch.tensor(x)
    return (
        inputs["input_features"].to(dev),
        inputs["attention_mask"].to(dev),
        lab.to(dev),
    )


# ---------- evaluation ----------


def evaluate(
    model, processor, loras, rows, audios, batch_size: int
) -> tuple[float, list[str]]:
    set_train(model, False)
    invalidate_luts(loras)  # fresh centroids of the current merged weights
    hyps = transcribe(model, processor, audios, batch_size=batch_size)
    refs = [r.get("text", r.get("ref")) for r in rows]
    wer = jiwer.wer([x.lower() for x in refs], [h.lower() or "∅" for h in hyps])
    return wer, hyps


def mem_gb(dev) -> dict:
    out = {"rss_gb": round(psutil.Process().memory_info().rss / 1e9, 2)}
    if dev.type == "mps":
        out |= {
            "mps_alloc_gb": round(torch.mps.current_allocated_memory() / 1e9, 2),
            "mps_driver_gb": round(torch.mps.driver_allocated_memory() / 1e9, 2),
        }
    elif dev.type == "cuda":
        out |= {"cuda_peak_gb": round(torch.cuda.max_memory_allocated() / 1e9, 2)}
    return out


def parser() -> argparse.ArgumentParser:
    ap = argparse.ArgumentParser(
        prog="ara fit",
        description="One training run: a cross-validation fold, or the final model.",
    )
    ap.add_argument("--fold", required=True)
    ap.add_argument("--name", default="e2")
    ap.add_argument("--max-steps", type=int, default=800)
    ap.add_argument(
        "--batch-seconds",
        type=float,
        help="audio per micro-batch; default 80 on CUDA (12 GB), 20 elsewhere (45 s swaps a 16 GB Mac)",
    )
    ap.add_argument(
        "--accum",
        type=int,
        help="micro-batches per optimizer step; default 1 on CUDA, 4 elsewhere",
    )
    ap.add_argument("--lr-lora", type=float, default=1e-4)
    ap.add_argument("--lr-dec", type=float, default=1e-4)
    ap.add_argument("--warmup", type=float, default=0.05)
    ap.add_argument("--rank", type=int, default=16)
    ap.add_argument("--alpha", type=float, default=32)
    ap.add_argument("--lora-dropout", type=float, default=0.1)
    ap.add_argument(
        "--qat-frac",
        type=float,
        default=0.4,
        help="last fraction of steps with the 6-bit STE on",
    )
    ap.add_argument("--qat-refresh", type=int, default=50)
    ap.add_argument("--eval-every", type=int, default=50)
    ap.add_argument(
        "--patience",
        type=int,
        default=4,
        help="evaluations without dev gain before stopping",
    )
    ap.add_argument("--dev-frac", type=float, default=0.1)
    ap.add_argument("--amp", choices=["none", "bf16", "fp16"], default="none")
    ap.add_argument("--eval-batch", type=int, default=4)
    ap.add_argument("--seed", type=int, default=0)
    ap.add_argument(
        "--init",
        help="start from these trained weights (a run's trainable.safetensors); with --max-steps 0, scores that "
        "model. Test dictations listed in the trained_on.json next to it are marked seen",
    )
    ap.add_argument(
        "--pilot",
        action="store_true",
        help="time and memory per step, no evaluation, no save",
    )
    return ap


def main(argv: list[str] | None = None) -> None:
    args = parser().parse_args(argv)
    torch.manual_seed(args.seed)
    rng = random.Random(args.seed)
    dev = device()
    cuda = dev.type == "cuda"
    args.batch_seconds = args.batch_seconds or (80.0 if cuda else 20.0)
    args.accum = args.accum or (1 if cuda else 4)
    out = OUTPUT / args.name / f"fold{args.fold}"
    out.mkdir(parents=True, exist_ok=True)
    log = (out / "log.jsonl").open("a")

    def emit(**kw):
        kw["t"] = round(time.time() - t_start, 1)
        print(json.dumps(kw), flush=True)
        log.write(json.dumps(kw) + "\n")
        log.flush()

    t_start = time.time()
    train, dev_set, test = split(args.fold, args.dev_frac, args.seed)
    model, processor = load_model(BASE_HF, dev)
    loras = setup_model(model, args.rank, args.alpha, args.lora_dropout)
    seen: set[str] = set()
    if args.init:
        missing, unexpected = model.load_state_dict(load_file(args.init), strict=False)
        trained = {n for n, p in model.named_parameters() if p.requires_grad}
        if unexpected or trained & set(missing):
            raise ValueError(
                f"{args.init} does not match the recipe: {unexpected or sorted(trained & set(missing))[:5]}"
            )
        trained_on = Path(args.init).parent / "trained_on.json"
        seen = set(json.loads(trained_on.read_text())) if trained_on.exists() else set()
    lora_params = [p for l in loras for p in (l.lora_A, l.lora_B)]
    lora_ids = {id(p) for p in lora_params}
    dec_params = [
        p for p in model.parameters() if p.requires_grad and id(p) not in lora_ids
    ]
    emit(
        event="start",
        args=vars(args),
        device=str(dev),
        train=len(train),
        dev=len(dev_set),
        test=len(test),
        train_min=round(sum(s["end"] - s["start"] for s in train) / 60, 1),
        lora_params=sum(p.numel() for p in lora_params),
        dec_params=sum(p.numel() for p in dec_params),
        **mem_gb(dev),
    )

    dev_audio = [seg_audio(s) for s in dev_set]
    best: dict[str, Any] = {"wer": math.inf, "step": 0, "state": trainable_state(model)}
    if dev_set and not args.pilot:
        wer, _ = evaluate(model, processor, loras, dev_set, dev_audio, args.eval_batch)
        best |= {"wer": wer}
        emit(event="dev", step=0, wer=round(wer, 4), **mem_gb(dev))

    opt = torch.optim.AdamW(
        [
            {"params": lora_params, "lr": args.lr_lora},
            {"params": dec_params, "lr": args.lr_dec},
        ],
        betas=(0.9, 0.98),
        weight_decay=1e-3,
    )
    warm = max(1, int(args.warmup * args.max_steps))
    sched = torch.optim.lr_scheduler.LambdaLR(
        opt,
        lambda s: (
            min(1.0, (s + 1) / warm)
            * (
                0.5
                * (
                    1
                    + math.cos(
                        math.pi
                        * min(1.0, max(0, s - warm) / max(1, args.max_steps - warm))
                    )
                )
                * 0.98
                + 0.02
            )
        ),
    )
    qat_start = (
        int(args.max_steps * (1 - args.qat_frac))
        if args.qat_frac > 0
        else args.max_steps + 1
    )
    amp = {"bf16": torch.bfloat16, "fp16": torch.float16}.get(args.amp)

    step, queue, bad_evals, epoch = 0, [], 0, 0
    t_steps, audio_s = time.time(), 0.0
    while step < args.max_steps:
        if not queue:
            queue = batches(train, args.batch_seconds, rng)
            epoch += 1
        if step == qat_start:
            for l in loras:
                l.qat = True
                l.refresh_lut()
            emit(event="qat_on", step=step)
        elif step > qat_start and step % args.qat_refresh == 0:
            for l in loras:
                l.refresh_lut()
        set_train(model, True)
        opt.zero_grad(set_to_none=True)
        loss_sum = 0.0
        for _ in range(args.accum):
            if not queue:
                queue = batches(train, args.batch_seconds, rng)
                epoch += 1
            segs = queue.pop()
            feats, mask, labels = encode_batch(processor, segs, dev)
            feats = spec_augment(feats, mask.sum(-1), rng)
            with torch.autocast(dev.type, dtype=amp, enabled=amp is not None):
                loss = tdt_loss(model, feats, mask, labels)
            (loss / args.accum).backward()
            loss_sum += loss.item() / args.accum
            audio_s += sum(s["end"] - s["start"] for s in segs)
            del feats, mask, labels, loss
        gn = torch.nn.utils.clip_grad_norm_(lora_params + dec_params, 1.0).item()
        opt.step()
        sched.step()
        step += 1
        if step % 5 == 0 or args.pilot:
            el = time.time() - t_steps
            emit(
                event="step",
                step=step,
                epoch=epoch,
                loss=round(loss_sum, 4),
                grad_norm=round(gn, 3),
                lr=sched.get_last_lr()[0],
                s_per_step=round(el / (5 if not args.pilot else 1), 2),
                audio_s_per_s=round(audio_s / el, 2),
                **mem_gb(dev),
            )
            t_steps, audio_s = time.time(), 0.0
        if (
            dev_set
            and not args.pilot
            and (step % args.eval_every == 0 or step == args.max_steps)
        ):
            wer, _ = evaluate(
                model, processor, loras, dev_set, dev_audio, args.eval_batch
            )
            if wer < best["wer"] - 1e-6:
                best = {"wer": wer, "step": step, "state": trainable_state(model)}
                bad_evals = 0
            else:
                bad_evals += 1
            emit(
                event="dev",
                step=step,
                wer=round(wer, 4),
                best_step=best["step"],
                **mem_gb(dev),
            )
            t_steps, audio_s = time.time(), 0.0
            if bad_evals >= args.patience and step >= qat_start:
                emit(event="early_stop", step=step)
                break
        if (
            dev.type == "mps"
        ):  # unified memory: give the cache back, or the system swaps
            gc.collect()
            torch.mps.empty_cache()

    if args.pilot:
        emit(event="pilot_done", steps=step, **mem_gb(dev))
        return
    if not dev_set:
        best = {"wer": None, "step": step, "state": trainable_state(model)}
    model.load_state_dict(best["state"], strict=False)
    for l in loras:
        l.qat = True
    if args.fold == "all" and not (
        args.init and step == 0
    ):  # fold models are scored, not kept; scoring existing weights: no copy of them
        save_file(
            {k: v.contiguous() for k, v in best["state"].items()},
            str(out / "trainable.safetensors"),
        )
    if (
        args.fold == "all"
    ):  # lets a later model be compared with this one on dictations it never saw
        trained_on = sorted({s["id"] for s in train + dev_set})
        (out / "trained_on.json").write_text(json.dumps(trained_on, indent=0))

    summary = {
        "best_step": best["step"],
        "dev_wer": best["wer"],
        "steps_run": step,
        "minutes": round((time.time() - t_start) / 60, 1),
    }
    if test:
        audios = [load_audio(WAVS / f"{r['id']}.wav") for r in test]
        wer, hyps = evaluate(model, processor, loras, test, audios, args.eval_batch)
        rows = [
            {
                **{
                    k: r[k]
                    for k in ("id", "ref", "duration", "seed", "annotated_on_raw")
                },
                "hyp": h,
                "fold": int(args.fold),
                "seen": r["id"] in seen,
            }
            for r, h in zip(test, hyps)
        ]
        (out / "oof.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
        summary["test_wer_lower"] = round(wer, 4)
    emit(event="done", **summary, **mem_gb(dev))
    (out / "summary.json").write_text(json.dumps(summary, indent=1))
