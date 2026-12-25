import argparse
import json
from pathlib import Path

import numpy as np

from reference import REVISION, digest, layout, validate


def compare(left, right):
    a, b = [json.loads((root / "report.json").read_text()) for root in (left, right)]
    for key in ("ids", "lengths", "layers", "revision", "dtype", "device", "torch", "threads"):
        if a[key] != b[key]:
            raise ValueError(key)
    if a["revision"] != REVISION or left.samefile(right):
        raise ValueError("Expected independent runs at the pinned revision")
    validate(a["ids"], a["lengths"])
    layout(a["layers"])
    count = len(a["lengths"])
    shapes = {"logits": (count, 202048)}
    for i in range(a["layers"]):
        shapes[f"k{i}"] = shapes[f"v{i}"] = (2, len(a["ids"]), 128)
        shapes[f"h{i}"] = (count, 6656)
    maxima = {}
    for key, shape in shapes.items():
        values = []
        for root, report in ((left, a), (right, b)):
            path = root / (key + ".npy")
            if digest(path) != report["sha256"][key]:
                raise ValueError(f"Digest mismatch for {key}")
            t = np.load(path, allow_pickle=False)
            if t.dtype != np.float32 or t.shape != shape or not np.isfinite(t).all():
                raise ValueError(key)
            values.append(t)
        maxima[key] = float(np.abs(values[0] - values[1]).max())
    return maxima


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("left", type=Path)
    parser.add_argument("right", type=Path)
    args = parser.parse_args()
    print(json.dumps(compare(args.left, args.right), allow_nan=False))
