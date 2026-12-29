import unittest
import numpy as np
from experts import evaluate


class ExpertTests(unittest.TestCase):
    def test_tail_and_order(self):
        expected = np.arange(56, dtype='<f4').reshape(8, 7)
        self.assertEqual(evaluate(expected, expected), 0)
        for values in (expected[::-1], expected[:, :-1], np.full_like(expected, np.nan)):
            with self.assertRaises(ValueError):
                evaluate(values, expected)

    def test_width_and_short_tail(self):
        from experts import preferred
        self.assertEqual(preferred(512, 2048), 'expert_two')
        self.assertEqual(preferred(2048, 1024), 'expert_one')
        self.assertEqual(preferred(512, 7), 'expert_one')
        with self.assertRaises(ValueError):
            preferred(512, 0)

    def test_existing_directory_is_rejected_before_reading(self):
        from pathlib import Path
        from experts import run
        with self.assertRaises(FileExistsError):
            run(None, None, Path('missing'), Path.cwd())

    def test_error_contains_variant_and_size(self):
        with self.assertRaisesRegex(ValueError, r'down_two.*maximum=.*relative='):
            evaluate(np.ones(8) * 2, np.ones(8), 'down_two')
