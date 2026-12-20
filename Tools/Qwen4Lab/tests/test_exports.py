import unittest

from compare_exports import require_match


class ExportTests(unittest.TestCase):
    def test_graph_identity_is_separate_from_controlled_inputs(self):
        keys = ('source', 'fixture', 'table', 'recipe', 'encoded', 'quantization', 'format', 'language')
        controls = {key: f'verified-{key}' for key in keys}
        original = dict(graph='a', producer='old', controls=controls)
        newer = dict(graph='b', producer='new', controls=controls.copy())
        require_match(original, newer)
        for name in keys:
            with self.subTest(name=name), self.assertRaises(ValueError):
                require_match(original, dict(newer, controls={**controls, name: 'changed'}))
        with self.assertRaises(ValueError):
            require_match({'controls': {}}, {'controls': {}})

    def test_record_counts_and_weight_digests(self):
        from compare_exports import verify_records
        entries = {f'file{i}.safetensors' if i < 33 else f'config{i}': dict(size=12, sha256='0' * 64)
                   for i in range(41)}
        encoded = {str(i): [8, [128], '1' * 64] for i in range(40)}
        verify_records(dict(items=entries), encoded)
        with self.assertRaises(ValueError):
            verify_records(dict(items=entries), {})
        encoded['3'][-1] = ''
        with self.assertRaises(ValueError):
            verify_records(dict(items=entries), encoded)

    def test_both_weight_inventories_must_be_present(self):
        with self.assertRaises(ValueError):
            require_match({'controls': {'fixture': 'same'}}, {'controls': {'fixture': 'same'}})
