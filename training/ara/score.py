"""Out-of-fold report: each variant's transcriptions of every dictation against the references, per slice.

WER after normalize() (lowercase, punctuation, apostrophes and hyphens out), CER, and strict WER (case and punctuation
count). ΔWER against the baseline with a 95% paired bootstrap interval over dictations; * when it excludes 0.
The normalization and strict tokenization are those of experiments/silence-trimming/score.py.
"""

import json
import re
import unicodedata
from pathlib import Path

import jiwer
import numpy as np

from .paths import RUNS

RESAMPLES, SEED, N_FOLDS = 2000, 0, 5


def normalize(text: str) -> str:
    text = unicodedata.normalize("NFC", text.lower())
    text = text.replace("’", "'").replace("'", " ").replace("-", " ")
    text = re.sub(r"[^\w\s]", " ", text)
    return re.sub(r"\s+", " ", text).strip()


def strict_tokens(text: str) -> list[str]:
    """Words and punctuation marks as separate tokens, case kept."""
    return re.findall(
        r"\w+|[^\w\s]", unicodedata.normalize("NFC", text.replace("’", "'"))
    )


def counts(ref: str, hyp: str) -> dict[str, int]:
    r, h = normalize(ref), normalize(hyp)
    w = jiwer.process_words(r or "∅", h or "")
    c = jiwer.process_characters(r or "∅", h or "")
    rs, hs = strict_tokens(ref), strict_tokens(hyp)
    s = jiwer.process_words(" ".join(rs) or "∅", " ".join(hs)) if hs else None
    return {
        "we": w.substitutions + w.deletions + w.insertions,
        "wn": len(r.split()),
        "sub": w.substitutions,
        "del": w.deletions,
        "ins": w.insertions,
        "ce": c.substitutions + c.deletions + c.insertions,
        "cn": len(r),
        "wse": s.substitutions + s.deletions + s.insertions if s else len(rs),
        "wsn": len(rs),
    }


def rate(rows, e, n) -> float:
    return 100 * sum(r[e] for r in rows) / max(1, sum(r[n] for r in rows))


def boot(a, b, e, n):
    """ΔWER of b against a and its 95% CI, paired over dictations."""
    rng = np.random.default_rng(SEED)
    ae, an, be = (
        np.array([r[k] for r in rows]) for rows, k in ((a, e), (a, n), (b, e))
    )
    idx = rng.integers(0, len(a), (RESAMPLES, len(a)))
    d = 100 * (be[idx].sum(1) - ae[idx].sum(1)) / an[idx].sum(1)
    return 100 * (be.sum() - ae.sum()) / an.sum(), *np.percentile(d, [2.5, 97.5])


def pooled(name: str) -> list[dict]:
    """The out-of-fold rows of the 5 folds of a run; raises if a fold is missing."""
    rows = []
    for k in range(N_FOLDS):
        f = RUNS / name / f"fold{k}" / "oof.json"
        if not f.exists():
            raise FileNotFoundError(f"{name}: fold {k} not finished ({f})")
        rows += json.loads(f.read_text())
    return rows


def report(names: list[str], baseline: str) -> str:
    data = {
        n: {r["id"]: {**counts(r["ref"], r["hyp"]), **r} for r in pooled(n)}
        for n in [baseline, *names]
    }
    base = data[baseline]
    ids = sorted(base)
    seeds = sorted({base[i]["seed"] for i in ids})
    slices = {
        "all": ids,
        **{f"{s}-seeded": [i for i in ids if base[i]["seed"] == s] for s in seeds},
        "< 15 s": [i for i in ids if base[i]["duration"] < 15],
        ">= 15 s": [i for i in ids if base[i]["duration"] >= 15],
    }
    out = []
    for label, sel in slices.items():
        out += [
            f"\n### {label} ({len(sel)} files, {sum(base[i]['wn'] for i in sel)} words)\n",
            f"| Variant | WER | CER | strict WER | sub/del/ins | ΔWER vs {baseline} [95% CI] |",
            "|---|---|---|---|---|---|",
        ]
        a = [base[i] for i in sel]
        for v, rows in data.items():
            b = [rows[i] for i in sel]
            d, lo, hi = boot(a, b, "we", "wn")
            delta = (
                ""
                if v == baseline
                else f"{d:+.2f} pt [{lo:+.2f}, {hi:+.2f}]{' *' if lo > 0 or hi < 0 else ''}"
            )
            sdi = "/".join(str(sum(r[k] for r in b)) for k in ("sub", "del", "ins"))
            out.append(
                f"| {v} | {rate(b, 'we', 'wn'):.2f}% | {rate(b, 'ce', 'cn'):.2f}% | {rate(b, 'wse', 'wsn'):.2f}% | {sdi} | {delta} |"
            )
    return "\n".join(out) + "\n"


def summaries(name: str) -> list[dict]:
    return [
        json.loads((RUNS / name / f"fold{k}" / "summary.json").read_text())
        for k in range(N_FOLDS)
    ]


def write_report(name: str, baseline: str = "baseline") -> Path:
    folds = summaries(name)
    lines = [
        f"# {name}: out-of-fold cross-validation\n",
        "| Fold | best step | dev WER | test WER (lowercase) | minutes |",
        "|---|---|---|---|---|",
    ]
    lines += [
        f"| {k} | {s['best_step']} | {s['dev_wer']:.4f} | {s.get('test_wer_lower', 0):.4f} | {s['minutes']} |"
        for k, s in enumerate(folds)
    ]
    lines.append(
        f"\nSuggested steps for the final model (median best step × 1.25): **{suggested_steps(name)}**\n"
    )
    path = RUNS / name / "report.md"
    path.write_text("\n".join(lines) + report([name], baseline))
    return path


def suggested_steps(name: str) -> int:
    best = sorted(s["best_step"] for s in summaries(name))
    return round(np.median(best) * 1.25 / 50) * 50 or 50
