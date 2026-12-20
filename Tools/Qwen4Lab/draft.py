import math
import torch
from torch.nn import functional as F

LAYERS = (20, 24, 28, 32, 36)


def validate_tap(config, meta, values):
    requested = tuple(config['dflash_config']['target_layer_ids'])
    if tuple(i + 1 for i in requested) != LAYERS or tuple(meta['layers']) != LAYERS or meta['tap'] != 'attn_input':
        raise ValueError('Expected mixed attention inputs from the requested layers')
    if not config['is_causal'] or config['block_size'] != 8 or config['num_hidden_layers'] != 5:
        raise ValueError('Unsupported DFlash2 configuration')
    if values.ndim != 3 or values.shape[1:] != (5, 2048) or not len(values) or not torch.isfinite(values).all():
        raise ValueError('Invalid feature capture')


def norm(x, weight):
    return F.rms_norm(x, (x.shape[-1],), weight, eps=1e-6)


def rotary(x, positions):
    omega = torch.arange(64, dtype=torch.float32, device=x.device) / 64
    angle = positions[:, None, None] * (10000000.0 ** (-omega))
    left, right = x.chunk(2, -1)
    return torch.cat([left * angle.cos() - right * angle.sin(),
                      right * angle.cos() + left * angle.sin()], dim=-1)


def combine(x, weights, side):
    previous = F.pad(x[:-1], (0, 0, 1, 0))
    return weights[:, side, 0] * x + weights[:, side, 1] * previous


def dense(value, weight):
    return F.linear(value.to(weight.dtype), weight).float()


def proposal(weights, embedding, head, features, anchor, config, metadata):
    validate_tap(config, metadata, features)
    if type(anchor) is not int or not 0 <= anchor < 248320 or not 0 < len(features) <= 2040:
        raise ValueError('Invalid request')
    n = len(features)
    projected = norm(dense(features.flatten(1), weights['fc.weight']), weights['hidden_norm.weight'])
    tokens = torch.tensor([anchor] + [248077] * 7, device=features.device)
    x = embedding[tokens]
    timeline = torch.arange(n + 8, device=x.device)
    mask = timeline[None, :] <= timeline[n:, None]
    for layer in range(5):
        prefix = 'layers.' + str(layer) + '.'
        def linear(value, key):
            return dense(value, weights[prefix + key + '.weight'])
        def mix(value, key):
            dynamic = linear(value, key + '.kernel_projection').view(8, 2, 2, 128)
            return dynamic.repeat_interleave(16, -1) + weights[prefix + key + '.base_kernel']
        state = norm(x, weights[prefix + 'input_layernorm.weight'])
        block = mix(state, 'attention_conv')
        state = combine(state, block, 0)
        query = linear(state, 'self_attn.q_proj').view(8, 16, 128)
        ctx = torch.cat([projected, state], dim=0)
        key = linear(ctx, 'self_attn.k_proj').view(-1, 2, 128)
        value = linear(ctx, 'self_attn.v_proj').view(-1, 2, 128)
        query = rotary(norm(query, weights[prefix + 'self_attn.q_norm.weight']), timeline[n:])
        key = rotary(norm(key, weights[prefix + 'self_attn.k_norm.weight']), timeline)
        scores = torch.bmm(query.transpose(0, 1), key.repeat_interleave(8, 1).permute(1, 2, 0)) / math.sqrt(128)
        probabilities = torch.softmax(scores.masked_fill(~mask, float('-inf')), dim=-1)
        output = torch.bmm(probabilities, value.repeat_interleave(8, 1).transpose(0, 1))
        x = x + combine(linear(output.transpose(0, 1).reshape(8, 2048), 'self_attn.o_proj'), block, 1)
        state = norm(x, weights[prefix + 'post_attention_layernorm.weight'])
        block = mix(state, 'mlp_conv')
        state = combine(state, block, 0)
        ffn = F.silu(linear(state, 'mlp.gate_proj')) * linear(state, 'mlp.up_proj')
        x = x + combine(linear(ffn, 'mlp.down_proj'), block, 1)
    last = norm(x, weights['norm.weight'])[1:]
    logits = dense(last, head)
    if not torch.isfinite(logits).all():
        raise ValueError('Nonfinite proposal')
    unary, ids = logits.topk(16)
    gate = dense(last, weights['candidate_selector.hidden_projection.weight'])
    sequence = [anchor]
    for i in range(7):
        prev = weights['candidate_selector.predecessor_codebook'][sequence[-1]]
        nxt = weights['candidate_selector.successor_codebook'][ids[i]]
        scores = unary[i] + nxt @ (prev * gate[i])
        if not torch.isfinite(scores).all():
            raise ValueError('Nonfinite selector')
        best = int(ids[i][scores == scores.max()].min().item())
        sequence.append(best)
        if best in (248044, 248046):
            break
    return sequence[1:]
