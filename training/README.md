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
uv run ara cv ara-2                # 5 folds + baseline, ~2.5 h on an RTX 4070; resumable
uv run ara final ara-2             # 100% of the data, steps = median best step × 1.25
uv run ara eval ara-2              # the final model on the 5 folds (all seen), as run ara-2-final
uv run ara eval ara-1 --cv         # the previous release: its 5 fold models (ara-1-cv) and its final model (ara-1-final)
uv run ara eval ara-1
uv run ara compare ara-1-cv ara-2 ara-1-final ara-2-final   # vs Oriloq: build/training/runs/compare-*.md
uv run ara export ara-2            # Mac only (CoreML): build/training/models/ara-2/coreml
uv run ara install ara-2           # then restart Perroquet
uv run ara prefill ara-2           # optional: re-transcribe the dictations still to annotate
```

Read `build/training/runs/ara-2/report.md` before going past `cv`. Only ship the new model if it beats the baseline on all dictations, and if no category of dictations (each pre-filling model, short and long dictations) gets worse.

### On the Windows PC (RTX 4070, WSL)

`prepare` and `export` run on the Mac. Training is faster on the PC: about 2 s per step, compared with 4–5 s on the Mac.

```bash
export ARA_HOST=secardia@192.168.1.195
training/remote.sh push            # code, base weights, prepared data
training/remote.sh run cv ara-2    # detached: closing SSH does not stop it
training/remote.sh log
training/remote.sh run final ara-2
training/remote.sh night ara-2 ara-1  # or all of it in a row: cv, final, the evals and compare
training/remote.sh pull            # runs back to build/training/runs
```

- Keep Windows from sleeping while it runs: CUDA does not survive standby in WSL.
- If a run stops, re-running the same command resumes it: finished folds are skipped.
- To pause it, freeze the process with `kill -STOP <pid>` and later `kill -CONT <pid>`, using the PIDs of `train.py` and `uv`. Do not use `pkill -f` from SSH: it matches its own shell and freezes the SSH command too.

## Commands

| Command | Does | Output (in `build/training/`) |
|---|---|---|
| `ara base <template.nemo> <oriloq.safetensors> <hf-v3-dir>` | Once: rebuilds Oriloq's `.nemo` from its MLX weights, then the transformers copy | `base/oriloq.nemo`, `base/oriloq-hf/` |
| `ara prepare` | Lists the validated dictations of prod and Dev (a Dev copy of a prod dictation counts once). Splices them as the app does, assigns new days to folds (existing ones keep theirs), and cuts 15 s segments | `data/{manifest,folds,segments}.json`, `data/wav/` |
| `ara cv <name> [fit options]` | Baseline (base model, 6-bit simulated) and recipe on the 5 folds. Each dictation is scored by the model that did not see it | `runs/{baseline,<name>}/fold<k>/`, `runs/<name>/report.md` |
| `ara final <name> [--steps N]` | Trains on 100% of the dictations | `runs/<name>/foldall/{trainable.safetensors, trained_on.json}` |
| `ara eval <name> [--cv]` | Scores the final model `<name>` on the 5 folds; the dictations it trained on (`trained_on.json`) are marked seen. `--cv`: its 5 fold models, each on its own fold | `runs/<name>-final/` or `runs/<name>-cv/` |
| `ara compare <run>...` | Baseline and these runs on the same dictations, in every scoring of `score.py` (normalized, +case, +punct, strict, lax). When a run has seen some of them, every slice is also given on the others | `runs/compare-<runs>.md` |
| `ara fit --fold k\|all --name <name> ...` | One run, with every recipe option (`ara fit --help`) | `runs/<name>/fold<k>/` |
| `ara export <name>` | Merges LoRA into the base weights, then `.nemo`, CoreML, the 6-bit encoder and the model card | `models/<name>/{coreml/, card.json}` |
| `ara install <name>` | Copies `coreml/` to the folder the app loads | `~/Library/Application Support/Perroquet/Models/parakeet-local` |
| `ara prefill <name>` | Re-transcribes the dictations still to annotate, skipping any text edited by hand, after a backup | `prefill/<name>-<time>.tgz` (backup) |

`export` needs `base/oriloq.nemo` only as a template: it overwrites every weight except the preprocessor. If that file is lost but `base/oriloq-hf/` is still there, no MLX download is needed. Put `nvidia/parakeet-tdt-0.6b-v3`'s `.nemo` in its weights with `hf_to_nemo`, then run `convert/to_nemo.py <parakeet.nemo> <state.pt> base/oriloq.nemo`.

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
