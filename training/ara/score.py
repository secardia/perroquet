"""Out-of-fold report: each variant's transcriptions of every dictation against the references, per slice.

The scorings of experiments/silence-trimming/score.py, plus case and punctuation on their own:
- WER, CER: lowercase, punctuation, apostrophes and hyphens out (normalize), the usual ASR metric;
- +case: case kept, punctuation out; +punct: lowercase, each punctuation mark a token;
- strict WER, strict CER: raw text, case and punctuation count as full errors;
- lax WER: the strict alignment, but an error that only differs by case or punctuation weighs 0.5.
Each variant against the baseline: Δ in points, * when the 95% paired bootstrap interval over dictations excludes 0.
A variant scored with fixed weights (`ara eval`) marks the dictations it trained on as seen: those flatter it. For each
such variant that left out enough dictations (MIN_UNSEEN), every slice is also given on the dictations it never saw.
"""

import json
import re
import unicodedata
from pathlib import Path

import jiwer
import numpy as np

from .paths import OUTPUT

RESAMPLES, SEED, N_FOLDS = 2000, 0, 5
MINOR_WEIGHT = 0.5
MIN_UNSEEN = 30
# (column, key): key_e / key_n are the errors and reference size of each dictation
METRICS = [
    ("WER", "w"),
    ("+case", "wc"),
    ("+punct", "wp"),
    ("strict WER", "ws"),
    ("lax WER", "wl"),
    ("CER", "c"),
    ("strict CER", "cs"),
]


def nfc(text: str) -> str:
    return unicodedata.normalize("NFC", text.replace("’", "'"))


def words(text: str) -> list[str]:
    """Words without punctuation, apostrophes and hyphens; case kept."""
    text = nfc(text).replace("'", " ").replace("-", " ")
    return re.sub(r"[^\w\s]", " ", text).split()


def normalize(text: str) -> str:
    return " ".join(words(text.lower()))


def strict_tokens(text: str) -> list[str]:
    """Words and punctuation marks as separate tokens, case kept."""
    return re.findall(r"\w+|[^\w\s]", nfc(text))


def is_punct(token: str) -> bool:
    return not re.search(r"\w", token)


def minor_sub(r: str, h: str) -> bool:
    """A substitution that only changes case or punctuation."""
    return r.lower() == h.lower() or (is_punct(r) and is_punct(h))


def align(ref: list[str], hyp: list[str]) -> tuple[int, int, int, float]:
    """(substitutions, deletions, insertions, lax errors) of hyp against ref, over tokens."""
    if not hyp:
        return 0, len(ref), 0, sum(MINOR_WEIGHT if is_punct(t) else 1 for t in ref)
    if not ref:
        return 0, 0, len(hyp), float(len(hyp))
    enc = lambda ts: " ".join(
        t if t != " " else "▁" for t in ts
    )  # jiwer splits on spaces
    out = jiwer.process_words(enc(ref), enc(hyp))
    r, h = out.references[0], out.hypotheses[0]
    lax = 0.0
    for c in out.alignments[0]:
        rs, hs = r[c.ref_start_idx : c.ref_end_idx], h[c.hyp_start_idx : c.hyp_end_idx]
        if c.type == "substitute":
            lax += sum(MINOR_WEIGHT if minor_sub(a, b) else 1 for a, b in zip(rs, hs))
        elif c.type != "equal":
            lax += sum(
                MINOR_WEIGHT if is_punct(t) else 1
                for t in (rs if c.type == "delete" else hs)
            )
    return out.substitutions, out.deletions, out.insertions, lax


def counts(ref: str, hyp: str) -> dict[str, float]:
    out: dict[str, float] = {}

    def put(key, r, h):
        s, d, i, lax = align(r, h)
        out[f"{key}_e"], out[f"{key}_n"] = s + d + i, len(r)
        return s, d, i, lax

    out["sub"], out["del"], out["ins"], _ = put(
        "w", normalize(ref).split(), normalize(hyp).split()
    )
    put("wc", words(ref), words(hyp))
    put("wp", strict_tokens(ref.lower()), strict_tokens(hyp.lower()))
    _, _, _, lax = put("ws", strict_tokens(ref), strict_tokens(hyp))
    out["wl_e"], out["wl_n"] = lax, out["ws_n"]
    put("c", list(normalize(ref)), list(normalize(hyp)))
    put("cs", list(nfc(ref).strip()), list(nfc(hyp).strip()))
    return out


def rate(rows, key) -> float:
    return (
        100
        * sum(r[f"{key}_e"] for r in rows)
        / max(1, sum(r[f"{key}_n"] for r in rows))
    )


def boot(a, b, key):
    """Δ rate of b against a and its 95% CI, paired over dictations."""
    rng = np.random.default_rng(SEED)
    ae, an, be = (
        np.array([r[k] for r in rows])
        for rows, k in ((a, f"{key}_e"), (a, f"{key}_n"), (b, f"{key}_e"))
    )
    idx = rng.integers(0, len(a), (RESAMPLES, len(a)))
    d = 100 * (be[idx].sum(1) - ae[idx].sum(1)) / np.maximum(1, an[idx].sum(1))
    return 100 * (be.sum() - ae.sum()) / max(1, an.sum()), *np.percentile(
        d, [2.5, 97.5]
    )


def pooled(name: str) -> list[dict]:
    """The out-of-fold rows of the 5 folds of a run; raises if a fold is missing."""
    rows = []
    for k in range(N_FOLDS):
        f = OUTPUT / name / f"fold{k}" / "oof.json"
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
    seen = {v: {i for i in ids if rows[i].get("seen")} for v, rows in data.items()}

    def slices_of(sel: list[str], suffix: str) -> dict[str, list[str]]:
        seeds = sorted({base[i]["seed"] for i in sel})
        parts = {
            **{
                f"{s}-seeded{suffix}": [i for i in sel if base[i]["seed"] == s]
                for s in seeds
            },
            f"< 15 s{suffix}": [i for i in sel if base[i]["duration"] < 15],
            f">= 15 s{suffix}": [i for i in sel if base[i]["duration"] >= 15],
        }
        # outside the full set, a slice of a few files is noise
        return {
            f"all{suffix}": sel,
            **{k: v for k, v in parts.items() if not suffix or len(v) >= MIN_UNSEEN},
        }

    slices = slices_of(ids, "")
    for v in data:
        unseen = [i for i in ids if i not in seen[v]]
        if seen[v] and len(unseen) >= MIN_UNSEEN:
            slices |= slices_of(unseen, f", never seen by {v}")
    out = []
    for label, sel in slices.items():
        out += [
            f"\n### {label} ({len(sel)} files, {sum(base[i]['w_n'] for i in sel)} words)\n",
            f"| Variant | seen | WER | ΔWER vs {baseline} [95% CI] | "
            + " | ".join(m for m, _ in METRICS[1:])
            + " | sub/del/ins |",
            "|---|---|---|---|" + "---|" * (len(METRICS) - 1) + "---|",
        ]
        a = [base[i] for i in sel]
        for v, rows in data.items():
            b = [rows[i] for i in sel]
            cells = []
            for _, key in METRICS:
                d, lo, hi = boot(a, b, key)
                star = "*" if lo > 0 or hi < 0 else ""
                cells.append((rate(b, key), d, lo, hi, star))
            r, d, lo, hi, star = cells[0]
            main = (
                ["", ""]
                if v == baseline
                else ["", f"{d:+.2f} pt [{lo:+.2f}, {hi:+.2f}]{' *' if star else ''}"]
            )
            rest = [
                f"{c[0]:.2f}%" + ("" if v == baseline else f" ({c[1]:+.2f}{c[4]})")
                for c in cells[1:]
            ]
            sdi = "/".join(
                str(int(sum(x[k] for x in b))) for k in ("sub", "del", "ins")
            )
            n_seen = sum(i in seen[v] for i in sel)
            out.append(
                f"| {v} | {n_seen} | {r:.2f}% | {main[1]} | "
                + " | ".join(rest)
                + f" | {sdi} |"
            )
    return "\n".join(out) + "\n"


def summaries(name: str) -> list[dict]:
    return [
        json.loads((OUTPUT / name / f"fold{k}" / "summary.json").read_text())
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
        f"| {k} | {s['best_step']} | {s['dev_wer'] or 0:.4f} | {s.get('test_wer_lower', 0):.4f} | {s['minutes']} |"
        for k, s in enumerate(folds)
    ]
    lines.append(
        f"\nSuggested steps for the final model (median best step × 1.25): **{suggested_steps(name)}**\n"
    )
    path = OUTPUT / name / "report.md"
    path.write_text("\n".join(lines) + report([name], baseline))
    return path


def write_comparison(names: list[str], baseline: str = "baseline") -> Path:
    path = OUTPUT / f"compare-{'-vs-'.join(names)}.md"
    head = [
        f"# {baseline} vs {', '.join(names)}: every dictation scored by each model\n",
        f"- `{baseline}`: Oriloq, 6-bit, not fine-tuned.",
        (
            "- `<name>`: cross-validation of the recipe on today's data, each dictation scored by the fold model that"
            " did not train on it."
        ),
        "- `<name>-cv`: the 5 fold models of a past release, each re-scored on today's same fold.",
        (
            "- `<name>-final`: the model trained on all its data. `seen` counts the dictations it trained on: on those"
            " its score is flattered."
        ),
        "- Columns after ΔWER: rate (Δ in points vs the baseline, * = 95% CI excludes 0). See `ara/score.py`.",
    ]
    path.write_text("\n".join(head) + "\n" + report(names, baseline))
    return path


def suggested_steps(name: str) -> int:
    best = sorted(s["best_step"] for s in summaries(name))
    return round(np.median(best) * 1.25 / 50) * 50 or 50
