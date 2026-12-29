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


class ExportFileTests(unittest.TestCase):
    def setUp(self):
        import hashlib
        import json
        from pathlib import Path
        self.model = Path('model')
        self.program = self.model / 'tr-qwen4-gg4-l4.aimodel'
        self.files = {
            Path('fixture'): b'input', Path('rows/ple.iq4'): b'values',
            Path('rows/ple.json'): b'layout', self.model/'quantization.json': b'recipe',
            self.program/'main.mlirb': b'graph', self.program/'metadata.json': b'{"producer":"v1"}',
            self.program/'main.hash': hashlib.sha256(b'graph').digest(),
        }
        names = [f'file{i}.safetensors' for i in range(33)] + [f'config{i}' for i in range(8)]
        entries = {k: dict(size=1, sha256='1'*64) for k in names}
        self.files[Path('inventory')] = json.dumps(dict(items=entries)).encode()
        encoded = {str(i): [8, [128], 'a'*64] for i in range(40)}
        self.files[self.model/'encoding.json'] = json.dumps(encoded).encode()
        self.update_manifest(self.program.name)

    def update_manifest(self, name):
        import hashlib
        import json
        self.files[self.model/'metadata.json'] = json.dumps(
            dict(assets=dict(main=name), tr_format={'layers': 4}, language={'vocab': 248320})).encode()
        records = {str(k.relative_to(self.model)): dict(sha256=hashlib.sha256(b).hexdigest())
                   for k, b in self.files.items() if self.model in k.parents and k.name != 'manifest.json'}
        self.files[self.model/'manifest.json'] = json.dumps(records).encode()

    def read_capture(self):
        import io
        from pathlib import Path
        from unittest.mock import patch
        from compare_exports import capture
        def open_bytes(p, mode='r', **kwargs):
            self.assertEqual(mode, 'rb')
            return io.BytesIO(self.files[p])
        with patch.object(Path, 'open', open_bytes):
            return capture(self.model, Path('rows'), Path('fixture'), Path('inventory'))

    def test_stale_graph_files_and_distinct_hashes(self):
        from pathlib import Path
        self.assertEqual(self.read_capture()['producer'], 'v1')
        for path, error in [(self.program/'main.hash', 'Graph hash mismatch'),
                            (self.program/'main.mlirb', 'Graph hash mismatch'),
                            (self.model/'metadata.json', 'Stale graph metadata'),
                            (self.program/'metadata.json', 'Stale producer record')]:
            original = self.files[path]
            self.files[path] = b'other'
            with self.assertRaisesRegex(ValueError, error):
                self.read_capture()
            self.files[path] = original
        initial = self.read_capture()
        self.files[Path('fixture')] = b'different input'
        with self.assertRaisesRegex(ValueError, 'controls: fixture'):
            require_match(initial, self.read_capture())
        self.update_manifest('other.aimodel')
        with self.assertRaisesRegex(ValueError, 'Unexpected graph name'):
            self.read_capture()

    def test_change_after_inference_stops_the_comparison(self):
        from pathlib import Path
        from unittest.mock import patch
        from compare_exports import run
        original = self.read_capture()
        altered = dict(original, graph='changed')
        with patch.object(Path, 'mkdir'), patch.object(Path, 'write_text'), \
                patch('compare_exports.capture', side_effect=[original, original, original, altered]), \
                patch('compare_exports.digest', return_value='exe'), patch('compare_exports.read_times'), \
                patch('compare_exports.subprocess.run'), patch('compare_exports.compare') as compare:
            with self.assertRaisesRegex(ValueError, 'Inputs changed'):
                run(*map(Path, ['exe', 'a', 'b', 'rows', 'input', 'out']))
            compare.assert_not_called()
