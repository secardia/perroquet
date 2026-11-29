"""Score every variant of a results folder against `base-int8.json` (the shipped model), per slice.

Reuses the normalization and strict tokenization of ../silence-trimming/score.py.
Rows: {id, ref, hyp, duration, seed, ...}; seed = which model's output the reference was corrected from.
Usage: uv run score.py results/app [baseline-variant]
"""

import json
import sys
from pathlib import Path

import jiwer
import numpy as np

sys.path.insert(0, str(Path(__file__).parent.parent / "silence-trimming"))
from score import normalize, strict_scores

RESAMPLES, SEED = 2000, 0


def counts(ref: str, hyp: str) -> dict[str, int]:
    r, h = normalize(ref), normalize(hyp)
    assert r, f"empty reference: {ref!r}"
    w = jiwer.process_words(r, h)
    c = jiwer.process_characters(r, h)
    errs, sizes = strict_scores(ref, hyp)
    return {
        "we": w.substitutions + w.deletions + w.insertions,
        "wn": len(r.split()),
        "sub": w.substitutions,
        "del": w.deletions,
        "ins": w.insertions,
        "ce": c.substitutions + c.deletions + c.insertions,
        "cn": len(r),
        "wse": errs["wer_strict"],
        "wsn": sizes["wer_strict"],
    }


def rate(rows, e, n):
    return 100 * sum(r[e] for r in rows) / max(1, sum(r[n] for r in rows))


def boot(a, b, e, n):
    """95% CI of rate(b) - rate(a), paired over files."""
    rng = np.random.default_rng(SEED)
    ae, an = np.array([r[e] for r in a]), np.array([r[n] for r in a])
    be = np.array([r[e] for r in b])
    idx = rng.integers(0, len(a), (RESAMPLES, len(a)))
    d = 100 * (be[idx].sum(1) - ae[idx].sum(1)) / an[idx].sum(1)
    return 100 * (be.sum() - ae.sum()) / an.sum(), *np.percentile(d, [2.5, 97.5])


def main():
    src = Path(sys.argv[1])
    base_name = sys.argv[2] if len(sys.argv) > 2 else "base-int8"
    data = {}
    for f in sorted(src.glob("*.json")):
        rows = json.loads(f.read_text())
        data[f.stem] = {r["id"]: {**counts(r["ref"], r["hyp"]), **r} for r in rows}
    base = data[base_name]
    ids = sorted(base)
    slices = {
        "all": ids,
        "parakeet-seeded": [i for i in ids if base[i]["seed"] == "parakeet"],
        "oriloq-seeded": [i for i in ids if base[i]["seed"] == "oriloq"],
        "< 15 s": [i for i in ids if base[i]["duration"] < 15],
        ">= 15 s": [i for i in ids if base[i]["duration"] >= 15],
    }
    for name, sel in slices.items():
        print(
            f"\n### {name} ({len(sel)} files, {sum(base[i]['wn'] for i in sel)} words)\n"
        )
        print(
            f"| Variant | WER | CER | strict WER | sub/del/ins | ΔWER vs {base_name} [95% CI] |"
        )
        print("|---|---|---|---|---|---|")
        a = [base[i] for i in sel]
        for v, rows in data.items():
            if not all(i in rows for i in sel):
                continue
            b = [rows[i] for i in sel]
            d, lo, hi = boot(a, b, "we", "wn")
            sig = " *" if lo > 0 or hi < 0 else ""
            delta = "" if v == base_name else f"{d:+.2f} pt [{lo:+.2f}, {hi:+.2f}]{sig}"
            sdi = "/".join(str(sum(r[k] for r in b)) for k in ("sub", "del", "ins"))
            print(
                f"| {v} | {rate(b, 'we', 'wn'):.2f}% | {rate(b, 'ce', 'cn'):.2f}% | {rate(b, 'wse', 'wsn'):.2f}% | {sdi} | {delta} |"
            )


if __name__ == "__main__":
    main()
