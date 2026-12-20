import math
import re
import numpy as np


def targets(name):
    result = re.fullmatch(r'model\.layers\.(0|[1-9][0-9]?)\.linear_attn\.(in_proj_all\.gate_qkv|out_proj)', name)
    if not result or int(result[1]) >= 40 or int(result[1]) % 4 == 3:
        raise ValueError('Protected tensor')
    return (12288, 2048) if result[2].startswith('in_proj') else (2048, 4096)


def split_ids(calibration, held):
    if not calibration or not held:
        raise ValueError('Missing data')
    prefixes = {}
    def insert(row):
        node = prefixes
        known = 0
        if not 1 <= len(row) <= 512:
            raise ValueError('Invalid input length')
        for token in row:
            if type(token) is not int or not 0 <= token < 248320:
                raise ValueError('Invalid input')
            if token in node:
                known += 1
            node = node.setdefault(token, {})
        return known

    for row in calibration:
        insert(row)
    offsets = []
    for row in held:
        shared = insert(row)
        if shared == len(row):
            raise ValueError('No unseen position in held sequence')
        offsets.append(shared)
    return offsets


def measurements(reference, candidate):
    if reference.shape != candidate.shape or reference.ndim != 2 or min(reference.shape) < 1:
        raise ValueError('Invalid projection samples')
    def distribution(tensor):
        x = tensor.astype(np.float64)
        if not np.isfinite(x).all():
            raise ValueError('Nonfinite projection')
        x = x - x.max(axis=1, keepdims=True)
        return x - np.log(np.exp(x).sum(axis=1, keepdims=True))
    a, b = map(distribution, [reference, candidate])
    kl = (np.exp(a) * (a - b)).sum(axis=1)
    return dict(meanKL=float(kl.mean()), peakKL=float(kl.max()),
                changes=int((a.argmax(1) != b.argmax(1)).sum()), positions=len(kl))


def saving(names):
    if len(set(names)) != len(names):
        raise ValueError('Duplicate tensor')
    return sum(math.prod(targets(name)) // 32 * (34 - 20) for name in names)


def select(observations, limit):
    if not math.isfinite(limit) or limit < 0:
        raise ValueError('Invalid threshold')
    ranking = []
    for name, metrics in observations.items():
        size = saving([name])
        if metrics['changes'] == 0 and 0 <= metrics['peakKL'] <= limit:
            ranking.append((metrics['peakKL'] / size, name))
    return [key for _, key in sorted(ranking)]


def candidate_rows(reference, low, name, group=128):
    if targets(name) != (2048, 4096) or group != 128:
        raise ValueError('This experiment only tests 128-row output tiles')
    if reference.shape != low.shape or reference.ndim != 2 or reference.shape[1] != 2048:
        raise ValueError('Unexpected activation shape')
    scores = []
    for start in range(0, 2048, group):
        variant = reference.copy()
        variant[:, start:start + group] = low[:, start:start + group]
        score = measurements(reference, variant)
        scores.append((score['changes'], score['peakKL'], start))
    return min(scores)[2]
