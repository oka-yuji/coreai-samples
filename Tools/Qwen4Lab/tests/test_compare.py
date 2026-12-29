import unittest
import numpy as np

from compare import POINTS, read_times, score


class ComparisonTests(unittest.TestCase):
    def test_all_positions_in_order(self):
        rows = [f'{n} {i} {i + 1}' for n, i in POINTS]
        self.assertEqual(read_times(rows), dict(input=1, transition=2, steady=4.5))
        for broken in (rows[1:], rows + rows[:1], rows[::-1], rows[:-1] + ['197 5 nan']):
            with self.assertRaises(ValueError):
                read_times(broken)

    def test_first_tie_and_nonfinite(self):
        x = np.ones(248320, dtype='<f2')
        self.assertTrue(score(x, x)['valid'])
        y = x.copy()
        y[1] += .001
        self.assertFalse(score(x, y)['valid'])
        y[1] = np.nan
        with self.assertRaises(ValueError):
            score(x, y)


class PrimeTests(unittest.TestCase):
    def test_only_the_candidate_primes_the_same_function(self):
        from compare import trial_order
        self.assertEqual(trial_order('decode', True), [
            ('baseline', 'decode', False), ('candidate', 'decode', True),
            ('candidate_reverse', 'decode', True), ('baseline_reverse', 'decode', False)])
        self.assertEqual([entry for _, entry, _ in trial_order('decode', False)],
                         ['main', 'decode', 'decode', 'main'])
        with self.assertRaises(ValueError):
            trial_order('main', True)

    def test_warmup_cost_cannot_be_missing_or_nonfinite(self):
        from compare import priming_time
        from unittest.mock import Mock
        path = Mock()
        path.exists.return_value = True
        path.read_text.return_value = '1.375'
        self.assertEqual(priming_time(path, True), 1.375)
        with self.assertRaises(ValueError):
            priming_time(path, False)
        for value in ('0', 'nan', '-3', 'inf'):
            path.read_text.return_value = value
            with self.assertRaises(ValueError):
                priming_time(path, True)
        path.exists.return_value = False
        with self.assertRaises(ValueError):
            priming_time(path, True)
        self.assertEqual(priming_time(path, False), 0)
