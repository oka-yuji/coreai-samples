from dataclasses import dataclass
import numpy as np

STOPS = {248044, 248046}


def checked(token):
    if type(token) is not int or not 0 <= token < 248320:
        raise ValueError('Invalid token ID')
    return token


def audit(batch, serial, states, after, next_serial):
    if not states or set(states) != {'conv', 'gdn', 'ple'}:
        raise ValueError('Missing fixed state')
    if batch.shape != serial.shape or batch.ndim != 2 or batch.shape[1] != 248320 or len(batch) < 2:
        raise ValueError('Missing positions')
    if after.shape != next_serial.shape or after.shape != (248320,):
        raise ValueError('Invalid next distribution')
    values = [batch, serial, after, next_serial]
    if not all(a.dtype == np.dtype('<f2') and np.isfinite(a).all() for a in values):
        raise ValueError('Invalid vocabulary')
    return dict(firstMismatch=next((i for i, (a, b) in enumerate(zip(batch, serial, strict=True))
                                   if a.tobytes() != b.tobytes()), None),
                sameState=all(value is True for value in states.values()),
                sameNext=after.tobytes() == next_serial.tobytes(),
                changedIDs=int(np.count_nonzero(batch.argmax(axis=1) != serial.argmax(axis=1))))


@dataclass(frozen=True)
class Window:
    accepted: int
    emitted: tuple
    state: object


def validate(initial, seed, draft, step, fork, interrupted):
    if not 1 <= len(draft) <= 7 or checked(seed) in STOPS:
        raise ValueError('Invalid verification window')
    guesses = tuple(checked(token) for token in draft)
    private = fork(initial)
    if private is initial:
        raise ValueError('A distinct mutable checkpoint is required')
    current = seed
    emitted = []
    for i in range(len(guesses) + 1):
        if interrupted():
            raise InterruptedError
        prediction = checked(step(private, current))
        if interrupted():
            raise InterruptedError
        emitted.append(prediction)
        if i == len(guesses) or guesses[i] != prediction:
            return Window(i, tuple(emitted), private)
        if prediction in STOPS:
            return Window(i + 1, tuple(emitted), private)
        current = prediction
    raise RuntimeError('Unreachable')


def replay(teacher, proposals):
    if len(teacher) < 2 or len(proposals) != len(teacher) - 1:
        raise ValueError('Missing proposal records')
    if any(checked(t) in STOPS for t in teacher[:-1]):
        raise ValueError('History extends past EOS')
    state, produced, counts = [], [teacher[0]], []
    def step(private, current):
        if current != teacher[len(private)]:
            raise ValueError('Mismatched history')
        private.append(current)
        return teacher[len(private)]
    while len(produced) < len(teacher) - 1:
        begin = len(produced) - 1
        guess = proposals[begin][:len(teacher) - len(produced) - 1]
        verified = validate(state, produced[-1], guess, step, list.copy, lambda: False)
        state, produced = verified.state, produced + list(verified.emitted)
        counts.append(verified.accepted)
    if len(produced) != len(teacher):
        produced.append(checked(step(state, produced[-1])))
    if produced != teacher or state != teacher[:-1]:
        raise ValueError('Committed a speculative suffix')
    return dict(accepted=sum(counts), windows=len(counts), counts=counts, serialSteps=len(state))


def window_report(lines):
    import statistics
    import math
    kinds = ('mtp', 'forced', 'matched', 'interrupt')
    expected = {(kind, offset, size) for size in (2, 3) for offset in range(14-size) for kind in kinds}
    groups = {}
    for line in lines:
        kind, i, n, take, consumed, check, replay_ms, snapshot = line.split()
        width, accepted, used = int(n), int(take), int(consumed)
        key = (kind, int(i), width)
        context = f'kind={kind} offset={key[1]} width={width} accepted={accepted} consumed={used}'
        if key not in expected:
            raise ValueError(f'Unknown or duplicate window: {context}')
        expected.remove(key)
        bounds = {'forced': width-2, 'matched': width-1, 'interrupt': 0}
        if not 0 <= accepted < width or accepted != bounds.get(kind, accepted):
            raise ValueError(f'Unexpected acceptance for a control window: {context}')
        if used != (0 if kind == 'interrupt' else accepted + 1):
            raise ValueError(f'Wrong history length: {context}')
        times = tuple(map(float, (check, replay_ms, snapshot)))
        if not all(math.isfinite(x) and x >= 0 for x in times) or times[0] == 0 or times[2] == 0:
            raise ValueError(f'Invalid measurement: {context}')
        groups.setdefault((kind, width), []).append((accepted, *times))
    if expected:
        raise ValueError(f'Missing windows: {sorted(expected)}')
    return {f'{kind}-{width}': {'windows': len(entries), 'accepted': sum(x[0] for x in entries),
                                'medianMS': dict(zip(('check', 'replay', 'snapshot'),
                                    (statistics.median(col) for col in list(zip(*entries))[1:]), strict=True))}
            for (kind, width), entries in groups.items()}


if __name__ == '__main__':
    import json
    import sys
    print(json.dumps(window_report(sys.stdin), indent=2))
