"""ara: fine-tune Parakeet on the validated dictations and ship the result to the app. See training/README.md.

ara base <oriloq-mlx.safetensors> <hf-v3-dir>   once: the starting weights (needs cache/raw/parakeet-tdt-0.6b-v3.nemo)
ara prepare                     manifest, spliced audio, folds, segments from the validated dictations
ara cv <name> [fit options]     baseline + 5 folds + report (resumable: finished folds are skipped)
ara fit --fold k|all ...        one training run (what cv and final call)
ara final <name> [--steps N]    train on 100% (steps default: the cv suggestion)
ara eval <name>                 score the final model <name> on the 5 folds, as run <name>-final
ara compare <run>...            baseline vs these runs on the same dictations -> output/compare-*.md
ara export <name>               merge, .nemo, CoreML 6-bit -> output/<name>/coreml
ara install <name>              copy to the folder the app loads (restart Perroquet); this release's
                                evaluations (baseline, *-final, compare-*.md) move to output/<name>/evals/
ara prefill <name>              re-transcribe the dictations still to annotate with this model
"""

import argparse
import shutil
import subprocess
import sys

from . import paths


def fit(argv: list[str]) -> None:
    from .train import main

    main(argv)


def run_fold(name: str, fold: str, extra: list[str]) -> None:
    if (paths.OUTPUT / name / f"fold{fold}" / "summary.json").exists():
        print(f"skip {name} fold {fold} (done)")
        return
    # one process per run: frees the GPU between folds, and a crash costs one fold only
    subprocess.run(
        [
            sys.executable,
            "-m",
            "ara.cli",
            "fit",
            "--fold",
            fold,
            "--name",
            name,
            *extra,
        ],
        check=True,
    )


def cv(name: str, extra: list[str]) -> None:
    from .score import write_report

    for k in range(5):
        run_fold("baseline", str(k), ["--max-steps", "0"])
    for k in range(5):
        run_fold(name, str(k), extra)
    print("report:", write_report(name))


def final(name: str, steps: int | None, extra: list[str]) -> None:
    from .score import suggested_steps

    steps = steps or suggested_steps(name)
    print(f"final {name}: {steps} steps on 100% of the data")
    run_fold(name, "all", ["--max-steps", str(steps), *extra])


def evaluate(name: str) -> None:
    for k in range(5):
        run_fold("baseline", str(k), ["--max-steps", "0"])
    weights = paths.OUTPUT / name / "foldall" / "trainable.safetensors"
    for k in range(5):
        run_fold(f"{name}-final", str(k), ["--max-steps", "0", "--init", str(weights)])


def base(mlx: str, hf_config: str) -> None:
    from .export import convert
    from .nemo_to_hf import nemo_to_hf

    nemo = paths.CACHE / "oriloq.nemo"  # only a step towards oriloq-hf
    nemo.parent.mkdir(parents=True, exist_ok=True)
    convert(
        str(paths.CONVERT / "mlx_to_nemo.py"), str(paths.TEMPLATE_NEMO), mlx, str(nemo)
    )
    nemo_to_hf(str(nemo), hf_config, str(paths.BASE_HF))
    nemo.unlink()


def archive_evals(name: str) -> None:
    """The runs that compared this release with the previous one were scored on this release's dictations: they stay
    with the release, and the next cycle scores its baseline again on its own data (run_fold skips finished runs)."""
    evals = paths.OUTPUT / name / "evals"
    for p in sorted(paths.OUTPUT.iterdir()):
        if (
            p.name == "baseline"
            or p.name.endswith("-final")
            or p.name.startswith("compare-")
        ):
            evals.mkdir(exist_ok=True)
            shutil.move(str(p), str(evals / p.name))
            print("moved", p.name, "to", evals)


def install(name: str) -> None:
    src = paths.OUTPUT / name / "coreml"
    shutil.rmtree(paths.APP_MODEL, ignore_errors=True)
    paths.APP_MODEL.parent.mkdir(parents=True, exist_ok=True)
    shutil.copytree(src, paths.APP_MODEL)
    print(
        f"{name} installed in {paths.APP_MODEL}; restart Perroquet. Delete that folder to go back to the download."
    )
    archive_evals(name)


def main() -> None:
    ap = argparse.ArgumentParser(
        prog="ara",
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("base")
    p.add_argument("mlx")
    p.add_argument("hf_config")
    sub.add_parser("prepare")
    sub.add_parser("fit", add_help=False)
    p = sub.add_parser("cv")
    p.add_argument("name")
    p = sub.add_parser("final")
    p.add_argument("name")
    p.add_argument("--steps", type=int)
    p = sub.add_parser("eval")
    p.add_argument("name")
    p = sub.add_parser("compare")
    p.add_argument("runs", nargs="+")
    p = sub.add_parser("export")
    p.add_argument("name")
    p.add_argument("--run", help="run to export (default: the same name)")
    p = sub.add_parser("install")
    p.add_argument("name")
    p = sub.add_parser("prefill")
    p.add_argument("name")
    args, extra = ap.parse_known_args()

    if args.cmd == "fit":
        return fit(extra)
    if extra and args.cmd not in ("cv", "final"):
        ap.error(f"unknown arguments: {extra}")
    if args.cmd == "base":
        base(args.mlx, args.hf_config)
    elif args.cmd == "prepare":
        from .data import prepare

        prepare(paths.DATASETS)
    elif args.cmd == "cv":
        cv(args.name, extra)
    elif args.cmd == "final":
        final(args.name, args.steps, extra)
    elif args.cmd == "eval":
        evaluate(args.name)
    elif args.cmd == "compare":
        from .score import write_comparison

        print("report:", write_comparison(args.runs))
    elif args.cmd == "export":
        from .export import export

        export(args.name, args.run or args.name)
    elif args.cmd == "install":
        install(args.name)
    elif args.cmd == "prefill":
        from .prefill import prefill

        prefill(paths.OUTPUT / args.name / "coreml", paths.DATASETS)


if __name__ == "__main__":
    main()
