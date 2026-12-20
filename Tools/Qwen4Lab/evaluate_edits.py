import json
import math
from pathlib import Path
import select
import statistics
import subprocess
import sys
import time

from edit_span import edit, train


def assess(cases, predict, normal):
    if not cases:
        raise ValueError('No evaluation cases')
    times = [[], []]
    direct = kept = errors = disagreement = unstable = 0
    for i, item in enumerate(cases):
        text = item['text']
        pairs = [[], []]
        durations = [[], []]
        routes = []
        first = i % 2
        for candidate in (first, 1-first, 1-first, first):
            begin = time.perf_counter_ns()
            value = predict(text) if candidate else None
            if value is None:
                answer = normal(text)
            else:
                answer = dict(version=1, status='ok', value=value)
            elapsed = (time.perf_counter_ns() - begin) / 1e6
            if candidate:
                routes.append(value)
            pairs[candidate].append(answer)
            durations[candidate].append(elapsed)
        valid = pairs[0][0] == pairs[0][1] and pairs[1][0] == pairs[1][1] and routes[0] == routes[1]
        unstable += int(not valid)
        disagreement += int(pairs[0] != pairs[1])
        if any(v is not None for v in routes):
            direct += 1
            kept += int(routes[0] == text)
            if item['expected'] is None or any(v != item['expected'] for v in routes):
                errors += 1
        for m in (0, 1):
            times[m].append(statistics.mean(durations[m]))

    def stats(samples):
        return dict(mean=statistics.mean(samples), median=statistics.median(samples),
                    p95=sorted(samples)[math.ceil(.95*len(samples))-1])

    return dict(count=len(cases), keep=kept, edited=direct-kept, deferred=len(cases)-direct, incorrect=errors,
                unstable=unstable, differing=disagreement, normalMS=stats(times[0]), routedMS=stats(times[1]))


def parse_examples(raw):
    expected = set()
    for entry in raw:
        text, value = entry['text'], entry['expected']
        if (not isinstance(text, str) or not text.strip() or len(text.encode()) > 8192 or text in expected
                or (value is not None and not isinstance(value, str))):
            raise ValueError('Invalid or duplicate held-out input')
        expected.add(text)
    if not expected:
        raise ValueError('Empty held-out set')
    return expected


def run(package, inputs, report):
    if report.exists():
        raise FileExistsError(report)
    fixture = json.loads(inputs.read_bytes())
    cases, policy = fixture['held'], fixture['policy']
    excluded = parse_examples(cases) | set(fixture['excluded'])
    model = train(fixture['train'], policy, excluded)
    with subprocess.Popen([package/'qwen', 'serve'], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def normal(text):
            request = dict(version=1, operation='rewrite', text=text)
            proc.stdin.write(json.dumps(request, ensure_ascii=False).encode() + b'\n')
            proc.stdin.flush()
            if not select.select([proc.stdout], [], [], 390)[0]:
                raise TimeoutError('No reply')
            reply = json.loads(proc.stdout.readline())
            if reply.get('version') != 1 or reply.get('status') not in ('ok', 'invalid', 'failed'):
                raise ValueError('Invalid normal path')
            if reply['status'] == 'ok' and not isinstance(reply.get('value'), str):
                raise ValueError('Missing normal response')
            return reply
        try:
            if normal(cases[0]['text'])['status'] != 'ok':
                raise ValueError('Warmup failed')
            result = assess(cases, lambda s: edit(s, policy, model), normal)
        finally:
            proc.stdin.close()
        if proc.wait(timeout=60) or proc.stdout.read(1):
            raise ValueError('Unclean shutdown')
    with report.open('x') as stream:
        json.dump(result, stream, indent=2, allow_nan=False)
    if result['incorrect'] or result['differing'] or result['unstable']:
        raise ValueError('Unsafe or non-equivalent shortcut')


if __name__ == '__main__':
    run(*(Path(arg).resolve() for arg in sys.argv[1:]))
