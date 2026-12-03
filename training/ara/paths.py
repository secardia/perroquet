"""Where everything lives. Code is in training/; generated files in cache/ and output/ at the repo root (not committed).

cache/ can be deleted at any time: raw/ is downloaded again, formatted/ rebuilt by `ara base` and `ara prepare`.
output/ is what a training produces and must be kept: one folder per run, the shipped models among them.
"""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TRAINING = ROOT / "training"
CONVERT = TRAINING / "convert"
RUNNER = ROOT / "build" / "ffrunner" / "release" / "ffrunner"

CACHE = ROOT / "cache"
RAW = CACHE / "raw"  # downloaded as is
TEMPLATE_NEMO = (
    RAW / "parakeet-tdt-0.6b-v3.nemo"
)  # nvidia's .nemo: template of `ara base` and `ara export` (config, tokenizer, preprocessor)
FORMATTED = CACHE / "formatted"  # the minimum a training reads
BASE_HF = (
    FORMATTED / "oriloq-hf"
)  # transformers copy of Oriloq, made once by `ara base`
DATA = (
    FORMATTED / "data"
)  # manifest.json, wav/, folds.json, segments.json, rebuilt by `ara prepare`
WAVS = DATA / "wav"
MANIFEST = DATA / "manifest.json"
FOLDS = DATA / "folds.json"
SEGMENTS = DATA / "segments.json"

OUTPUT = (
    ROOT / "output"
)  # <run>/{fold<k>/, foldall/, report.md, card.json, coreml/}, compare-*.md
PREFILL_BACKUPS = OUTPUT / "prefill"

APP_SUPPORT = Path.home() / "Library" / "Application Support"
DATASETS = [
    APP_SUPPORT / "Perroquet" / "FineTuningDataset",
    APP_SUPPORT / "Perroquet Dev" / "FineTuningDataset",
]
APP_MODEL = (
    APP_SUPPORT / "Perroquet" / "Models" / "parakeet-local"
)  # loaded by Transcriber.swift when present
FLUIDAUDIO_V3 = (
    APP_SUPPORT / "FluidAudio" / "Models" / "parakeet-tdt-0.6b-v3"
)  # Preprocessor and vocab for exports

# modelIdentifier in infos.json -> seed (which model pre-filled the text the reference was corrected from)
SEEDS = {
    "FluidInference/parakeet-tdt-0.6b-v3-coreml": "parakeet",
    "NeoRoth/oriloq-asr-fr-coreml": "oriloq",
}


def seed_of(model_id: str) -> str:
    return SEEDS.get(model_id) or model_id.removeprefix("perroquet/")
