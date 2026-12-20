import unittest
import torch
from draft import LAYERS, combine, validate_tap


class DraftTests(unittest.TestCase):
    def test_attention_only_at_correct_layer_boundary(self):
        c = dict(is_causal=True, block_size=8, num_hidden_layers=5,
                 dflash_config=dict(target_layer_ids=[19, 23, 27, 31, 35]))
        values = torch.zeros(4, 5, 2048)
        validate_tap(c, dict(layers=LAYERS, tap='attn_input'), values)
        for layers, mode in [(LAYERS, 'hc_mean'), (LAYERS[::-1], 'attn_input'),
                             ([19, 23, 27, 31, 35], 'attn_input')]:
            with self.assertRaises(ValueError):
                validate_tap(c, dict(layers=layers, tap=mode), values)

    def test_previous_position_is_zero_padded(self):
        x = torch.arange(1, 4).view(3, 1)
        y = torch.ones(3, 2, 2, 1)
        y[:, 1, 1] = 10
        self.assertEqual(combine(x, y, 1).flatten().tolist(), [1, 12, 23])

    def test_live_protocol_checks_feature_tag_and_order(self):
        import struct
        from check_draft import header
        def pack(tag, layers):
            return struct.pack('<10s5I', tag, *layers)
        self.assertEqual(header(pack(b'attn_input', LAYERS))['layers'], list(LAYERS))
        for row in (pack(b'attn_input', LAYERS[::-1]), pack(b'hc_mean', LAYERS)):
            with self.assertRaises(ValueError):
                header(row)

    def test_incomplete_features_are_rejected(self):
        from check_draft import exact
        import os
        a, b = os.pipe()
        with os.fdopen(a, 'rb') as stream:
            with os.fdopen(b, 'wb') as writer:
                writer.write(b'incomplete')
            with self.assertRaises(EOFError):
                exact(stream, 11)

    def test_unchecked_suffix_is_not_a_mismatch(self):
        from check_draft import record_prediction
        for matched, eos, last, size, expected in [
            (True, False, True, 7, 'step_limit'), (False, False, True, 7, 'mismatch'),
            (True, True, False, 7, 'eos'), (True, False, False, 1, 'exhausted'),
        ]:
            event = dict(proposed=size, checked=0, prefix=0, reason='active')
            record_prediction(event, matched, eos, last)
            self.assertEqual((event['checked'], event['prefix'], event['reason']), (1, int(matched), expected))
            with self.assertRaises(ValueError):
                record_prediction(event, True, False, False)

    def test_prefix_followed_by_mismatch(self):
        from check_draft import record_prediction
        event = dict(proposed=7, checked=0, prefix=0, reason='active')
        record_prediction(event, True, False, False)
        record_prediction(event, False, False, False)
        self.assertEqual(event, dict(proposed=7, checked=2, prefix=1, reason='mismatch'))
