import json
import math
import statistics
import sys


def finite(value):
    return ((type(value) is int and abs(value) <= sys.float_info.max)
            or (type(value) is float and math.isfinite(value)))


def summarize(rows):
    if len(rows) not in (83, 166):
        raise ValueError('Expected one or two complete common-corpus runs')
    metrics = {key: [] for key in ('firstMS', 'elapsedMS', 'readyMS', 'tokensPerSecond', 'msPerToken')}
    for row in rows:
        tokens = row['tokens']
        if (type(row['cached']) is not int or row['cached'] != 0 or row['stop'] != 'eos'
                or not isinstance(tokens, list) or not 1 < len(tokens) <= 384
                or type(tokens[-1]) is not int or tokens[-1] not in (248044, 248046)
                or type(row.get('thermal')) is not int or row['thermal'] not in (0, 1)
                or not all(type(t) is int and 0 <= t < 248044 for t in tokens[:-1])):
            raise ValueError('Not a valid autonomous run')
        first, end, ready = (row[k] for k in ('first', 'elapsed', 'ready'))
        if not all(map(finite, [first, end, ready])) or not 0 < first < end <= ready:
            raise ValueError('Invalid timing')
        duration = (end - first) / (len(tokens) - 1)
        if not duration:
            raise ValueError('Zero duration')
        for k, value in zip(metrics, (first*1000, end*1000, ready*1000, 1/duration, duration*1000), strict=True):
            if not finite(value):
                raise ValueError('Unrepresentable timing')
            metrics[k].append(value)

    def summary(a):
        median = statistics.median(a)
        if not finite(median):
            raise ValueError('Unrepresentable median')
        return dict(median=median, mad=statistics.median(abs(v-median) for v in a),
                    p95=sorted(a)[math.ceil(.95 * len(a)) - 1])

    return {k: summary(values) for k, values in metrics.items()}


def match(runs, keys):
    if (len(keys) != 83 or len(set(keys)) != 83 or len(runs) < 2
            or any(type(key) is not str or not key for key in keys)):
        raise ValueError('Incomplete comparison')
    results = {}
    expected = {}
    for name, records in runs.items():
        ordered = []
        if len(records) not in (1, 2):
            raise ValueError('One or two runs are required')
        for run in records:
            items = {row['key']: row for row in run}
            if len(items) != len(run) or set(items) != set(keys):
                raise ValueError('Mismatched or duplicate text keys')
            for key in keys:
                prompt = items[key]['prompt']
                if (type(prompt) is not list or not 1 <= len(prompt) <= 4096
                        or not all(type(t) is int and 0 <= t < 248320 for t in prompt)):
                    raise ValueError('Invalid prompt tokens')
                pair = prompt, items[key]['tokens']
                if expected.setdefault(key, pair) != pair:
                    raise ValueError('Token mismatch')
                ordered.append(items[key])
        results[name] = summarize(ordered)
    return results


def compare(keys, abba):
    a, b, c, d = abba
    pooled = match(dict(control=[a, d], candidate=[b, c]), keys)
    for run, order in zip(abba, (keys, keys, keys[::-1], keys[::-1]), strict=True):
        if [item['key'] for item in run] != order:
            raise ValueError('Wrong document order')
    by_run = [summarize(rows) for rows in abba]
    changes = {}
    for metric in pooled['control']:
        baseline, candidate = (pooled[name][metric] for name in ('control', 'candidate'))
        x, y, z, w = (run[metric]['median'] for run in by_run)
        noise = max(baseline['mad'], candidate['mad'], abs(x-w), abs(y-z))
        sign = 1 if metric == 'tokensPerSecond' else -1
        delta = candidate['median']-baseline['median']
        changes[metric] = dict(delta=delta, p95Delta=candidate['p95']-baseline['p95'], noise=noise,
                               bothOrders=min(sign*(y-x), sign*(z-w)) > 0, aboveNoise=sign*delta > noise)
    rate = pooled['candidate']['tokensPerSecond']['median']
    return dict(**pooled, changes=changes, targets={str(n): rate >= n for n in (49, 52, 60, 65, 70)})


def reasons(observed):
    checks = {
        'fortyLayers': 40, 'sameOutputs': 83, 'qualityCases': 108, 'cliIdentical': 185,
        'longCorrect': 14, 'newFailures': 0, 'recoveryChecks': 11, 'bothOrders': True,
        'numericVerified': True, 'aboveNoise': True, 'fasterResponse': True, 'greedy': True, 'gpuBudgetVerified': True,
    }
    failures = [k for k, v in checks.items()
                if type(observed.get(k)) is not type(v) or observed[k] != v]
    for name, limit in [('rssDeltaGB', 2.), ('wiredDeltaGB', 2.), ('idleDeltaMS', 0.),
                        ('p95DeltaMS', 0.), ('peakDeltaGB', 0.), ('readyP95DeltaMS', 0.),
                        ('firstDeltaMS', 0.), ('cliDeltaMS', 0.)]:
        v = observed.get(name)
        if not finite(v) or v > limit:
            failures.append(name)
    rate = observed.get('tokensPerSecond')
    if not finite(rate) or rate < 49.0:
        failures.append('tokensPerSecond')
    return failures


def selection(records, combined=None):
    if any(type(k) is not int for k in records) or set(records) != set(range(1, 18)):
        raise ValueError('Missing candidate records')
    rejected = {index: reasons(records[index]) for index in range(1, 18)}
    shortlist = [index for index, problems in rejected.items() if not problems]
    if len(shortlist) <= 1:
        return shortlist, rejected, ['notRequired'] if combined else []
    if not combined:
        return [], rejected, ['unmeasured']
    members = combined.get('members')
    blockers = reasons(combined)
    if members != shortlist or any(type(k) is not int for k in members):
        blockers.append('members')
    return ([] if blockers else shortlist), rejected, blockers


def evaluate(keys, entry):
    if entry is None:
        return {}, None
    timing = compare(keys, entry['abba'])
    raw = entry['checks']
    fields = set(reasons({}))
    observed = {k: v if type(v) is bool or finite(v) else None
                for k, v in raw.items() if k in fields}
    if 'members' in raw:
        members = raw['members']
        valid = isinstance(members, list) and all(type(i) is int and 1 <= i <= 17 for i in members)
        observed['members'] = members if valid else None
    delta = timing['changes']
    rate = delta['tokensPerSecond']
    end = delta['elapsedMS']
    observed.update(sameOutputs=len(keys), bothOrders=rate['bothOrders'], aboveNoise=rate['aboveNoise'],
                    fasterResponse=end['bothOrders'] and end['aboveNoise'],
                    firstDeltaMS=delta['firstMS']['delta'], readyP95DeltaMS=delta['readyMS']['p95Delta'],
                    tokensPerSecond=timing['candidate']['tokensPerSecond']['median'])
    return observed, timing


def report(data):
    checks, timings = {}, {}
    reference = None
    if len(data['candidates']) != 17:
        raise ValueError('Expected all 17 experiments in issue order')
    for index, record in enumerate(data['candidates'], 1):
        checks[index], timings[index] = evaluate(data['keys'], record)
    joint, together = evaluate(data['keys'], data.get('combined'))
    for record in [*data['candidates'], data.get('combined')]:
        if record is None:
            continue
        pairs = [(row['prompt'], row['tokens']) for row in record['abba'][0]]
        if reference is not None and reference != pairs:
            raise ValueError('Different control corpus')
        reference = pairs
    selected, rejected, problems = selection(checks, joint)
    return dict(selected=selected, rejected=rejected, timings=timings, observed=checks, combined=together,
                combinedFailures=problems, combinedChecks=joint)


if __name__ == '__main__':
    print(json.dumps(report(json.load(sys.stdin)), indent=2, allow_nan=False))
