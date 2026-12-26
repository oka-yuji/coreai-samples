import hashlib
import json
import statistics
import subprocess
import sys
from pathlib import Path

import numpy as np


def preferred(width, rows):
    if width not in (512, 2048) or not 1 <= rows <= 2048:
        raise ValueError('Unsupported projection')
    return 'expert_two' if (width, rows) == (512, 2048) else 'expert_one'


def evaluate(values, reference, label='output'):
    if values.shape != reference.shape or not values.size:
        raise ValueError(f'{label}: wrong output shape')
    if not np.isfinite(values).all() or not np.isfinite(reference).all():
        raise ValueError(f'{label}: nonfinite output')
    diff = values.astype(np.float64) - reference
    norm = np.linalg.norm(reference.astype(np.float64))
    maximum = float(np.max(np.abs(diff)))
    relative = float(np.linalg.norm(diff) / norm) if norm else float('inf')
    if maximum > .001 or relative > .0001:
        raise ValueError(f'{label}: maximum={maximum}, relative={relative}')
    return maximum


def measure(exe, library, source, dest, name, width, rows):
    dest.mkdir()
    subprocess.run([exe, library, source, dest, str(width), str(rows)], check=True, timeout=60)
    reference = np.frombuffer((source / (name + '.ref0')).read_bytes(), '<f4')
    results = {}
    times = json.loads((dest / 'gpu.json').read_bytes())
    if reference.size != rows * 8 or set(times) != {'expert_one', 'expert_two', 'expert_four'}:
        raise ValueError('Incomplete trial')
    failures = []
    for variant, samples in times.items():
        label = f'{name} {rows} rows {variant}'
        try:
            if len(samples) != 36 or not all(x > 0 and np.isfinite(x) for x in samples):
                raise ValueError('Invalid GPU time')
            observed = np.frombuffer((dest / (variant + '.bin')).read_bytes(), '<f4')
            results[variant] = dict(error=evaluate(observed, reference, label), medianUS=statistics.median(samples))
        except (ValueError, OSError) as error:
            failures.append(f'{label}: {error}')
    if failures:
        with (dest / 'rejected.json').open('x') as stream:
            json.dump(dict(failures=failures, checked=list(results)), stream)
        raise ValueError(' | '.join(failures))
    print(name, width, rows, 'selected', preferred(width, rows), results[preferred(width, rows)])
    return results


def run(executable, library, source, out):
    out.mkdir(mode=0o700)
    if (source / 'routes').stat().st_size != 32 or len(set(np.fromfile(source / 'routes', '<u4'))) != 8:
        raise ValueError('Use eight distinct experts for the permutation check')
    files = json.loads((source / 'manifest.json').read_bytes())['files']
    results = {}
    for name, width, rows in [('down_proj', 512, 2048), ('gate_up_proj', 2048, 1024)]:
        for key in [name + '.q4', name + '.x', name + '.ref0', 'routes']:
            with (source / key).open('rb') as raw:
                if hashlib.file_digest(raw, 'sha256').hexdigest() != files[key]:
                    raise ValueError('Changed input')
        results[name] = measure(executable, library, source, out / name, name, width, rows)
        small = out / (name + '-tail')
        small.mkdir()
        codes = np.memmap(source / (name + '.q4'), 'u1', 'r', shape=(256, rows, width // 256 * 144))
        codes[:, :7].tofile(small / (name + '.q4'))
        order = [7, 3, 2, 6, 4, 5, 1, 0]
        np.fromfile(source / 'routes', '<u4')[order].tofile(small / 'routes')
        x = np.fromfile(source / (name + '.x'), '<f4').reshape(-1, width)
        (x[order] if width == 512 else x).tofile(small / (name + '.x'))
        y = np.fromfile(source / (name + '.ref0'), '<f4').reshape(8, rows)
        y[order, :7].tofile(small / (name + '.ref0'))
        results[small.name] = measure(executable, library, small, small / 'out', name, width, 7)
    with (out / 'measured.json').open('x') as stream:
        json.dump(results, stream, indent=2, allow_nan=False)
    print(results)


if __name__ == '__main__':
    run(*map(Path, sys.argv[1:]))
