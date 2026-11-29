"""Training data from the validated dictations: manifest, Silero-spliced audio, folds, segments of 15 s or less.

- manifest.json: every validated recording with a non-empty text, as {id, path, duration, ref, validated_at,
  annotated_on_raw, seed}. validated_at is infos.json validatedAt (Unix time), or the mtime of
  transcription.txt for a folder without it. seed comes from infos.json modelIdentifier: the model whose output the
  reference was corrected from.
- wav/<id>.wav: the audio spliced by the Swift runner exactly as the app does before transcribing.
- folds.json: {id: fold}, 5 folds of whole days, greedy on spliced duration (longest day first). Ids already assigned
  keep their fold, so adding dictations does not reshuffle the cross-validation.
- Cuts: the base model transcribes each long file once, with token frame times. Its words are aligned with
  the reference words; a cut is allowed only between two reference words that both match consecutive hypothesis words,
  at the quietest 10 ms of the gap between them. Dynamic programming picks the cuts: every segment <= 15 s, few
  segments, quiet gaps, sentence ends preferred. A file with no valid cut path is dropped and logged.
- Check: each segment is re-transcribed; a cut through a word shows up as a segment WER well above the whole-file WER.
- Filter: segments outside [MIN_WPS, MAX_WPS] words per second are dropped and logged.
Output: segments.json, rows {seg, id, fold, start, end, text}.
"""

import difflib
import json
import re
import subprocess
from collections import defaultdict
from datetime import datetime
from pathlib import Path

import jiwer
import numpy as np
import torch

from .asr import SR, device, load_audio, load_model, transcribe
from .paths import BASE_HF, FOLDS, MANIFEST, SEGMENTS, WAVS, seed_of
from .runner import runner

MAX_SEG = 15.0
MIN_SEG = 1.0
FRAME = 0.08  # encoder frame
N_FOLDS = 5
MIN_WPS, MAX_WPS = 0.5, 5.0
RAW_ANNOTATION_START = datetime(
    2026, 11, 25
).timestamp()  # references written listening to the raw audio
APPLE_EPOCH = (
    978307200  # Unix time of the Foundation reference date, origin of validatedAt
)
CHAR_MAP = {
    "’": "'",
    "«": '"',
    "»": '"',
    " ": " ",
    " ": " ",
    "(": " ",
    ")": " ",
    "_": " ",
}


def clean(text: str) -> str:
    for a, b in CHAR_MAP.items():
        text = text.replace(a, b)
    return re.sub(r"\s+", " ", text).strip()


def key(word: str) -> str:
    return re.sub(r"[^\w]", "", word.lower())


def build_manifest(datasets: list[Path]) -> list[dict]:
    """Validated recordings of the given FineTuningDataset folders; an id found twice (Dev copy of prod) is kept once."""
    rows: dict[str, dict] = {}
    for root in datasets:
        folder = root / "Validated_Recordings"
        for d in sorted(folder.iterdir()) if folder.exists() else []:
            audio, info, ref = (
                d / "audio.flac",
                d / "infos.json",
                d / "transcription.txt",
            )
            if d.name in rows or not (
                audio.exists() and info.exists() and ref.exists()
            ):
                continue
            text = ref.read_text().strip()
            if not text:
                continue
            infos = json.loads(info.read_text())
            raw = d / "transcription_raw.txt"
            validated_at = (
                infos["validatedAt"] + APPLE_EPOCH
                if "validatedAt" in infos
                else ref.stat().st_mtime
            )
            rows[d.name] = {
                "id": d.name,
                "path": str(audio),
                "duration": float(infos["duration"]),
                "ref": text,
                "validated_at": validated_at,
                "annotated_on_raw": validated_at >= RAW_ANNOTATION_START,
                "seed": seed_of(infos.get("modelIdentifier", "")),
                "edited": not raw.exists() or raw.read_text().strip() != text,
            }
    out = sorted(rows.values(), key=lambda r: r["id"])
    MANIFEST.parent.mkdir(parents=True, exist_ok=True)
    MANIFEST.write_text(json.dumps(out, ensure_ascii=False, indent=1))
    seeds = defaultdict(int)
    for r in out:
        seeds[r["seed"]] += 1
    print(
        f"manifest: {len(out)} dictations, {sum(r['duration'] for r in out) / 60:.1f} min, seeds {dict(seeds)}"
    )
    return out


def splice(rows: list[dict]) -> None:
    """Silero splicing by the Swift runner (same settings as the app); only dictations without a wav yet."""
    todo = [r for r in rows if not (WAVS / f"{r['id']}.wav").exists()]
    if not todo:
        return
    lst = WAVS.parent / "splice-todo.json"
    lst.write_text(json.dumps(todo, ensure_ascii=False))
    subprocess.run([str(runner()), "splice", str(lst), str(WAVS)], check=True)
    lst.unlink()


def make_folds(rows: list[dict], durations: dict[str, float]) -> dict[str, int]:
    old = json.loads(FOLDS.read_text()) if FOLDS.exists() else {}
    folds = {r["id"]: old[r["id"]] for r in rows if r["id"] in old}
    load = [0.0] * N_FOLDS
    for i, k in folds.items():
        load[k] += durations[i]
    days = defaultdict(list)
    for r in rows:
        if r["id"] not in folds:
            days[r["id"][:8]].append(r["id"])
    for day in sorted(days, key=lambda d: (-sum(durations[i] for i in days[d]), d)):
        k = min(range(N_FOLDS), key=lambda f: (load[f], f))
        load[k] += sum(durations[i] for i in days[day])
        folds.update({i: k for i in days[day]})
    print("fold minutes:", [round(x / 60, 1) for x in load])
    return folds


def hyp_words(
    processor, seq: list[int], frames: list[int], blank: int
) -> list[tuple[str, float, float]]:
    """(word, start s, end s) from emitted tokens: a word starts at a token beginning with '▁'."""
    words: list[list] = []
    for tok, fr in zip(seq, frames):
        if tok == blank or tok >= processor.tokenizer.vocab_size:
            continue
        piece = processor.tokenizer.convert_ids_to_tokens(tok)
        if piece.startswith("▁") or not words:
            words.append([piece.lstrip("▁"), fr, fr])
        else:
            words[-1][0] += piece
            words[-1][2] = fr
    return [(w, s * FRAME, (e + 1) * FRAME) for w, s, e in words]


@torch.inference_mode()
def timestamps(model, processor, audio: np.ndarray) -> list[tuple[str, float, float]]:
    dev = next(model.parameters()).device
    inputs = processor([audio], sampling_rate=SR, return_tensors="pt").to(dev)
    out = model.generate(**inputs)
    seq = out.sequences[0].tolist()
    dur = out.durations[0].tolist()
    frames = list(
        np.cumsum(dur) - np.array(dur)
    )  # frame at which each step was emitted
    return hyp_words(processor, seq[1:], frames[1:], model.config.blank_token_id)


def quietest(audio: np.ndarray, t0: float, t1: float) -> tuple[float, float]:
    """Centre and RMS (dBFS) of the quietest 10 ms window in [t0, t1]."""
    a, b = int(t0 * SR), max(int(t1 * SR), int(t0 * SR) + 160)
    seg = audio[a:b]
    n = len(seg) // 160
    if n == 0:
        return t0, 0.0
    rms = np.sqrt((seg[: n * 160].reshape(n, 160) ** 2).mean(1) + 1e-12)
    i = int(rms.argmin())
    return (a + i * 160 + 80) / SR, 20 * np.log10(rms[i])


def cut_points(ref: str, words, audio: np.ndarray) -> list[tuple[int, float, float]]:
    """Candidate cuts (number of ref tokens before the cut, time, badness)."""
    ref_tokens = ref.split()
    ref_keys = [key(t) for t in ref_tokens]
    ref_idx = [
        i for i, k in enumerate(ref_keys) if k
    ]  # punctuation-only tokens stick to the previous word
    hyp_idx = [j for j, w in enumerate(words) if key(w[0])]
    sm = difflib.SequenceMatcher(
        a=[ref_keys[i] for i in ref_idx],
        b=[key(words[j][0]) for j in hyp_idx],
        autojunk=False,
    )
    cands = []
    for blk in sm.get_matching_blocks():
        for o in range(blk.size - 1):
            rn = ref_idx[blk.a + o + 1]
            hj, hn = words[hyp_idx[blk.b + o]], words[hyp_idx[blk.b + o + 1]]
            t, db = quietest(audio, hj[2], hn[1])
            gap = hn[1] - hj[2]
            if db > -35 and gap < 0.15:
                continue
            sentence_end = ref_tokens[rn - 1][-1] in ".?!" or ref_tokens[rn - 1] in {
                "?",
                "!",
            }
            badness = 1.0 + max(db + 60, 0) / 30 - min(gap, 1.0) - 0.5 * sentence_end
            cands.append((rn, t, badness))
    return cands


def segment(ref: str, cands, total: float) -> list[tuple[float, float, str]] | None:
    """Dynamic programming over candidate cuts: every segment in [MIN_SEG, MAX_SEG], minimal total badness."""
    tokens = ref.split()
    nodes = (
        [(0, 0.0, 0.0)]
        + sorted(cands, key=lambda c: c[1])
        + [(len(tokens), total, 0.0)]
    )
    best = [np.inf] * len(nodes)
    prev = [-1] * len(nodes)
    best[0] = 0.0
    for j in range(1, len(nodes)):
        for i in range(j):
            span = nodes[j][1] - nodes[i][1]
            if (
                best[i] < np.inf
                and MIN_SEG <= span <= MAX_SEG
                and nodes[j][0] > nodes[i][0]
            ):
                cost = (
                    best[i] + nodes[j][2] + 0.5
                )  # 0.5 per segment favours fewer, longer segments
                if cost < best[j]:
                    best[j], prev[j] = cost, i
    if best[-1] == np.inf:
        return None
    path, j = [], len(nodes) - 1
    while j > 0:
        path.append((prev[j], j))
        j = prev[j]
    return [
        (nodes[i][1], nodes[j][1], " ".join(tokens[nodes[i][0] : nodes[j][0]]))
        for i, j in reversed(path)
    ]


def prepare(datasets: list[Path]) -> None:
    rows = build_manifest(datasets)
    splice(rows)
    durations = {r["id"]: len(load_audio(WAVS / f"{r['id']}.wav")) / SR for r in rows}
    folds = make_folds(rows, durations)
    FOLDS.write_text(json.dumps(folds, indent=1, sort_keys=True))

    dev = device()
    model, processor = load_model(BASE_HF, dev)
    segments, dropped, check = [], [], []
    for n, r in enumerate(rows):
        ref = clean(r["ref"])
        if not ref:
            dropped.append((r["id"], "empty reference"))
            continue
        total = durations[r["id"]]
        if total <= MAX_SEG:
            segments.append(
                {
                    "seg": r["id"],
                    "id": r["id"],
                    "fold": folds[r["id"]],
                    "start": 0.0,
                    "end": total,
                    "text": ref,
                }
            )
            continue
        audio = load_audio(WAVS / f"{r['id']}.wav")
        words = timestamps(model, processor, audio)
        cuts = segment(ref, cut_points(ref, words, audio), total)
        if cuts is None:
            dropped.append((r["id"], f"no valid cut path ({total:.0f} s)"))
            continue
        whole = " ".join(w[0] for w in words)
        check.append((r["id"], ref, whole, len(segments), len(cuts)))
        for k, (s, e, text) in enumerate(cuts):
            segments.append(
                {
                    "seg": f"{r['id']}-{k}",
                    "id": r["id"],
                    "fold": folds[r["id"]],
                    "start": round(s, 3),
                    "end": round(e, 3),
                    "text": text,
                }
            )
        print(
            f"{n + 1}/{len(rows)} {r['id']} {total:.0f} s -> {len(cuts)} segments",
            flush=True,
        )

    # cut check: re-transcribe the segments of the cut files, compare with the whole-file decode
    cut_segs = [s for s in segments if s["seg"] != s["id"]]
    hyps = transcribe(
        model,
        processor,
        [load_audio(WAVS / f"{s['id']}.wav", s["start"], s["end"]) for s in cut_segs],
        batch_size=8,
    )
    seg_wer = jiwer.wer(
        [s["text"].lower() for s in cut_segs], [h.lower() for h in hyps]
    )
    whole_wer = jiwer.wer([c[1].lower() for c in check], [c[2].lower() for c in check])
    print(
        f"cut check on {len(check)} files: whole-file WER {whole_wer:.2%}, segments WER {seg_wer:.2%} (lowercase, with punctuation)"
    )
    worst = sorted(
        zip(cut_segs, hyps),
        key=lambda x: -jiwer.wer(x[0]["text"].lower(), x[1].lower() or "∅"),
    )[:8]
    for s, h in worst:
        print(
            f"  {s['seg']} [{s['start']}-{s['end']}]\n    REF {s['text']}\n    HYP {h}"
        )

    kept = []
    for s in segments:
        wps = len(s["text"].split()) / (s["end"] - s["start"])
        if MIN_WPS <= wps <= MAX_WPS:
            kept.append(s)
        else:
            dropped.append((s["seg"], f"{wps:.2f} words/s: {s['text'][:60]}"))
    SEGMENTS.write_text(json.dumps(kept, ensure_ascii=False, indent=1))
    secs = sum(s["end"] - s["start"] for s in kept)
    print(
        f"{len(kept)} segments, {secs / 60:.1f} min, max {max(s['end'] - s['start'] for s in kept):.1f} s"
    )
    print(f"dropped {len(dropped)}:")
    for d in dropped:
        print("  ", *d)
