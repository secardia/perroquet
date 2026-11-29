# Fine-tuning Parakeet TDT 0.6B v3 on our dictations

**Question:** can we fine-tune Parakeet TDT v3 on the annotated dictations (RTX 3060 first, Mac M5 as a second route, no rented GPU), and bring the result back into the app (FluidAudio, CoreML) without losing speed or general French?

**Verdict:** yes, on paper. Nobody has published a 0.6B fine-tune on a 12 GB card, so every memory and time figure below is an estimate to confirm with a short pilot. Nothing in this report has been run: it is research plus a reading of the code.

- **Three goals, three different tools** (see [Goals and model anatomy](#goals-and-model-anatomy)): their voice goes to the encoder, their manner of speaking (French with English words, formatting, the model's habit of drifting into English mid-dictation) goes to the decoder and joint, and proper nouns are **not** a fine-tuning job: they are a separate app feature (FluidAudio vocabulary boosting).
- **Main recipe:** LoRA on the encoder attention (voice) plus full training of decoder + joint, about 18 M parameters (manner of speaking), in one run. Tokenizer, preprocessor and TDT durations stay unchanged. Training goes through PyTorch + Hugging Face `transformers` (`ParakeetForTDT`) + PEFT, on the 3060 or on the Mac GPU, because its TDT loss is plain PyTorch. All of that is **[unverified]** until a pilot run.
- **Plan B and control (NeMo, 3060 only):** a full fine-tune with two parameter groups (encoder at a very low LR), and decoder + joint only as a control.
- **Way back:** merge LoRA, map the weights to a NeMo `.nemo`, convert with FluidInference's `mobius` scripts, palettize the encoder to 6 bits (`build_model_dir.py`, as shipped), load with `AsrModels.loadLocal`. Three parity checks before trusting any WER.
- **Expected gain (estimate):** 10-30% relative on top of Oriloq 6-bit (7.38%), so about 5.2-6.6% WER, mostly on personal vocabulary, formatting and English drift. Oriloq already took part of the domain gain (8.68% to 7.38%), so less is left to win. The closest published case (976 German medical dictations, decoder + joint only) went 11.7% to 3.3%, but from a much worse baseline.
- **Main risks:**
  1. PEFT on `ParakeetForTDT` and the Hugging Face to NeMo weight map are untested for this model.
  2. Little data. A single test split of 80 files could not detect 1 point. 5-fold cross-validation scores all 378 files, at the cost of 6 training runs per recipe.
  3. Forgetting. A frozen-encoder French fine-tune lost English badly (FLEURS-en 7.5% to 17.2%), and Oriloq's French fine-tune got worse on FLEURS-fr (5.40% to 7.53%).
  4. The NeMo version used for training may not match the conversion environment (2.3.1 pinned).
  5. Quantization after training can flip tokens. Measure it.

- **Starting point (decided 2026-11-29): Oriloq with the 6-bit encoder, not the NVIDIA model.** On our dictations it beats the shipped model by 1.30 pt WER, with the same speed and RAM ([`french-finetunes`](../french-finetunes/README.md)). Oriloq publishes only merged weights. We rebuilt its `.nemo` from the MLX weights, and every recipe below starts from it (see [Starting point: Oriloq](#starting-point-oriloq)).
- **Evaluation by 5-fold cross-validation**, grouped by day: 5 training runs on 80% of the dictations, each one scored on the 20% it never saw, so all 378 dictations are scored exactly once by a model that did not train on them. Then a final model is trained on 100%. Guardrails: FLEURS fr and en (see [Split](#3-split-5-fold-cross-validation)). The 378 are the dictations of `experiments/french-finetunes/manifest.json`: 380 validated recordings minus 2 excluded by the manifest.

## Result: E2 became Ara-1 (2026-11-29)

**E2 won and shipped as Ara-1.** The code now lives in [training/](../../training/README.md), which also holds the steps for the next release. This section keeps the measurements and choices behind it.

- **Cross-validation:** 5 folds on 378 dictations, out-of-fold, in PyTorch with the 6-bit simulation. Report: [`report.md`](report.md).

  | | WER | strict WER | ΔWER vs Oriloq [95% CI] |
  |---|---|---|---|
  | Oriloq 6-bit (baseline) | 6.90% | 12.30% | |
  | E2 | 6.12% | 10.04% | −0.77 pt [−1.15, −0.42] |

  - The gain is significant on every category: < 15 s −1.61 pt, ≥ 15 s −0.52 pt, and on dictations pre-filled by Oriloq.
  - Test WER per fold (lowercase): 13.7/11.7/12.4/13.4/14.5% → 11.3/10.0/10.3/10.9/11.5%.
  - Best step per fold: 300/100/100/250/400. Early stopping cut every fold at 500–600 steps out of 800.
- **Run on the RTX 4070 (WSL), not on the Mac:**
  - Speed: 80 s of audio per step, about 2 s per step, 7.4 GB of VRAM, about 18 min per fold.
  - On the Mac, 4 × 20 s took 4–5 s per step, with 7–10.5 GB of GPU memory and the risk of swapping.
- **Final model:** trained on 100% of the dictations for 400 steps in 14 min (final loss 0.30), merged, then exported to CoreML 6-bit.
  - In FluidAudio, it scores 5.82% against 7.38% for Oriloq on the same 378 dictations. That gain is inflated, because the model was trained on those dictations.
  - The out-of-fold −0.77 pt is the honest figure.
  - The CoreML run confirms that the 6-bit palette does not break the model: no corrupted tokens.
- **Smoke test on the Mac (60 steps, fold 0):** loss 0.69 → 0.47, dev WER 14.1% → 13.4%.
- **Memory:** 45 s micro-batches made the Mac swap (steps went from 9 s to 430 s). bf16 autocast was neither faster nor lighter. The TDT loss in transformers ran out of memory at 45 s per batch, which is why `ara/tdt.py` exists.
- **Cut check:** Oriloq scores 11.31% on the cut segments against 11.14% on the same 135 files whole, so the cuts cost almost nothing.

**Choices and deviations from the guide**

- **Data:** the Silero-spliced WAVs of `french-finetunes` (`build/ff-wav`, as the app hears them). Text: `’` → `'`, `« »` → `"`, `( ) _` removed (they are `<unk>` in the vocabulary). Long dictations are cut with Oriloq's own token times: a cut only falls between two reference words that both match the hypothesis, at the quietest 10 ms of the gap, and dynamic programming picks the cuts (segments 1-15 s, quiet gaps, sentence ends). **Check:** Oriloq on the cut segments scores 11.31% against 11.14% on the same 135 files whole, so the cuts cost almost nothing. No file was dropped for lack of a cut; 4 short fast dictations (5.0-6.2 words/s) were dropped by the 5 words/s filter, which is too strict (raise `MAX_WPS` next time).
- **LoRA written by hand, not PEFT:** the 6-bit simulation has to round the merged weight W + (α/r)·B·A, which PEFT cannot do. r 16, α 32, dropout 0.1 on q/k/v/o of the 24 attention blocks (3.1 M parameters), plus decoder, `encoder_projector` and joint head trained in full (18.1 M). AdamW (0.9, 0.98), weight decay 1e-3, lr 1e-4 for both groups, warmup 5%, cosine, clip 1.0, fp32. BatchNorm kept in eval mode. SpecAugment as NeMo (2 × 27 mel bins, 10 × 5% of time).
- **6-bit simulation:** the 198 frozen encoder tensors of ≥ 2,048 elements are palettized once at the start (1-D k-means, 64 centroids, per tensor), so the model adapts to the base that ships. The 96 merged LoRA tensors go through a straight-through estimator during the last 40% of steps (centroids refreshed every 50 steps). Every dev and test score uses the palettized weights. Our k-means is not coremltools' (quantile init, Lloyd): E6 still has to compare it with the real export.
- **Split:** test = fold k, never used for any choice. Dev = 10% of the training days (27 segments, small and noisy), scored every 50 steps; the best dev checkpoint is kept, with early stopping after 4 evaluations without gain once the simulation is on.
- **Out-of-fold scoring in PyTorch, not CoreML:** each test dictation is transcribed whole, in one pass, by the 6-bit-simulated model, and compared with the Oriloq baseline put through the same runtime (`baseline`). On fold 0 this baseline scores 7.33% against 8.34% for the real Oriloq 6-bit CoreML on the same 76 files (one pass instead of 15 s windows, our k-means, fp16 and ANE). So tonight measures the gain of the recipe inside one runtime; the CoreML numbers come after the conversion of the winner.
- **Saved per fold:** only the trained weights (`trainable.safetensors`, ~85 MB) in `build/ft/runs/e2/fold<k>/`, not the 2.4 GB model.


Legend: **[estimate]** is our own reasoning, **[unverified]** could not be confirmed from a source. External claims point to [Sources](#sources); a few URLs there are built from a repository path and were not opened.

## Goals and model anatomy

### Goals

1. **Their voice** (timbre, diction, microphone): the encoder.
2. **Their manner of speaking:** French with English words inside ("checker", "meeting", "déployer"), turns of phrase, formatting, and the base model's habit of switching to English mid-dictation. Mostly decoder + joint, plus a bit of encoder to hear English words in a French accent.
3. **Proper nouns** (client names, project names): **not fine-tuning.** A separate future task: FluidAudio's existing vocabulary boosting, a list that can be updated without retraining, at the cost of a small extra keyword-spotting model (memory and latency to measure). Frequent names will be learned by the fine-tune anyway; the list catches rare and new ones. This report only states it and its metric (see [Evaluation](#evaluation-protocol)).

### Model anatomy

Parakeet TDT is a transducer. The app loads it as four CoreML files: `Preprocessor`, `Encoder`, `Decoder`, `JointDecisionv3`.

| Part | Role | Size | Trained how | Goal |
|---|---|---|---|---|
| Preprocessor | Audio to 128-mel spectrogram (16 kHz, 25 ms window, 10 ms stride). No learned weights | 0 parameters | Never: frozen, and the base `Preprocessor.mlmodelc` is reused | none |
| Encoder | FastConformer, 24 layers, d_model 1024, 8x subsampling (80 ms per frame). It listens: audio to acoustic frames | about 608 M | LoRA on attention (main), very low LR (plan B), or frozen (control) | 1 (and a bit of 2) |
| Decoder | 2-layer LSTM, 640 units. It remembers what was already written, like a small language model | with the joint, about 18 M | Fully trained | 2 |
| Joint | Combines one encoder frame and the decoder state. Outputs logits for 8192 tokens + blank, and 5 TDT duration logits (0-4): it also decides how many frames to skip | (above) | Fully trained | 2 |
| Tokenizer | SentencePiece BPE, 8192 tokens, shared by 25 languages | not a network | Never: frozen, so `parakeet_vocab.json` is copied as is | none |

## Current state

### Inference in the app

- **Runtime:** FluidAudio 0.18.3 (Swift, CoreML), Parakeet TDT 0.6B v3. `Transcriber.swift` calls `AsrModels.downloadAndLoad(version: .v3, encoderPrecision: .int8, encoderComputeUnits: .cpuAndNeuralEngine)`. In FluidAudio, `.int8` is the default encoder, which is 6-bit palettized (64-entry LUT per tensor), not int8.
- **Decoding:** greedy TDT, `language: nil`, fresh decoder state per dictation. The model is downloaded from `FluidInference/parakeet-tdt-0.6b-v3-coreml` at first launch, and that id is written into each recording's `infos.json`.
- **Windows:** the encoder takes a fixed 15 s window (`mel [1,128,1501]`, 80 ms per encoder frame). Longer audio runs in windows of about 14.96 s with 2 s overlap, with silence-aligned starts for the v3 family. Dictations under 15 s run in a single window.
- **Before the ASR:** the app transcribes only the speech found by Silero (threshold 0.5, hysteresis 0.15, min speech 0.15 s, min silence 1.0 s). `SpeechSpans` pads each span by 1 s, merges them, and `spliced(samples)` joins them with 150 ms of zeros. If detection fails, the model hears the whole audio. See [`experiments/silence-trimming`](../silence-trimming/README.md).
- **Stored audio is always raw** (FLAC, 16 kHz, mono, 16-bit). The spliced audio is never saved.

### Data

Prod dataset: `~/Library/Application Support/Perroquet/FineTuningDataset/`. One folder per recording: `audio.flac`, `transcription.txt` (reference after validation), `transcription_raw.txt` (model output), `infos.json`, and an optional `speech_spans.json`.

| | Validated | Pending |
|---|---|---|
| Recordings | 380 | 2,611 |
| Audio | 2.24 h, 14,129 reference words | 13.8 h |
| Duration | median 12.6 s, max 219.7 s | not measured |

Validated recordings by duration:

| Bucket | Files | Audio |
|---|---|---|
| < 5 s | 75 | 4.1 min |
| 5-15 s | 138 | 21.9 min |
| 15-30 s | 89 | 31.3 min |
| 30-60 s | 52 | 35.0 min |
| > 60 s | 26 | 42.1 min |

- **31% of the audio sits in files over 60 s.** They cannot go into training as they are (see [segmentation](#2-segment-long-dictations-to-15-s-or-less)).
- **Dates:** 2026-06-26 to 2026-11-28. Per month: 06: 41, 07: 137, 08: 13, 09: 15, 10: 41, 11: 133. Ids are UTC timestamps, so sorting by id is chronological.
- **Provenance:** 320 `transcription_raw.txt` come from Oriloq (`NeoRoth/oriloq-asr-fr-coreml`, on Oriloq-cut audio), 60 from FluidAudio Parakeet. 145 references are identical to the raw output.
- **Annotation conditions:** references written before 2026-11-25 were annotated while listening to Oriloq's cut audio, later ones on the raw audio (`annotated_on_raw` in `make_manifest.py`). The old references may lack words that Oriloq's cut had removed: the raw or spliced audio then holds speech the reference does not contain.
- **The dev dataset has no validated recordings:** ignore it.

### Baseline

On the 378 dictations of `experiments/french-finetunes/manifest.json`, spliced as in the app (`silero-t0.5-pad1.0-sil1.0`), through the CoreML runtime: **the shipped model scores 8.68% WER, Oriloq 6-bit 7.38%** (corpus, normalized). Oriloq 6-bit is the bar to beat. The earlier silence-trimming figure (8.71% / 4.68% CER on 374 files, whole audio 10.49% / 5.74%) was measured on a slightly smaller set. The ASR is deterministic.

### The English drift problem

Parakeet v3 has no language input, and it sometimes decodes French speech as phonetic English in the middle of a message.

- **Real example** from the user's own dictation of 2026-11-29: French speech came out as "you have a mother simply", "angles that I sit", "you call this truck later".
- **Measured, crudely:** an English-stopword heuristic (at least 15% of at least 8 Latin words among {the, you, is, are, and, this, that, it, i, my, of, to, with, have, what, so, but}) flags **3 strong switches among the 535 pending dictations transcribed by Parakeet** (the others come from Oriloq) and **0 among the 60 validated Parakeet ones**. Example: "So I'm not the concept because I think I'm enjoying that it sounds instantanely enough. But you coup for sûr…".
- **The true rate is higher:** partial switches like the user's example escape this heuristic. A word-level language-ID metric has to be built (see [Evaluation](#evaluation-protocol)).
- **Why fine-tuning should help:** the decoder learns the real French/English proportion of this speaker. Archime's French fine-tune dropped English output sharply, and HF discussions #46 and #49 note a French-specialized model hallucinates other languages less. Here that side effect is wanted.
- **Forcing French in FluidAudio is not the fix:** the `.french` option adds an English-word blacklist, which would kill anglicisms, and the earlier language bench showed no gain. Keep `language: nil`.
- **Opposite risk:** francizing the anglicisms ("tchéquer"). **Annotation rule:** write each anglicism with one consistent spelling, because the model learns the references' spelling.

## Starting point: Oriloq

### What Oriloq publishes

- **Only the merged weights**, as MLX FP32 ([NeoRoth/oriloq-asr-fr-mlx](https://huggingface.co/NeoRoth/oriloq-asr-fr-mlx), tag `qat-20261006-e11`) and as CoreML ([NeoRoth/oriloq-asr-fr-coreml](https://huggingface.co/NeoRoth/oriloq-asr-fr-coreml)). Licence CC-BY-4.0: keep the attribution to NVIDIA and Oriloq, and state our changes.
- **No training code, no separate LoRA adapters, no data.** From the card: « Le corpus de dictée française reste privé. » « Aucun audio, transcript, diagnostic contenant des exemples, checkpoint d'entraînement ou chemin local privé n'est publié. »
- **That does not block us:** a fine-tune only needs the full weights. `experiments/french-finetunes/mlx_to_nemo.py` rebuilds a `.nemo` from the MLX weights (697 tensors mapped, 0 unused). The resulting `build/ff-dl/oriloq.nemo` loads in NeMo 2.3.1 and transcribes better than the base model. Our conversion of it to CoreML reproduces the published behaviour, and the same pipeline applied to the stock NVIDIA `.nemo` reproduces the shipped model to 0.02 pt.

### How Oriloq was trained

From the `finetune_metadata.json` they publish:

| Item | Value |
|---|---|
| Base | `nvidia/parakeet-tdt-0.6b-v3` |
| Method | LoRA, rank 16, alpha 32, dropout 0.1, 1,000 warmup steps. Target modules, LR and batch size not stated |
| Epochs | 15, epoch 11 kept, selected on "combined_validation_wer" |
| QAT | "coreml-int8-per-channel-v1": int8 per-channel quantization simulated during training |
| Data | private French dictation corpus, size not stated |
| Their metrics | local validation 3.02% WER. FLEURS-fr dev 7.53%, against 5.40% for the base model |
| Framework, hardware | not stated. The weights are in MLX layouts, which suggests training on a Mac with MLX **[unverified]** |

- **Forgetting already started:** FLEURS-fr went from 5.40% to 7.53% in their own run. Fine-tuning on top of Oriloq stacks a second specialization on the first one, so the FLEURS guardrails are mandatory here.
- **The QAT targets int8, not 6-bit.** That is why Oriloq is better with the int8 encoder (6.80%) than with the 6-bit palette (7.38%) on our test. We ship the 6-bit encoder (same RAM as today, about 490 MB wired against about 630 MB). So our fine-tune is optimised for, and measured at, 6-bit: see E6.

### How Oriloq adapts to one voice

- **It is an app feature, not a published recipe.** In Oriloq's changelog, version 1.0.21 adds "Parakeet dataset curation and fine-tuning", where the user validates their own dictations and trains on them. Version 1.0.29 supports "transcription models fine-tuned with adapters", and 1.0.36 can stop and resume a training run and install a `.oriloqmodel` archive. The homepage says: "Train models on your voice and domain via fine-tuning".
- **Most likely method [unverified]:** the same LoRA recipe, run on the Mac on top of the French model, with the user's validated dictations. The result is an adapter.
- **Why we do not use it as is:** the `.oriloqmodel` format is undocumented, nothing says it can be converted for FluidAudio, and we could not evaluate it with our protocol. It remains a quick sanity check: if the user trains with Oriloq's app, its gain on the same folds is a point of comparison.

### What changes in this guide

1. Every recipe starts from `oriloq.nemo` (`init_from_nemo_model` in NeMo, or the same weights loaded into the transformers model) instead of the NVIDIA checkpoint.
2. The LoRA configuration follows theirs: rank 16, alpha 32, dropout 0.1.
3. The baseline to beat is **Oriloq 6-bit** (7.38% on our 378 dictations), not the shipped model.
4. The way back is the existing chain: merge the LoRA, `.nemo`, mobius conversion, `experiments/french-finetunes/build_model_dir.py` (6-bit encoder), then `ffrunner transcribe ... int8` and `score.py`.

## Does the inference stack constrain fine-tuning?

**Yes, in six ways. None is a blocker.**

| Constraint | What it forces |
|---|---|
| Architecture and tokenizer | Same 24-layer FastConformer (d_model 1024), 2-layer LSTM decoder (640), joint 640, SentencePiece vocab 8192 + blank (id 8192), TDT durations `[0,1,2,3,4]`, `num_extra_outputs=5`, same 128-mel preprocessor. In NeMo: `model.tokenizer.update_tokenizer=false`. Swift hard-codes these constants (`blankId`, `encoderHiddenSize`, `decoderLayers`, `TdtConfig.durationBins`). |
| Method | The CoreML graph is a trace of the stock encoder, decoder and joint. Native NeMo adapters are not mergeable (`x + Linear(act(Linear(LayerNorm(x))))`), so they would change the graph: do not use them. They are also "not well tested" on v3 (NeMo issue #14848). Use full or partial fine-tuning, or **LoRA merged into the base weights** (`W += (alpha/r)·B·A`) and saved as a plain `.nemo` before export, as Oriloq did (rank 16, alpha 32). |
| Quantization | Export at 6 bits, the shipped format (`Encoder.mlmodelc`, loaded with `encoderPrecision: .int8`). The palette is the most fragile format (FluidAudio issue #760: tokens corrupted depending on window content), which is why every recipe simulates the compression during training (see [below](#6-bit-compression-simulated-during-training-all-recipes)). The alternative is int8 per-channel linear (`Encoder_v2.mlmodelc`, `.int8V2`), at about +140 MB of wired RAM. It was WER-neutral on Ultra (2.12% vs 2.13% FP16 on test-clean), though Ultra's tensor cosine fell to 0.9906 on ANE against 0.99957 for stock v3. Oriloq used int8 QAT, but its code is private. |
| 15 s window | Train on segments of 15 s or less. FluidAudio never feeds the encoder more than 240,000 samples, so longer training clips teach a context the app never gives. |
| Silero splice | The model hears spliced speech, not raw audio. See the trade-off below. |
| Loading | Use `AsrModels.loadLocal(from:version:encoderPrecision:encoderComputeUnits:)`. **Never `load(from:)` or `downloadAndLoad`**: they resolve through `ModelHub`, check a revision marker, and after a failed load delete and re-download the stock weights over a fine-tuned folder. |

**Train on spliced or raw audio?** The app feeds spliced audio, so train on it (and evaluate on it). The silence-trimming experiment showed the model is clearly better on it (WER 8.71% vs 10.49%), and training on the same distribution avoids learning to handle silences that the app removes.

- **Cost, two directions:** (1) the references of recordings annotated on raw audio may contain a word that Silero dropped, so the training audio lacks it, which teaches the model to hallucinate; (2) the 145 references written before 2026-11-25 (`annotated_on_raw` false) may lack words that Oriloq's cut removed, which teaches the model to delete. Mitigation: use spliced audio only where the app would (detection worked), and filter on words per second of spliced audio in both directions (too many words and too few; thresholds to be set on the data). E0 deletion rates split by `annotated_on_raw` will show how bad case (2) is. Optionally re-check those old references by ear before training.
- **Where the spans come from:** `speech_spans.json` is optional and exists only for some recordings. For the others, run the same Silero configuration. A Python Silero port may differ slightly from FluidAudio's CoreML one **[unverified]**: the safest source is spans exported from the app (or FluidAudio CLI) itself.
- **Raw audio** is the simpler alternative and keeps the splice decision out of the training data. It is worth one experiment (E4b below) only if the spliced version underperforms.

**App change:** pointing the app at a custom folder (`loadLocal`, a new `modelIdentifier`, a download or import path) is a separate task. For testing, `fluidaudiocli transcribe x.wav --local-model-dir <dir> --model-version v3` and `asr-benchmark --local-model-dir <dir>` already take a local folder.

**Licence:** the FluidInference card says CC-BY-4.0, so a fine-tune needs attribution.

## Why an NVIDIA GPU? (and what else can train)

Training needs the TDT loss and its gradients. The requirement for NVIDIA comes from NeMo's code, not from the hardware.

- **NeMo: CUDA only.** The TDT loss exists only as Numba CUDA kernels. In `nemo/collections/asr/parts/numba/rnnt_loss/rnnt_pytorch.py` (l.146) the non-CUDA branch raises `"TDT is not yet implemented for non CUDA computation."`. The pure-PyTorch fallback `TDTLossPytorch` (`loss_name: tdt_pytorch`, "Slow and for debugging purposes only") is a Python triple loop over (b, t, u) with `.cuda()` hard-coded: unusable on CPU or MPS.
- **Hugging Face `transformers`: device-agnostic.** Release 5.24.1 ships `ParakeetForTDT` with a TDT loss in plain PyTorch, vectorized over anti-diagonals (`src/transformers/loss/loss_tdt.py`: "Ported from NeMo's TDTLossPytorch with anti-diagonal processing", `device = token_logits.device`, no CUDA call). The same training script can in principle run on the 3060 (CUDA) or the Mac GPU (MPS). **Unverified:** MPS operator coverage, memory, speed, and numerical agreement with NeMo's loss.
- **Apple Neural Engine: cannot train.** No public framework trains on it. Core ML on-device updates (`MLUpdateTask`) only cover old-format neural networks with convolution and fully connected layers. MLX and PyTorch MPS train on the Mac GPU, not the ANE.
- **MLX:** `mlx-tune` reimplemented the TDT loss in MLX (see [Mac section](#mac-m5-fallback-16-gb)).

## Methods: full, partial, LoRA, QLoRA

| Method | Which weights move | Who did it |
|---|---|---|
| Full fine-tune | All 627 M | NVIDIA's official script (`speech_to_text_finetune.py`); Basque (AdamW, lr 1e-4); Slovak (lr 4e-4, 3 epochs); Dutch; German medical (117 h) |
| Partial | A subset: encoder frozen (decoder + joint, about 18 M), or top N layers only | German medical dictation (976 samples, decoder + joint, 11.73% to 3.28%); Archime French TV (frozen encoder) |
| LoRA | Small low-rank matrices added to some layers (here encoder attention). The base stays frozen. Mergeable into the base weights | Oriloq French dictation (rank 16, alpha 32, merged, plus int8 QAT); `mlx-tune` default (Standard preset on encoder attention). NeMo has no LoRA path for ASR |
| QLoRA | LoRA over a base quantized to 4 bits | Made for 7-70 B language models. Not used for Parakeet: none found |

- **QLoRA is useless here.** The model is about 1.2 GB in bf16. Quantizing the base saves nothing that matters and degrades the precision of the forward pass for no gain.
- **Literature with little data:**
  - A subset of layers often beats full fine-tuning (Shor 2019: two layers recovered 86% of the full gain on L2-Arctic).
  - Adapters match full fine-tuning per speaker (Tomanek 2021: 77% vs 80% relative on atypical speech).
  - At about 2 h neither dominates: full fine-tuning was 15-39% better than rank-8 LoRA at 1.4 h in one Whisper case, and LoRA was worse at 0.5-1 h but better at 2 h in another (both "reported" in the source notes).
  - Per NVIDIA's own blog, full fine-tuning gives the best new-domain result but "harshly impairs general speech recognition", and adapter-style methods come close without that damage.
- **Conclusion:** with 2.24 h, LoRA on the encoder is the safer default (it forgets less), but compare it with the others empirically (E1-E3).

## Recipe on the RTX 3060

Nothing below has been run end to end. Two toolchains are involved:

- **Main recipe (E2):** PyTorch + `transformers` + PEFT, to train; NeMo to rebuild the `.nemo`, evaluate and check parity.
- **Plan B (E3) and control (E1):** NeMo only.

### 0. Environment

- **OS:** native Linux is the least risky. WSL2 works with caveats. Native Windows has multiprocessing pickling failures in NeMo training: avoid it. **The OS and the VRAM of the 3060 (probably 12 GB) are still to confirm.**
- **WSL2 rules:**
  - Install only the Windows NVIDIA driver, never a Linux display driver or `cuda-drivers` inside WSL.
  - Pinned memory is limited: set `pin_memory=false`.
  - Keep the data on the Linux filesystem (`~/...`), not `/mnt/c`.
  - Intermittent OOM and slowdowns in parakeet fine-tuning were reported "both on Windows and WSL2" (NeMo issue #15037).
- **GPU:** Ampere (compute capability 8.6), so bf16 is supported.
- **NeMo install** (current `nemo-toolkit` is 3.0.0, needs Python >= 3.10 and torch >= 2.6; the README tests Python 3.13 with torch 2.11 + CUDA 12.9):

```bash
uv venv --python 3.12 && source .venv/bin/activate
uv pip install torch --index-url https://download.pytorch.org/whl/cu126
uv pip install 'nemo-toolkit[asr]'
git clone https://github.com/NVIDIA-NeMo/Speech && cd Speech && git checkout v3.0.0   # example scripts are not in the wheel
```

- **Transformers route:** `transformers` 5.24.1 (has `ParakeetForTDT`) and `peft`, in a separate environment. Check that the release includes the `layerdrop` fix (the v3 HF config had `layerdrop: 0.1` while NeMo used 0.0, which caused loss spikes up to about 2000; fixed by transformers PR #49191, HF discussion #50). 5.24.1 should include it **[to verify]**; otherwise set `layerdrop=0.0` in the config.
- An older NeMo stack known to work for v3 (HF discussion #35): Python 3.12.9, torch 2.6 + CUDA 11.8, NeMo 2.4.1. NVIDIA's skill recommends the NGC container to avoid CUDA, numba and audio-library problems.
- **Version reconciliation (unverified):** the `mobius` conversion pins `nemo-toolkit==2.3.1`, `torch==2.7.0`, Python 3.10.12, and runs on macOS. Training or rebuilding the `.nemo` with 3.0.0 may not match. Before training for hours, do this check: save a `.nemo` with the version you will use (even the untouched base model), restore it with `EncDecRNNTBPEModel.restore_from` in the conversion environment, and run `compare-components.py` on it. If it fails, use `nemo-toolkit==2.3.1` for the `.nemo` steps instead.

### 1. Export the data

`make_manifest.py` already lists the validated recordings as `{id, path, duration, ref, annotated_on_raw}`. NeMo wants JSONL with `audio_filepath`, `duration`, `text` (FLAC is fine). The conversion is a one-liner, not a new tool:

```bash
cd experiments/silence-trimming && uv run make_manifest.py
jq -c 'sort_by(.id)[] | {audio_filepath: .path, duration, text: .ref}' manifest.json > all.jsonl
```

This gives the raw, whole-file manifest. Training needs the spliced and segmented one (next step), which is a script for the follow-up task. The transformers route reads the same JSONL.

**Text rules** (the checkpoint is trained on cased, punctuated text; mixed conventions make the model drift):

- Keep case and punctuation as annotated. Never lowercase or strip targets.
- One apostrophe form, `'` or `’`. Check which one v3 emits on the baseline outputs, and that it exists in the tokenizer (`asr_model.tokenizer.text_to_ids`). A character missing from the vocabulary becomes `<unk>`.
- One number convention. v3's French output mixes digits and words inconsistently ("21h40" vs "neuf heures trente", HF discussion #34). Pick one (for example digits for times and amounts), apply it to every label, normalize both sides when scoring.
- One spelling per anglicism (see [English drift](#the-english-drift-problem)).
- Check the guillemets and the other French marks (« » …) against the vocabulary too.
- Drop empty references. Keep short real commands, and set `min_duration` below the shortest clip. Short clips with trailing silence deserve their own evaluation slice: an open bug makes v3 decode empty text on them (NeMo issue #15757).
- Log what every filter removes (Lhotse's duration filtering is silent).

### 2. Segment long dictations to 15 s or less

- Do the Silero splice first, then cut the spliced audio, so segments match what the encoder gets.
- 26 files over 60 s hold 42.1 min, and 52 files of 30-60 s hold 35.0 min. Together they are 77 of the 134 minutes, so segment rather than drop. Dropping the few outliers over 150 s is acceptable (record it).
- The joint memory grows with T × U and attention with T²: a 190 s clip would need about 70 GB for the joint alone **[estimate]**. NVIDIA trained v3 with `max_duration: 10`, and Oriloq also used 10 s. The finetune YAML uses 20.
- **How to cut the reference text:**
  - NeMo Forced Aligner (`tools/nemo_forced_aligner/align.py`) aligns your reference to the audio and gives word and segment timestamps. It needs a CTC model, for example a French FastConformer hybrid CTC checkpoint.
  - Or use v3's own word timestamps (`transcribe(..., timestamps=True)`) and cut at pauses where its hypothesis agrees with the reference.
  - Do not use Lhotse `truncate_duration` or `cut_into_windows`: they cut audio without re-segmenting the transcript.
- Cut at pauses, never mid-word, and check a sample by ear.

### 3. Split: 5-fold cross-validation

**Why:** if the model trains on every annotated dictation, none is left to measure it, and a single test set of about 80 files is too small to detect 1 point (see the size formula below). Cross-validation uses all 378 dictations for evaluation without ever scoring a model on its own training data.

**Folds**
- **5 folds, grouped by day:** all the dictations from one day go into the same fold. Dictations repeat formulas (salutations, signatures, recurring names), so a dictation from the same day as a training file would leak and inflate the gain.
- **Balanced:** assign whole days to folds so that each fold holds about 20% of the audio duration and a similar mix of months. Use a greedy assignment, longest days first, and fix the seed. Write the fold of each dictation into a `folds.json` committed with the experiment, **before any training**.
- **Run k:** train on folds ≠ k (80%), transcribe fold k (20%) with that model. After the 5 runs, every dictation has exactly one transcription from a model that never saw it: the "out-of-fold" predictions.
- **Dev set inside each run:** set aside 10% of the training days (about 30 files) for early stopping and to pick the checkpoint. **Never use fold k to choose anything for run k:** not the epoch, not the LR, not a threshold.
- **Segmentation after the split:** segments of one dictation never straddle train and test.
- **Dedupe check:** flag test files whose normalized text has a word-trigram Jaccard above 0.5 with a training file of the same run. Report WER on all files and on the "novel" subset.

**Scoring**
- Pool the 378 out-of-fold transcriptions into one JSON, in the format of `experiments/french-finetunes/score.py`, and score them against Oriloq 6-bit and the shipped model on the same 378 files. The paired bootstrap applies unchanged, because every file has one prediction per variant.
- Also report the WER of each fold. A gain that comes from one fold only is fragile.
- Keep the slices by reference seed (Oriloq-seeded vs Parakeet-seeded) and `annotated_on_raw`. Training on references corrected from Oriloq's output teaches the model Oriloq's surface habits, so the Parakeet-seeded slice is the least biased check.

**Final model**
- The cross-validation estimates the gain of the **recipe**, not of one specific model. Once a recipe wins, train it once on 100% of the dictations, with the step count fixed beforehand (the median of the 5 best dev checkpoints, scaled by 1.25 for the extra data), without a dev set. That model is what ships. Its expected gain is the cross-validation gain.
- Check the final model on FLEURS fr/en and on the parity ladder. Do not re-score it on the 378 dictations: it trained on them, so its number would be meaningless.

**Choosing between recipes without fooling ourselves**
- Comparing E1, E2, E3... on the same folds and keeping the best one is itself a selection, which inflates the winner a little. So fix the decision rule and the short list of recipes before running, and keep it short.
- **Forward test, free:** dictations validated after the final model's training date were never seen by any model or decision. Once 80-100 have accumulated, score the final model and Oriloq 6-bit on them. This is the most honest number, and the one that confirms the choice.

**Size:** with w̄ of about 50 words per file and a 1-point target, n ≈ 16·σ_d² files (σ_d = standard deviation of the per-file change in error count): 64 files for σ_d = 2, 144 for σ_d = 3, 256 for σ_d = 4 **[estimate]**. 378 out-of-fold files cover σ_d up to about 4.8, where a single 80-file test set covers only about 2.2.

**Cost:** each recipe is 5 training runs, plus 1 for the final model. If one run takes 30-60 min on the 3060 (see [Time estimate](#time-estimate)), a recipe is 3-6 h, overnight.

### 4. Train

#### 6-bit compression simulated during training (all recipes)

The app ships the encoder palettized to 6 bits: one 64-entry table per tensor, values found by k-means. Every recipe trains with that compression simulated, as Oriloq did for int8, so that the weights the model learns are the ones that survive the export.

- **Exactly the export's scheme:** same rule as `experiments/french-finetunes/build_model_dir.py`. K-means, 6 bits, `per_tensor`, `weight_threshold=2048`. Only encoder tensors of 2,048 elements or more are concerned. Decoder and joint stay in fp16 in the export, so they are not simulated.
- **In the forward pass:** each concerned weight is replaced by its nearest table value. In the backward pass, the gradient goes through as if there were no rounding (straight-through estimator). With LoRA, the rounding applies to the **merged** weight (W + B·A·α/r), because that is what gets palettized at export. PEFT does not do this natively: a wrapper module per encoder layer that rebuilds W + BA, rounds it and calls the functional op **[unverified, to write]**.
- **Tables:** k-means over 600 M weights at every step is too slow. Recompute the 64 centroids of each tensor every 100-200 steps (k-means++ init, a few iterations, on GPU), and keep only the nearest-centroid assignment at every step **[estimate]**.
- **When:** first train normally, then enable the simulation for the last 30-50% of the steps, the usual QAT practice. Since Oriloq already went through int8 QAT, its weights start close to a quantization grid, which should help.
- **Off the shelf, as an alternative:** `coremltools.optimize.torch.palettization` (DKM, differentiable k-means). Its per-weight attention over 64 centroids is very memory-hungry on 600 M parameters: probably out of reach on 12 GB **[estimate]**.
- **Checks:**
  1. In a fold run, the WER of the simulated model in PyTorch should match the WER of the 6-bit CoreML export to within the parity noise.
  2. **Control, once:** the same recipe without simulation, quantized afterwards. If the gap is below 0.1 pt, the simulation is not worth its complexity.

#### Main recipe (E2): LoRA on the encoder + full decoder and joint

- **What moves:** LoRA on the encoder attention projections (rank about 16, alpha 32, as Oriloq, **[estimate]**) for the voice, and full training of decoder + joint for the manner of speaking. Preprocessor and tokenizer frozen.
- **With PEFT:** `LoraConfig(r=16, lora_alpha=32, target_modules=<encoder attention projections>, modules_to_save=<decoder and joint>)`. The module names of `ParakeetForTDT` and PEFT's support for it are **[unverified]**: list the modules first (`model.named_modules()`).
- **Two learning rates:** about 1e-4 for decoder + joint, and 1e-4 to 2e-4 for the LoRA matrices **[estimate]**. Use `max_steps` of a few hundred to 1,500, warmup 1-2%, cosine, AdamW (betas 0.9/0.98, weight decay 1e-3 as in NeMo), gradient clip 1.0, bf16.
- **TDT loss:** the transformers TDT loss (see [above](#why-an-nvidia-gpu-and-what-else-can-train)). Check once that its value on a few utterances matches NeMo's on the same inputs **[unverified]**.
- **Layerdrop** off (see Environment). SpecAugment as in NeMo's config is the reference; whether the HF model applies it is to check **[unverified]**.
- **After training:** merge the LoRA into the encoder (`merge_and_unload()` in PEFT), then rebuild a `.nemo` (see [Way back](#way-back-to-nemo-conversion-and-parity-checks)).

#### Plan B (E3) and control (E1): NeMo

The official script is `examples/asr/speech_to_text_finetune.py` with `examples/asr/conf/asr_finetune/speech_to_text_finetune.yaml`. It requires exactly one of `init_from_nemo_model` or `init_from_pretrained_model`, and replaces only `train_ds`, `validation_ds`, `test_ds`, `optim` and `spec_augment`. Everything else (joint, loss, decoding, encoder) stays as in the `.nemo`.

**Starting point** (key names from NVIDIA's docs, YAML and skill; the Hydra `+`/`++` prefixes and the removal of `trainer.strategy` are **[unverified]** until the first dry run):

```bash
export PYTORCH_CUDA_ALLOC_CONF=expandable_segments:True
python examples/asr/speech_to_text_finetune.py \
  +init_from_nemo_model=<path>/oriloq.nemo \
  model.tokenizer.update_tokenizer=false \
  ++model.train_ds.manifest_filepath=/data/train.jsonl \
  ++model.validation_ds.manifest_filepath=/data/dev.jsonl \
  ++model.train_ds.use_lhotse=true model.train_ds.batch_size=null \
  ++model.train_ds.batch_duration=60 ++model.train_ds.quadratic_duration=15 \
  ++model.train_ds.use_bucketing=true ++model.train_ds.num_buckets=10 \
  model.train_ds.max_duration=15 model.train_ds.min_duration=0.3 \
  model.train_ds.pin_memory=false model.train_ds.num_workers=4 \
  ++trainer.use_distributed_sampler=false \
  model.optim.name=adamw model.optim.lr=3e-5 model.optim.betas=[0.9,0.98] model.optim.weight_decay=1e-3 \
  model.optim.sched.name=CosineAnnealing ++model.optim.sched.max_steps=1000 model.optim.sched.warmup_steps=30 model.optim.sched.min_lr=1e-6 \
  trainer.devices=1 trainer.max_epochs=-1 trainer.max_steps=1000 trainer.precision=bf16-true \
  trainer.gradient_clip_val=1.0 trainer.accumulate_grad_batches=4 \
  exp_manager.exp_dir=/exp exp_manager.name=ft-e3 \
  exp_manager.checkpoint_callback_params.monitor=val_wer \
  exp_manager.checkpoint_callback_params.mode=min \
  exp_manager.checkpoint_callback_params.save_top_k=5 \
  exp_manager.checkpoint_callback_params.always_save_nemo=true
```

- The finetune YAML sets `strategy: DDPStrategy`: on one GPU, remove it (`~trainer.strategy`) or edit the YAML so Lightning uses `auto`.
- Validation should use Lhotse with a static `batch_size` and no bucketing. With so little data, a static `batch_size` and no bucketing is also fine for training.
- `val_wer` is the in-training metric. Always re-score the chosen checkpoint with the standalone evaluation (below). A community report says the CUDA-graph greedy decoder can give odd validation WER with bf16 training **[unverified]**.
- `always_save_nemo=true` can overwrite with a later checkpoint: check which one you have. Or call `asr_model.save_to("final.nemo")`.
- Optional: average the top-k checkpoints (`scripts/checkpoint_averaging/checkpoint_averaging.py`), and keep the result only if it beats the best single checkpoint. Early stopping on `val_wer` is available through Lightning (`exp_manager` early-stopping parameters, key name **[unverified]**).

**Starting hyperparameters** (NVIDIA's skill: "for small domain adaptation, especially below roughly 20 hours, start around 3e-5", then 1e-5, then 5e-6 for final refinement; "do not blindly use 1e-4"):

| Setting | Control, decoder + joint only (E1) | Plan B, full with groups (E3) |
|---|---|---|
| Learning rate | 1e-4 to 2e-4 | decoder + joint about 1e-4, encoder 1e-5 or less **[estimate]** |
| Steps (`trainer.max_steps`, not epochs) | 300-1,500 | 300-1,500 |
| Warmup | 1-2% of steps (20-50) | same |
| Schedule | cosine, `max_steps` equal to the trainer's | same |
| Precision | `bf16-mixed` (little to hold) | `bf16-true` first; `bf16-mixed` if unstable |
| Gradient clip | 1.0 | 1.0 |
| SpecAugment | as shipped (2 freq masks of 27, 10 time masks of 0.05) | same |
| Selection | best `val_wer` on dev, then guardrail set | same |

- The 1e-4 to 2e-4 for decoder + joint follows the German medical case (lr 2e-4, 976 samples, 5 epochs) **[estimate for our data]**.
- Pure bf16 weights have about 0.4% relative precision, so updates at lr 1e-5 can be rounded away. Watch for a loss that stops moving. **[theoretical, not tested]**
- Optional augmentation: speed perturbation (0.9x, 1.1x), noise at 10-20 dB SNR with a mix probability of 0.5. Keep augmented sources under about 30% of the weight: real in-domain data should dominate.

**Freezing and parameter groups need a wrapper.** The finetune script silently ignores keys such as `model.freeze_encoder`. Write a small Python wrapper that loads the model, freezes or groups parameters, and calls the same training entry:

- `asr_model.encoder.freeze()` sets `requires_grad=False` and calls `.eval()`.
- Lightning calls `model.train()` at every epoch start, which puts dropout and BatchNorm back in train mode. Re-apply `encoder.eval()` in a callback's `on_train_epoch_start` **[inference from the code]**.
- The built-in `model.freeze_updates` (`{enabled: true, modules: {encoder: -1}}`) calls `train()` after `freeze()`, so BatchNorm statistics keep updating on tiny data. It reads `self.cfg`, so it must be injected with `open_dict(asr_model.cfg)`.
- Two learning rates (plan B): build the optimizer with two parameter groups in the wrapper **[untested]**.
- Partial freezing (train the top N of 24 layers): `for l in asr_model.encoder.layers[:16]: l.freeze()` **[untested]**.
- Changing `model.joint.fused_batch_size` also needs the wrapper (the script does not override `joint`). Whether a live edit takes effect is **[unverified]**.

### Memory budget on 12 GB

All **[estimate]**, from 0.63 B parameters (encoder 608 M, decoder + joint about 18 M).

| Item | Decoder + joint only (E1) | LoRA + decoder/joint (E2) | Full fine-tune (E3) |
|---|---|---|---|
| Weights | 1.2 GB (bf16) to 2.5 GB (fp32) | 1.2-2.5 GB | 1.2-2.5 GB |
| Gradients + Adam moments | under 0.3 GB | well under 1 GB (LoRA matrices + 18 M) | `bf16-true`: about 3.7 GB, `bf16-mixed` (fp32 master): about 7.5 GB |
| Encoder activations | none stored (frozen) | stored: backprop goes through all 24 layers, like a full fine-tune | the main variable cost |
| Joint (B × T × (U+1) × V, fp32 upcast) | main risk | main risk | main risk |
| Total | comfortable | static memory small, activations the open question | `bf16-true`: about 5 GB static, `bf16-mixed`: about 10 GB static (borderline to infeasible) |

- **Joint:** V = 8192 + 1 + 5. A 20 s clip (T about 250, U about 100) is about 205 M logits, 0.8 GB in fp32 and about double with gradient. With `fused_batch_size: 4` in NeMo, four such clips are processed at once: about 6 GB. NeMo's RNNT loss upcasts with `log_probs.float()`, which is where the OOMs in issue #15037 happen. Segments of 15 s or less cut this by roughly 2x or more (T x U falls quadratically). The transformers loss may use memory differently: measure **[unverified]**.
- **Long clips cost the most:** the 190 s clip would need about 70 GB for the joint. This is why segmentation is not optional.
- **Levers if you hit OOM:** lower `batch_duration` (30-60 s is the estimate for full fine-tuning), raise gradient accumulation, lower `fused_batch_size` to 1 or 2 (NeMo), run NeMo's OOMptimizer (`scripts/speech_recognition/oomptimizer.py`; it simulates full training, so it is pessimistic for a frozen encoder), or use an 8-bit optimizer (NeMo has none built in; `bitsandbytes.optim.AdamW8bit` can be registered in the wrapper).
- **Not available in NeMo:** activation checkpointing has no config switch for the ASR Conformer. A wrapper could apply `apply_activation_checkpointing` to `model.encoder.layers` **[unverified, test first]**. Gradient checkpointing in the HF model: **[unverified]**. The "Joint Turbo Kernel" and `turbo_rnnt` are not compatible with TDT.
- NVIDIA's skill advises against fused loss and tuning `fused_batch_size` for RNNT/TDT. It targets data-centre GPUs: on 12 GB, test both.

### Time estimate

**[estimate, nothing published for the 3060]** 2 h of audio is about 90,000 encoder frames per epoch. A full fine-tune should take a few minutes per epoch, a frozen encoder less, so a 1,000-step run is likely tens of minutes to a couple of hours. Measure with a 20-step pilot before planning anything. Cross-validation multiplies this by 6 per recipe (5 folds + final), which is what makes the pilot's measured time the deciding number. Add the data preparation, which will take longer than any training run.

## Way back to NeMo, conversion and parity checks

### From the transformers model to a `.nemo` (main recipe only)

FluidInference's conversion reads a `.nemo`. The E2 model lives in the Hugging Face layout, so:

1. Merge the LoRA into the encoder (`merge_and_unload()`) and save plain weights.
2. Map the Hugging Face weight names back to NeMo's (the reverse of the NeMo-to-HF conversion that transformers uses to import Parakeet). Whether a script for this exists is **[unverified]**; otherwise it is a key map written and tested by us.
3. Load `oriloq.nemo` with `restore_from`, `load_state_dict` the mapped weights (check for no missing or unexpected keys), and `save_to("ft.nemo")`.
4. **Gate:** transcripts of the HF model and of the rebuilt `.nemo` must match on the dev set before any conversion.

NeMo stays useful for the `.nemo` artifact, the eval scripts and the parity checks. Plan B and the control (E1) already produce a `.nemo`.

### Conversion

Source: FluidInference `mobius`, `models/stt/parakeet-tdt-v3-0.6b/coreml/`, and FluidAudio's `Documentation/ModelConversion.md`. Run this on the Mac (needs Xcode for `coremlcompiler`).

1. **Environment:** `uv venv`, with Python 3.10.12, `coremltools==9.0b1`, `torch==2.7.0`, `nemo-toolkit==2.3.1`, `pytorch-lightning==2.5.2`.
2. **Export** (from a `.nemo`):

```bash
uv run python convert-parakeet.py convert --nemo-path ft.nemo --output-dir out --compute-precision FLOAT16
```

   - It restores with `EncDecRNNTBPEModel.restore_from`, so any `.nemo` with the same class and architecture is accepted.
   - It traces each part on a bundled 15 s clip and writes `parakeet_preprocessor`, `parakeet_encoder`, `parakeet_decoder`, `parakeet_joint_decision_single_step` (top-K 64, the v3 contract) and `metadata.json`. It does **not** write `parakeet_vocab.json`.
   - The default compute precision when the flag is omitted is unclear (help text says FLOAT32, coremltools defaults to FP16 for mlprogram). Pass it explicitly and check `metadata.json`.
3. **Palettize the encoder to 6 bits** (K-means, `per_tensor`, `weight_threshold=2048`) with `experiments/french-finetunes/build_model_dir.py`, the script that built the shipped model folder. It writes the compiled folder with the names `loadLocal` expects:

| mobius output | FluidAudio file |
|---|---|
| `parakeet_encoder` (6-bit palette) | `Encoder.mlmodelc` |
| `parakeet_decoder` | `Decoder.mlmodelc` |
| `parakeet_joint_decision_single_step` | `JointDecisionv3.mlmodelc` |
| (copy from the base repo) | `Preprocessor.mlmodelc`, `parakeet_vocab.json` |

   Manual compilation, if needed: `xcrun coremlcompiler compile X.mlpackage outdir/`. The I/O names must stay exactly as they are (`mel`, `mel_length` to `encoder`, `encoder_length`; `targets`, `target_length`, `h_in`, `c_in` to `decoder`, `h_out`, `c_out`; `encoder_step`, `decoder_step` to `token_id`, `token_prob`, `duration`, `top_k_ids`, `top_k_logits`). The preprocessor has no learned weights, so reuse the base one as long as the mel settings are unchanged. The vocabulary can be copied as is because the tokenizer did not change.
4. **Load** (the 6-bit palette is the `.int8` slot):

```swift
let ft = try AsrModels.loadLocal(from: ftDir, version: .v3, encoderPrecision: .int8,
                                 encoderComputeUnits: .cpuAndNeuralEngine)
```

   Aside: the int8 per-channel alternative (`quantize_encoder_int8.py` from `parakeet-ultra/coreml`, `Encoder_v2.mlmodelc`, `encoderPrecision: .int8V2`) costs about +140 MB of wired RAM and is not the shipped format.

### Parity ladder

Do these in order, each one isolates a different failure:

1. **Components, unquantized** (`compare-components.py compare --output-dir out --nemo-path ft.nemo --validation-audio clip15s.wav`): expect small max_abs differences, like stock v3 (encoder max_abs about 0.0054, joint logits about 0.099).
2. **6-bit encoder vs torch** (`validate_encoder.py <Encoder.mlmodelc> --ref encoder_ref.npz --units ane,gpu`, from the Redux and Ultra folders): cosine at or above 0.99 on ANE (stock v3 int8: about 0.9996, Ultra: 0.9906; the 6-bit palette may sit lower, compare with Oriloq 6-bit).
3. **Transcripts on a test fold, the decisive test:** decode with NeMo (FP32, greedy TDT, in 15 s windows) and with FluidAudio CLI (`--local-model-dir`). Compute the WER against the references on both, and the WER between the two outputs. Measured noise in `experiments/french-finetunes` (files under 15 s, from `experiments/french-finetunes/parity.py`: NeMo `results/nemo/*.json` against CoreML `results/app/*.json`): stock 2.99% (int8 encoder) and 5.06% (6-bit); Oriloq 1.36% (int8) and 3.60% (6-bit). A gap clearly above the noise of the same model at 6-bit (about 3.6% for an Oriloq-derived model) means the export or the quantization is at fault, not the fine-tune.
4. Optional: `FLUIDAUDIO_LOCAL_TEST_MODELS=<dir> FLUIDAUDIO_LOCAL_TEST_AUDIO=<wav> swift test --filter AsrModelsLocalTests`.

An independent check on the Mac: `parakeet-mlx` runs FP32/BF16 on `model.safetensors` and a `config.json`, but does not read `.nemo` directly. senstella's gist converts `model_weights.ckpt` (drop `preprocessor.*`, permute convs to channels-last, rename LSTM keys). It separates "the fine-tune is bad" from "the CoreML export is bad". Not run.

**Speed and RAM:** repeat the protocol of [`experiments/asr-engines`](../asr-engines/README.md) on the final folder: RTFx and median latency per duration bucket, process peak footprint and system peak increase (sysmem). Reference for the shipped model: RTFx 162, median 56 ms, about 730 MB system peak on ANE (6-bit encoder). The runners are in git at commit `5224d41` (`bench/`). Two `AsrManager` instances for an A/B hold two encoders (about 0.5 GB each, **[estimate]**): measure each model in its own process.

## Evaluation protocol

All evaluations use the spliced audio, as the app does. Re-measure the baseline in our own pipeline: public numbers are not comparable (the Open ASR Leaderboard applies an English Whisper-style normalizer even to French).

**Overall:** corpus WER and CER on the pooled out-of-fold transcriptions (see [Split](#3-split-5-fold-cross-validation)), normalized (lowercase, no punctuation) and strict (case and punctuation count), for the shipped baseline and each candidate, with `experiments/french-finetunes/score.py`, giving Oriloq 6-bit as the baseline variant argument (`uv run score.py <results folder> <variant>`). It needs one JSON per variant, rows `{id, ref, hyp, duration, seed, ...}`. Any new runner only has to write that format. Also report substitutions, deletions, insertions (jiwer `process_words`; a rise in deletions is a sign of overfitting or truncation), buckets (under 10 s, 10-30 s, over 30 s; `annotated_on_raw`), the per-file WER distribution, and short clips with trailing silence as their own slice (issue #15757).

**Four metrics, one per goal.** Every list is written from the training side only, before looking at test errors.

| Goal | Metric | How |
|---|---|---|
| 1. Voice | WER on test utterances with no personal term | Overall WER restricted to files with none of the listed terms |
| 2. Manner of speaking | Recall of anglicisms and turns of phrase | Curated list (for example "checker", "meeting", "déployer"); recall, precision and F1 per term (NeMo has `scripts/asr_context_biasing/compute_key_words_fscore.py`) |
| 2b. English drift | Language-switch rate | Share of dictations whose output switches to English, before and after. Needs a word-level language-ID metric, to build (the stopword heuristic in [English drift](#the-english-drift-problem) is only a floor) |
| 3. Proper nouns | Recall of the names list | Measured for the base model + vocabulary boosting: this is the metric of the separate feature, and the cheap comparison point to beat. Report the fine-tune with and without boosting |

**E0 also runs an error analysis:** the share of errors on personal terms vs elsewhere, deletion rates split by `annotated_on_raw`, and the switch rate.

**Significance:** the paired bootstrap already in `score.py` (resample files, 2000 resamples, seed 0, 95% CI on the WER difference). Caveats:

- If several files come from the same day, a block bootstrap over days gives wider, more honest intervals.
- Each extra candidate compared raises the odds of a chance "significant" result (about 1 in 20 at 95%): compare few candidates and fix the criterion before looking.
- Size: see the formula under [Split](#3-split-5-fold-cross-validation). With the first comparison in hand, compute σ_d and check whether the 378 out-of-fold files can detect the gain that was measured. If not, say "inconclusive" rather than ship on a point estimate.

**Forgetting checks**, before and after each candidate, with our own normalizer. v3 reference WERs from the model card, greedy, case and punctuation removed:

| Set | v3 WER (card) | Note |
|---|---|---|
| FLEURS fr_fr test (676 utterances) | 5.15% | main guardrail, easy to get |
| MLS French test (2,426 utterances) | 4.97% | a 500-utterance subset is enough; lowercase without punctuation, so use it for scoring only, not for replay |
| CoVoST-2 fr | 6.05% | optional |
| FLEURS en_us test (647 utterances) | 4.85% | English guardrail, same format and normalizer as FLEURS-fr |
| LibriSpeech test-clean (optional) | 1.93% | 2,620 utterances |

- **Measure three models on FLEURS fr and en**, through our CoreML runtime (`ffrunner transcribe`, 6-bit): the shipped model, Oriloq 6-bit, and each candidate. Oriloq's own run already shows FLEURS-fr 5.40% → 7.53%, so the baseline for the gate is **Oriloq 6-bit as we measure it**, and the shipped model shows how much has already been lost.
- Gate **[estimate]**: at most +0.5 point on FLEURS-fr and at most +0.5 point on FLEURS-en against Oriloq 6-bit, measured on the final model trained on 100%. A larger rise signals forgetting. The English check matters less for this user, who dictates French with English words, than the drift metric above: do not over-constrain it, but a collapse on English speech would also hurt anglicisms.
- Common Voice is now distributed only through Mozilla Data Collective (account and terms required), so FLEURS and MLS are the easy local checks.
- **Oriloq as a cautionary example:** its release `qat-20261006-e11` reports a local French validation WER of 3.02% but FLEURS-fr dev 7.53% against 5.40% for the base model, a regression on general French in exchange for domain gains. Those numbers are training-time simulated QAT, "not an end-to-end benchmark of the exported artifacts", on a private corpus: not comparable with ours. We already measure Oriloq 6-bit ourselves through the same runtime (7.38% on the 378), so the comparison with our candidates is fair.

**Speed and RAM:** unchanged within noise against the shipped model, per the asr-engines protocol above.

## Experiments

Run in this order. Every E1-E5 is **5 fold runs + scoring of the pooled out-of-fold transcriptions** (see [Split](#3-split-5-fold-cross-validation)), always starting from `oriloq.nemo`. Only the winner gets the final training on 100%. Gains are estimates unless stated.

| Id | Change | Why | Expected | Decision rule |
|---|---|---|---|---|
| E0 | No training. Baselines on the 378 dictations and FLEURS fr/en: shipped model and Oriloq 6-bit, through `ffrunner` (CoreML) and through NeMo FP32 (`oriloq.nemo`), spliced audio, scored with `score.py`. Error analysis and switch rate | Oriloq 6-bit is the number to beat. The NeMo vs CoreML gap gives the export noise | Oriloq 6-bit 7.38% (already measured), NeMo vs CoreML parity about 3.6% WER between transcripts (6-bit, measured) | Freeze `folds.json` here, before E1. Also measure anglicism recall, switch rate, and name recall with FluidAudio vocabulary boosting |
| E1 | Control: decoder + joint only (NeMo, from `oriloq.nemo`, encoder frozen), lr 1e-4 to 2e-4 | Separates what comes from vocabulary and style from what comes from acoustics. Closest published case: 11.7% to 3.3% | Relative gain 10-30%, most on anglicisms and drift | Reference point for E2 and E3. Reject for shipping if the forgetting gate fails |
| E2 | **Main:** LoRA on encoder attention + full decoder and joint (transformers + PEFT), about 1e-4 | Voice and manner of speaking in one run; LoRA forgets less | Better than E1 if part of the gain is acoustic | Needs the `.nemo` round-trip gate passed. **If within the CI, keep LoRA** |
| E3 | Plan B: full fine-tune with two parameter groups (encoder at 1e-5 or less, decoder + joint at 1e-4), `bf16-true` (NeMo) | The most documented path (official script and loss), no weight round-trip | Like E2; more forgetting risk | Needs a margin over E2 beyond the CI to be chosen. If `bf16-true` stalls, try `bf16-mixed` with the top half of the encoder trainable |
| E4 | Best of E1-E3 + replay of public French (Common Voice FR or FLEURS train, cased and punctuated), through Lhotse `input_cfg` weights or an equivalent mix | Curbs forgetting. The EN-Medical case kept CV17-en at 9.11% with a 97.5%/2.5% general/domain mix, against 13.53% without | Same target gain, forgetting gate passed | Keep only if forgetting improves and the target gain stays within the CI of the winner. Start at 0.5/0.5 and lower the general weight. Do not use MLS: lowercase and unpunctuated, it teaches the model to drop punctuation |
| E4b | The winning recipe trained on raw instead of spliced audio | Tests the trade-off from the constraints section | Probably worse on the spliced out-of-fold transcriptions | Run only if the spliced training is disappointing or the splice filtering removes many files |
| E5 | E4 + confidence-filtered pseudo-labels from the pending dictations (see next section) | 13.8 h of in-domain audio versus 2.24 h labeled | Gain on acoustic robustness; risk of cementing errors | Must beat E4 beyond the CI, evaluated on anglicisms and drift too. Keep the gold set in every epoch. Stop if term recall falls |
| E6 | Check of the 6-bit compression simulated during training (see [above](#6-bit-compression-simulated-during-training-all-recipes)): PyTorch-simulated WER against 6-bit CoreML WER, and once the same recipe without simulation | Oriloq's QAT targets int8 and loses 0.58 pt at 6-bit. Our simulation targets the format that actually ships | 6-bit CoreML within the parity noise of the simulated model. Without simulation, 0.3-0.6 pt worse **[estimate]** | Keep the simulation if it brings at least 0.1 pt. Otherwise drop it for simplicity |

- Ship criterion: a significant gain over **Oriloq 6-bit** on the pooled out-of-fold transcriptions at 6-bit, not carried by a single fold, then confirmed by the forward test (or an inconclusive set with a large gain on anglicisms and drift and a clean forgetting gate), parity ladder passed, speed and RAM unchanged. Otherwise keep the current model.
- Change one thing at a time. The Silero setting is not a variable here: keep `silero-t0.5-pad1.0-sil1.0`.

## Pending dictations

2,611 recordings, 13.8 h, never annotated.

- **Annotate first the dictations whose raw output switched to English.** They show exactly the error to fix. An automatic detector can surface them in the review queue (an app change: a separate task).
- **Pseudo-labeling:** transcribe them with the fine-tuned model (not the base: its errors sit on the personal terms we want to fix), with confidence enabled (`transcribe_speech.py confidence=true` writes `word_confidence` and `token_confidence`). Keep utterances above a word-confidence threshold (minimum or mean per utterance), and optionally only those where two models agree (the base and the fine-tune, or a second engine such as Canary-1B-v2 or Whisper-large-v3). Retrain on gold + pseudo-labels, with lower weight on the pseudo-labels (`input_cfg` weights).
- **Risk:** confirmation bias. Self-training reinforces what the model already gets right, and its errors concentrate on personal vocabulary and English drift. Exclude or down-weight spans with personal terms unless both models agree. A known bug (`len(words) != len(word_confidence)` on v3) is fixed in NeMo issue #15143 / PR #16064: use a recent version.
- **Evidence it can work:** Noisy Student Training (LibriSpeech 100 h labeled + 860 h unlabeled reached 4.2/8.6% WER) when the unlabeled data is in-domain, which ours is. Personalization-specific work uses confidence filtering with several rounds (Samsung, arXiv 2401.12085). Quality degrades off-domain.
- **Active learning:** rank the pending dictations by lowest minimum word confidence, by disagreement between the base and fine-tuned models, and by rare or personal terms, and annotate the top ones first. In an Amazon simulation, confidence-based selection cut transcription cost by about 70% against random (older hybrid ASR, simulation).
- **How much to annotate before training:**
  - Literature points to strong diminishing returns: 71% of Google's Euphonia gain came from 5 minutes; the Microsoft email-dictation study (the closest to us) got 21% relative WER reduction from 3-5 minutes of real speech per speaker.
  - We already have 2.24 h, so the **coverage of personal terms** matters more than hours. After E1-E3, annotate the lowest-confidence 100-200 dictations (a few hours of work, a rough guess), retrain, and see whether the curve flattens. Doubling from 2 h to 4 h should give less than the first 2 h did.
  - Treat the user's corrected final text as free supervision, if the app ever keeps it (Google's name-personalization work: 64.4% name recall when only names were corrected, 73.5% when all errors were).
- Treat pseudo-labeling as the E5 ablation, not as part of the first recipe.

## Mac M5 fallback (16 GB)

**NeMo on MPS: impossible** for TDT (see [Why an NVIDIA GPU?](#why-an-nvidia-gpu-and-what-else-can-train)). Two other routes exist.

**Route 1 (preferred): PyTorch MPS + `transformers` `ParakeetForTDT`.**
- Same training script as the 3060 route, same recipe (LoRA on encoder + full decoder/joint), same way back to `.nemo`.
- Its TDT loss is plain PyTorch and device-agnostic. **Unverified:** MPS operator coverage (possibly needing `PYTORCH_ENABLE_MPS_FALLBACK=1`), memory, speed, numerical agreement with NeMo's loss, and PEFT support.
- Memory: frozen weights 1.2-2.4 GB; the joint for a 20 s clip is about 0.8 GB in fp32 (about double with gradients); macOS takes 4-5 GB **[estimate]**. LoRA plus decoder/joint should fit. A full fine-tune (about 9.6 GB of weights, gradients and Adam state in fp32 before activations) is risky.
- Speed: guess **2 to 5x slower than the 3060** per step **[estimate, unverified]** (10-core GPU, about 153 GB/s bandwidth against about 360 GB/s). For 2 h of audio, hours rather than days. Generic MPS training numbers are old and from a different task (a 2023 run had the 3060 about 4.7x faster than an M1).

**Route 2: `mlx-tune`** (`parakeet-mlx` and `mlx-audio` are inference only).
- LoRA on encoder attention (Standard preset about 5.9 M parameters, Aggressive about 30 M). The LSTM prediction network and BatchNorm stay frozen, so the decoder is not trained: weaker for goal 2. A full fine-tune exists, but its authors call it memory-heavy and prone to gradient explosions on tiny sets.
- Use `loss_type="tdt"` or `"hybrid"` (CTC + TDT): the examples use `"ctc"`, which trains a new random CTC head and leaves the TDT joint untouched, which is useless for FluidAudio.
- The default cut is 10 s (`max_audio_samples=160000`), audio training is batch 1 (use accumulation), and its TDT loss is not independently checked against NeMo's.
- **No export to `.nemo` or CoreML.** Getting back needs a custom reverse key map (rename, transpose conv weights back to NeMo layout), then the same `.nemo` rebuild and mobius conversion. Gate it with an equivalence test first. MLX needs `mx.set_cache_limit`: an earlier MLX run in this repo's benchmarks grew its GPU cache to about 12 GB and froze the Mac.

**Verdict:** the Mac is a real second option through route 1, not just a last resort: the recipe and the path back are shared with the 3060. The 3060 is still faster, and the NeMo path (plan B) is the most documented. Use route 2 only if route 1 fails on MPS.

## Open questions and unverified points

- The 3060's VRAM (12 GB assumed) and the OS (Linux, WSL2 or Windows) are to confirm.
- No published fine-tuning report or epoch time for the 0.6B model on a 12 GB card. All memory and time figures here are estimates.
- **PEFT on `ParakeetForTDT`:** the module names, `modules_to_save` for decoder and joint, gradient checkpointing, and whether the HF model applies SpecAugment.
- **Hugging Face to NeMo weight map:** whether a script exists, and whether the rebuilt `.nemo` reproduces the HF transcripts.
- **transformers TDT loss vs NeMo's:** numerical agreement, memory and speed. Whether 5.24.1 includes the `layerdrop` fix (PR #49191).
- **MPS coverage** of the transformers route on the Mac: operators, memory, speed.
- **Switch-rate metric:** a word-level language-ID metric has to be built. The stopword heuristic only finds strong switches.
- Whether a `.nemo` saved by NeMo 3.0.0 restores and traces in `convert-parakeet.py` (pinned to 2.3.1). Test it first.
- The default compute precision of `convert-parakeet.py` when `--compute-precision` is omitted.
- The Hydra syntax for `~trainer.strategy` and the `+`/`++` prefixes, the early-stopping key name in `exp_manager`, and whether a live edit of `joint.fused_batch_size` takes effect. Two parameter groups with different LRs in the NeMo wrapper.
- Activation checkpointing for the ASR Conformer (no config switch), and `bf16-true` with a low LR (the rounding concern is theoretical).
- Whether FLEURS-fr and Common Voice FR text matches v3's punctuation and case conventions (check each dataset's text fields before using them as replay).
- Silero spans: whether a Python port matches FluidAudio's CoreML Silero closely enough to cut the training audio. The `speech_spans.json` files exist only for some recordings.
- The 6-bit simulation wrapper with merged LoRA (rounding on W + B·A·α/r, centroid refresh): **[unverified, to write]**.
- The NeMo-vs-FluidAudio windowing: NeMo decodes in one pass, FluidAudio in 15 s windows with overlap. Segments of 15 s or less avoid it for training, but the parity test must decode in windows too.
- The memory and latency cost of FluidAudio vocabulary boosting in the app (a separate task).
- The mobius README calls the shipped default "8-bit palettized" in one table and 6-bit elsewhere. The MIL shows a 64-entry LUT, so it is 6-bit.
- Several literature numbers come from atypical-speech or older studies. A few are flagged "reported" in the source notes (the arXiv IDs 2606.31722 and 2603.06310 on Whisper LoRA were not checked, and are left out of the sources below).

## Sources

**NeMo and fine-tuning**

- Model card: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 (training recipe: HF discussion #17, https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/17)
- NVIDIA ASR fine-tuning skill (merged 2026-05-28): https://github.com/NVIDIA-NeMo/Speech/tree/main/.claude/skills/nemo-speech-asr-finetune , PR https://github.com/NVIDIA-NeMo/Speech/pull/15733
- Script and docs: https://github.com/NVIDIA-NeMo/Speech/blob/main/examples/asr/speech_to_text_finetune.py , https://github.com/NVIDIA-NeMo/Speech/blob/main/docs/source/asr/fine_tuning.rst , https://github.com/NVIDIA-NeMo/Speech/blob/main/docs/source/asr/configs.rst
- Lhotse data loading: https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/collections/common/data/lhotse/dataloader.py
- Eval script: https://github.com/NVIDIA-NeMo/Speech/blob/main/examples/asr/speech_to_text_eval.py
- Forced aligner: https://github.com/NVIDIA-NeMo/Speech/blob/main/tools/nemo_forced_aligner/README.md
- Install and versions: https://docs.nvidia.com/nemo/speech/latest/starthere/install.html , https://pypi.org/pypi/nemo-toolkit/json , https://github.com/NVIDIA/NeMo/releases/tag/v3.0.0 , https://github.com/NVIDIA-NeMo/Speech/blob/main/README.md , https://developer.nvidia.com/cuda-gpus
- WSL2: https://docs.nvidia.com/cuda/wsl-user-guide/index.html , https://forums.developer.nvidia.com/t/nvidia-nemo-training-throws-picklingerror/126060
- Freezing and optimizers: https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/core/classes/module.py , https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/core/classes/modelPT.py , https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/core/optim/optimizers.py
- Adapters: https://github.com/NVIDIA-NeMo/Speech/tree/main/examples/asr/asr_adapters , https://arxiv.org/abs/2210.03255 , https://developer.nvidia.com/blog/controlled-adaptation-of-speech-recognition-models-to-new-domains/
- NeMo issues: #14848 https://github.com/NVIDIA-NeMo/Speech/issues/14848 , #15037 https://github.com/NVIDIA-NeMo/Speech/issues/15037 , #15757 https://github.com/NVIDIA-NeMo/Speech/issues/15757 , #14029 https://github.com/NVIDIA-NeMo/Speech/issues/14029 , #14132 https://github.com/NVIDIA-NeMo/Speech/issues/14132
- HF discussions: #34 (numbers) https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/34 , #50 (layerdrop) https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/50
- Community fine-tunes: https://huggingface.co/itzune/parakeet-tdt-0.6b-v3-basque , https://huggingface.co/johannhartmann/parakeet_de_med , https://huggingface.co/Archime/parakeet-tdt-0.6b-v3-fr-tv-media , https://huggingface.co/kinit/parakeet-tdt-0.6b-v3-sk , https://huggingface.co/yuriyvnv/parakeet-tdt-0.6b-dutch , https://huggingface.co/Mediform/parakeet-medical-de , https://huggingface.co/yuriyvnv/parakeet-tdt-0.6b-EN-Medical , https://huggingface.co/dys-asr/parakeet-tdt-0.6b-unconstrained-soup

**Training loss and hardware (TDT on CUDA, MPS, ANE)**

- NeMo TDT loss, CUDA only: https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/collections/asr/parts/numba/rnnt_loss/rnnt_pytorch.py and https://github.com/NVIDIA/NeMo/blob/main/nemo/collections/asr/parts/numba/rnnt_loss/rnnt_pytorch.py
- NeMo pure-PyTorch fallback `TDTLossPytorch`: https://github.com/NVIDIA-NeMo/Speech/blob/main/nemo/collections/asr/losses/rnnt_pytorch.py
- transformers `ParakeetForTDT` and its TDT loss: https://github.com/huggingface/transformers/blob/v5.24.1/src/transformers/loss/loss_tdt.py , https://huggingface.co/docs/transformers/model_doc/parakeet (the "TDT Training" section is at https://huggingface.co/docs/transformers/main/en/model_doc/parakeet)
- Core ML on-device update (`MLUpdateTask`): https://developer.apple.com/documentation/coreml/mlupdatetask

**CoreML, FluidAudio, Oriloq**

- FluidAudio (tag v0.18.3, read locally): `AsrModels.loadLocal`, `ModelNames.swift`, `ASRConstants.swift`, `ChunkProcessor.swift`; PR https://github.com/FluidInference/FluidAudio/pull/928 , issues https://github.com/FluidInference/FluidAudio/issues/760 , https://github.com/FluidInference/FluidAudio/issues/190
- Conversion scripts: https://github.com/FluidInference/mobius/tree/main/models/stt (`parakeet-tdt-v3-0.6b/coreml`, `parakeet-ultra/coreml`, `parakeet-redux/coreml`)
- FluidInference CoreML model: https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml
- Quantization: https://apple.github.io/coremltools/docs-guides/source/opt-quantization-algos.html
- Oriloq: https://huggingface.co/NeoRoth/oriloq-asr-fr-mlx , https://huggingface.co/NeoRoth/oriloq-asr-fr-coreml (tag `qat-20261006-e11`)
- transformers PR #49191 (layerdrop): https://github.com/huggingface/transformers/pull/49191 ; HF discussions #35, #46, #49: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3/discussions/35 , .../46 , .../49 ; FluidAudio `Documentation/ModelConversion.md`: https://github.com/FluidInference/FluidAudio/blob/main/Documentation/ModelConversion.md
- Other: https://huggingface.co/oruk/orukeet , https://huggingface.co/DictionLabs/parakeet-tdt-0.6b-v3-coreml , https://github.com/senstella/parakeet-mlx , https://gist.github.com/senstella/77178bb5d6ec67bf8c54705a5f490bed

**Mac fallback**

- https://github.com/ARahim3/mlx-tune , https://arahim.dev/mlx-tune/audio.html , https://arahim.dev/mlx-tune/performance.html , https://github.com/Blaizzy/mlx-audio
- M5: https://www.apple.com/newsroom/2025/10/apple-unleashes-m5-the-next-big-leap-in-ai-performance-for-apple-silicon/ ; old MPS vs 3060 comparison: https://nicerwang.github.io/article/train_and_inference_speed_of_cuda_and_mps_on_mac.html

**Evaluation**

- Open ASR Leaderboard: https://arxiv.org/html/2510.06961v3
- Bootstrap: Bisani and Ney, ICASSP 2004; blockwise bootstrap https://arxiv.org/abs/1912.09508 ; https://www-i6.informatik.rwth-aachen.de/~bisani/bootlog.html ; SCTK https://github.com/usnistgov/SCTK
- Keyword scoring and boosting: https://docs.nvidia.com/nemo-framework/user-guide/26.02/nemotoolkit/asr/asr_customization/word_boosting.html , https://arxiv.org/abs/2508.07014 , https://docs.fluidinference.com/asr/custom-vocabulary
- Grouped splits: https://scikit-learn.org/stable/modules/cross_validation.html#group-k-fold
- Common Voice: https://huggingface.co/datasets/mozilla-foundation/common_voice_17_0

**Data amounts, forgetting, pseudo-labels**

- Confidence: https://docs.nvidia.com/nemo/speech/latest/asr/asr_language_modeling_and_customization.html , https://arxiv.org/abs/2212.08703
- Noisy Student: https://arxiv.org/abs/2005.09629 , off-domain https://arxiv.org/abs/2211.04717 , TopIPL https://arxiv.org/abs/2506.07659 , personalization self-training https://arxiv.org/abs/2401.12085 , STAR https://arxiv.org/abs/2405.14161
- Experience replay: https://arxiv.org/abs/2512.16401
- Active learning: https://arxiv.org/abs/1903.02852
- Speaker adaptation: https://www.isca-archive.org/interspeech_2019/shor19_interspeech.html , https://research.google/blog/project-euphonias-personalized-speech-recognition-for-non-standard-speech/ , https://research.google/pubs/pub50459 , https://arxiv.org/abs/2110.04612 , https://arxiv.org/abs/2109.06952 , https://www.isca-archive.org/interspeech_2021/huang21c_interspeech.html , https://www.microsoft.com/en-us/research/uploads/prod/2021/08/Rapid-Speaker-Adaptation-for-Conformer-Transducer-Attention-and-Bias-are-All-You-Need_INTERSPEECH_2021-Final-submission.pdf , https://www.microsoft.com/en-us/research/uploads/prod/2020/08/interspeech2020_RNNT_adapt_final-5f401f4f7a8e3.pdf , https://arxiv.org/abs/1912.09251
