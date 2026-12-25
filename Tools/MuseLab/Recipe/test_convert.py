from contextlib import chdir
import hashlib
import os
import sys
from unittest.mock import patch
import json
import tempfile
import unittest
from pathlib import Path

import convert


class RecipeTests(unittest.TestCase):
    def test_targets(self):
        for depth, total in [(4, 34), (52, 418)]:
            eight = convert.settings("int8", depth)["quantization_config"]
            mixed = convert.settings("mixed", depth)["quantization_config"]
            self.assertIsNone(mixed["global_config"])
            self.assertEqual(mixed["execution_mode"], "eager")
            control = eight["module_name_configs"]
            selected = mixed["module_name_configs"]
            self.assertEqual(control.keys(), selected.keys())
            self.assertEqual(len(control), total)
            self.assertEqual(
                {name for name in selected if selected[name] != control[name]},
                {rf"model\.layers\.{layer}\.mlp\.gate_proj"
                 for layer in list(range(1, 18)) + [31] + list(range(38, 45)) if layer < depth},
            )
            for key, value in selected.items():
                self.assertIsNone(value["op_input_spec"])
                self.assertIsNone(value["op_output_spec"])
                weight = value["op_state_spec"]["weight"]
                self.assertEqual(weight["granularity"], {"type": "per_block", "block_size": 32, "axis": 1})
                self.assertEqual(weight["qscheme"], "symmetric_with_clipping")
                self.assertEqual(weight["dtype"], "int4" if value != control[key] else "int8")

    def test_missing_and_modified_inputs(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            record = {"size": 3, "sha256": hashlib.sha256(b"abc").hexdigest()}
            path = root / "config.json"
            for data in [None, b"ab", b"aBc"]:
                if data is not None:
                    path.write_bytes(data)
                with self.assertRaises(ValueError):
                    convert.verify(root, {"config.json": record})
            path.write_bytes(b"abc")
            convert.verify(root, {"config.json": record})
            with self.assertRaises(ValueError):
                convert.verify(root, {"../config.json": record})

    def test_existing_directory(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            snapshot = root / "source"
            snapshot.mkdir()
            with self.assertRaises(FileExistsError):
                convert.reserve(snapshot, root)
            with self.assertRaises(ValueError):
                convert.reserve(snapshot, snapshot / "new")
            convert.reserve(snapshot, root / "out")
            self.assertTrue((root / "out").is_dir())

    def test_metadata_and_arguments(self):
        pinned = json.loads(convert.PIN.read_text())
        self.assertEqual(pinned["revision"], convert.REVISION)
        sizes = [v["size"] for k, v in pinned["files"].items() if k.endswith(".safetensors")]
        self.assertEqual((len(sizes), sum(sizes)), (12, 59553432752))
        for recipe in ["fp16", "int8", "mixed"]:
            for depth in [4, 52]:
                args = convert.arguments(recipe, depth, Path("job"))
                expected = [
                    "meta-models/Muse-Glimmer-1.5-30B", "--experimental",
                    "--compute-precision", "float16",
                ]
                if recipe == "fp16":
                    expected += ["--compression", "none"]
                else:
                    expected += ["--compression-config", "job/weights.yaml"]
                expected += [
                    "--max-context-length", "8192", "--output-dir", "job",
                    "--output-name", f"muse{depth}{recipe}",
                ]
                if depth == 4:
                    expected += ["--num-layers", "4"]
                self.assertEqual(args, expected)

    def test_same_named_directory_at_launch(self):
        with tempfile.TemporaryDirectory() as temp, chdir(temp):
            root = Path.cwd()
            source = root / convert.MODEL
            source.mkdir(parents=True)
            (source / "config.json").write_text("abc")
            record = {"size": 3, "sha256": hashlib.sha256(b"abc").hexdigest()}
            pin = root / "fake.json"
            pin.write_text(json.dumps({"revision": convert.REVISION, "files": {"config.json": record}}))
            observed = []

            def inspect(args, output, verified, manifest):
                observed.append((Path.cwd(), Path(convert.MODEL).exists(), verified))

            old = os.umask(0o077)
            try:
                argv = ["convert.py", convert.MODEL, "job", "mixed", "--plan"]
                with patch.object(convert, "PIN", pin), patch.object(sys, "argv", argv), patch.object(
                    convert, "export_verified", inspect
                ):
                    convert.main()
            finally:
                os.umask(old)
            self.assertEqual(observed, [(root / "job", False, source)])
            self.assertEqual(Path.cwd(), root)

    def test_tokenizer_mismatch(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            tokenizer = root / "tokenizer"
            tokenizer.mkdir()
            files = {}
            for name in ("tokenizer.json", "chat_template.jinja"):
                files[name] = {"size": 3, "sha256": hashlib.sha256(b"abc").hexdigest()}
                (tokenizer / name).write_bytes(b"abc")
            convert.verify_tokenizer(root, files)
            (tokenizer / "chat_template.jinja").write_bytes(b"def")
            with self.assertRaises(ValueError):
                convert.verify_tokenizer(root, files)
