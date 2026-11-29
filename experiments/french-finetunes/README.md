# French fine-tunes of Parakeet v3: evaluation plan

**Question:** does an existing French fine-tune of Parakeet TDT 0.6B v3 beat the model the app ships, on our dictations, once it runs the way the app runs it?

**Status:** run on 2026-11-29 (results below). The plan that follows is the method; the deviations are listed at the end of the results.

## Results

378 validated dictations (15,022 reference words, `manifest.json`), Silero-spliced audio exactly as the app (`runner splice`), FluidAudio 0.18.3 `loadLocal`, ANE, greedy, fresh decoder state per file. `base-int8` = the shipped model and setting. Full tables: [`results/app-report.md`](results/app-report.md) (app runtime) and [`results/nemo-report.md`](results/nemo-report.md) (NeMo FP32, files under 15 s).

**App runtime, all files**

| Variant | WER | CER | strict WER | sub/del/ins | ΔWER vs shipped [95% CI] |
|---|---|---|---|---|---|
| **base-int8** (shipped: FluidInference, 6-bit encoder) | 8.68% | 4.69% | 13.46% | 759/285/260 | |
| base-int8v2 (FluidInference, int8 encoder) | 8.85% | 4.69% | 13.62% | 797/267/265 | +0.17 [-0.44, +0.78] |
| archime-int8 | 8.97% | 5.52% | 15.27% | 629/**527**/191 | +0.29 [-0.81, +1.40] |
| archime-int8v2 | 8.79% | 5.34% | 14.94% | 633/**507**/180 | +0.11 [-1.22, +1.37] |
| oriloq-int8 | 7.38% | 3.76% | 12.53% | 616/252/240 | **-1.30 [-2.39, -0.27] \*** |
| **oriloq-int8v2** | **6.80%** | **3.50%** | **11.83%** | 597/209/215 | **-1.88 [-2.92, -0.88] \*** |

**By reference seed** (which model's output the reference was corrected from):

| Variant | Oriloq-seeded (319 files) | Parakeet-seeded (59 files, 1,582 words) |
|---|---|---|
| base-int8 | 8.91% | 6.76% |
| archime-int8v2 | 8.68% | 8.15% (+1.39 [-1.45, +5.01]) |
| oriloq-int8v2 | 6.82% (-2.09 [-3.17, -1.08] \*) | 6.64% (-0.13 [-4.67, +3.58]) |

\* 95% CI of the paired bootstrap (2000 resamples, seed 0) excludes 0.

- **Conversion is validated.** The stock NVIDIA `.nemo` pushed through the same pipeline (`baseconv`) reproduces the shipped model: 8.70% vs 8.68% (6-bit, +0.02 [-0.04, +0.08]), and the int8 encoder gives exactly FluidInference's `Encoder_v2` figures. The NeMo-FP32 vs CoreML gap is the same for the stock model (3.0% WER between transcripts, int8 encoder) as for the candidates (Archime 3.8%, Oriloq 1.4%). So the differences below are the models, not the export.
- **Same footprint.** Encoders are 425 MB (6-bit) and 568 MB (int8), byte-for-byte the sizes of the shipped ones; the other components are unchanged in shape. Speed and RAM are identical between models of the same precision (see [Speed and memory](#speed-and-memory-clean-run)).
- **Oriloq is better, but the evidence is biased.** -1.88 pt (-22% relative) overall, significant; the gain holds on files over 15 s too (-1.84 pt). But 319 of 378 references were corrected starting from Oriloq's own output, which favours it. On the 59 Parakeet-seeded files it is level with the base (6.64% vs 6.76%), and that slice is far too small to conclude (CI ±4 pt). Its strict WER is also lower (11.83% vs 13.46%): it writes punctuation and case closer to our references, as expected from a model trained on similar dictations.
- **Oriloq's int8 encoder beats its 6-bit one** (6.80% vs 7.38%): it was trained with int8 QAT, so `.int8V2` is its right setting.
- **Archime is not usable.** It drops the end of utterances: deletions almost double (285 → 527). In the examples, after a pause it stops ("… dans le dossier src." instead of the full sentence). Probably learned from TV segments cut at sentence ends, and the spliced audio has 150 ms gaps that look like ends. It writes jargon better when it does transcribe ("PyTest").
- **Not done:** FLEURS-fr / English guardrails, the blind re-listen of the most divergent files. Deviations from the plan: Oriloq's reference runtime is our NeMo rebuild, not MLX (the rebuild transcribes coherently and better than the base, which shows the weight mapping is right, but its parity with Oriloq's own MLX runtime was not measured); NeMo runs cover files under 15 s only.

**Verdict:** Oriloq `qat-20261006-e11` is a real candidate. It runs unchanged in FluidAudio. With the int8 encoder it gains 1.9 pt of WER for about 140 MB more RAM. With the 6-bit encoder it gains 1.3 pt for the same RAM as today. **Decision (2026-11-29): Oriloq 6-bit becomes the starting point of our fine-tune** ([`fine-tuning`](../fine-tuning/README.md)). Before switching the app, settle the bias: re-annotate blind the ~50 files where Oriloq and the base disagree most, or wait for more Parakeet-seeded annotations, and run FLEURS-fr. Licence CC-BY-4.0, attribution to NVIDIA and Oriloq. Archime: rejected.

## Reproduce

```bash
# 1. spliced audio (Swift runner, FluidAudio checkout of the app build)
cd runner && swift build -c release --scratch-path ../../../build/ffrunner && cd ..
../../build/ffrunner/release/ffrunner splice manifest.json ../../build/ff-wav
# 2. conversion env: mobius models/stt/parakeet-tdt-v3-0.6b/coreml, `uv sync`, then scipy==1.14.1 numpy==1.26.4
#    (the locked scipy wheel does not load on macOS 27)
python mlx_to_nemo.py archime.nemo oriloq-mlx/model.safetensors oriloq.nemo   # any v3 .nemo works as template
python convert-parakeet.py --nemo-path X.nemo --output-dir X_coreml --compute-precision FLOAT16
python build_model_dir.py X_coreml <FluidAudio v3 cache dir> <model dir>        # 6-bit + int8 encoders, compiled
# 3. transcribe and score
../../build/ffrunner/release/ffrunner transcribe <model dir> int8v2 manifest.json ../../build/ff-wav results/app/X-int8v2.json
python nemo_transcribe.py X.nemo manifest.json ../../build/ff-wav results/nemo/X-nemo.json
uv run score.py results/app > results/app-report.md && uv run parity.py
```

Pinned versions: Archime `main` @ `99e70e9b`, Oriloq MLX tag `qat-20261006-e11`, mobius `main` (2026-11-29), nemo-toolkit 2.3.1, coremltools 9.0b1. Models and audio live in `build/` (not committed).

## Candidates

| | Archime | Oriloq |
|---|---|---|
| Repo | [Archime/parakeet-tdt-0.6b-v3-fr-tv-media](https://huggingface.co/Archime/parakeet-tdt-0.6b-v3-fr-tv-media) | [NeoRoth/oriloq-asr-fr-coreml](https://huggingface.co/NeoRoth/oriloq-asr-fr-coreml) (CoreML) · [NeoRoth/oriloq-asr-fr-mlx](https://huggingface.co/NeoRoth/oriloq-asr-fr-mlx) (MLX FP32) |
| Domain | French TV, radio, podcasts | French dictation |
| Method | encoder frozen, decoder + joint trained (18 M params) | LoRA r16/α32 merged, int8 QAT |
| Published files | one `.nemo` (2.5 GB, FP32) | CoreML encoder (int8 per-channel, 3 input sizes) + `predictor_joint.safetensors` (FP32, CPU); MLX `model.safetensors` |
| Version to pin | `main` (single commit at time of writing; record the hash) | tag `qat-20261006-e11` (the published metrics) and `main` = `qat-20261120-e6` |
| Published FLEURS-fr | 8.71 → 8.74 % (stable) | 5.40 → 7.53 % (worse) |
| Published FLEURS-en | 7.53 → 17.16 % | not published |

Baseline: `FluidInference/parakeet-tdt-0.6b-v3-coreml`, encoder `.int8` (6-bit palette), ANE: WER 8.71 % / CER 4.68 % on 374 validated dictations (`experiments/silence-trimming`).

## Principle: two stages, one test set

Each model is scored twice, so that a bad conversion is never mistaken for a bad model:

1. **Reference runtime** (the model as published): NeMo for Archime, MLX for Oriloq. This measures the model.
2. **App runtime** (FluidAudio, CoreML, ANE, after conversion): this measures what we would ship. The gap between 1 and 2 is the conversion cost and must be small (≤ 0.2 pt WER, see [parity](#4-parity-gate)).

All runs use the same inputs, the same scoring, and the baseline run through the same harness.

## 1. Frozen test set

- `cd experiments/silence-trimming && uv run make_manifest.py` → copy `manifest.json` here as `manifest.json` and commit it. That fixes the list of recordings and references (380 at time of writing). Never regenerate it during this experiment.
- **Input audio = what the app feeds the model:** the raw FLAC spliced by the shipped Silero setting (`silero-t0.5-pad1.0-sil1.0`, 150 ms of zeros between spans). Produce the spliced 16 kHz WAVs **once**, with FluidAudio (the app's own VAD), and use those same files for every model and runtime. Files where detection fails → whole audio, as in the app.
- Also keep the whole-audio variant as a secondary check (it removes the VAD from the comparison).

### Reference bias (important)

The references were corrected starting from a model's output, which favours that model:

- 320 recordings: `transcription_raw.txt` is **Oriloq's** output. A missed Oriloq error stays in the reference and counts as correct for Oriloq.
- 60 recordings: the raw output is the shipped Parakeet's.

So report every result on three slices: **all**, **Oriloq-seeded (320)**, **Parakeet-seeded (60)**. A win for Oriloq that exists only on the Oriloq-seeded slice is not a win. The `modelIdentifier` in `infos.json` gives the slice; add it to the manifest. For a decisive comparison, re-listen to the 30–50 files where the candidates disagree most and fix the references blind (without seeing which model wrote what), then rescore.

## 2. Reference runtime

### Archime (NeMo, any machine; CPU works, slow)

```bash
uv venv --python 3.12 && uv pip install 'nemo_toolkit[asr]==2.6.1'   # version from the model card
```

```python
import nemo.collections.asr as nemo_asr
m = nemo_asr.models.ASRModel.from_pretrained("Archime/parakeet-tdt-0.6b-v3-fr-tv-media")  # pin revision
m.change_decoding_strategy(decoding_cfg=...)  # greedy TDT, as FluidAudio
hyps = m.transcribe(wav_paths, batch_size=1)
```

Run the base `nvidia/parakeet-tdt-0.6b-v3` through the same script: it is the NeMo baseline, and NeMo-base vs FluidAudio-base tells how far the two runtimes differ before any fine-tune is involved.

Windowing: NeMo decodes a file in one pass, FluidAudio in 15 s windows with 2 s overlap. For files > 15 s, either chunk the same way in the script or accept the difference and look at the < 15 s bucket for the clean comparison.

### Oriloq (MLX, on the Mac)

- Try `parakeet-mlx` on `NeoRoth/oriloq-asr-fr-mlx` (tag `qat-20261006-e11`): same architecture, MLX layouts. Whether its `config.json` / key names load in parakeet-mlx as is is **unverified**: if not, map the keys (small script), checking first that the base `mlx-community/parakeet-tdt-0.6b-v3` gives the same output through the same code.
- Cap the MLX cache (`mx.set_cache_limit`): an earlier MLX run here froze the 16 GB Mac.
- Fallback that needs no conversion: the Oriloq app's CLI (`Oriloq transcribe`, see `experiments/asr-engines`). It only accepts clips < 5 s with the installed bundle, so it is a sanity check, not the evaluation.

Output for every run: one JSON per variant in the `score.py` format (rows `{id, ref, hyp, duration, …}`), e.g. `results/ref-runtime/{base-nemo,archime-nemo,base-mlx,oriloq-mlx}.json`.

## 3. App runtime (conversion to FluidAudio)

Target folder layout for `AsrModels.loadLocal(from:version: .v3, encoderPrecision:, encoderComputeUnits: .cpuAndNeuralEngine)`:
`Preprocessor.mlmodelc`, `Encoder.mlmodelc` (6-bit) and/or `Encoder_v2.mlmodelc` (int8), `Decoder.mlmodelc`, `JointDecisionv3.mlmodelc`, `parakeet_vocab.json`.

### Archime: standard path

1. `mobius` (`models/stt/parakeet-tdt-v3-0.6b/coreml`, Python 3.10, coremltools 9.0b1, torch 2.7, nemo 2.3.1): `convert-parakeet.py convert --nemo-path parakeet-tdt-0.6b-v3-fr-tv-media.nemo --compute-precision FLOAT16`. If NeMo 2.3.1 refuses a `.nemo` saved by 2.6.1, re-save the model from 2.6.1 with only its weights restored into a 2.3.1 instance (`state_dict`), the architecture being identical.
2. Encoder in **both** precisions the app can use: 6-bit palette (what ships today, like-for-like) and int8 per-channel (`parakeet-ultra/coreml/quantize_encoder_int8.py`).
3. Copy `Preprocessor.mlmodelc` and `parakeet_vocab.json` from the FluidInference repo (tokenizer unchanged; check `vocab_size` = 8192 in the `.nemo` config).
4. Rename to the FluidAudio names, `xcrun coremlcompiler compile`.

### Oriloq: two possible routes

- **Route A (recommended): MLX → NeMo → mobius.** Load the base `nvidia/parakeet-tdt-0.6b-v3` in NeMo, overwrite its weights with Oriloq's MLX FP32 weights (reverse key map, transpose conv weights back to PyTorch layout), `save_to("oriloq.nemo")`, then the same steps as Archime. Gate: the rebuilt `.nemo` must reproduce the MLX transcripts of stage 2 (≥ 99 % identical on the test set) before conversion.
- Route B: reuse Oriloq's CoreML encoder directly. Not recommended: it is a multi-function encoder (501/1501/3001 frames) where FluidAudio expects one fixed 1501-frame window, and its decoder/joint are not CoreML. It would need FluidAudio changes: out of scope.

Note: Oriloq was trained with int8 QAT, so its natural CoreML form is int8 per-channel; also score it with the 6-bit encoder, but expect the int8 one to be its fair result.

### Runner

A small Swift CLI (copy of the removed runner at commit `5224d41`, `bench/fluidbench/Sources/trimbench`) that takes a model folder and the spliced WAVs, calls `loadLocal`, transcribes each file with a fresh decoder state, writes the `score.py` JSON. Or `fluidaudiocli transcribe --local-model-dir <dir> --model-version v3` in a loop. The baseline goes through the **same** runner, loaded from a local copy of the FluidInference folder.

Variants: `base-6bit` (= `full.json`, the reference for `score.py`), `base-int8`, `archime-6bit`, `archime-int8`, `oriloq-6bit`, `oriloq-int8`.

## 4. Parity gate

Before reading any app-runtime WER:

- `mobius compare-components.py` on the unquantized export: component outputs close to PyTorch.
- WER between the stage-2 transcripts and the FluidAudio transcripts of the same model (not against the references): ≤ 0.5 % on files < 15 s. Larger → the conversion is broken, fix it before going on.

## 5. Scoring

```bash
uv run ../silence-trimming/score.py results/app-runtime > report.md   # full.json = base-6bit
```

Report, per variant and per slice (all / Oriloq-seeded / Parakeet-seeded / duration < 15 s, 15–60 s, > 60 s):

- corpus WER and CER, normalized and strict (case + punctuation count: both fine-tunes may write differently, e.g. numbers);
- ΔWER vs `base-6bit` with the paired bootstrap 95 % CI already in `score.py`;
- substitutions / deletions / insertions;
- the 10 files with the largest disagreement, with all hypotheses side by side, listened to.

**Guardrails** (same runtime for all, ideally app runtime): FLEURS fr_fr test and a 500-utterance LibriSpeech test-clean subset, each base vs candidate. We dictate in French but mix in English words: a candidate that loses English (Archime: 7.5 → 17.2 % on FLEURS-en) may break those.

**Speed and RAM**, app runtime only, protocol of `experiments/asr-engines` (RTFx, median latency per bucket, process peak, system peak via sysmem), one model per process. Expected: same as base for the same encoder precision.

## 6. Decision

A candidate is worth shipping if, in the app runtime:

1. ΔWER vs `base-6bit` is negative with a 95 % CI excluding 0 on **all** and on the **Parakeet-seeded** slice (or the blind re-listen confirms it);
2. FLEURS-fr does not worsen by more than 0.5 pt, and the English check does not visibly break mixed dictations;
3. speed and RAM unchanged within noise.

Shipping it (download URL, `modelIdentifier`, `loadLocal`, licence attribution CC-BY-4.0) is a separate app task. If neither wins, the numbers still serve as baselines for our own fine-tune (`experiments/fine-tuning`): Archime is exactly our recipe E1 trained on other data.

## Order of work

1. Frozen manifest + spliced WAVs (+ slice column).
2. Base in NeMo and in FluidAudio runner → runtime gap.
3. Archime: NeMo run, conversion, parity, app run. (cheapest, do first)
4. Oriloq: MLX run, MLX → NeMo rebuild, conversion, parity, app run.
5. Scoring, guardrails, speed/RAM, blind re-listen of top disagreements, report table in this README.

## Speed and memory (clean run)

`./bench.sh`, then `python3 bench_report.py`. Each run is its own process, on an otherwise idle Mac M5 16 GB, on mains power, with `caffeinate`. There are 3 rounds, and the order of the variants rotates each round. Before each timed run, a 5-file priming run warms the ANE compile cache, which is the app's normal case. Each timed run covers all 378 spliced files after one warm-up. The figures are medians over the rounds.

| Variant | median latency | p90 | RTFx | load (cached) | process footprint | system memory (loaded, after run) |
|---|---|---|---|---|---|---|
| archime-int8 | 56 ms | 272 ms | 164× | 0.11 s | 57 MB | +486 MB, +1186 MB (range +621…+1244) |
| archime-int8v2 | 57 ms | 273 ms | 161× | 0.11 s | 59 MB | +595 MB, +1030 MB (range +999…+1214) |
| base-int8 | 57 ms | 248 ms | 167× | 0.11 s | 50 MB | +572 MB, +1138 MB (range +680…+1273) |
| base-int8v2 | 57 ms | 249 ms | 165× | 0.11 s | 62 MB | +587 MB, +1155 MB (range +736…+1473) |
| oriloq-int8 | 58 ms | 231 ms | 173× | 0.11 s | 57 MB | +478 MB, +860 MB (range +87…+910) |
| oriloq-int8v2 | 58 ms | 235 ms | 172× | 0.11 s | 51 MB | +589 MB, +980 MB (range +891…+1048) |

- **Speed**: all variants are equivalent, with a median of about 57 ms per file. Oriloq is slightly faster on long files (p90 231 ms vs 248 ms) because it emits fewer tokens. The 372–542 ms reported earlier were distorted by other jobs running at the same time.
- **Load**: 0.11 s once the ANE cache is warm. The first load of a new model, for example after an update, compiles for the ANE and takes 10–12 s.
- **Memory**: the "process footprint" column above does **not** measure the model. On the ANE, the weights live in kernel wired memory, which no process is charged for. `ffrunner` stays around 65 MB and `aned` around 3 MB (read as root with `footprint`). The real cost is the system's "wired down" delta around a load (`./mem.sh`, Perroquet closed, 3 rounds, `results/wired-mem.txt`). It falls back to within ±50 MB once the process quits.

| Model | 6-bit encoder (`int8`) | int8 encoder (`int8v2`) |
|---|---|---|
| base (shipped) | 491 MB | 623 MB |
| Oriloq | 490 MB | 637 MB |
| Archime | 459 MB | 626 MB |

  Between models of the same precision, the gaps are within the noise between rounds (about ±60 MB). The int8 encoder costs about 130 MB more than the 6-bit one, in line with the file sizes (568 vs 425 MB). The best variant, Oriloq with the int8 encoder, therefore costs about 140 MB more than what ships today. Oriloq with the 6-bit encoder costs the same as today, for -1.30 pt of WER.
