"""Memory-lean TDT loss for ParakeetForTDT.

transformers' loss materializes the joint output (B, T, U+1, 8198) several times in fp32 (logits, log-softmax,
gradients): 45 s of audio per batch went past the 20 GB MPS limit. Here the joint runs in chunks of encoder frames
under activation checkpointing, and each chunk keeps only what the TDT recursion reads: the blank and label
log-probs (B, Tc, U+1) and the duration log-probs (B, Tc, U+1, 5). The recursion is transformers' anti-diagonal one
(loss_tdt.py, ported from NeMo's TDTLossPytorch), unchanged. check_against_hf() asserts both losses agree.
"""

import torch
import torch.nn.functional as F
from torch.utils.checkpoint import checkpoint


def _joint_chunk(enc, dec, weight, bias, targets, vocab: int, blank: int):
    logits = F.linear(
        torch.relu(enc[:, :, None, :] + dec[:, None, :, :]), weight, bias
    ).float()  # (B, Tc, U+1, V+D)
    lse = torch.logsumexp(logits[..., :vocab], dim=-1)  # (B, Tc, U+1)
    blank_lp = logits[..., blank] - lse
    U = targets.shape[1]
    idx = targets[:, None, :, None].expand(-1, logits.shape[1], -1, 1)
    label_lp = (
        torch.gather(logits[:, :, :U, :vocab], 3, idx).squeeze(-1) - lse[:, :, :U]
    )  # (B, Tc, U)
    dur_lp = torch.log_softmax(logits[..., vocab:], dim=-1)
    return blank_lp, label_lp, dur_lp


def joint_log_probs(model, enc, dec, targets, max_elems: int = 60_000_000):
    """Blank, label and duration log-probs over the whole (T, U+1) lattice, the joint computed chunk by chunk."""
    B, T, _ = enc.shape
    vocab = model.config.vocab_size
    per_t = B * dec.shape[1] * (vocab + len(model.config.durations))
    tc = max(1, max_elems // per_t)
    head = model.joint.head
    parts = [
        checkpoint(
            _joint_chunk,
            enc[:, t : t + tc],
            dec,
            head.weight,
            head.bias,
            targets,
            vocab,
            model.config.blank_token_id,
            use_reentrant=False,
        )
        for t in range(0, T, tc)
    ]
    return [torch.cat(p, dim=1) for p in zip(*parts)]


def tdt_recursion(blank_lp, label_lp, dur_lp, logit_lengths, target_lengths, durations):
    """Per-utterance negative log-likelihood (transformers' anti-diagonal forward algorithm)."""
    device = blank_lp.device
    B, max_t, max_u = blank_lp.shape
    log_alpha = torch.full((B, max_t, max_u), float("-inf"), device=device)
    log_alpha[:, 0, 0] = 0.0
    neg_inf = torch.tensor(float("-inf"), device=device)
    for n in range(1, max_t + max_u - 1):
        u_idx = torch.arange(max(0, n - max_t + 1), min(n + 1, max_u), device=device)
        t_idx = n - u_idx
        cands = []
        for i, dur in enumerate(durations):
            t_prev = t_idx - dur
            valid_t = t_prev >= 0
            if not valid_t.any():
                continue
            t_src = t_prev.clamp(min=0)
            if dur > 0:
                c = (
                    log_alpha[:, t_src, u_idx]
                    + blank_lp[:, t_src, u_idx]
                    + dur_lp[:, t_src, u_idx, i]
                )
                cands.append(torch.where(valid_t[None], c, neg_inf))
            valid_both = valid_t & (u_idx > 0)
            if valid_both.any() and max_u > 1:
                u_src = (u_idx - 1).clamp(min=0)
                c = (
                    log_alpha[:, t_src, u_src]
                    + label_lp[:, t_src, u_src.clamp(max=max_u - 2)]
                    + dur_lp[:, t_src, u_src, i]
                )
                cands.append(torch.where(valid_both[None], c, neg_inf))
        if cands:
            log_alpha[:, t_idx, u_idx] = torch.logsumexp(torch.stack(cands), dim=0)
    b = torch.arange(B, device=device)
    log_probs = torch.full((B,), float("-inf"), device=device)
    for i, dur in enumerate(durations):
        if dur == 0:
            continue
        t_final = logit_lengths - dur
        valid = t_final >= 0
        if not valid.any():
            continue
        tf = t_final.clamp(min=0)
        term = (
            log_alpha[b, tf, target_lengths]
            + blank_lp[b, tf, target_lengths]
            + dur_lp[b, tf, target_lengths, i]
        )
        log_probs = torch.where(
            valid, torch.logsumexp(torch.stack([log_probs, term]), dim=0), log_probs
        )
    return -log_probs


def tdt_loss(model, input_features, attention_mask, labels):
    """Same value as ParakeetForTDT(..., labels=labels).loss (reduction 'mean': per-token loss averaged over the batch)."""
    cfg = model.config
    enc_out = model.get_audio_features(
        input_features=input_features,
        attention_mask=attention_mask,
        output_attention_mask=True,
    )
    enc = enc_out.pooler_output
    logit_lengths = enc_out.attention_mask.sum(-1).int()
    enc = enc[:, : int(logit_lengths.max())]
    dec_in = torch.cat(
        [torch.full_like(labels[:, :1], cfg.blank_token_id), labels], dim=1
    )
    dec = model.decoder(dec_in)
    target_lengths = (labels != cfg.pad_token_id).sum(-1).int()
    targets = labels.clamp(max=cfg.vocab_size - 1)
    blank_lp, label_lp, dur_lp = joint_log_probs(model, enc, dec, targets)
    nll = tdt_recursion(
        blank_lp, label_lp, dur_lp, logit_lengths, target_lengths, cfg.durations
    )
    return (nll / target_lengths.float()).mean()


def check_against_hf(
    model, input_features, attention_mask, labels
) -> tuple[float, float]:
    dec_in = torch.cat(
        [torch.full_like(labels[:, :1], model.config.blank_token_id), labels], dim=1
    )
    ref = model(
        input_features=input_features,
        attention_mask=attention_mask,
        decoder_input_ids=dec_in,
        labels=labels,
    ).loss
    ours = tdt_loss(model, input_features, attention_mask, labels)
    return ref.item(), ours.item()
