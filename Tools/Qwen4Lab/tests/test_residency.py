import unittest

from residency import parse


class ResidencyTests(unittest.TestCase):
    def setUp(self):
        self.item = dict(phase='main', gpu=773, durationMS=1.2, rss=b'  112\n',
                         vm=b'(page size of 16384 bytes)\nPages wired down:    13.\n')

    def test_distinct_counters(self):
        self.assertEqual(parse(self.item, 'main'),
                         dict(rss=112 * 1024, wired=13 * 16384, gpu=773, durationMS=1.2))

    def test_invalid_observations(self):
        for bad in [dict(phase='bound'), dict(gpu=-1),
                    dict(vm=b''), dict(rss=b'0'), dict(durationMS=float('nan'))]:
            with self.assertRaises(ValueError):
                parse(dict(self.item, **bad), 'main')

    def test_shared_model_samples_are_complete(self):
        import json
        import plistlib
        from pathlib import Path
        from unittest.mock import patch
        from residency import PHASES, RUNS, report

        comparison = dict(passed=30, control=dict(passed=30), reverse=dict(passed=30), entry='decode')
        def sample(path):
            return plistlib.dumps(dict(self.item, phase=path.stem))

        with patch.object(Path, 'read_text', side_effect=lambda: json.dumps(comparison)), \
                patch.object(Path, 'read_bytes', sample):
            runs = report(Path('example'))['bytesByRun']
            self.assertEqual(list(runs), list(RUNS))
            for values in runs.values():
                self.assertEqual(tuple(values['samples']), PHASES)
                self.assertEqual(values['activeMinusBefore'], dict(rss=0, wired=0, gpu=0))
            comparison['reverse']['passed'] = 29
            with self.assertRaises(ValueError):
                report(Path('example'))
