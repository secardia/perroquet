"""The Swift runner (training/runner): Silero splicing and CoreML transcription with FluidAudio, as the app does."""

import subprocess
from pathlib import Path

from .paths import ROOT, RUNNER, TRAINING


def runner() -> Path:
    """Path of the release build, built on first use. FluidAudio comes from the app's Xcode package checkout."""
    if not RUNNER.exists():
        subprocess.run(
            [
                "swift",
                "build",
                "-c",
                "release",
                "--scratch-path",
                str(ROOT / "build" / "ffrunner"),
            ],
            cwd=TRAINING / "runner",
            check=True,
        )
    return RUNNER


def transcribe(model_dir: Path, manifest: Path, wavs: Path, out: Path) -> None:
    """CoreML 6-bit encoder on the ANE, greedy, fresh decoder state per file; rows {id, ref, hyp, ...} in out."""
    subprocess.run(
        [
            str(runner()),
            "transcribe",
            str(model_dir),
            "int8",
            str(manifest),
            str(wavs),
            str(out),
        ],
        check=True,
    )
