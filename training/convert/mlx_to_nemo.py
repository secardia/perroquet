"""Rebuild a .nemo from parakeet-mlx weights (inverse of senstella's NeMo -> MLX gist).

The template .nemo gives the architecture, tokenizer and preprocessor (any Parakeet TDT 0.6B v3 checkpoint:
same keys and shapes). LSTM: MLX keeps one summed bias, put back as bias_ih with bias_hh = 0 (same output).
Run in the mobius conversion environment (nemo 2.3.1, torch):
    python mlx_to_nemo.py <template.nemo> <model.safetensors> <out.nemo>
"""

import sys

import torch
from nemo.collections.asr.models import ASRModel
from safetensors.torch import load_file


def mlx_key(key: str) -> str:
    for nemo, mlx in (
        ("weight_ih_l", ".Wx"),
        ("weight_hh_l", ".Wh"),
        ("bias_ih_l", ".bias"),
        ("bias_hh_l", ".bias"),
    ):
        if nemo in key:
            return key.replace(nemo, "") + mlx
    return key


def permuted(key: str) -> bool:
    return (
        "conv" in key
        or "ctc_decoder" in key
        or key == "decoder.decoder_layers.0.weight"
    )


def main(template: str, weights: str, out: str) -> None:
    model = ASRModel.restore_from(template, map_location="cpu")
    mlx = load_file(weights)
    state = {k: v.clone() for k, v in model.state_dict().items()}
    used, new = set(), {}
    for key, ref in state.items():
        if key.startswith("preprocessor") or "num_batches_tracked" in key:
            new[key] = ref
            continue
        mk = mlx_key(key)
        if "bias_hh_l" in key:
            new[key] = torch.zeros_like(ref)
            used.add(mk)
            continue
        v = mlx[mk]
        used.add(mk)
        if permuted(key):
            if v.ndim == 4:
                v = v.permute(0, 3, 1, 2)
            elif v.ndim == 3:
                v = v.permute(0, 2, 1)
        assert v.shape == ref.shape, (key, tuple(v.shape), tuple(ref.shape))
        new[key] = v.to(ref.dtype).contiguous()
    unused = set(mlx) - used
    print(
        f"{len(used)} MLX tensors mapped, {len(unused)} unused: {sorted(unused)[:10]}"
    )
    model.load_state_dict(new, strict=True)
    changed = sum(
        not torch.equal(new[k], state[k])
        for k in state
        if not k.startswith("preprocessor")
    )
    print(f"{changed} tensors differ from the template")
    model.save_to(out)
    print("saved", out)


if __name__ == "__main__":
    main(*sys.argv[1:4])
