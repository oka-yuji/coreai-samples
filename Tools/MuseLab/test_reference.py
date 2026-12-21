import unittest

import torch

import reference as ref


class ReferenceTests(unittest.TestCase):
    def test_missing_or_wrong_shape(self):
        shapes = {"x": (3, 2)}
        with self.assertRaises(ValueError):
            ref.check_shapes({}, shapes)
        with self.assertRaises(ValueError):
            ref.check_shapes({"x": (2, 3)}, shapes)
        ref.check_shapes(shapes, shapes)
        self.assertEqual(len(ref.layout(52)), 627)

    def test_window_and_causality(self):
        q = k = torch.zeros(2, 5, 2)
        v = torch.arange(5, dtype=torch.float32).expand(2, 2, 5).transpose(1, 2)
        for window, expected in [(None, [0, 0.5, 1, 1.5, 2]), (3, [0, 0.5, 1, 2, 3])]:
            y = ref.attend(q, k, v, window, 2)
            self.assertTrue(torch.allclose(y[0, :, 0], torch.tensor(expected)))
            changed = v.clone()
            changed[:, -1] += 10
            z = ref.attend(q, k, changed, window, 2)
            self.assertTrue(torch.equal(z[:, :-1], y[:, :-1]))

    def test_multi_query(self):
        rng = torch.Generator().manual_seed(11)
        q, k, v = [torch.randn(n, 7, 8, generator=rng) for n in (6, 2, 2)]
        y = ref.attend(q, k, v, 4, 3)
        for i in range(7):
            keys = k.repeat_interleave(3, 0)[:, max(i - 3, 0):i + 1]
            values = v.repeat_interleave(3, 0)[:, max(i - 3, 0):i + 1]
            scores = q[:, i:i + 1] @ keys.transpose(1, 2) / 8**0.5
            torch.testing.assert_close(y[:, i:i + 1], scores.softmax(-1) @ values)

    def test_input(self):
        for ids, lengths in [([True], [1]), ([202048], [1]), ([0], [0]),
                             ([0], [1, 1]), ([0, 1], [1]), ([0], [2]), ([], [])]:
            with self.assertRaises(ValueError):
                ref.validate(ids, lengths)

    def test_rotary_split(self):
        x = torch.ones(1, 2, 128)
        y = ref.rotate(x, 500000)
        torch.testing.assert_close(x[:, 0], y[:, 0])
        torch.testing.assert_close(y[0, 1, 0], torch.tensor(-0.30116868))
        torch.testing.assert_close(y[0, 1, 64], torch.tensor(1.3817733))


if __name__ == "__main__":
    unittest.main()
