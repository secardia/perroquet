"""WER between the NeMo (FP32) and FluidAudio (CoreML) transcripts of the same model, files under 15 s."""

import json
import sys
from pathlib import Path

import jiwer

sys.path.insert(0, str(Path(__file__).parent.parent / "silence-trimming"))
from score import normalize

for m in ("base", "archime", "oriloq"):
    nemo = {
        r["id"]: r["hyp"]
        for r in json.loads(Path(f"results/nemo/{m}-nemo.json").read_text())
    }
    for p in ("int8", "int8v2"):
        app = {
            r["id"]: r["hyp"]
            for r in json.loads(Path(f"results/app/{m}-{p}.json").read_text())
        }
        ids = [i for i in nemo if normalize(nemo[i])]
        w = jiwer.wer(
            [normalize(nemo[i]) for i in ids], [normalize(app[i]) for i in ids]
        )
        same = sum(nemo[i].strip() == app[i].strip() for i in ids)
        print(
            f"{m}-{p}: NeMo vs CoreML WER {100 * w:.2f}%, identical {same}/{len(ids)}"
        )
