import json
import math
import plistlib
import re
import sys
from pathlib import Path

PHASES = ('before', 'specialized', 'main', 'bound', 'active')
RUNS = ('baseline', 'candidate', 'candidate_reverse', 'baseline_reverse')


def parse(item, phase):
    if item['phase'] != phase or not math.isfinite(item['durationMS']) or item['durationMS'] <= 0:
        raise ValueError('Wrong sample')
    usage = item['gpu']
    pages = re.search(rb'page size of (\d+) bytes', item['vm'])
    wired = re.search(rb'^Pages wired down:\s*(\d+)\.', item['vm'], re.MULTILINE)
    if not pages or not wired or type(usage) is not int or usage < 0:
        raise ValueError('Invalid memory counters')
    rss = int(item['rss'])
    if rss <= 0 or not int(pages[1]):
        raise ValueError('Invalid process measurement')
    return dict(rss=rss * 1024, wired=int(pages[1]) * int(wired[1]), gpu=usage,
                durationMS=item['durationMS'])


def report(folder):
    comparison = json.loads((folder / 'comparison.json').read_text())
    if any(part['passed'] != 30 for part in [comparison, comparison['reverse'], comparison['control']]):
        raise ValueError('Inconsistent model outputs')
    result = {}
    for name in RUNS:
        events = {key: parse(plistlib.loads((folder / name / (key + '.plist')).read_bytes()), key)
                  for key in PHASES}
        increases = {k: events['active'][k] - events['before'][k] for k in ('rss', 'wired', 'gpu')}
        result[name] = dict(samples=events, activeMinusBefore=increases)
    return dict(entry=comparison['entry'], bytesByRun=result)


if __name__ == '__main__':
    print(json.dumps(report(Path(sys.argv[1])), indent=2, allow_nan=False))
