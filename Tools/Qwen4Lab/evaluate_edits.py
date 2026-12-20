import errno
import json
import math
from pathlib import Path
import os
import re
import select
import signal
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


def exchange(proc, message, timeout=390):
    deadline = time.monotonic() + timeout
    pending = memoryview(message)
    answer = bytearray()
    while pending or not answer.endswith(b'\n'):
        left = deadline - time.monotonic()
        if left <= 0:
            raise TimeoutError('No complete reply')
        read, write, _ = select.select([] if pending else [proc.stdout], [proc.stdin] if pending else [], [], left)
        if write:
            size = os.write(proc.stdin.fileno(), pending)
            if not size:
                raise BrokenPipeError('No request progress')
            pending = pending[size:]
        elif read:
            part = os.read(proc.stdout.fileno(), 16384)
            if not part:
                raise EOFError('Truncated response')
            answer.extend(part)
            if len(answer) > 262144:
                raise ValueError('Oversized response')
        else:
            raise TimeoutError('No complete reply')
    return json.loads(answer)


def signal_group(proc, action):
    proc.poll()
    try:
        os.killpg(proc.pid, action)
    except ProcessLookupError:
        return False
    except PermissionError as error:
        if error.errno != errno.EPERM:
            raise
        # Darwin can report EPERM when the last member is already a zombie.
        result = subprocess.run(['/bin/ps', '-ax', '-o', 'pgid=,stat='], capture_output=True,
                                text=True, check=True, timeout=5)
        rows = [line.split() for line in result.stdout.splitlines() if line.strip()]
        if not rows or any(len(row) != 2 or not row[0].isascii() or not row[0].isdigit()
                           or not re.fullmatch(r'[RSDITZWUX?][A-Za-z+<>=?-]*', row[1]) for row in rows):
            raise RuntimeError('Could not verify service group') from error
        if any(int(group) == proc.pid and not state.startswith('Z') for group, state in rows):
            raise
        return False
    return True


def shutdown(proc, grace=10):
    for action in (signal.SIGTERM, signal.SIGKILL):
        if not signal_group(proc, 0) or not signal_group(proc, action):
            break
        deadline = time.monotonic() + grace
        while signal_group(proc, 0) and time.monotonic() < deadline:
            time.sleep(.025)
    proc.wait(timeout=10)
    if signal_group(proc, 0):
        raise RuntimeError('Unreaped service group')


def require_exit(proc):
    if proc.wait(timeout=60) or proc.stdout.read(1) != b'' or signal_group(proc, 0):
        raise ValueError('Unclean shutdown')


def run(package, inputs, report):
    if report.exists():
        raise FileExistsError(report)
    fixture = json.loads(inputs.read_bytes())
    cases, policy = fixture['held'], fixture['policy']
    excluded = parse_examples(cases) | set(fixture['excluded'])
    model = train(fixture['train'], policy, excluded)
    proc = subprocess.Popen([package/'qwen', 'serve'], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            bufsize=0, start_new_session=True)
    try:
        os.set_blocking(proc.stdin.fileno(), False)
        os.set_blocking(proc.stdout.fileno(), False)
        def normal(text):
            request = dict(version=1, operation='rewrite', text=text)
            reply = exchange(proc, json.dumps(request, ensure_ascii=False).encode() + b'\n')
            if reply.get('version') != 1 or reply.get('status') not in ('ok', 'invalid', 'failed'):
                raise ValueError('Invalid normal path')
            if reply['status'] == 'ok' and not isinstance(reply.get('value'), str):
                raise ValueError('Missing normal response')
            return reply
        if normal(cases[0]['text'])['status'] != 'ok':
            raise ValueError('Warmup failed')
        result = assess(cases, lambda s: edit(s, policy, model), normal)
        proc.stdin.close()
        require_exit(proc)
    finally:
        try:
            shutdown(proc)
        finally:
            proc.stdin.close()
            proc.stdout.close()
    with report.open('x') as stream:
        json.dump(result, stream, indent=2, allow_nan=False)
    if result['incorrect'] or result['differing'] or result['unstable']:
        raise ValueError('Unsafe or non-equivalent shortcut')


if __name__ == '__main__':
    def terminate(signum, frame):
        raise SystemExit(128 + signum)
    signal.signal(signal.SIGTERM, terminate)
    run(*(Path(arg).resolve() for arg in sys.argv[1:]))
