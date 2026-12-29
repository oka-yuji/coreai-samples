import hashlib
import json
import os
from pathlib import Path
import select
import struct
import subprocess
import sys
import time

import numpy as np
import torch
from safetensors import safe_open
from safetensors.torch import load_file

from draft import LAYERS, proposal

SHARDS = (
    '3541f3a49fa532033534566924d059f408365636fb0bb7e43743e3a1868e972c',
    '5adee87dac6970b651dae0221d822f8ffbe99f3dbd49b9f654c750ae091a0634',
    '70d8ede707bb6c36bdd91c3d728b76378e61a991177cdcc7b65bee70dde5f5e7',
)
STOPS = (248044, 248046)


def verified(path, checksum):
    with path.open('rb') as f:
        if hashlib.file_digest(f, 'sha256').hexdigest() != checksum:
            raise ValueError('Unexpected model file: ' + path.name)
    return path


def exact(stream, count):
    deadline = time.monotonic() + 180
    buf = bytearray()
    while len(buf) < count:
        wait = deadline - time.monotonic()
        if wait <= 0 or not select.select([stream], [], [], wait)[0]:
            raise TimeoutError('Target stalled')
        data = os.read(stream.fileno(), count - len(buf))
        if not data:
            raise EOFError('Truncated target response')
        buf.extend(data)
    return buf


def header(raw):
    tag, *layers = struct.unpack('<10s5I', raw)
    if tag != b'attn_input' or tuple(layers) != LAYERS:
        raise ValueError('Incorrect attention feature type or source layer')
    return dict(tap=tag.decode(), layers=layers)


def record_prediction(window, matched, eos, last):
    if window['reason'] != 'active' or window['checked'] >= window['proposed']:
        raise ValueError('Closed proposal window')
    window['checked'] += 1
    if matched:
        window['prefix'] += 1
    if not matched:
        window['reason'] = 'mismatch'
    elif eos:
        window['reason'] = 'eos'
    elif window['checked'] == window['proposed']:
        window['reason'] = 'exhausted'
    elif last:
        window['reason'] = 'step_limit'


def trial(exe, shard, prompt, draft=None):
    start = time.perf_counter()
    history, tokens, steps, costs, windows = [], [], [], [], []
    pending = []
    with subprocess.Popen([exe, shard], stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0) as process:
        try:
            message = struct.pack('<197I', *prompt)
            if process.stdin.write(message) != len(message):
                raise EOFError('Incomplete prompt')
            meta = header(exact(process.stdout, 30))
            for i in range(14):
                if i and process.stdin.write(b'N') != 1:
                    raise EOFError('Target closed')
                token, = struct.unpack('<I', exact(process.stdout, 4))
                if token >= 248320:
                    raise ValueError('Bad prediction')
                count = 1 if i else len(prompt)
                data = np.frombuffer(exact(process.stdout, 5 * count * 2048 * 4), '<f4')
                if not np.isfinite(data).all():
                    raise ValueError('Nonfinite features')
                history.append(data.reshape(5, count, 2048).transpose(1, 0, 2))
                tokens.append(token)
                if pending:
                    record_prediction(windows[-1], pending.pop(0) == token, token in STOPS, i == 13)
                    if windows[-1]['reason'] != 'active':
                        pending.clear()
                if draft and not pending and token not in STOPS and i != 13:
                    before = time.perf_counter()
                    pending = draft(np.concatenate(history), token, meta)
                    costs.append((time.perf_counter() - before) * 1000)
                    if not 1 <= len(pending) <= 7:
                        raise ValueError('Invalid proposal size')
                    windows.append(dict(anchor=i, proposed=len(pending), checked=0, prefix=0, reason='active'))
                now = time.perf_counter()
                steps.append((now - start) * 1000)
                start = now
                if token in STOPS:
                    break
            if process.wait(timeout=60) or process.stdout.read(1):
                raise ValueError('Target failed or emitted trailing data')
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    if any(w['reason'] == 'active' or not w['checked'] for w in windows):
        raise ValueError('Unclosed proposal')
    return tokens, dict(stepsMS=steps, proposedMS=costs, windows=windows,
                        stopped='eos' if tokens[-1] in STOPS else 'step_limit', totalMS=sum(steps))


@torch.inference_mode()
def run(exe, gguf, source, package, draft, fixture, report):
    if report.exists() or not torch.backends.mps.is_available():
        raise ValueError('Use a new report on a machine with MPS')
    prompt = json.loads(fixture.read_bytes())[0]['tokens']
    if len(prompt) != 197 or not all(type(t) is int and 0 <= t < 248320 for t in prompt):
        raise ValueError('Expected 197 target input IDs')
    config = json.loads(verified(draft / 'config.json',
        '62812584d0cb5a1824a8141d7996cd546a97df952fe785a8e6e0c07e96a0801f').read_bytes())
    draft_file = verified(draft / 'model.safetensors',
        '50dd263ecee4e8e8ec26c1a7c3d3b9630450305483c35cad2f4b60cb7ad3dc9d')
    files = json.loads(verified(package / 'Conversion/source-verified.json',
        '1fbb1c3598207a7502e3292aa2c660ba5e180512e4e2affbbf6e1f67203aec4c').read_bytes())['items']
    def check(name):
        return verified(source / name, files[name]['sha256'])
    index = json.loads(check('model.safetensors.index.json').read_bytes())['weight_map']
    def shared(name, dtype):
        with safe_open(check(index[name]), framework='pt') as reader:
            return reader.get_tensor(name).to(device='mps', dtype=dtype)
    shards = [verified(gguf / f'Qwen4-35B-A3B-Q4_K_M-{i:05d}-of-00003.gguf', h)
              for i, h in enumerate(SHARDS, 1)]
    baseline, control = trial(exe, shards[0], prompt)
    embedding = shared('model.language_model.embed_tokens.weight', torch.float32)
    head = shared('lm_head.weight', torch.float16)
    weights = {k: (v.half() if k.endswith('weight') and v.ndim == 2 else v.float()).to('mps')
               for k, v in load_file(draft_file).items()}
    torch.mps.synchronize()
    def suggest(data, anchor, meta):
        return proposal(weights, embedding, head, torch.tensor(data, device='mps'), anchor, config, meta)
    target, experiment = trial(exe, shards[0], prompt, suggest)
    if baseline != target or not experiment['proposedMS']:
        raise ValueError('Unverified output or no completed proposal')
    with report.open('x') as stream:
        json.dump(dict(verified=len(target), control=control, experiment=experiment),
                  stream, indent=2, allow_nan=False)


if __name__ == '__main__':
    run(*(Path(arg).resolve() for arg in sys.argv[1:]))
