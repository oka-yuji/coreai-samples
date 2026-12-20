import unittest

from selection import selection, compare, match, reasons, report


def eligible():
    return dict(numericVerified=True, fortyLayers=40, sameOutputs=83, qualityCases=108, cliIdentical=185,
                longCorrect=14, newFailures=0, recoveryChecks=11, bothOrders=True, fasterResponse=True,
                aboveNoise=True, greedy=True, gpuBudgetVerified=True, rssDeltaGB=.5, firstDeltaMS=0,
                wiredDeltaGB=.4, idleDeltaMS=-1, p95DeltaMS=-5, peakDeltaGB=0, tokensPerSecond=49.6,
                readyP95DeltaMS=-1, cliDeltaMS=-10)


def sample(seconds):
    return [dict(key=str(k), prompt=[k+1], tokens=[k, 248044], first=.1, elapsed=.1+seconds, ready=.11+seconds,
                 stop='eos', cached=0, thermal=0) for k in range(83)]


class SelectionTests(unittest.TestCase):
    def test_reject_missing_quality_and_memory_regression(self):
        self.assertFalse(reasons(eligible()))
        for key in eligible():
            missing = eligible()
            del missing[key]
            self.assertEqual(reasons(missing), [key])
        for failure in (dict(longCorrect=13), dict(cliIdentical=184), dict(newFailures=1),
                        dict(peakDeltaGB=24), dict(p95DeltaMS=2), dict(wiredDeltaGB=None),
                        dict(tokensPerSecond=float('inf')), dict(greedy=1), dict(fasterResponse=False),
                        dict(tokensPerSecond=48.99), dict(firstDeltaMS=.1), dict(gpuBudgetVerified=False)):
            self.assertTrue(reasons({**eligible(), **failure}))
        with self.assertRaises(ValueError):
            selection({1: eligible()})

    def test_combined_execution_must_pass_too(self):
        groups = {k: {} for k in reversed(range(1, 18))}
        groups[1] = eligible()
        groups[4] = eligible()
        self.assertFalse(selection(groups)[0])
        self.assertFalse(selection(groups, dict(eligible(), members=[1, 4], cliIdentical=170))[0])
        for members in ([1, 2], [True, 4], [4, 1]):
            self.assertFalse(selection(groups, dict(eligible(), members=members))[0])
        self.assertEqual(selection(groups, dict(eligible(), members=[1, 4]))[0], [1, 4])

    def test_order_and_eos_are_checked(self):
        data = sample(.02)
        keys = [x['key'] for x in data]
        other = [x.copy() for x in reversed(data)]
        values = match(dict(a=[data], b=[other]), keys)
        self.assertAlmostEqual(values['b']['tokensPerSecond']['median'], 50.)
        for changes in (dict(key='0'), dict(stop='limit'), dict(tokens=[9, 248044]),
                        dict(first=.13), dict(ready=float('nan')), dict(cached=False), dict(thermal=None),
                        dict(thermal=2), dict(tokens=[82, 248044.0]), dict(first=True), dict(prompt=[2])):
            with self.assertRaises(ValueError):
                match(dict(a=[data], b=[[dict(other[0], **changes)] + other[1:]]), keys)
        for broken in (other[:-1], other+[dict(other[0], key='extra')]):
            with self.assertRaises(ValueError):
                match(dict(a=[data], b=[broken]), keys)
        with self.assertRaises(ValueError):
            compare(keys, [data, other, other, data])

    def test_two_orders_and_between_run_noise(self):
        keys = [x['key'] for x in sample(.02)]
        def measure(a, b, c, d):
            return compare(keys, [sample(a), sample(b), sample(c)[::-1], sample(d)[::-1]])['changes']
        fast = measure(.025, .02, .02, .025)
        self.assertTrue(fast['tokensPerSecond']['aboveNoise'])
        self.assertTrue(fast['elapsedMS']['bothOrders'])
        self.assertAlmostEqual(fast['readyMS']['p95Delta'], -5)
        reverse = measure(.025, .02, .02, .019)
        self.assertFalse(reverse['tokensPerSecond']['bothOrders'])
        self.assertFalse(reverse['elapsedMS']['aboveNoise'])
        within = measure(.025, .024, .020, .021)
        self.assertTrue(within['tokensPerSecond']['bothOrders'])
        self.assertFalse(within['tokensPerSecond']['aboveNoise'])

    def test_report_overrides_claimed_speed_with_measured_results(self):
        a, b = sample(.025), sample(.02)
        entry = dict(checks=eligible(), abba=[a, b, b[::-1], a[::-1]])
        data = dict(keys=[x['key'] for x in a], candidates=[entry]+[None]*16)
        self.assertEqual(report(data)['selected'], [1])
        entry['abba'] = [a, a, a[::-1], a[::-1]]
        actual = report(data)
        self.assertFalse(actual['selected'])
        self.assertIn('tokensPerSecond', actual['rejected'][1])
        self.assertIn('fasterResponse', actual['rejected'][1])

    def test_joint_result_requires_the_same_documents_and_members(self):
        a, b = sample(.025), sample(.02)
        entry = dict(checks=eligible(), abba=[a, b, b[::-1], a[::-1]])
        joint = dict(checks=dict(eligible(), members=[1, 2]), abba=entry['abba'])
        data = dict(keys=[x['key'] for x in a], candidates=[entry, entry]+[None]*15)
        self.assertEqual(report(data)['combinedFailures'], ['unmeasured'])
        data['combined'] = joint
        self.assertEqual(report(data)['selected'], [1, 2])
        joint['checks']['members'] = [1, 3]
        self.assertEqual(report(data)['combinedFailures'], ['members'])
        joint['abba'] = [[dict(row, prompt=[9]) for row in group] for group in entry['abba']]
        with self.assertRaisesRegex(ValueError, 'control corpus'):
            report(data)

    def test_invalid_external_measurements_produce_complete_json(self):
        import json
        from pathlib import Path
        import subprocess
        import sys

        a, b = sample(.025), sample(.02)
        entry = dict(checks=eligible(), abba=[a, b, b[::-1], a[::-1]])
        bad = dict(entry, checks=dict(eligible(), rssDeltaGB=float('inf'), idleDeltaMS=float('nan'),
                                     firstDeltaMS=None, peakDeltaGB=10**400, unexpected='private'))
        combined = dict(entry, checks=dict(eligible(), members=[1, 2], wiredDeltaGB=float('-inf')))
        data = dict(keys=[x['key'] for x in a], candidates=[entry, entry, bad]+[None]*14, combined=combined)
        script = Path(__file__).resolve().parents[1] / 'selection.py'
        result = subprocess.run([sys.executable, '-IB', script], input=json.dumps(data).replace('-Infinity', '-1e400'),
                                capture_output=True, check=True, text=True, timeout=10)
        output = json.loads(result.stdout)
        json.dumps(output, allow_nan=False)
        self.assertNotIn('private', result.stdout)
        self.assertFalse(output['selected'])
        self.assertEqual(output['combinedFailures'], ['wiredDeltaGB'])
        self.assertIsNone(output['combinedChecks']['wiredDeltaGB'])
        for key in ('rssDeltaGB', 'idleDeltaMS', 'peakDeltaGB'):
            self.assertIn(key, output['rejected']['3'])
            self.assertIsNone(output['observed']['3'][key])
