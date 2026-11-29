"""Shared helpers: device, audio loading, features, greedy TDT transcription with the transformers model."""

import json
from pathlib import Path

import numpy as np
import soundfile as sf
import torch
from transformers import AutoProcessor, ParakeetForTDT

from .paths import MANIFEST

SR = 16000


def device() -> torch.device:
    return torch.device(
        "cuda"
        if torch.cuda.is_available()
        else "mps"
        if torch.backends.mps.is_available()
        else "cpu"
    )


def load_audio(path: Path, start: float = 0.0, end: float | None = None) -> np.ndarray:
    audio, sr = sf.read(
        path,
        dtype="float32",
        start=int(start * SR),
        stop=None if end is None else int(end * SR),
    )
    assert sr == SR and audio.ndim == 1, (path, sr, audio.shape)
    return audio


def load_model(model_dir: Path, dev: torch.device) -> tuple[ParakeetForTDT, object]:
    processor = AutoProcessor.from_pretrained(model_dir)
    model = ParakeetForTDT.from_pretrained(model_dir, dtype=torch.float32).to(dev)
    return model, processor


def manifest() -> list[dict]:
    return json.loads(MANIFEST.read_text())


@torch.inference_mode()
def transcribe(
    model,
    processor,
    audios: list[np.ndarray],
    batch_size: int = 4,
    max_seconds: float = 60.0,
) -> list[str]:
    """Greedy TDT decoding, one pass over each whole audio (no 15 s windows), longest first to limit padding.
    A batch holds at most batch_size files and max_seconds of padded audio (long files go alone)."""
    model.eval()
    order = sorted(range(len(audios)), key=lambda i: -len(audios[i]))
    out: dict[int, str] = {}
    dev = next(model.parameters()).device
    b = 0
    while b < len(order):
        n = max(1, min(batch_size, int(max_seconds * SR // len(audios[order[b]]))))
        idx = order[b : b + n]
        b += n
        inputs = processor(
            [audios[i] for i in idx], sampling_rate=SR, return_tensors="pt"
        ).to(dev)
        seqs = model.generate(**inputs)
        seqs = seqs.sequences if hasattr(seqs, "sequences") else seqs
        for i, text in zip(idx, processor.batch_decode(seqs, skip_special_tokens=True)):
            out[i] = text.strip()
        if dev.type == "mps":
            torch.mps.empty_cache()
    return [out[i] for i in range(len(audios))]
