# Silence trimming

**Question:** does cutting the silences before Parakeet lower the WER, compared with sending the whole dictation?

**Decision:** yes, with Silero VAD and a wide margin. The app transcribes only the speech found by `silero-t0.5-pad1.0-sil1.0` (`SpeechSpans` and `SpeechDetector` in PerroquetCore). The raw audio is still what gets stored.

## Result

374 validated recordings (133 min, 14,820 reference words), 69 variants, one transcription per file per variant. Full tables: [report.md](report.md).

| Variant | WER | CER | ΔWER vs full [95% CI] | ΔCER vs full [95% CI] | Kept audio | Net time gain |
|---|---|---|---|---|---|---|
| `silero-t0.5-pad1.0-sil1.0-edge1.0` | 8.52% | 4.48% | -1.97 pt [-3.24, -0.64] * | -1.26 pt [-2.10, -0.42] * | 80.6% | +8% |
| **`silero-t0.5-pad1.0-sil1.0`** (shipped) | 8.71% | 4.68% | -1.77 pt [-2.86, -0.62] * | -1.06 pt [-1.74, -0.36] * | 80.6% | +10% |
| `energy-db8-pad0.5-sil0.75` (best energy) | 9.69% | 5.30% | -0.80 pt [-1.79, +0.26] | -0.44 pt [-1.06, +0.16] | 84.9% | +13% |
| `full-sil0.5` | 9.93% | 5.31% | -0.56 pt [-1.43, +0.33] | -0.43 pt [-0.97, +0.08] | 100% | -4% |
| `full` | 10.49% | 5.74% | | | 100% | 0 |
| `fsmn-pad0.5` (best FSMN) | 10.53% | 5.62% | +0.04 pt [-1.30, +1.42] | -0.12 pt [-0.91, +0.68] | 72.5% | +18% |

\* the 95% CI excludes 0.

- Only the Silero cut with 1 s of padding beats full audio significantly, in WER and CER, and also in the strict and lax scorings. On the 230 recordings annotated on raw audio the gain is -2.45 pt.
- Adding silence at the edges does not help: against the same cut without it, 1 s gives -0.20 pt [-1.01, +0.62] and 0.5 s +0.60 pt [-0.29, +1.52]. The same holds for full audio (`full-sil0.5`, `full-sil1.0`).
- Tight cuts (padding 0.3 s or less, FSMN without padding, energy gate at 15 dB) are significantly worse: they clip words, mostly as deletions.
- The ASR is deterministic: a second run gave the same 374 × 4 transcripts character for character. The uncertainty is only which recordings are in the set, which the bootstrap measures.
- With 66 variants against `full`, about 3 "significant" results are expected by chance. The shipped setting should be confirmed on recordings annotated after this run.
- Speed: the cut pays only on dictations over 15 s (+14% net); under 15 s the VAD (about 10 ms per file) costs more than it saves.

## Method

- **Test set:** `make_manifest.py` lists every validated recording with its annotated text (`ref`). `annotated_on_raw` marks the references written while listening to the raw audio (from 2026-11-25), as opposed to Oriloq's cut audio.
- **ASR:** same settings as the app (Parakeet TDT v3 CoreML, int8 encoder, ANE, no forced language, fresh decoder state per file).
- **Variants:** `full` (whole audio, baseline); Silero VAD (entry threshold t, exit t - 0.15, min speech 0.15 s, padding, min silence); FSMN-VAD with padding; an energy gate (30 ms frames, speech above the file's 10th-percentile level + D dB). Spans are merged and spliced with 150 ms of zeros. `-edgeX` and `full-silX` add X s of silence before and after.
- **Scoring (`score.py`):** corpus WER and CER on normalized text (lowercase, no punctuation), plus strict (case and punctuation count) and lax (those count half). Significance: paired bootstrap over files, 2000 resamples, seed 0. Net time gain = ASR time of `full` - ASR time of the variant - VAD and splice cost.

## History

1. **Raw vs Oriloq-cut audio (2026-11-25).** 2044 dictations existed both raw and cut by Oriloq. On the 121 validated ones: WER 6.9% raw vs 7.3% cut, not significant (and the references had been written on the cut audio). Blind listening on the 13 most divergent pairs: raw better 7 times, cut 2. Decision: store only raw audio, trim on the fly.
2. **First run, 184 recordings (2026-11-25).** No variant beat `full` significantly (best: `fsmn-pad0.5`, -0.23 pt). Trimming was cancelled.
3. **Second run, 374 recordings (2026-11-26).** The 1 s Silero padding, added among the gentler variants, came out significantly better. Trimming was shipped with it.

## Reproduce

The runner that produced the transcripts (Swift, FluidAudio) was removed once the decision was made; it is in git at commit `5224d41` (`bench/fluidbench/Sources/trimbench`). Any new runner only has to write one JSON per variant in the format `score.py` documents.

```bash
uv run make_manifest.py          # writes manifest.json from the prod dataset
uv run score.py results/<run>    # prints the report
```
