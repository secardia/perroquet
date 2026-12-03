"""From a final run to a FluidAudio model folder: merge, .nemo, CoreML, 6-bit encoder, model card.

1. merge (here): the unpalettized base weights plus W + (alpha/r)·B·A on q/k/v/o and the trained decoder,
   encoder_projector and joint head, written as a NeMo state dict (the CoreML export palettizes the encoder itself).
2. convert environment (training/convert, pinned NeMo 2.3.1 and coremltools 9.0b1): to_nemo.py loads it into the base
   template .nemo (nvidia's: Oriloq has the same config, tokenizer and preprocessor), mobius/convert-parakeet.py exports the CoreML packages, build_model_dir.py makes the FluidAudio folder.
Output: output/<name>/{coreml/, card.json}; coreml/model_id.txt is the id written in infos.json.
"""

import json
import shutil
import subprocess
from datetime import date

import torch
from safetensors.torch import load_file

from .nemo_to_hf import hf_to_nemo, nemo_state_dict
from .paths import BASE_HF, CACHE, CONVERT, FLUIDAUDIO_V3, OUTPUT, ROOT, TEMPLATE_NEMO


def merge(run_dir, out) -> None:
    args = json.loads((run_dir / "log.jsonl").read_text().splitlines()[0])["args"]
    scale = args["alpha"] / args["rank"]
    hf = load_file(str(BASE_HF / "model.safetensors"))
    trained = load_file(str(run_dir / "trainable.safetensors"))
    merged = 0
    for key, value in trained.items():
        if key.endswith(".lora_A"):
            prefix = key.removesuffix(".lora_A")
            w = hf[prefix + ".weight"]
            hf[prefix + ".weight"] = (
                w + scale * (trained[prefix + ".lora_B"] @ value)
            ).to(w.dtype)
            merged += 1
        elif not key.endswith(".lora_B"):
            assert key in hf and hf[key].shape == value.shape, key
            hf[key] = value
    state = hf_to_nemo(hf, list(nemo_state_dict(str(TEMPLATE_NEMO))))
    torch.save(state, out)
    print(
        f"merged {merged} LoRA pairs, {len(trained) - 2 * merged} full tensors -> {len(state)} NeMo tensors"
    )


def convert(*cmd: str) -> None:
    subprocess.run(
        ["uv", "run", "--project", str(CONVERT), "python", *cmd],
        cwd=CONVERT / "mobius",
        check=True,
    )


def export(name: str, run: str) -> None:
    run_dir = OUTPUT / run / "foldall"
    model = OUTPUT / name
    work = CACHE / "export" / name
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True, exist_ok=True)
    merge(run_dir, work / "state.pt")
    convert(
        str(CONVERT / "to_nemo.py"),
        str(TEMPLATE_NEMO),
        str(work / "state.pt"),
        str(work / f"{name}.nemo"),
    )
    convert(
        "convert-parakeet.py",
        "--nemo-path",
        str(work / f"{name}.nemo"),
        "--output-dir",
        str(work / "mlpackages"),
        "--compute-precision",
        "FLOAT16",
    )
    convert(
        str(CONVERT / "build_model_dir.py"),
        str(work / "mlpackages"),
        str(FLUIDAUDIO_V3),
        str(model / "coreml"),
    )
    model_id = f"perroquet/{name}"
    (model / "coreml" / "model_id.txt").write_text(model_id + "\n")
    summary = json.loads((run_dir / "summary.json").read_text())
    args = json.loads((run_dir / "log.jsonl").read_text().splitlines()[0])["args"]
    commit = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=True,
    ).stdout.strip()
    card = {
        "model_id": model_id,
        "date": date.today().isoformat(),
        "run": run,
        "steps": summary["steps_run"],
        "recipe": {
            k: args[k]
            for k in (
                "rank",
                "alpha",
                "lora_dropout",
                "lr_lora",
                "lr_dec",
                "qat_frac",
                "max_steps",
            )
        },
        "args": args,
        "commit": commit,
        "precision": f"trained in {'float32' if args['amp'] == 'none' else args['amp'] + ' autocast'}; shipped encoder 6-bit k-means palettized, decoder and joint fp16",
        "base": "Oriloq (NeoRoth/oriloq-asr-fr-mlx, tag qat-20261006-e11), itself a fine-tune of nvidia/parakeet-tdt-0.6b-v3",
        "license": "CC-BY-4.0: derived from NVIDIA Parakeet TDT 0.6B v3 and Oriloq; fine-tuned by Perroquet on its own dictations",
        "cross_validation": f"output/{run}/report.md",
    }
    (model / "card.json").write_text(json.dumps(card, ensure_ascii=False, indent=1))
    shutil.rmtree(work)
    print(f"{model_id} -> {model / 'coreml'}")
