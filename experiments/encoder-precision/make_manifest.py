"""Build the test set: manifest.json listing every validated recording with its annotated text.

Usage: uv run make_manifest.py [Validated_Recordings folder (default: the prod dataset)]
Rows: {id, path, duration, ref, annotated_on_raw, spans_path, prefilled_by_int8}.
annotated_on_raw is true when the reference was written after 2026-11-25, i.e. while listening to the raw audio
rather than Oriloq's cut audio. spans_path is the recording's speech_spans.json, null when it has none (the app
then transcribes the whole audio). prefilled_by_int8 is true when Parakeet int8 wrote the pre-filled text.
"""

import json
import sys
from datetime import datetime
from pathlib import Path
from typing import TypedDict

ROOT = Path(__file__).parent
DEFAULT_SRC = (
    Path.home()
    / "Library/Application Support/Perroquet/FineTuningDataset/Validated_Recordings"
)
SRC = Path(sys.argv[1]) if len(sys.argv) > 1 else DEFAULT_SRC
RAW_ANNOTATION_START = datetime(2026, 11, 25).timestamp()
PARAKEET_MODEL_ID = "FluidInference/parakeet-tdt-0.6b-v3-coreml"


class Row(TypedDict):
    id: str
    path: str
    duration: float
    ref: str
    annotated_on_raw: bool
    spans_path: str | None
    prefilled_by_int8: bool


rows: list[Row] = []
for d in sorted(SRC.iterdir()):
    info, ref_file = d / "infos.json", d / "transcription.txt"
    audio = next((d / n for n in ("audio.flac", "audio.wav") if (d / n).exists()), None)
    if audio is None or not info.exists() or not ref_file.exists():
        continue
    ref = ref_file.read_text().strip()
    if not ref:
        continue
    infos = json.loads(info.read_text())
    spans = d / "speech_spans.json"
    rows.append(
        {
            "id": d.name,
            "path": str(audio.resolve()),
            "duration": float(infos["duration"]),
            "ref": ref,
            "annotated_on_raw": ref_file.stat().st_mtime >= RAW_ANNOTATION_START,
            "spans_path": str(spans.resolve()) if spans.exists() else None,
            "prefilled_by_int8": infos.get("modelIdentifier") == PARAKEET_MODEL_ID,
        }
    )

rows.sort(key=lambda r: r["duration"])
(ROOT / "manifest.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1))
print(
    f"{len(rows)} recordings, {sum(r['duration'] for r in rows) / 60:.1f} min, "
    f"{sum(r['annotated_on_raw'] for r in rows)} annotated on raw, "
    f"{sum(r['spans_path'] is not None for r in rows)} with spans, "
    f"{sum(r['prefilled_by_int8'] for r in rows)} prefilled by int8"
)
