import argparse
import hashlib
import json
import time
from pathlib import Path

import numpy as np
import torch
import torch.nn.functional as F
from safetensors import safe_open


PREFIX = "model.language_model."
REVISION = "4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa"
CONFIG = "31b40c168a3f00c9ad4c4c480733b3329a11223fdd50b95d286350b3098cb30e"
INDEX = "4f2dfe74a36e18dc6ce8f2a45e9c44eb4bd513d689a37c0c17c0385add651780"
SHARDS = (
    "92cbecd24438599fc8600ded73eb185ed89abc1dc4fb92d8613cbc9ae98bdcb9",
    "ad167f48c44a5a82a9e4202f9ec31aa5f6f8a98c8a786f660bfc99e717a2b044",
    "5adc0fc5668e126c84e222d1b317d7a1a4000bc1c25a2b5d70a96d51574a5cdf",
    "eacf17a529b17c5ebfd9b5c7b9811970406bb9b7aace5cc0527de08dbca06223",
    "d8b455f4ab64a11e553226bdfd093a595c17c7c882a02e2de98601aa6d152e39",
    "c3e1a6c1c05831d0a19ecf19bac071d87937295b3c6cd0cdb46a283ca809d5e8",
    "cb1b66d828c1e299b1726532997c6b18efcb9aeeb449c58ad6e1560559a48ee8",
    "6439f7f1a08e990aeecea3b52ae5e90d6ee3e3d55a97d46f0a10272dfa904fdf",
    "33a78917ab1bc81f583bf663fb4f2c70f05b0159f75134b27c43bf3dd75bbdd7",
    "e894e20ca66d8c5af47f05e52884ce558fae2b165b73d3b7734a72794e78af34",
    "97d7399778057b6d313c45b1603c43e6ca27cdc3259c0496c136d56f56557105",
    "afabe749552c201b438c6a9a8d2fddfb5a7cddee03195f4907df1b6ed2eeb43a",
)


def layout(depth):
    if depth not in (4, 52):
        raise ValueError("Expected four or 52 layers")
    shapes = {
        "lm_head.weight": (202048, 6656),
        PREFIX + "embed_tokens.weight": (202048, 6656),
        PREFIX + "norm.weight": (6656,),
    }
    fields = {
        "input_layernorm": (6656,),
        "post_attention_layernorm": (6656,),
        "pre_feedforward_layernorm": (6656,),
        "post_feedforward_layernorm": (6656,),
        "self_attn.q_proj": (4096, 6656),
        "self_attn.k_proj": (256, 6656),
        "self_attn.v_proj": (256, 6656),
        "self_attn.gate_proj": (4096, 6656),
        "self_attn.o_proj": (6656, 4096),
        "mlp.up_proj": (19968, 6656),
        "mlp.gate_proj": (19968, 6656),
        "mlp.down_proj": (6656, 19968),
    }
    for i in range(depth):
        for key, dims in fields.items():
            shapes[f"{PREFIX}layers.{i}.{key}.weight"] = dims
    return shapes


def check_shapes(actual, expected):
    for key, dims in expected.items():
        if actual.get(key) != dims:
            raise ValueError(f"Invalid or missing weight {key}: expected {dims}")


def digest(path):
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def checkpoint(root, depth):
    index = root / "model.safetensors.index.json"
    if digest(root / "config.json") != CONFIG or digest(index) != INDEX:
        raise ValueError("Unexpected configuration or index")
    files = json.loads(index.read_text())["weight_map"]
    sizes = layout(depth)
    selected = {files[key] for key in sizes}
    tensors = {}
    for n, sha in enumerate(SHARDS, 1):
        name = f"model-{n:05}-of-00012.safetensors"
        if name not in selected:
            continue
        path = root / name
        if digest(path) != sha:
            raise ValueError(f"Digest mismatch for {name}")
        with safe_open(path, framework="pt", device="cpu") as shard:
            for key in sizes:
                if files[key] == name:
                    weight = shard.get_tensor(key)
                    if weight.dtype != torch.bfloat16:
                        raise ValueError(key)
                    tensors[key] = weight
    check_shapes({k: tuple(v.shape) for k, v in tensors.items()}, sizes)
    return tensors, json.loads((root / "config.json").read_text())["text_config"]


def validate(ids, lengths):
    if not isinstance(ids, list) or not 1 <= len(ids) <= 8192 or any(
        type(i) is not int or not 0 <= i < 202048 or i in (200091, 200092) for i in ids
    ):
        raise ValueError("Invalid input IDs")
    if not isinstance(lengths, list) or not lengths or any(
        type(n) is not int or not 1 <= n <= len(ids) for n in lengths
    ) or lengths != sorted(set(lengths)) or lengths[-1] != len(ids):
        raise ValueError("Expected strictly increasing prefix lengths ending at input length")


def norm(x, eps):
    return x * torch.rsqrt(x.square().mean(-1, keepdim=True) + eps)


def rotate(x, theta):
    rates = 1.0 / (theta ** (torch.arange(0, x.size(-1), 2).float() / x.size(-1)))
    angles = torch.outer(torch.arange(x.size(1)).float(), rates)
    a, b = x.chunk(2, dim=-1)
    c, s = angles.cos(), angles.sin()
    return torch.cat((a * c - b * s, b * c + a * s), dim=-1)


def attend(q, k, v, window, block=128):
    count = q.size(1)
    keys = k.repeat_interleave(q.size(0) // k.size(0), 0)
    values = v.repeat_interleave(q.size(0) // v.size(0), 0)
    output = torch.empty_like(q)
    for start in range(0, count, block):
        end = min(start + block, count)
        left = max(0, start - window + 1) if window else 0
        distance = torch.arange(start, end)[:, None] - torch.arange(left, end)
        allowed = distance >= 0
        if window:
            allowed &= distance < window
        scores = q[:, start:end] @ keys[:, left:end].transpose(1, 2)
        scores *= q.size(-1) ** -0.5
        scores.masked_fill_(~allowed, -torch.inf)
        output[:, start:end] = scores.softmax(-1) @ values[:, left:end]
    return output


def layer(x, weights, config, i):
    def linear(t, name):
        return F.linear(t, weights[name + ".weight"].float())

    def centered(t, name, eps):
        return norm(t, eps) * (weights[name + ".weight"].float() + 1)

    eps, post = config["rms_norm_eps"], config["post_norm_eps"]
    pre = centered(x, "input_layernorm", eps)

    def project(name):
        t = linear(pre, "self_attn." + name + "_proj")
        return t.view(len(x), -1, config["head_dim"]).transpose(0, 1)

    q = norm(project("q"), eps) * config["qk_scale_factor"]
    k, v = norm(project("k"), eps), project("v")
    theta = config["layer_rope_theta"][i]
    if theta:
        q, k = rotate(q, theta), rotate(k, theta)
    window = config["sliding_window"] if config["layer_types"][i] == "sliding_attention" else None
    context = attend(q, k, v, window).transpose(0, 1).reshape(len(x), -1)
    gated = context * linear(pre, "self_attn.gate_proj").sigmoid()
    x = x + centered(linear(gated, "self_attn.o_proj"), "post_attention_layernorm", post)
    h = centered(x, "pre_feedforward_layernorm", eps)
    h = F.silu(linear(h, "mlp.gate_proj")) * linear(h, "mlp.up_proj")
    x = x + centered(linear(h, "mlp.down_proj"), "post_feedforward_layernorm", post)
    return x, k, v


def save(folder, name, tensor):
    if not torch.isfinite(tensor).all().item():
        raise ValueError(f"Non-finite {name}")
    path = folder / (name + ".npy")
    with path.open("xb") as f:
        np.save(f, tensor.contiguous().numpy(), allow_pickle=False)
    return digest(path)


@torch.inference_mode()
def generate(root, depth, request, out):
    start = time.monotonic()
    ids, lengths = request["ids"], request["lengths"]
    validate(ids, lengths)
    out.mkdir(mode=0o700)
    w, config = checkpoint(root, depth)
    eps = config["rms_norm_eps"]
    x = norm(w[PREFIX + "embed_tokens.weight"][ids].float(), eps)
    hashes = {}
    for i in range(depth):
        prefix = f"{PREFIX}layers.{i}."
        state = {key[len(prefix):]: t for key, t in w.items() if key.startswith(prefix)}
        x, k, v = layer(x, state, config, i)
        for name, t in [(f"k{i}", k), (f"v{i}", v), (f"h{i}", x[[n - 1 for n in lengths]])]:
            hashes[name] = save(out, name, t)
        print(f"layer {i + 1}/{depth} at {time.monotonic() - start:.3f}s", flush=True)
    last = norm(x[[n - 1 for n in lengths]], eps) * w[PREFIX + "norm.weight"].float()
    scores = torch.cat([F.linear(last, part.float()) for part in w["lm_head.weight"].split(8192)], -1)
    cap = config["final_logit_softcapping"]
    logits = (scores * config["output_multiplier"] / cap).tanh() * cap
    hashes["logits"] = save(out, "logits", logits)
    top = torch.topk(logits, 2)
    record = dict(revision=REVISION, layers=depth, ids=ids, lengths=lengths, sha256=hashes,
                  torch=str(torch.__version__), threads=torch.get_num_threads(), dtype="float32",
                  device="cpu", top=top.indices.tolist(), values=top.values.tolist(),
                  elapsed=time.monotonic() - start)
    with (out / "report.json").open("x") as f:
        json.dump(record, f, allow_nan=False)


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("source", type=Path)
    p.add_argument("input", type=Path)
    p.add_argument("output", type=Path)
    p.add_argument("--depth", type=int, default=4, choices=[4, 52])
    args = p.parse_args()
    torch.set_float32_matmul_precision("highest")
    generate(args.source, args.depth, json.loads(args.input.read_text()), args.output)
