import re
from collections import Counter
import unicodedata

import numpy as np


def sample(text, policy):
    if not isinstance(text, str) or not 4 <= len(text) <= 64:
        return None
    match = [(i, marker) for marker in policy['fillers'] for i in range(len(text)) if text.startswith(marker, i)]
    match = [(i, w) for i, w in match
             if not any(a < i and a + len(b) == i + len(w) for a, b in match)]
    if len(match) > 1:
        return None
    offset, marker = match[0] if match else (0, '')
    body = text[:offset] + text[offset + len(marker):]
    prefix = body[:offset]
    checked = body.removesuffix(policy['period'])
    flags = [
        any(part in checked for part in policy['risk'] + policy['ambiguous']),
        re.fullmatch(policy['alphabet'], checked) is None,
        not any(checked.endswith(part) for part in policy['endings']),
        bool(prefix) and not prefix.endswith(policy['particle']),
        re.fullmatch(policy['grammar'], checked) is None,
    ]
    features = np.array([1., not marker, bool(marker) and not prefix, bool(prefix),
                         *flags, len(body)/64, min(offset, 32)/32], dtype=float)
    return features, (offset, offset + len(marker)), body, not any(flags)


def train(rows, policy, excluded):
    features = {}
    for text, label in rows:
        if not isinstance(text, str) or text in excluded or type(label) is not int or label not in (0, 1, 2, 3):
            raise ValueError('Evaluation overlap or invalid label')
        point = sample(text, policy)
        if point:
            key = tuple(point[0])
            if key in features and features[key] != label:
                features[key] = 3
            else:
                features[key] = label
    labels = np.array(list(features.values()))
    if set(labels) != {0, 1, 2, 3}:
        raise ValueError('Missing route')
    x = np.array(list(features))
    targets = np.eye(4)[labels]
    weight = np.zeros((x.shape[1], 4))
    counts = Counter(labels)
    scale = np.array([1 / (4 * counts[y]) for y in labels])[:, None]
    for _ in range(1000):
        logits = x @ weight
        exp = np.exp(logits - logits.max(axis=1, keepdims=True))
        weight -= 3 * (x.T @ ((exp / exp.sum(axis=1, keepdims=True) - targets) * scale) + 1e-5 * weight)
    return weight


def edit(text, policy, model):
    if not isinstance(text, str) or not 4 <= len(text) <= 64:
        return None
    if not policy['risk'] or not policy['particle'] or not policy['endings']:
        return None
    if any(ch.isnumeric() or unicodedata.category(ch)[0] in 'CMZ' for ch in text):
        return None
    if any(key in text for key in policy['risk']):
        return None
    row = sample(text, policy)
    if row is None or not row[3]:
        return None
    features, (start, end), body, _ = row
    if model.shape != (len(features), 4) or not np.isfinite(model).all():
        return None
    if any(not ch.isalpha() for ch in body.removesuffix(policy['period'])):
        return None
    scores = features @ model
    if not np.isfinite(scores).all():
        return None
    confidence = np.exp(scores - scores.max())
    action = int(scores.argmax())
    if confidence.max() / confidence.sum() < .98:
        return None
    required = 0 if start == end else 1 if start == 0 else 2
    if action != required or (start != end and text[start:end] not in policy['fillers']):
        return None
    if not isinstance(body, str) or not body or text[:start] + text[end:] != body:
        return None
    return body
