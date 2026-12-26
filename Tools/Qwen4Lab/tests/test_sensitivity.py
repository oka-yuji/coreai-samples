import unittest
import numpy as np
from sensitivity import split_ids, select, measurements, saving


class SensitivityTests(unittest.TestCase):
    def test_only_approved_targets(self):
        key = 'model.layers.0.linear_attn.'
        self.assertEqual(saving([key + 'out_proj']), 3670016)
        for x in [key+'beta_alpha', 'model.layers.0.mlp.gate', 'lm_head',
                  'model.layers.3.linear_attn.out_proj', 'model.layers.42.linear_attn.out_proj']:
            with self.assertRaises(ValueError):
                saving([x])

    def test_held_out_reuse(self):
        split_ids([[1, 3]], [[1, 4]])
        with self.assertRaises(ValueError):
            split_ids([[1, 3]], [[1], [1, 3]])

    def test_changed_maximum_is_not_selected(self):
        key = 'model.layers.0.linear_attn.'
        x = np.array([[3., 2.], [5., 6.]])
        choices = {key+'in_proj_all.gate_qkv': measurements(x, x[::-1]),
                   key+'out_proj': measurements(x, x)}
        self.assertEqual(select(choices, 1), [key+'out_proj'])

    def test_only_one_output_tile_is_selected(self):
        from sensitivity import candidate_rows
        key = 'model.layers.2.linear_attn.'
        original = np.zeros((2, 2048))
        low = np.ones_like(original)
        low[:, 896:1024] = 0
        self.assertEqual(candidate_rows(original, low, key+'out_proj'), 896)
        with self.assertRaises(ValueError):
            candidate_rows(original, low, key+'in_proj_all.gate_qkv')

    def test_corrupt_activations_and_split_ids_do_not_count(self):
        for example in ([], [[]], [[True]], [[-1]], [[248320]]):
            with self.assertRaises(ValueError):
                split_ids(example, [[1]])
        for example in [np.array([[np.nan]]), np.array([[np.inf]]), np.empty((0, 2))]:
            with self.assertRaises(ValueError):
                measurements(example, example)

    def test_threshold_and_budget(self):
        entry = 'model.layers.0.linear_attn.in_proj_all.gate_qkv'
        output = 'model.layers.0.linear_attn.out_proj'
        self.assertEqual(saving([output, entry]), 14680064)
        with self.assertRaises(ValueError):
            saving([entry, entry])
        self.assertEqual(select({entry: dict(changes=0, peakKL=.0011),
                                 output: dict(changes=0, peakKL=.001)}, .001), [output])

    def test_shared_history_affects_state_but_not_the_held_score(self):
        self.assertEqual(split_ids([[1, 2, 3], [4, 2, 3]], [[1, 2, 5, 6], [1, 2, 5, 7], [8, 2, 3]]),
                         [2, 3, 0])
        with self.assertRaisesRegex(ValueError, 'No unseen position'):
            split_ids([[1, 2, 3]], [[1, 2]])
        with self.assertRaisesRegex(ValueError, 'No unseen position'):
            split_ids([[1]], [[2, 3, 4], [2, 3]])
