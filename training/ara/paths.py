"""Where everything lives. Code is in training/, every generated file in build/training/ (not committed)."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TRAINING = ROOT / "training"
CONVERT = TRAINING / "convert"
RUNNER = ROOT / "build" / "ffrunner" / "release" / "ffrunner"

WORK = ROOT / "build" / "training"
BASE = WORK / "base"  # oriloq.nemo and oriloq-hf, made once by `ara base`
BASE_NEMO = BASE / "oriloq.nemo"
BASE_HF = BASE / "oriloq-hf"
DATA = (
    WORK / "data"
)  # manifest.json, wav/, folds.json, segments.json, rebuilt by `ara prepare`
WAVS = DATA / "wav"
MANIFEST = DATA / "manifest.json"
FOLDS = DATA / "folds.json"
SEGMENTS = DATA / "segments.json"
RUNS = WORK / "runs"  # runs/<name>/fold<k>|foldall/
MODELS = WORK / "models"  # models/<name>/{card.json, coreml/}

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
