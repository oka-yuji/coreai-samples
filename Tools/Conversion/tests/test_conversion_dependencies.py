import contextlib
import io
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

from Tools.Conversion import runner
from Tools.Conversion.recipe import load_recipe
from Tools.Conversion.storage import read_json


class ConversionDependencies(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.tool = self.root / "Tools/Conversion"
        self.code = self.tool / "adapters"
        self.code.mkdir(parents=True)

    def test_five_mobile_exports_notice_an_indirect_metadata_change(self):
        source = Path(__file__).resolve().parents[1]
        package = "qwen_image21"
        shutil.copytree(source / "adapters" / package, self.code / package, ignore=shutil.ignore_patterns("__pycache__"))
        directory = self.tool / "recipes/qwen_image21_mobile"
        shutil.copytree(source / "recipes" / directory.name, directory)
        snapshot = self.root / "snapshot"
        snapshot.mkdir()
        for name in ("text_encoder", "transformer", "vae", "processor", "scheduler", "LICENSE", "model_index.json"):
            (snapshot / name).write_bytes(b"synthetic")
        recipe = load_recipe(directory / "recipe-export.json",
                             {"python": sys.executable, "snapshot": str(snapshot), "heavy_lock": "unused"}, self.root)
        def fingerprints():
            return {s["id"]: runner.inventory(s, recipe["variables"]) for s in recipe["steps"] if s["role"] == "export"}
        before = fingerprints()
        self.assertEqual(set(before), {"text", "vision", "denoiser", "vae_encoder", "vae_decoder"})
        helper = self.code / package / "fixtures.py"
        helper.write_text(helper.read_text().replace('return {"bytes":', 'return {"marker": 1, "bytes":'))
        after = fingerprints()
        self.assertEqual([key for key in before if before[key] == after[key]], [])

    def test_transitive_source_change_invalidates_only_the_affected_cache(self):
        directory = self.code / "example"
        directory.mkdir()
        helper = directory / "helper.py"
        helper.write_text("VALUE = 1")
        (directory / "api.py").write_text("from .helper import VALUE")
        entry = directory / "main.py"
        entry.write_text("from .api import VALUE\nfrom pathlib import Path\nimport sys\n"
                         "Path(sys.argv[1], 'value').write_text(str(VALUE))")
        other = directory / "unused.py"
        other.write_text("VALUE = 0")
        path = self.root / "recipe.json"
        stage = {"id": "export", "role": "export", "inputs": [str(entry)], "outputs": ["value"],
                 "command": [sys.executable, "-m", "Tools.Conversion.adapters.example.main", "$out"], "cwd": "$repo"}
        path.write_text(json.dumps({"version": 1, "name": "example", "steps": [stage]}))
        def execute():
            with contextlib.redirect_stdout(io.StringIO()):
                record = read_json(runner.run(load_recipe(path, {}, self.root), self.root / "cache"))["stages"][0]
            return record["status"], (Path(record["artifacts"]) / "value").read_text()
        self.assertEqual(execute(), ("executed", "1"))
        other.write_text("VALUE = 2")
        self.assertEqual(execute(), ("reused", "1"))
        helper.write_text("VALUE = 3")
        self.assertEqual(execute(), ("executed", "3"))
        entry.write_text("import importlib, sys\nfrom pathlib import Path\n"
                         "m = importlib.import_module('.helper', __package__)\n"
                         "Path(sys.argv[1], 'value').write_text(str(m.VALUE))")
        self.assertEqual(execute(), ("executed", "3"))
        self.assertEqual(execute(), ("executed", "3"))

    def test_a_late_missing_module_is_rejected_before_the_first_worker_starts(self):
        script = self.code / "first.py"
        script.write_text("from pathlib import Path\nPath('result').write_text('done')")
        first = {"id": "first", "role": "prepare", "command": [sys.executable, str(script)],
                 "inputs": [str(script)], "outputs": ["result"]}
        second = dict(first, id="second", command=[sys.executable, "-m", "Tools.Conversion.adapters.missing"],
                      depends=["first"], cwd="$repo")
        path = self.root / "broken.json"
        path.write_text(json.dumps({"version": 1, "name": "broken", "steps": [first, second]}))
        with contextlib.redirect_stdout(io.StringIO()), self.assertRaisesRegex(ValueError, "missing"):
            runner.run(load_recipe(path, {}, self.root), self.root / "cache")
        self.assertFalse((self.root / "cache").exists())
