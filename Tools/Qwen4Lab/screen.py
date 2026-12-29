import hashlib
import importlib.util
import json
from pathlib import Path
import sys
from types import SimpleNamespace

import numpy as np
import torch
from coreai_models.models.macos.qwen3_5 import GatedDeltaNet
from safetensors import safe_open

from sensitivity import candidate_rows, measurements, saving, select, split_ids, targets


def verified(path, checksum):
    with path.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != checksum:
            raise ValueError('Changed source: ' + path.name)
    return path


def codec(package, library):
    module = verified(package / 'Conversion/ggparams.py',
                      'bfafe4e2d763deabd096ac2d0f69ff1986a57207113dd1cbcd0e683540eef01e')
    spec = importlib.util.spec_from_file_location('block_codec', module)
    blocks = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(blocks)
    return blocks.Blocks(library.resolve(strict=True), workers=3)


def alternatives(blocks, weights, name, records):
    if tuple(weights.shape) != targets(name):
        raise ValueError('Wrong projection')
    result = []
    for kind in (8, 12):
        raw = blocks.encode(weights.contiguous(), kind)
        if kind == 8 and [kind, list(weights.shape), hashlib.sha256(raw).hexdigest()] != records[name]:
            raise ValueError('Published reference mismatch')
        q, scale, bias = blocks.translate(raw, tuple(weights.shape), kind)
        decoded = q.float().view(*scale.shape, 32) * scale.float().unsqueeze(-1)
        if bias is not None:
            decoded += bias.float().unsqueeze(-1)
        result.append(decoded.reshape(weights.shape))
    return result


def screen_layer(layer, cfg, blocks, load, records, features, boundary, offsets):
    prefix = f'layers.{layer}.linear_attn.'
    def weight(name):
        return load(prefix + name)

    model = GatedDeltaNet(cfg, layer).eval()
    names = ['model.' + prefix + k for k in ('in_proj_all.gate_qkv', 'out_proj')]
    first = torch.cat([weight('in_proj_qkv.weight'), weight('in_proj_z.weight')])
    incoming = alternatives(blocks, first, names[0], records)
    outgoing = alternatives(blocks, weight('out_proj.weight'), names[1], records)
    for key in ('A_log', 'dt_bias', 'norm.weight'):
        model.get_parameter(key).copy_(weight(key))
    model.conv_weight.copy_(weight('conv1d.weight').squeeze(1).T)
    model.in_proj_all.weight[12288:].copy_(torch.cat([weight('in_proj_b.weight'), weight('in_proj_a.weight')]))

    def apply(index, matrix):
        model.in_proj_all.weight[:12288].copy_(incoming[index])
        model.out_proj.weight.copy_(matrix)
        return [model(x).squeeze(0).numpy() for x in features]

    reference = apply(0, outgoing[0])
    def evaluate(values):
        def unseen(samples):
            return np.concatenate([x[start:] for x, start in zip(samples[boundary:], offsets, strict=True)])
        return dict(calibration=measurements(np.concatenate(reference[:boundary]), np.concatenate(values[:boundary])),
                    held=measurements(unseen(reference), unseen(values)))

    output_only = apply(0, outgoing[1])
    trials = {names[0]: evaluate(apply(1, outgoing[0])), names[1]: evaluate(output_only)}
    for name, trial in trials.items():
        trial['savedBytes'] = saving([name])
    selected = select({key: item['calibration'] for key, item in trials.items()}, .001)
    joint = evaluate(apply(1, outgoing[1]))
    joint['savedBytes'] = saving(names)
    start = candidate_rows(np.concatenate(reference[:boundary]), np.concatenate(output_only[:boundary]), names[1])
    mixed = outgoing[0].clone()
    mixed[start:start + 128] = outgoing[1][start:start + 128]
    subset = evaluate(apply(0, mixed))
    subset.update(start=start, savedBytes=saving([names[1]]) // 16)
    return dict(layer=layer, single=trials, joint=joint, outputTile=subset, shortlist=selected)


@torch.inference_mode()
def run(package, snapshot, library, fixture, destination):
    if not __debug__ or destination.exists():
        raise ValueError('Use assertions and a new output path')
    rows = json.loads(fixture.read_bytes())
    calibration, held = rows['calibration'], rows['held']
    offsets = split_ids(calibration, held)
    inventory = verified(package / 'Conversion/source-verified.json',
                         '1fbb1c3598207a7502e3292aa2c660ba5e180512e4e2affbbf6e1f67203aec4c')
    for filename, value in json.loads(inventory.read_bytes())['items'].items():
        verified(snapshot / filename, value['sha256'])
    assets = package / 'Assets'
    files = verified(assets / 'inventory.json', 'a92c2b43c1d80cce62fe7b0304ee71619656f08c6d0a683054e7040ce5efcff1')
    enc = verified(assets / 'model/encoding.json', json.loads(files.read_bytes())['model/encoding.json']['sha256'])
    records = json.loads(enc.read_bytes())
    cfg = SimpleNamespace(**json.loads((snapshot / 'config.json').read_bytes())['text_config'])
    index = json.loads((snapshot / 'model.safetensors.index.json').read_bytes())['weight_map']

    def load(name):
        key = 'model.language_model.' + name
        with safe_open(snapshot / index[key], framework='pt') as part:
            return part.get_tensor(key)

    torch.set_num_threads(3)
    embed = load('embed_tokens.weight')
    features = [torch.nn.functional.rms_norm(embed[ids].float(), (2048,)).unsqueeze(0) for ids in calibration + held]
    blocks = codec(package, library)
    results = [screen_layer(i, cfg, blocks, load, records, features, len(calibration), offsets) for i in range(3)]
    with destination.open('x') as stream:
        json.dump(results, stream, indent=2, allow_nan=False)


if __name__ == '__main__':
    run(*map(Path, sys.argv[1:]))
