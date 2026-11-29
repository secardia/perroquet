"""Convert a Parakeet TDT v3 .nemo (Oriloq rebuilt by convert/mlx_to_nemo.py) to a transformers ParakeetForTDT folder.

The key map is 1:1 (697 tensors, preprocessor buffers dropped: the HF feature extractor computes the same mel).
hf_to_nemo() is the inverse, used to bring a fine-tuned model back to a .nemo for the CoreML conversion.
The config and tokenizer come from nvidia/parakeet-tdt-0.6b-v3 (same architecture); layerdrop is set to 0, as in NeMo.
"""

import re
import shutil
import tarfile
from pathlib import Path

import torch
from transformers import ParakeetForTDT, ParakeetTDTConfig

RULES = [  # (NeMo regex, HF replacement), applied in order, first match wins
    (r"^encoder\.pre_encode\.conv\.(\d+)\.", r"encoder.subsampling.layers.\1."),
    (r"^encoder\.pre_encode\.out\.", r"encoder.subsampling.linear."),
    (r"\.conv\.batch_norm\.", r".conv.norm."),
    (r"\.self_attn\.pos_bias_u$", r".self_attn.bias_u"),
    (r"\.self_attn\.pos_bias_v$", r".self_attn.bias_v"),
    (r"\.self_attn\.linear_q\.", r".self_attn.q_proj."),
    (r"\.self_attn\.linear_k\.", r".self_attn.k_proj."),
    (r"\.self_attn\.linear_v\.", r".self_attn.v_proj."),
    (r"\.self_attn\.linear_out\.", r".self_attn.o_proj."),
    (r"\.self_attn\.linear_pos\.", r".self_attn.relative_k_proj."),
    (r"^decoder\.prediction\.embed\.", r"decoder.embedding."),
    (r"^decoder\.prediction\.dec_rnn\.lstm\.", r"decoder.lstm."),
    (r"^joint\.pred\.", r"decoder.decoder_projector."),
    (r"^joint\.enc\.", r"encoder_projector."),
    (r"^joint\.joint_net\.2\.", r"joint.head."),
]


def nemo_to_hf_key(key: str) -> str:
    for pattern, repl in RULES:
        key = re.sub(pattern, repl, key)
    return key


def nemo_state_dict(nemo: str) -> dict[str, torch.Tensor]:
    with tarfile.open(nemo) as tar:
        member = next(
            m for m in tar.getmembers() if m.name.endswith("model_weights.ckpt")
        )
        return torch.load(
            tar.extractfile(member), map_location="cpu", weights_only=True
        )


def hf_to_nemo(
    hf_state: dict[str, torch.Tensor], nemo_keys: list[str]
) -> dict[str, torch.Tensor]:
    """Inverse map: NeMo state dict (without preprocessor buffers) from an HF state dict."""
    return {
        k: hf_state[nemo_to_hf_key(k)]
        for k in nemo_keys
        if not k.startswith("preprocessor.")
    }


def nemo_to_hf(nemo: str, config_dir: str, out: str) -> None:
    config = ParakeetTDTConfig.from_pretrained(config_dir)
    config.encoder_config.layerdrop = 0.0
    model = ParakeetForTDT(config)
    state = {
        nemo_to_hf_key(k): v
        for k, v in nemo_state_dict(nemo).items()
        if not k.startswith("preprocessor.")
    }
    missing, unexpected = model.load_state_dict(state, strict=False)
    assert not missing and not unexpected, (missing, unexpected)
    model.save_pretrained(out)
    for name in (
        "processor_config.json",
        "tokenizer.json",
        "tokenizer_config.json",
        "generation_config.json",
    ):
        shutil.copy(Path(config_dir) / name, Path(out) / name)
    print(f"{len(state)} tensors -> {out}")
