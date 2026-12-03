"""Load a NeMo state dict written by export.merge into a template .nemo and save it (mobius environment, nemo 2.3.1).
python to_nemo.py <template.nemo> <state.pt> <out.nemo>
The template is nvidia's parakeet-tdt-0.6b-v3.nemo: every weight is replaced, and its config, tokenizer and
preprocessor are the same as Oriloq's.
"""

import sys

import torch
from nemo.collections.asr.models import ASRModel


def main(template: str, state_path: str, out: str) -> None:
    model = ASRModel.restore_from(template, map_location="cpu")
    ref = {
        k: v.clone() for k, v in model.state_dict().items()
    }  # load_state_dict copies in place
    state = torch.load(state_path, map_location="cpu", weights_only=True)
    missing, unexpected = model.load_state_dict(state, strict=False)
    assert not unexpected and all(
        k.startswith("preprocessor.") or "num_batches_tracked" in k for k in missing
    ), (missing, unexpected)
    changed = sum(not torch.equal(state[k], ref[k]) for k in state)
    print(f"{len(state)} tensors loaded, {changed} differ from {template}")
    model.save_to(out)
    print("saved", out)


if __name__ == "__main__":
    main(*sys.argv[1:4])
