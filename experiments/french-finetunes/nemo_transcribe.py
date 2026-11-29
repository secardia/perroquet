"""Reference runtime: transcribe the spliced WAVs under 15 s with NeMo (PyTorch, CPU, FP32, greedy TDT).

Files under 15 s are one encoder window in FluidAudio too, so NeMo vs FluidAudio differ only by the export.
    python nemo_transcribe.py <model.nemo> <manifest.json> <wavdir> <out.json>
"""

import json
import sys
from pathlib import Path

import torch
from nemo.collections.asr.models import ASRModel


def main(nemo: str, manifest: str, wavdir: str, out: str) -> None:
    torch.set_num_threads(4)
    rows = [r for r in json.loads(Path(manifest).read_text()) if r["duration"] < 15]
    model = ASRModel.restore_from(nemo, map_location="cpu").eval()
    paths = [str(Path(wavdir) / f"{r['id']}.wav") for r in rows]
    with torch.inference_mode():
        hyps = model.transcribe(paths, batch_size=8, verbose=False)
    res = [
        {**r, "hyp": h.text if hasattr(h, "text") else h} for r, h in zip(rows, hyps)
    ]
    Path(out).write_text(json.dumps(res, ensure_ascii=False, indent=1))
    print(f"wrote {len(res)} rows to {out}")


if __name__ == "__main__":
    main(*sys.argv[1:5])
