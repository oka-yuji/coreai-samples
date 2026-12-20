import json
import math
import os
import plistlib
import subprocess
import sys
from pathlib import Path

from residency import parse

GAPS = (0, 1000, 1500, 2000, 3000, 5000, 6500)
MODES = ('split', 'main', 'main', 'split')


def schedule(lines):
    expected = [(r, g, mode) for r, mode in enumerate(MODES)
                for g in (GAPS if r < 2 else reversed(GAPS))]
    if len(lines) != len(expected):
        raise ValueError('Incomplete idle study')
    for key, line in zip(expected, lines):
        index, pause, mode, actual, elapsed = line.split()
        if (int(index), int(pause), mode) != key:
            raise ValueError('Unexpected execution order')
        delay, duration = float(actual), float(elapsed)
        if not math.isfinite(delay) or not math.isfinite(duration) or delay < key[1] or duration <= 0:
            raise ValueError('Invalid timing')
        yield key, delay, duration


def summarize(folder, lines):
    series = {gap: {'split': [], 'main': []} for gap in GAPS}
    for (index, gap, mode), delay, duration in schedule(lines):
        phase = f'resume-{index}-{gap}'
        data = plistlib.loads((folder / (phase + '.plist')).read_bytes())
        series[gap][mode].append(dict(actualGapMS=delay, elapsedMS=duration, memory=parse(data, phase)))
    return series


def run(executable, graph, rows, fixture, destination):
    folder = Path(destination)
    command = [executable, graph, rows, fixture, folder, 'decode', '--idle']
    log = folder.with_name(folder.name + '.idle.txt')
    with log.open('x') as stream:
        subprocess.run(command, env={**os.environ, 'QWEN4_RESIDENCY': '1'},
                       stdout=stream, check=True, timeout=420)
    series = summarize(folder, log.read_text().splitlines())
    with (folder / 'recovery.json').open('x') as output:
        json.dump(series, output, indent=2, allow_nan=False)


if __name__ == '__main__':
    run(*sys.argv[1:])
