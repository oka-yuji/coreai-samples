from concurrent.futures import ThreadPoolExecutor
import contextlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

from Tools.Conversion import __main__ as cli
from Tools.Conversion.core import registry, scaffold
from Tools.Conversion.storage import read_json, write_json


class ScaffoldTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.source = registry.lookup("qwen3_tts")

    def create(self, name="new_model"):
        return scaffold.initialize(self.source, name, directory=self.root)

    def test_partial_drafts_never_use_the_visible_name(self):
        target = self.root / "new_model"
        observed = []

        def observe(path, value):
            write_json(path, value)
            observed.append(target.exists())

        with patch.object(scaffold, "write_json", observe):
            self.assertEqual(self.create(), target)
        self.assertGreaterEqual(len(observed), 3)
        self.assertFalse(any(observed))
        self.assertEqual(read_json(target / "model.draft.json")["id"], target.name)
        self.assertTrue((target / "recipes/README.md").is_file())
        self.assertEqual(list(self.root.iterdir()), [target])

    def test_failed_write_copy_and_cancellation_leave_the_name_available(self):
        for operation, failure in (("write_json", OSError("full")), ("write_json", KeyboardInterrupt()),
                                   ("shutil.copyfile", OSError("copy failed"))):
            with self.subTest(operation=operation, failure=type(failure)):
                with patch(f"{scaffold.__name__}.{operation}", side_effect=failure), self.assertRaises(type(failure)):
                    self.create()
                self.assertEqual(list(self.root.iterdir()), [])
        self.create()

    def test_conflicting_destinations_including_links_are_preserved(self):
        for name in ("empty", "registered", "draft"):
            (self.root / name).mkdir()
        (self.root / "registered/model.json").write_bytes(b"old registration")
        (self.root / "draft/model.draft.json").write_bytes(b"old draft")
        (self.root / "link").symlink_to("empty")
        (self.root / "dangling").symlink_to("absent")
        (self.root / "file").write_bytes(b"file")
        names = {p.name for p in self.root.iterdir()}
        for name in names:
            with self.subTest(name=name), self.assertRaises(FileExistsError):
                self.create(name)
        self.assertEqual({p.name for p in self.root.iterdir()}, names)
        self.assertEqual(list((self.root / "empty").iterdir()), [])
        self.assertEqual((self.root / "registered/model.json").read_bytes(), b"old registration")
        self.assertEqual((self.root / "draft/model.draft.json").read_bytes(), b"old draft")
        self.assertEqual((self.root / "file").read_bytes(), b"file")
        self.assertEqual(os.readlink(self.root / "link"), "empty")
        self.assertEqual(os.readlink(self.root / "dangling"), "absent")

    def test_empty_directory_created_at_publication_wins(self):
        target = self.root / "new_model"

        def reserve(path, value):
            write_json(path, value)
            if path.name == "model.draft.json":
                target.mkdir()

        with patch.object(scaffold, "write_json", reserve), self.assertRaises(FileExistsError):
            self.create()
        self.assertEqual(list(target.iterdir()), [])

    def test_two_builders_of_the_same_name_publish_one_whole_draft(self):
        ready = threading.Barrier(2, timeout=10)

        def synchronize(path, value):
            write_json(path, value)
            if path.name == "model.draft.json":
                ready.wait()

        def attempt(source):
            try:
                scaffold.initialize(registry.lookup(source), "shared", directory=self.root)
                return source
            except FileExistsError:
                return None

        with patch.object(scaffold, "write_json", synchronize), ThreadPoolExecutor(max_workers=2) as pool:
            winners = list(filter(None, pool.map(attempt, ("qwen3_tts", "qwen3_tts_17b"))))
        self.assertEqual(len(winners), 1)
        target = self.root / "shared"
        self.assertEqual(list(self.root.iterdir()), [target])
        self.assertIn("based on the " + winners[0] + " workflow", (target / "recipes/README.md").read_text())
        self.assertEqual(read_json(target / "model.draft.json")["id"], "shared")
        self.assertEqual(read_json(target / "recipes/recipe.json")["steps"],
                         read_json(registry.lookup(winners[0]).pack / "recipe.json")["steps"])

    def test_a_direct_path_cannot_start_an_inactive_muse_export(self):
        models = self.root / "Tools/Conversion/models"
        models.mkdir(parents=True)
        source = registry.lookup("muse_glimmer")
        draft = scaffold.initialize(source, "example", directory=models)
        recipe = draft / "recipes/recipe.json"
        link = self.root / "alias.json"
        link.symlink_to(recipe)
        snapshot = self.root / "snapshot"
        snapshot.mkdir()
        (snapshot / "example").write_bytes(b"synthetic")
        shutil.copytree(registry.ROOT / "Tools/MuseLab/Recipe", self.root / "Tools/MuseLab/Recipe")
        args = ["--set", f"python={sys.executable}", "--set", f"snapshot={snapshot}",
                "--work-dir", str(self.root / "work"), "--lock-dir", str(self.root / "unused")]
        with patch.object(cli, "ROOT", self.root), patch.object(cli, "run") as run, \
                contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            for target in (recipe, link):
                for action in ("plan", "run"):
                    with self.subTest(action=action, target=target):
                        self.assertEqual(cli.main([action, str(target), *args]), 1)
            run.assert_not_called()
            self.assertFalse((self.root / "work").exists())
            shutil.copyfile(source.pack / "model.json", recipe.parent / "model.json")
            shutil.copyfile(draft / "model.draft.json", draft / "model.json")
            self.assertEqual(cli.main(["run", str(recipe), *args]), 1)
            run.assert_not_called()
            (draft / "model.draft.json").unlink()
            self.assertEqual(cli.main(["plan", str(recipe), *args]), 0)
            self.assertEqual(cli.main(["run", str(recipe), *args]), 0)
            run.assert_called_once()

    def test_crash_during_creation_does_not_block_catalog_commands_or_a_retry(self):
        tool = self.root / "Tools/Conversion"
        for pattern in ("*.py", "core/*.py", "components/*.py", "families/qwen3_tts/*.py",
                        "adapters/qwen3_tts/*.py", "tests/test_qwen3_tts*.py", "models/qwen3_tts/model.json",
                        "recipes/qwen3_tts/*", "schemas/*.json", "templates/*.in"):
            for path in registry.TOOL.glob(pattern):
                if path.is_file():
                    destination = tool / path.relative_to(registry.TOOL)
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copyfile(path, destination)
        model = tool / "models/qwen3_tts/model.json"
        registration = read_json(model)
        registration.pop("report", None)
        write_json(model, registration)
        env = {k: v for k, v in os.environ.items() if k != "PYTHONPATH"}

        def call(*args, status=0):
            proc = subprocess.run([sys.executable, "-B", "-m", "Tools.Conversion", *args],
                                  cwd=self.root, env=env, capture_output=True, text=True)
            self.assertEqual(proc.returncode, status, proc.stderr)
            return proc.stdout

        call("catalog")
        original = call("list", "--json")
        self.assertEqual([m["id"] for m in json.loads(original)], ["qwen3_tts"])
        init = ("init", "--model", "example", "--from", "qwen3_tts")
        code = """
import os
from Tools.Conversion.core import scaffold
from Tools.Conversion.__main__ import main
save = scaffold.write_json
def crash(path, data):
    save(path, data)
    os._exit(79)
scaffold.write_json = crash
main()
"""
        process = subprocess.run([sys.executable, "-B", "-c", code, *init], cwd=self.root, env=env)
        self.assertEqual(process.returncode, 79)
        self.assertEqual(call("list", "--json"), original)
        self.assertEqual(call("search", "qwen", "--json"), original)
        call("validate")
        call("catalog")
        call("validate")
        self.assertFalse((tool / "models/example").exists())
        remains = [p for p in (tool / "models").iterdir() if p.name.startswith(".init-")]
        self.assertEqual(len(remains), 1)
        saved = {p: p.read_bytes() for p in remains[0].rglob("*") if p.is_file()}
        self.assertTrue(saved)
        call(*init)
        self.assertEqual(call("list", "--json"), original)
        call("show", "--model", "example", status=1)
        self.assertEqual(saved, {p: p.read_bytes() for p in saved})
        model.write_bytes(b"{")
        call("list", status=1)
        call("validate", status=1)
