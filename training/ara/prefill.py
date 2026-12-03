"""Re-transcribe the dictations still to annotate with a model, so annotation starts from its (better) output.

Only Pending_Recordings whose text was never edited (transcription.txt == transcription_raw.txt) are touched.
An id present in several datasets (a Dev copy of a prod dictation) is transcribed once and written to every copy.
Before writing, the texts and infos.json of every touched folder are saved to output/prefill/<model>-<time>.tgz.
Each folder gets transcription.txt = transcription_raw.txt = the new text, and infos.json modelIdentifier = the model id.
"""

import json
import subprocess
import tarfile
import time
from collections import defaultdict
from pathlib import Path

from .paths import PREFILL_BACKUPS
from .runner import runner, transcribe


def pending(datasets: list[Path]) -> dict[str, list[Path]]:
    """id -> folders of that dictation still unedited, over all datasets."""
    out: dict[str, list[Path]] = defaultdict(list)
    for root in datasets:
        folder = root / "Pending_Recordings"
        for d in sorted(folder.iterdir()) if folder.exists() else []:
            raw, cur = d / "transcription_raw.txt", d / "transcription.txt"
            if (
                (d / "audio.flac").exists()
                and raw.exists()
                and cur.exists()
                and raw.read_text().strip() == cur.read_text().strip()
            ):
                out[d.name].append(d)
    return out


def prefill(model_dir: Path, datasets: list[Path]) -> None:
    model_id = (model_dir / "model_id.txt").read_text().strip()
    todo = pending(datasets)
    work = (
        PREFILL_BACKUPS / f"{model_id.split('/')[-1]}-{time.strftime('%Y%m%d-%H%M%S')}"
    )
    work.mkdir(parents=True)
    rows = [
        {
            "id": i,
            "path": str(ds[0] / "audio.flac"),
            "duration": 0.0,
            "ref": "",
            "annotated_on_raw": False,
            "seed": "",
        }
        for i, ds in todo.items()
    ]
    (work / "manifest.json").write_text(json.dumps(rows))
    subprocess.run(
        [str(runner()), "splice", str(work / "manifest.json"), str(work / "wav")],
        check=True,
    )
    transcribe(model_dir, work / "manifest.json", work / "wav", work / "hyp.json")
    hyps = {r["id"]: r["hyp"] for r in json.loads((work / "hyp.json").read_text())}

    with tarfile.open(work.with_suffix(".tgz"), "w:gz") as tar:
        for folders in todo.values():
            for d in folders:
                for f in ("transcription.txt", "transcription_raw.txt", "infos.json"):
                    tar.add(d / f, arcname=str(d.relative_to(d.parents[3]) / f))
    written = changed = empty = 0
    for i, folders in todo.items():
        text = hyps[i]
        empty += not text.strip()
        for d in folders:
            if (d / "transcription.txt").read_text().strip() != (
                d / "transcription_raw.txt"
            ).read_text().strip():
                continue  # edited while we were transcribing
            changed += text.strip() != (d / "transcription.txt").read_text().strip()
            (d / "transcription_raw.txt").write_text(text)
            (d / "transcription.txt").write_text(text)
            info = json.loads((d / "infos.json").read_text())
            info["modelIdentifier"] = model_id
            (d / "infos.json").write_text(json.dumps(info, indent=2))
            written += 1
    for p in (work / "wav").glob("*.wav"):
        p.unlink()
    print(
        f"{written} folders written with {model_id} ({len(todo)} dictations, {changed} texts changed, {empty} empty)"
    )
    print(
        f"backup: {work.with_suffix('.tgz')} (extract in ~/Library/Application Support to restore)"
    )
