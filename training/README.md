# Training: the Ara models

Ara is Perroquet's own speech model: Parakeet TDT 0.6B v3 as fine-tuned by Oriloq, fine-tuned again on the dictations validated in the app. Ara-N is the N-th release.

Each release goes through the same steps:

1. Move the dictations validated in Perroquet Dev to prod, then prepare the data from `Validated_Recordings`.
2. Measure the recipe with a 5-fold cross-validation against the base model.
3. Train on all the data.
4. Export to CoreML 6-bit.
5. Install the model in the app.
6. Pre-fill the dictations still to annotate.

The study behind the recipe, its choices and Ara-1's results are in [experiments/fine-tuning](../experiments/fine-tuning/README.md).

## Release a model

```bash
tools/promote_dev_dictations.py   # dry run; --apply with both apps quit
cd training
uv run ara prepare                 # Mac (MPS) or any GPU: manifest, spliced audio, folds, 15 s segments
uv run ara cv ara-3                # 5 folds + baseline, ~2.5 h on an RTX 4070; resumable
uv run ara final ara-3             # 100% of the data, steps = median best step × 1.25
uv run ara eval ara-2              # the previous release on the 5 folds, as run ara-2-final
uv run ara eval ara-3              # the new one (it has seen everything), as run ara-3-final
uv run ara compare ara-3 ara-2-final ara-3-final   # vs Oriloq: output/compare-*.md
uv run ara export ara-3            # Mac only (CoreML): output/ara-3/coreml
uv run ara install ara-3           # then restart Perroquet
uv run ara prefill ara-3           # optional: re-transcribe the dictations still to annotate
```

Read `output/ara-3/report.md` before going past `cv`. Only ship the new model if it beats the baseline on all dictations, and if no category of dictations (each pre-filling model, short and long dictations) gets worse.

Against the previous release: `ara-2-final` has seen the dictations it was trained on (its `trained_on.json`), so only the dictations added since compare it fairly with `ara-3`, whose cross-validation scores each dictation by a fold model that did not see it. `compare` gives every slice on those unseen dictations too. If the recipe changed, also run the old recipe with `ara cv` under another name: the two cross-validations then share the same folds.

### On the Windows PC (RTX 4070, WSL)

`prepare` and `export` run on the Mac. Training is faster on the PC: about 2 s per step, compared with 4–5 s on the Mac.

```bash
export ARA_HOST=secardia@192.168.1.195
training/remote.sh push            # code, cache/formatted, output/ without CoreML
training/remote.sh run cv ara-3    # detached: closing SSH does not stop it
training/remote.sh log
training/remote.sh run final ara-3
training/remote.sh night ara-3 ara-2  # or all of it in a row: cv, final, the evals and compare
training/remote.sh pull            # output/ back
```

- Keep Windows from sleeping while it runs: CUDA does not survive standby in WSL.
- If a run stops, re-running the same command resumes it: finished folds are skipped.
- To pause it, freeze the process with `kill -STOP <pid>` and later `kill -CONT <pid>`, using the PIDs of `train.py` and `uv`. Do not use `pkill -f` from SSH: it matches its own shell and freezes the SSH command too.

## Commands

| Command | Does | Output |
|---|---|---|
| `ara base <oriloq.safetensors> <hf-v3-dir>` | Once: rebuilds Oriloq's `.nemo` from its MLX weights on the template, then keeps only the transformers copy | `cache/formatted/oriloq-hf/` |
| `ara prepare` | Lists the validated dictations of prod and Dev (a Dev copy of a prod dictation counts once). Splices them as the app does, assigns new days to folds (existing ones keep theirs while `cache/` lives), and cuts 15 s segments | `cache/formatted/data/{manifest,folds,segments}.json`, `data/wav/` |
| `ara cv <name> [fit options]` | Baseline (base model, 6-bit simulated) and recipe on the 5 folds. Each dictation is scored by the model that did not see it. The fold models are not kept: their scores are in `oof.json` | `output/{baseline,<name>}/fold<k>/`, `output/<name>/report.md` |
| `ara final <name> [--steps N]` | Trains on 100% of the dictations | `output/<name>/foldall/{trainable.safetensors, trained_on.json}` |
| `ara eval <name>` | Scores the final model `<name>` on the 5 folds; the dictations it trained on (`trained_on.json`) are marked seen | `output/<name>-final/` |
| `ara compare <run>...` | Baseline and these runs on the same dictations, in every scoring of `score.py` (normalized, +case, +punct, strict, lax). When a run has seen some of them, every slice is also given on the others | `output/compare-<runs>.md` |
| `ara fit --fold k\|all --name <name> ...` | One run, with every recipe option (`ara fit --help`) | `output/<name>/fold<k>/` |
| `ara export <name>` | Merges LoRA into the base weights, then `.nemo`, CoreML, the 6-bit encoder and the model card | `output/<name>/{coreml/, card.json}` |
| `ara install <name>` | Copies `coreml/` to the folder the app loads, then moves this cycle's evaluations (`baseline`, `*-final`, `compare-*.md`) into the release | `~/Library/Application Support/Perroquet/Models/parakeet-local`, `output/<name>/evals/` |
| `ara prefill <name>` | Re-transcribes the dictations still to annotate, skipping any text edited by hand, after a backup | `output/prefill/<name>-<time>.tgz` (backup) |

## Files

Everything generated is outside git, at the repo root:

| Path | Contents | If lost |
|---|---|---|
| `cache/raw/parakeet-tdt-0.6b-v3.nemo` | nvidia's `.nemo`, downloaded as is. Template of `base` and `export`: they replace every weight, and its config, tokenizer and preprocessor are the same as Oriloq's | download it again |
| `cache/formatted/oriloq-hf/` | Oriloq in transformers format, float32 (2.3 GB): the only weights a training reads | `ara base` from Oriloq's MLX weights |
| `cache/formatted/data/` | What `ara prepare` makes from the app's dictations | `ara prepare`; a dictation deleted from the app is gone |
| `output/<name>/` | A release, standalone: `foldall/trainable.safetensors` (the adapter, 81 MB: LoRA, decoder, joint), `foldall/log.jsonl` (first line: every training option), `foldall/trained_on.json`, `fold<k>/oof.json` (each dictation's id, reference, fold and transcription), `report.md`, `card.json`, `coreml/` (the shipped model), `evals/` | keep it |

A release can be retrained from Oriloq, its options, its dictation ids and its commit (`card.json`). It is compared with a new one through its adapter, on the dictations it never saw. The shipped `coreml/` is kept because re-exporting the same adapter does not give the same model to the bit (6 of 378 dictations differ by a comma or a word).

### The app side

When `~/Library/Application Support/Perroquet/Models/parakeet-local/Encoder.mlmodelc` exists, `Transcriber.swift` loads the model from that folder instead of downloading FluidAudio's.

The first line of that folder's `model_id.txt` (`perroquet/ara-N`) is written into each new recording's `infos.json`. `ara prepare` reads it back as the dictation's `seed`, and the report has one category per seed. To go back to the downloaded model, delete the folder and restart the app.

## Layout

| Path | Contents |
|---|---|
| `ara/` | Training environment: Python 3.12+, torch, transformers. Runs on CUDA, MPS or CPU |
| `ara/train.py` | The recipe, see below |
| `ara/tdt.py` | TDT loss that computes the joint in chunks (the transformers version needs 20 GB at 45 s of audio), checked equal to the transformers loss |
| `ara/data.py` | Manifest, folds, cuts aligned on the base model's word times |
| `ara/score.py` | Pooled out-of-fold report with paired bootstrap |
| `ara/export.py`, `ara/nemo_to_hf.py` | LoRA merge and the 1:1 key map between transformers and NeMo names |
| `ara/prefill.py` | Pre-filling the dictations still to annotate |
| `convert/` | Conversion environment, kept separate (see below) |
| `convert/mobius/` | FluidInference's `convert-parakeet.py` and its helpers, copied from [mobius](https://github.com/FluidInference/mobius) (Apache-2.0, `LICENSE`), with the 15 s audio used for tracing |
| `convert/build_model_dir.py` | 6-bit k-means encoder (as FluidAudio ships it), int8 encoder, compiled FluidAudio folder |
| `runner/` | Swift runner on FluidAudio: splicing and CoreML transcription exactly as the app. Built on first use (it needs the app's package checkout in `build/SourcePackages`) |
| `remote.sh` | Training on a CUDA machine over SSH |

## The recipe (Ara-1)

- **Trained weights:** LoRA r16, α32, dropout 0.1 on q/k/v/o of the 24 encoder attention blocks, plus the full decoder, `encoder_projector` and joint head. That is 18.1 M trained parameters; the rest of the encoder stays frozen.
- **Optimizer:** AdamW, lr 1e-4, 5% warmup then cosine. SpecAugment as in NeMo, BatchNorm kept in eval.
- **6-bit simulated during training:**
  - The frozen encoder weights are palettized at the start.
  - The merged LoRA weights go through a straight-through estimator for the last 40% of the steps.
  - The model therefore learns the weights that survive the export.
- **Checkpoint choice:** the best step on a dev set of 10% of the training days. Training stops after 4 evaluations with no gain.
- **Batch size:** set from the GPU. CUDA (12 GB): 80 s of audio per step. Elsewhere: 4 × 20 s, because more swaps a 16 GB Mac.

## Why convert/ is a separate environment

The CoreML export is FluidInference's script, validated with NeMo 2.3.1, torch 2.7 and coremltools 9.0b1 on Python 3.10. Those versions do not mix with the training environment.

- **Pinned versions:** `convert/pyproject.toml` pins every package to the environment that produced Ara-1. Without that, a free torchaudio does not load with torch 2.7. scipy is at 1.14.1, because the 1.15.3 wheel does not load on macOS 27.
- **Check:** re-exporting Ara-1 from this environment gives the same model as the first export. On the 378 validated dictations, WER is 5.80% vs 5.82%: 6 dictations differ, by a comma or a word.
- **First use:** `uv sync` in `convert/` downloads Python 3.10.12 and the pinned wheels. This must run outside the Claude sandbox, which blocks uv's Python folder.

## Licence

Ara models derive from NVIDIA Parakeet TDT 0.6B v3 and from Oriloq ([NeoRoth/oriloq-asr-fr-mlx](https://huggingface.co/NeoRoth/oriloq-asr-fr-mlx)), both under CC-BY-4.0. Keep the attribution, which is in each `card.json`.
