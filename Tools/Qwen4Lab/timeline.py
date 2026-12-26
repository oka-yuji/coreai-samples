import bisect
import json
import statistics
import sys
from pathlib import Path
from xml.etree import ElementTree

SCHEMAS = ('metal-application-intervals', 'metal-application-command-buffer-submissions', 'metal-gpu-intervals')


def read(path, process):
    cache = {}
    def value(node):
        if 'ref' in node.attrib:
            return cache[node.attrib['ref']]
        for child in node:
            value(child)
        result = node.get('fmt', '') if node.tag == 'process' else node.text
        if 'id' in node.attrib:
            cache[node.attrib['id']] = result
        return result

    columns = []
    for _, element in ElementTree.iterparse(path, events=['end']):
        if element.tag == 'schema':
            columns = [x.text for x in element.iter('mnemonic')]
        if element.tag != 'row':
            continue
        row = dict(zip(columns, (value(cell) for cell in element), strict=True))
        element.clear()
        if row['process'] == process:
            yield row


def bounds(row):
    a, duration = int(row['start']), int(row['duration'])
    if a < 0 or duration <= 0:
        raise ValueError('Invalid interval')
    return a, a + duration


def merge(intervals):
    result = []
    for start, end in sorted(intervals):
        if end <= start:
            raise ValueError('Invalid GPU interval')
        if result and start <= result[-1][1]:
            result[-1] = result[-1][0], max(result[-1][1], end)
        else:
            result.append((start, end))
    return result


def measure(host, events):
    start, end = host
    if not events:
        return None
    if any(not start <= commit < end or commit > a for a, b, commit in events):
        raise ValueError('Submission outside encode or after GPU start')
    spans = merge((a, b) for a, b, _ in events)
    active = sum(b - a for a, b in spans)
    overlap = sum(max(0, min(b, end) - a) for a, b in spans)
    late = post = 0
    for (_, b), (c, _) in zip(spans, spans[1:]):
        ready = min(t for a, _, t in events if a == c)
        late += max(0, ready - b)
        post += c - max(ready, b)
    ordered = sorted(events)
    return {'gpuIntervals': len(events), 'active': active,
            'intervalDurationNS': [b - a for a, b, _ in ordered], 'hostEncode': end - start,
            'overlap': overlap, 'encodeWithoutThisGPU': end - start - overlap,
            'afterEncode': max(0, spans[-1][1] - end),
            'gpuAfterEncode': active - overlap, 'firstDispatch': spans[0][0] - start,
            'gapUntilNextSubmission': late, 'gapAfterSubmission': post}


def correlate(encodes, submissions, gpu):
    windows = sorted(bounds(r) for r in encodes if r['event-type'] == 'Encode MPSGraph')
    if not windows or any(a[1] > b[0] for a, b in zip(windows, windows[1:])):
        raise ValueError('Expected a serial MPSGraph trace')
    starts = [a for a, _ in windows]
    mapping = {}
    expected = [set() for _ in windows]
    for row in submissions:
        if int(row['num-encoders']) == 0:
            continue
        key = row['cmdbuffer-id']
        if not key or key in mapping:
            raise ValueError('Ambiguous command ID')
        commit = bounds(row)[1]
        idx = bisect.bisect_right(starts, commit) - 1
        if idx >= 0 and commit < windows[idx][1]:
            expected[idx].add(key)
        else:
            idx = None
        mapping[key] = idx, commit
    per_call = [[] for _ in windows]
    observed = [set() for _ in windows]
    outside = 0
    for row in gpu:
        key = row['cmdbuffer-id']
        if key not in mapping:
            raise ValueError('Missing GPU-to-host link')
        idx, commit = mapping[key]
        if idx is None:
            outside += 1
            continue
        observed[idx].add(key)
        per_call[idx].append((*bounds(row), commit))
    calls = [measure(window, values) if required == seen else None
             for window, values, required, seen in zip(windows, per_call, expected, observed, strict=True)]
    return calls, outside


def phases(calls, schedule):
    if len(schedule) != len(calls):
        raise ValueError('Trace and schedule have different lengths')
    if not calls:
        raise ValueError("No complete calls")
    samples = {}
    for call, item in zip(calls, schedule, strict=True):
        phase, expected = item
        if phase not in ('prompt', 'transition', 'steady') or type(expected) is not int or expected < 1:
            raise ValueError('Invalid phase specification')
        if call is None or call['gpuIntervals'] != expected:
            raise ValueError('Unobserved or incomplete call')
        group = samples.setdefault(phase, [])
        if group and group[0]['gpuIntervals'] != expected:
            raise ValueError('Expected a uniform interval count within each phase')
        group.append(call)
    result = {}
    for name, rows in samples.items():
        medians = {k: statistics.median(row[k] for row in rows) for k in rows[0]
                   if k not in ('gpuIntervals', 'intervalDurationNS')}
        ordered = [statistics.median(durations)
                   for durations in zip(*(r['intervalDurationNS'] for r in rows), strict=True)]
        result[name] = dict(count=len(rows), medianNS=medians, medianByOrdinalNS=ordered)
    return result


def inspect(folder, process, schedule):
    calls, outside = correlate(*(read(folder / (name + '.xml'), process) for name in SCHEMAS))
    return dict(phases=phases(calls, schedule), excludedGPUIntervals=outside, calls=calls)


if __name__ == '__main__':
    print(json.dumps(inspect(Path(sys.argv[1]), sys.argv[2], json.loads(Path(sys.argv[3]).read_text())), indent=2))
