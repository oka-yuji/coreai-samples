import json
import math
import statistics
import subprocess
import sys
from pathlib import Path

import numpy as np

POINTS = [(length, step) for length in (1, 16, 128, 129, 197) for step in range(6)]


def score(reference, candidate):
    x, y = (np.asarray(v, dtype=np.float64) for v in (reference, candidate))
    if x.shape != (248320,) or x.shape != y.shape or not (np.isfinite(x).all() and np.isfinite(y).all()):
        raise ValueError("Missing or invalid vocabulary")
    n, m = np.linalg.norm(x), np.linalg.norm(y)
    if not n or not m:
        raise ValueError("Empty signal")
    delta = x - y
    same = int(x.argmax()) == int(y.argmax())
    relative = float(np.linalg.norm(delta) / n)
    cosine = float(np.dot(x, y) / (n * m))
    maximum = float(abs(delta).max())
    return dict(valid=bool(same and relative <= .01 and cosine >= .9999 and maximum <= .125),
                same=same, equal=reference.tobytes() == candidate.tobytes(),
                relative=relative, cosine=cosine, maximum=maximum)


def read_times(lines):
    points = {}
    for line in lines:
        length, step, ms = line.split()
        key = int(length), int(step)
        if key in points or not math.isfinite(float(ms)) or float(ms) <= 0:
            raise ValueError("Invalid measurement")
        points[key] = float(ms)
    if list(points) != POINTS:
        raise ValueError("Incomplete sequence")
    return {label: statistics.median(ms for (n, i), ms in points.items() if n > 1 and i in steps)
            for label, steps in [('input', [0]), ('transition', [1]), ('steady', range(2, 6))]}


def compare(a, b):
    def vector(folder, name):
        raw = (folder / name).read_bytes()
        return np.frombuffer(raw, dtype='<f2')
    scores = {}
    for n, i in POINTS:
        name = f'out-{n}-{i}.f16'
        scores[name] = score(vector(a, name), vector(b, name))
    return dict(passed=sum(v['valid'] for v in scores.values()), scores=scores)


def trial_order(entry, prime):
    if entry not in ('mainroutes', 'decode'):
        raise ValueError('Supply a second entry')
    control = entry if prime else 'main'
    return [('baseline', control, False), ('candidate', entry, prime),
            ('candidate_reverse', entry, prime), ('baseline_reverse', control, False)]


def priming_time(path, enabled):
    if enabled != path.exists():
        raise ValueError('Mismatched priming evidence')
    if not enabled:
        return 0.0
    duration = float(path.read_text())
    if not math.isfinite(duration) or duration <= 0:
        raise ValueError('Invalid priming time')
    return duration


def experiment(exe, graph, rows, fixture, destination, entry, *, prime=False):
    order = trial_order(entry, prime)
    dest = Path(destination)
    dest.mkdir(mode=0o700)
    timings = {}
    for name, mode, prepare in order:
        command = [exe, graph, rows, fixture, dest / name, mode]
        if prepare:
            command.append('--prime')
        process = subprocess.run(command, check=True, stdout=subprocess.PIPE, text=True, timeout=420)
        (dest / (name + '.txt')).write_text(process.stdout)
        lines = process.stdout.splitlines()
        timings[name] = read_times(lines)
        timings[name]['preparation'] = priming_time(dest / name / 'priming-ms.txt', prepare)
        timings[name]['first_prompt'] = float(lines[0].split()[2])
        timings[name]['first_decode'] = float(lines[1].split()[2])
    report = compare(dest / 'baseline', dest / 'candidate')
    report['reverse'] = compare(dest / 'baseline_reverse', dest / 'candidate_reverse')
    report['control'] = compare(dest / 'baseline', dest / 'baseline_reverse')
    report.update(entry=entry, primingComparison=prime, milliseconds=timings)
    (dest / 'comparison.json').write_text(json.dumps(report, indent=2, allow_nan=False))
    print(report['passed'], timings)
    return all(r['passed'] == len(POINTS) for r in (report, report['reverse'], report['control']))


if __name__ == '__main__':
    sys.exit(0 if experiment(*sys.argv[1:]) else 1)
