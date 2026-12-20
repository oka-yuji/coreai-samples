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
        starts = {'baseline': (112, 35, 773), 'candidate': (101, 30, 330),
                  'candidate_reverse': (204, 20, 99), 'baseline_reverse': (212, 40, 430)}
        ends = {'baseline': (123, 23, 766), 'candidate': (135, 37, 377),
                'candidate_reverse': (207, 36, 150), 'baseline_reverse': (210, 41, 450)}
        expected = {'baseline': (11264, -196608, -7), 'candidate': (34816, 114688, 47),
                    'candidate_reverse': (3072, 262144, 51), 'baseline_reverse': (-2048, 16384, 20)}

        def sample(path):
            run = path.parent.name
            phase = path.stem
            raw = {'before': starts[run], 'active': ends[run]}
            extra = 100 * (RUNS.index(run) + 1) + PHASES.index(phase)
            rss, pages, usage = raw.get(phase, (extra + 1, extra + 2, extra + 3))
            vm = f'(page size of 16384 bytes)\nPages wired down: {pages}.\n'.encode()
            return plistlib.dumps(dict(self.item, phase=phase, rss=str(rss).encode(), vm=vm, gpu=usage))

        with patch.object(Path, 'read_text', side_effect=lambda: json.dumps(comparison)), \
                patch.object(Path, 'read_bytes', sample):
            runs = report(Path('example'))['bytesByRun']
            self.assertEqual(list(runs), list(RUNS))
            for name, values in runs.items():
                self.assertEqual(tuple(values['samples']), PHASES)
                rss, wired, gpu = expected[name]
                self.assertEqual(values['activeMinusBefore'], dict(rss=rss, wired=wired, gpu=gpu))
            comparison['reverse']['passed'] = 29
            with self.assertRaises(ValueError):
                report(Path('example'))
