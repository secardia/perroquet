# Encoder precision

**Question:** is the encoder the app ships (FluidAudio `.int8`, in fact the 6-bit palettized `Encoder.mlmodelc`, 425 MB) the right choice against `.int8V2` (`Encoder_v2.mlmodelc`, per-channel int8) and `.int4` (`EncoderInt4.mlmodelc`), in WER/CER, speed and RAM?

**Decision (2026-11-29):** keep `int8` (the 6-bit palettized encoder) for good. `int8-v2` is not better and holds more system RAM (+22% in the cached run); `int4` is clearly worse. No change to the app.

**Reading rule (fixed before looking at the numbers):** a precision replaces `int8` only if it beats it significantly in WER (95% CI of ΔWER entirely below 0), or if it is not significantly worse in WER **and** uses at least 20% less system RAM. Applied mechanically to the table below, the rule selects **no precision**: `int8-v2` is not significantly better (ΔWER -0.19 pt, CI [-0.78, +0.37]) and uses more system RAM, not less; `int4` is significantly worse.

## Result

378 validated recordings (134 min, 15,022 reference words), audio as the app sends it (raw audio spliced with `speech_spans.json`), one transcription per file per precision. Full tables: [report.md](report.md) (reference run `results/full-cached`, all three encoders already downloaded and compiled; the first run, `results/full`, gave the same transcripts character for character).

| Precision | Encoder | RTFx (spliced) | Median latency | Process peak | System peak | WER | CER | ΔWER vs int8 [95% CI] | ΔCER vs int8 [95% CI] |
|---|---|---|---|---|---|---|---|---|---|
| **`int8`** (shipped) | 446 MB | 164.4 | 58 ms | 133 MB | 629 MB | 8.92% | 4.81% | | |
| `int8-v2` | 601 MB | 159.9 | 58 ms | 126 MB | 766 MB | 8.73% | 4.69% | -0.19 pt [-0.78, +0.37] | -0.12 pt [-0.47, +0.22] |
| `int4` | 300 MB | 143.6 | 59 ms | 129 MB | 371 MB | 14.05% | 8.05% | +5.13 pt [+3.66, +6.67] * | +3.24 pt [+2.31, +4.28] * |

\* the 95% CI excludes 0. Encoder size is allocated bytes on disk.

- **Quality:** `int8-v2` is statistically indistinguishable from `int8` in every scoring (normalized, strict, lax) and in every duration bin and subset except one: on the 59 recordings whose pre-filled text came from Parakeet int8, `int8-v2` is worse (+2.21 pt [+0.42, +4.11]), which is the bias the plan expected (the reference was seeded by int8). On the other 319 it is -0.47 pt [-1.07, +0.11].
- **`int4`** is significantly worse everywhere (+5.13 pt WER overall, +13.7 pt under 5 s, +3.8 pt over 15 s) and returned an empty transcription for 6 files of 378 (`int8-v2`: 0).
- **Speed:** median latency is within 2% for the three (58-59 ms; 132-143 ms over 15 s). RTFx (spliced) is 164.4 for `int8`, 159.9 for `int8-v2` (-3%) and 143.6 for `int4` (-13%); the first run gave -3% and -14%. Differences are not tested statistically.
- **RAM:** peak system memory increase over baseline, cached run: `int8` +629 MB, `int8-v2` +766 MB (+22%), `int4` +371 MB (-41%). The first run, where `int8` was loaded from its compile cache but `int8-v2` and `int4` were downloaded and compiled inside the sampling window, gave +500 / +1002 / +571 MB, so it overstated the cost of `int8-v2`; do not use it for RAM. Even the cached figures vary by about 100-150 MB between runs (the Mac had a browser and Claude open, baseline about 14 GB used), so only the order of magnitude is reliable. Process footprint is about 125-135 MB for all (the ANE memory is outside the process). By the rule, `int4`'s RAM saving does not matter since it is significantly worse in WER.
- **int4 loading:** loaded on the ANE with no hang: 13.3 s in the first run (first-time compile; `int8-v2` 15.6 s, `int8` 0.2 s), 8.5 s in the cached run (`int8-v2` 9.0 s, `int8` 13.2 s: the cache is not always reused).
- **Coherence check not met:** `int8` here reproduces the shipped `silero-t0.5-pad1.0-sil1.0` transcripts of `silence-trimming/results/trim-374` on 363 of 374 common recordings, not all. A rerun of `int8` alone gave identical transcripts, so the ASR is deterministic today. For all 11 mismatches the audio sent is the same length as trim-374's (spliced length minus the 150 ms gaps equals its `kept_s`), including two single-segment files where trim-374's text also equals its whole-audio text. The cause is therefore not the splice: the old runner ran on a different software stack (a local FluidAudio checkout documented as 0.5.1 in its `bench/RESULTS.md`, a separate model copy, an earlier macOS), which cannot be rebuilt here. 9 of the 11 are recordings over 20 s, with small wording differences (an added "euh", a "?" for a "."). The comparison between the three precisions is unaffected (same stack, same run), but the absolute WER of `int8` differs slightly from `silence-trimming`'s.
- **Where precisions diverge most:** mostly very short or noisy clips, where `int4` produces unrelated words ("Don't stay fair.") or nothing, and `int8` and `int8-v2` differ by one or two words.

## Method

- **Test set:** `make_manifest.py` lists the validated recordings of the prod dataset with their text, `speech_spans.json` path, `annotated_on_raw` (reference written while listening to raw audio, from 2026-11-25) and `prefilled_by_int8` (`infos.json` names the Parakeet model). The folder holds 380; 2 have an empty reference and are skipped, so 378, all with spans (the full-audio fallback is never exercised).
- **ASR:** the app's settings: FluidAudio 0.18.3, Parakeet TDT v3, encoder on `.cpuAndNeuralEngine`, `language: nil`, greedy decoding, fresh decoder state per file, warm-up on 1 s of silence. Only `encoderPrecision` changes.
- **Audio:** the 16 kHz FLAC spliced with the speech ranges, 150 ms of silence between them (the runner re-implements `SpeechSpans.spliced` line by line).
- **Runs:** one precision per process (Swift runner, now removed), under `guard.py` (memory watchdog) and `sysmem.py` (system memory sampled every 100 ms, 3 s baseline), order int8, int8-v2, int4. Timing covers `transcribe` only. Load is capped at 10 minutes. `./run.sh` twice: `full` (first time, includes the downloads) and `full-cached`.
- **Scoring (`score.py`):** same as `silence-trimming`: corpus WER and CER on normalized text, strict and lax variants, paired bootstrap over files (2000 resamples, seed 0) for Δ vs `int8`. RTFx = total audio / total ASR time; "spliced" uses the audio the model received.

## Reproduce

The runner that produced the transcripts and the memory figures (`runner/` in Swift with FluidAudio, `run.sh`, `guard.py`, `sysmem.py`, `footprint.py`) was removed once the decision was made; it is in git at commit `91fe925`. Any new runner only has to write, per precision, the `<precision>.json`, `<precision>.meta.json` and `sysmem.jsonl` that `score.py` documents.

```bash
uv run make_manifest.py              # writes manifest.json from the prod dataset
uv run score.py results/<run-name> > report.md
```
