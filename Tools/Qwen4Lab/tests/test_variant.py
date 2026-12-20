import hashlib
from pathlib import Path
import unittest
from unittest.mock import patch

from host_variant import KERNEL, OUTPUT, prepare, transform


class VariantTest(unittest.TestCase):
    def test_verified_line_numbers_are_relative_to_the_original(self):
        raw = b'a\nb\nc\nd\n'
        goal = b'x\na\nnew\nc\nend\n'
        changes = [(0, 0, 'x\n'), (1, 2, 'new\n'), (3, 4, 'end\n')]
        recipe = hashlib.sha256(raw).hexdigest(), hashlib.sha256(goal).hexdigest(), changes
        self.assertEqual(transform(raw, recipe), goal)
        with self.assertRaisesRegex(ValueError, 'generated'):
            transform(raw, (*recipe[:2], changes[:-1]))
        for recipe in (KERNEL, OUTPUT):
            with self.assertRaisesRegex(ValueError, 'unmodified'):
                transform(raw, recipe)

    def test_inputs_checked_before_writes(self):
        with patch.object(Path, 'read_bytes', return_value=b'wrong'), patch.object(Path, 'mkdir') as create:
            with self.assertRaises(ValueError):
                prepare(Path('old'), Path('new'))
            create.assert_not_called()

    def test_original_is_never_a_destination(self):
        with patch('host_variant.transform', return_value=b'test'), patch.object(Path, 'read_bytes'), \
                patch.object(Path, 'mkdir') as create:
            with self.assertRaisesRegex(ValueError, 'separate'):
                prepare(Path('old'), Path('old/sub'))
            create.assert_not_called()

    def test_existing_destination_cannot_receive_files(self):
        with patch('host_variant.transform', return_value=b'test'), patch.object(Path, 'read_bytes'), \
                patch.object(Path, 'mkdir', side_effect=FileExistsError) as create, patch.object(Path, 'open') as write:
            with self.assertRaises(FileExistsError):
                prepare(Path('old'), Path('existing'))
            create.assert_called_once_with(mode=0o700)
            write.assert_not_called()
