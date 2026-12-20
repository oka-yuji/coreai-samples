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
