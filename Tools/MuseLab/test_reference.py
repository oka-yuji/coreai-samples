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
        for ids, lengths in [([True], [1]), ([200091], [1]), ([200092], [1]), ([202048], [1]), ([0], [0]),
                             ([0], [1, 1]), ([0, 1], [1]), ([0], [2]), ([], [])]:
            with self.assertRaises(ValueError):
                ref.validate(ids, lengths)

    def test_layer_routing(self):
        config = dict(rms_norm_eps=1e-5, post_norm_eps=1e-8, head_dim=4,
                      qk_scale_factor=1, sliding_window=3, layer_rope_theta=[0, 0],
                      layer_types=["sliding_attention", "full_attention"])
        weights = {name + ".weight": torch.zeros(4) for name in (
            "input_layernorm", "post_attention_layernorm",
            "pre_feedforward_layernorm", "post_feedforward_layernorm"
        )}
        for name in ("self_attn.q_proj", "self_attn.k_proj", "self_attn.gate_proj",
                     "mlp.up_proj", "mlp.gate_proj", "mlp.down_proj"):
            weights[name + ".weight"] = torch.zeros(4, 4)
        for name in ("self_attn.v_proj", "self_attn.o_proj"):
            weights[name + ".weight"] = torch.eye(4)
        original = torch.eye(4)
        changed = original.clone()
        changed[0] *= -1
        for index in (0, 1):
            x, _, _ = ref.layer(original, weights, config, index)
            y, _, _ = ref.layer(changed, weights, config, index)
            self.assertFalse(torch.equal(x[2], y[2]))
            self.assertEqual(torch.equal(x[3], y[3]), index == 0)
            future = original.clone()
            future[-1] *= -1
            z, _, _ = ref.layer(future, weights, config, index)
            torch.testing.assert_close(z[:-1], x[:-1], rtol=0, atol=0)

    def test_rotary_split(self):
        x = torch.ones(1, 2, 128)
        y = ref.rotate(x, 500000)
        angle = torch.tensor(1 / 500000**0.5)
        torch.testing.assert_close(y[0, 1, 32], angle.cos() - angle.sin())
        torch.testing.assert_close(x[:, 0], y[:, 0])
        torch.testing.assert_close(y[0, 1, 0], torch.tensor(-0.30116868))
        torch.testing.assert_close(y[0, 1, 64], torch.tensor(1.3817733))


if __name__ == "__main__":
    unittest.main()
