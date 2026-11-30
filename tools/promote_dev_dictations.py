#!/usr/bin/env python3
"""Move the dictations validated in Perroquet Dev into Perroquet's (prod) dataset.

    tools/promote_dev_dictations.py            show what would happen
    tools/promote_dev_dictations.py --apply    do it (both apps must be quit)

For each folder of Dev's Validated_Recordings with a non-empty transcription.txt:
- it moves to prod's Validated_Recordings;
- prod's Pending_Recordings copy of the same id, if any, is deleted (it is now annotated);
- a prod Validated_Recordings copy of the same id is replaced if Dev's validatedAt is newer, otherwise Dev's copy is
  left in Dev and reported.
Dev dictations with an empty text stay in Dev. Every folder that is moved, replaced or deleted is first saved to
~/Library/Application Support/Perroquet/Backups/promote-<time>.tgz.
"""

import argparse
import json
import shutil
import subprocess
import sys
import tarfile
import time
from pathlib import Path

SUPPORT = Path.home() / "Library" / "Application Support"
PROD = SUPPORT / "Perroquet" / "FineTuningDataset"
DEV = SUPPORT / "Perroquet Dev" / "FineTuningDataset"
BACKUPS = SUPPORT / "Perroquet" / "Backups"
VALIDATED, PENDING = "Validated_Recordings", "Pending_Recordings"
APPS = ["Perroquet", "Perroquet Dev"]


def validated_at(folder: Path) -> float:
    try:
        return json.loads((folder / "infos.json").read_text()).get("validatedAt", 0.0)
    except (OSError, ValueError):
        return 0.0


def has_text(folder: Path) -> bool:
    ref = folder / "transcription.txt"
    return ref.exists() and bool(ref.read_text().strip())


def running_apps() -> list[str]:
    return [
        a
        for a in APPS
        if subprocess.run(
            ["pgrep", "-x", a], capture_output=True, check=False
        ).returncode
        == 0
    ]


def plan() -> tuple[list[tuple[str, Path, list[Path]]], list[str]]:
    """(action, dev folder, prod folders to remove first) per dictation to move, and the skipped ones."""
    moves, skipped = [], []
    source = DEV / VALIDATED
    for d in sorted(source.iterdir()) if source.exists() else []:
        if not d.is_dir() or d.name.startswith("."):
            continue
        if not has_text(d):
            skipped.append(f"{d.name}: empty text, stays in Dev")
            continue
        prod_validated, prod_pending = (
            PROD / VALIDATED / d.name,
            PROD / PENDING / d.name,
        )
        if prod_validated.exists() and validated_at(prod_validated) >= validated_at(d):
            skipped.append(
                f"{d.name}: prod's validated copy is as recent or newer, stays in Dev"
            )
            continue
        remove = [p for p in (prod_validated, prod_pending) if p.exists()]
        action = (
            "replace prod validated"
            if prod_validated.exists()
            else ("move, drop prod pending" if prod_pending.exists() else "move")
        )
        moves.append((action, d, remove))
    return moves, skipped


def backup(folders: list[Path]) -> Path:
    BACKUPS.mkdir(parents=True, exist_ok=True)
    path = BACKUPS / f"promote-{time.strftime('%Y%m%d-%H%M%S')}.tgz"
    with tarfile.open(path, "w:gz") as tar:
        for f in folders:
            tar.add(f, arcname=str(f.relative_to(SUPPORT)))
    return path


def main() -> None:
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    ap.add_argument(
        "--apply",
        action="store_true",
        help="move the folders (default: only show the plan)",
    )
    args = ap.parse_args()

    moves, skipped = plan()
    for action, d, _ in moves:
        print(f"{action:24} {d.name}")
    for s in skipped:
        print(f"{'skip':24} {s}")
    if not moves:
        print("nothing to move")
        return
    if not args.apply:
        print(
            f"\n{len(moves)} to move. Re-run with --apply (Perroquet and Perroquet Dev quit)."
        )
        return
    if running := running_apps():
        sys.exit(
            f"quit {' and '.join(running)} first: the app keeps the lists in memory"
        )

    print(
        "backup:",
        backup([d for _, d, _ in moves] + [p for _, _, r in moves for p in r]),
    )
    (PROD / VALIDATED).mkdir(parents=True, exist_ok=True)
    for _, d, remove in moves:
        for p in remove:
            shutil.rmtree(p)
        shutil.move(d, PROD / VALIDATED / d.name)
    print(f"moved {len(moves)} dictations to prod")


if __name__ == "__main__":
    main()
