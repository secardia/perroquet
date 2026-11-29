"""Score the encoder-precision run: speed, memory, WER/CER per precision vs `int8`, with a paired bootstrap.

Three scorings of the same transcripts:
- normalized: lowercase, no punctuation (`normalize`), the usual ASR metric;
- strict: raw text, punctuation marks are tokens of their own, case and punctuation count as full errors;
- lax: the strict alignment, but an error that only differs by case or punctuation weighs 0.5.

Input: a run folder with `<precision>.json` (rows {id, ref, hyp, duration, spliced_s, time, annotated_on_raw,
prefilled_by_int8}), `<precision>.meta.json` (encoder size, load time, process peak footprint, error) and
optionally `sysmem.jsonl` (sysmem.py output, labelled by precision). Baseline is `int8`.

Usage: uv run score.py <results/run dir> > report.md
"""

import json
import re
import sys
import unicodedata
from dataclasses import dataclass
from pathlib import Path

import jiwer
import numpy as np

RESAMPLES, SEED = 2000, 0
MINOR_WEIGHT = 0.5
BASELINE = "int8"
BINS = {"< 5 s": (0, 5), "5-15 s": (5, 15), "> 15 s": (15, float("inf"))}
COHERENCE_REF = (
    Path(__file__).parent
    / "../silence-trimming/results/trim-374/silero-t0.5-pad1.0-sil1.0.json"
)
STRICT_KEYS = ("wer_strict", "cer_strict", "wer_lax", "cer_lax")


def normalize(text: str) -> str:
    """Lowercase, apostrophes, hyphens and punctuation turned into spaces, spaces collapsed."""
    text = unicodedata.normalize("NFC", text.lower())
    text = text.replace("’", "'").replace("'", " ").replace("-", " ")
    text = re.sub(r"[^\w\s]", " ", text)
    return re.sub(r"\s+", " ", text).strip()


def strict_tokens(text: str) -> list[str]:
    """Words and punctuation marks as separate tokens, case kept."""
    return re.findall(
        r"\w+|[^\w\s]", unicodedata.normalize("NFC", text.replace("’", "'"))
    )


def is_punct(token: str) -> bool:
    return not re.search(r"\w", token)


def minor_sub(r: str, h: str) -> bool:
    """A substitution that only changes case or punctuation."""
    return r.lower() == h.lower() or (is_punct(r) and is_punct(h))


def strict_and_lax(ref: list[str], hyp: list[str]) -> tuple[int, float]:
    """(strict errors, lax errors) of hyp against ref, from one Levenshtein alignment over the tokens."""
    if not hyp:
        return len(ref), sum(MINOR_WEIGHT if is_punct(t) else 1 for t in ref)
    # jiwer splits on spaces: tokens never contain one, chars are mapped to a placeholder.
    enc = lambda ts: " ".join(t if t != " " else "\u2581" for t in ts)
    out = jiwer.process_words(enc(ref), enc(hyp))
    r, h = out.references[0], out.hypotheses[0]
    strict, lax = 0, 0.0
    for c in out.alignments[0]:
        if c.type == "equal":
            continue
        if c.type == "substitute":
            for a, b in zip(
                r[c.ref_start_idx : c.ref_end_idx], h[c.hyp_start_idx : c.hyp_end_idx]
            ):
                strict += 1
                lax += MINOR_WEIGHT if minor_sub(a, b) else 1
        else:
            span = (
                r[c.ref_start_idx : c.ref_end_idx]
                if c.type == "delete"
                else h[c.hyp_start_idx : c.hyp_end_idx]
            )
            for t in span:
                strict += 1
                lax += MINOR_WEIGHT if is_punct(t) else 1
    return strict, lax


def strict_scores(
    ref_text: str, hyp_text: str
) -> tuple[dict[str, float], dict[str, int]]:
    """Strict and lax word and character errors, with their reference sizes."""
    ref_words, hyp_words = strict_tokens(ref_text), strict_tokens(hyp_text)
    ref_chars = list(unicodedata.normalize("NFC", ref_text.strip().replace("’", "'")))
    hyp_chars = list(unicodedata.normalize("NFC", hyp_text.strip().replace("’", "'")))
    ws, wl = strict_and_lax(ref_words, hyp_words)
    cs, cl = strict_and_lax(ref_chars, hyp_chars)
    errs = {"wer_strict": ws, "wer_lax": wl, "cer_strict": cs, "cer_lax": cl}
    refs = {
        "wer_strict": len(ref_words),
        "wer_lax": len(ref_words),
        "cer_strict": len(ref_chars),
        "cer_lax": len(ref_chars),
    }
    return errs, refs


@dataclass
class FileScore:
    """One file transcribed by one precision: word and character error counts against its reference."""

    sub: int
    dele: int
    ins: int
    wref: int
    cerr: int
    cref: int
    hyp: str
    ref: str
    duration: float
    spliced: float
    time: float
    raw: bool
    prefilled: bool
    errs: dict[str, float]
    refs: dict[str, int]

    @property
    def werr(self) -> int:
        return self.sub + self.dele + self.ins


def score_file(row: dict, ref: str, hyp: str) -> FileScore:
    words = jiwer.process_words(ref, hyp) if hyp else None
    chars = jiwer.process_characters(ref, hyp) if hyp else None
    n_words = len(ref.split())
    errs, refs = strict_scores(row["ref"], row["hyp"])
    return FileScore(
        sub=words.substitutions if words else 0,
        dele=words.deletions if words else n_words,
        ins=words.insertions if words else 0,
        wref=n_words,
        cerr=chars.substitutions + chars.deletions + chars.insertions
        if chars
        else len(ref),
        cref=len(ref),
        hyp=row["hyp"],
        ref=row["ref"],
        duration=row["duration"],
        spliced=row["spliced_s"],
        time=row["time"],
        raw=row.get("annotated_on_raw", False),
        prefilled=row.get("prefilled_by_int8", False),
        errs=errs,
        refs=refs,
    )


def per_file(rows: list[dict]) -> dict[str, FileScore]:
    """id -> scores, skipping empty normalized references."""
    out = {}
    for row in rows:
        ref = normalize(row["ref"])
        if ref:
            out[row["id"]] = score_file(row, ref, normalize(row["hyp"]))
    return out


def bootstrap(
    var: list[FileScore], full: list[FileScore]
) -> dict[str, tuple[float, float, float]]:
    """Paired bootstrap over files (same resamples for both metrics): metric(variant) - metric(full)."""
    idx = np.random.default_rng(SEED).integers(0, len(full), (RESAMPLES, len(full)))
    out = {}
    metrics = [
        ("wer", lambda f: f.werr, lambda f: f.wref),
        ("cer", lambda f: f.cerr, lambda f: f.cref),
    ] + [(k, lambda f, k=k: f.errs[k], lambda f, k=k: f.refs[k]) for k in STRICT_KEYS]
    for kind, err, ref in metrics:
        ve, fe = np.array([err(f) for f in var]), np.array([err(f) for f in full])
        refs = np.array([ref(f) for f in full])
        deltas = (ve[idx].sum(1) - fe[idx].sum(1)) / refs[idx].sum(1)
        lo, hi = np.percentile(deltas, [2.5, 97.5])
        out[kind] = ((ve.sum() - fe.sum()) / refs.sum(), lo, hi)
    return out


def median_ms(xs: list[float]) -> float:
    return float(np.median(xs)) * 1000 if len(xs) else float("nan")


def rtfx(files: list[FileScore], spliced: bool) -> float:
    total = sum(f.time for f in files)
    return (
        sum((f.spliced if spliced else f.duration) for f in files) / total
        if total
        else float("nan")
    )


def summarize(files: list[FileScore], base: list[FileScore]) -> dict:
    boot = bootstrap(files, base)
    return {
        "wer": sum(f.werr for f in files) / sum(f.wref for f in files),
        "cer": sum(f.cerr for f in files) / sum(f.cref for f in files),
        **{
            k: sum(f.errs[k] for f in files) / sum(f.refs[k] for f in files)
            for k in STRICT_KEYS
        },
        "boot": boot,
        "sig": {k: lo > 0 or hi < 0 for k, (_, lo, hi) in boot.items()},
    }


def delta_cell(boot: tuple[float, float, float], significant: bool) -> str:
    d, lo, hi = boot
    return f"{d * 100:+.2f} pt [{lo * 100:+.2f}, {hi * 100:+.2f}]{' *' if significant else ''}"


def mb(n: float | None) -> str:
    return f"{n / 1e6:.0f} MB" if n is not None else "-"


def load_run(
    src: Path,
) -> tuple[dict[str, dict[str, FileScore]], dict[str, dict], dict[str, int | None]]:
    """(scores by precision, meta by precision, sysmem peak MB by precision)."""
    metas = {
        p.name.removesuffix(".meta.json"): json.loads(p.read_text())
        for p in sorted(src.glob("*.meta.json"))
    }
    data = {
        p.stem: per_file(json.loads(p.read_text()))
        for p in sorted(src.glob("*.json"))
        if not p.name.endswith(".meta.json")
    }
    sysmem: dict[str, int | None] = {}
    log = src / "sysmem.jsonl"
    if log.exists():
        for line in log.read_text().splitlines():
            r = json.loads(line)
            sysmem[r["run"].split("/")[-1]] = r["system_peak_delta_mb"]
    return data, metas, sysmem


def main_table(
    names: list[str],
    metas: dict[str, dict],
    data: dict[str, dict[str, FileScore]],
    sysmem: dict[str, int | None],
    ids: list[str],
) -> None:
    base = [data[BASELINE][i] for i in ids]
    print(
        "\n### Speed, memory and quality\n\n"
        "RTFx = total audio / total `transcribe` time. RTFx (spliced) uses the audio the model actually received "
        "(compute-relative); RTFx (raw) uses the recording duration. Latency bins are by raw duration. "
        "System peak = peak increase of system memory over a 3 s baseline (sysmem.py). * = 95% CI excludes 0.\n"
    )
    print(
        "| Precision | Encoder | Load | RTFx (spliced) | RTFx (raw) | Median latency | < 5 s | 5-15 s | > 15 s "
        "| Process peak | System peak | WER | CER | ΔWER vs int8 [95% CI] | ΔCER vs int8 [95% CI] |"
    )
    print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for n in sorted(metas, key=lambda n: (n != BASELINE, n)):
        m = metas[n]
        if n not in data:
            print(f"| {n} | failed: {m.get('error', 'no result')} |" + " |" * 13)
            continue
        files = [data[n][i] for i in ids]
        s = summarize(files, base)
        lat = [
            f"{median_ms([f.time for f in files if lo <= f.duration < hi]):.0f} ms"
            for lo, hi in BINS.values()
        ]
        sm = sysmem.get(n)
        print(
            f"| {n} | {mb(m.get('encoder_bytes'))} | {m.get('load_s', float('nan')):.1f} s "
            f"| {rtfx(files, True):.1f} | {rtfx(files, False):.1f} | {median_ms([f.time for f in files]):.0f} ms "
            f"| {' | '.join(lat)} | {mb(m.get('peak_footprint_bytes'))} | {f'{sm} MB' if sm is not None else '-'} "
            f"| {s['wer']:.2%} | {s['cer']:.2%} "
            f"| {delta_cell(s['boot']['wer'], s['sig']['wer'])} | {delta_cell(s['boot']['cer'], s['sig']['cer'])} |"
        )


def strict_table(
    names: list[str], data: dict[str, dict[str, FileScore]], ids: list[str]
) -> None:
    base = [data[BASELINE][i] for i in ids]
    print(
        "\n### Strict (case and punctuation count) and lax (a case or punctuation error weighs 0.5)\n"
    )
    print(
        "| Precision | WER strict | ΔWER strict [95% CI] | WER lax | ΔWER lax [95% CI] "
        "| CER strict | ΔCER strict [95% CI] | CER lax | ΔCER lax [95% CI] |"
    )
    print("|---|---|---|---|---|---|---|---|---|")
    for n in names:
        s = summarize([data[n][i] for i in ids], base)
        cells = [
            f"{s[k]:.2%} | {delta_cell(s['boot'][k], s['sig'][k])}"
            for k in ("wer_strict", "wer_lax", "cer_strict", "cer_lax")
        ]
        print(f"| {n} | " + " | ".join(cells) + " |")


def subset_table(
    names: list[str], data: dict[str, dict[str, FileScore]], ids: list[str]
) -> None:
    print("\n### Quality by duration bin and subset\n")
    print("(* = 95% CI excludes 0)\n")
    print(
        "| Subset | Files | Ref words | Precision | WER | CER | ΔWER vs int8 [95% CI] | ΔCER vs int8 [95% CI] |"
    )
    print("|---|---|---|---|---|---|---|---|")
    base = data[BASELINE]
    subsets = {
        **{
            f"duration {k}": (lambda f, lo=lo, hi=hi: lo <= f.duration < hi)
            for k, (lo, hi) in BINS.items()
        },
        "annotated on raw": lambda f: f.raw,
        "annotated on cut audio": lambda f: not f.raw,
        "prefilled by int8": lambda f: f.prefilled,
        "not prefilled by int8": lambda f: not f.prefilled,
    }
    for label, pick in subsets.items():
        sub = [i for i in ids if pick(base[i])]
        if not sub:
            continue
        ref = [base[i] for i in sub]
        for n in names:
            s = summarize([data[n][i] for i in sub], ref)
            print(
                f"| {label} | {len(sub)} | {sum(f.wref for f in ref)} | {n} | {s['wer']:.2%} | {s['cer']:.2%} "
                f"| {delta_cell(s['boot']['wer'], s['sig']['wer'])} | {delta_cell(s['boot']['cer'], s['sig']['cer'])} |"
            )


def edit_distance(a: str, b: str) -> float:
    """Word edit distance between two normalized hypotheses, divided by the longer one's length."""
    longest = max(len(a.split()), len(b.split()))
    if longest == 0 or a == b:
        return 0.0
    if not a or not b:
        return 1.0
    out = jiwer.process_words(a, b)
    return (out.substitutions + out.deletions + out.insertions) / longest


def divergences(
    names: list[str], data: dict[str, dict[str, FileScore]], ids: list[str]
) -> None:
    def spread(i: str) -> float:
        hyps = [normalize(data[n][i].hyp) for n in names]
        return sum(
            edit_distance(hyps[x], hyps[y])
            for x in range(len(hyps))
            for y in range(x + 1, len(hyps))
        )

    top = sorted(ids, key=spread, reverse=True)[:5]
    print("\n### Files where the precisions diverge most\n")
    print(
        "Ranked by the sum of pairwise normalized word edit distances between hypotheses.\n"
    )
    print("| id | duration | ref | " + " | ".join(names) + " |")
    print("|---|---|---|" + "---|" * len(names))
    for i in top:
        f = data[names[0]][i]
        print(
            f"| {i[:15]} | {f.duration:.1f} s | {f.ref} | "
            + " | ".join(data[n][i].hyp for n in names)
            + " |"
        )


def coherence(data: dict[str, dict[str, FileScore]]) -> None:
    print("\n### Coherence with the shipped trim-374 run\n")
    print(
        "int8 here against `silero-t0.5-pad1.0-sil1.0` of `silence-trimming/results/trim-374` (same audio, same settings).\n"
    )
    if not COHERENCE_REF.exists():
        print(f"Reference file not found: {COHERENCE_REF.resolve()}")
        return
    old = {r["id"]: r["hyp"] for r in json.loads(COHERENCE_REF.read_text())}
    common = [i for i in data[BASELINE] if i in old]
    bad = [i for i in common if data[BASELINE][i].hyp != old[i]]
    print(
        f"{len(common) - len(bad)} of {len(common)} common recordings identical character for character.\n"
    )
    if bad:
        print("| id | trim-374 hyp | int8 hyp |")
        print("|---|---|---|")
        for i in bad:
            print(f"| {i[:15]} | {old[i]} | {data[BASELINE][i].hyp} |")


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: score.py <results/run dir>")
    data, metas, sysmem = load_run(Path(sys.argv[1]))
    if BASELINE not in data:
        sys.exit(f"no {BASELINE}.json in {sys.argv[1]}")
    names = [BASELINE, *sorted(n for n in data if n != BASELINE)]
    ids = [i for i in data[BASELINE] if all(i in data[n] for n in names)]
    print(f"# Encoder precision report: {Path(sys.argv[1]).name}\n")
    print(
        f"{len(ids)} files, {sum(data[BASELINE][i].wref for i in ids)} reference words, "
        f"baseline `{BASELINE}`, bootstrap {RESAMPLES} resamples (seed {SEED})."
    )
    main_table(names, metas, data, sysmem, ids)
    strict_table(names, data, ids)
    subset_table(names, data, ids)
    if len(names) > 1:
        divergences(names, data, ids)
    coherence(data)


if __name__ == "__main__":
    main()
