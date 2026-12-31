import contextlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

from Tools.Conversion import __main__ as cli
from Tools.Conversion.core import catalog, registry, scheduler
from Tools.Conversion.core.pipeline import Workflow, bind, external_variables
from Tools.Conversion.core.scaffold import initialize
from Tools.Conversion.recipe import load_recipe
from Tools.Conversion.storage import PipelineError, read_json


class FrameworkTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()

    def command(self, *args):
        with contextlib.redirect_stdout(io.StringIO()) as out, contextlib.redirect_stderr(io.StringIO()) as err:
            status = cli.main(list(args))
        self.assertEqual(status, 0, err.getvalue())
        return out.getvalue()

    def test_directory_search_and_specific_workflow_help(self):
        rows = json.loads(self.command("search", "--architecture", "qwen3_tts", "--task", "speech", "--json"))
        self.assertEqual({row["id"] for row in rows}, {"qwen3_tts", "qwen3_tts_17b"})
        result = json.loads(self.command("show", "--model", "gemma4_31b"))
        profiles = {v["id"]: v for v in result["variants"]}
        self.assertEqual(profiles["reference"]["exports"], [])
        self.assertIn("layers", profiles["8bit"]["inputs"])
        self.assertEqual(profiles["8bit"]["exports"], ["export"])
        self.assertEqual(profiles["fp16"]["verification"], [])
        self.assertIn("02", result["guides"])
        self.assertTrue((registry.ROOT / result["readme"]).is_file())

    def test_all_registered_commands_resolve_to_the_original_workflow(self):
        for model in registry.registered():
            for variant in model.variants:
                with self.subTest(model=model.id, variant=variant.id):
                    selection = Workflow(model, variant)
                    params = external_variables(read_json(selection.path))
                    values = {key: str(self.root / key) for key in params}
                    bindings = selection.bindings(self.root)
                    bindings.write_text(json.dumps(values))
                    lock = self.root / "heavy_lock"
                    args = cli.arguments(["run", "--model", model.id, "--variant", variant.id,
                                          "--workspace", str(self.root), "--lock-dir", str(lock)])
                    recipe, work, actual = cli.resolve(args)
                    self.assertEqual(actual, lock)
                    self.assertEqual(work, selection.work(self.root))
                    self.assertEqual(recipe, load_recipe(selection.path, values, registry.ROOT))
                    old = cli.arguments(["run", str(selection.path), "--work-dir", str(work),
                                         "--bindings", str(bindings), "--lock-dir", str(lock)])
                    self.assertEqual(cli.resolve(old), (recipe, work, actual))

    def test_bad_selectors_and_tampered_bindings_fail_before_start(self):
        with patch.object(cli, "run") as start, contextlib.redirect_stderr(io.StringIO()):
            for args in (["--model", "../other"], ["--model", "teleocr", "--variant", "unknown"],
                         ["--model", "qwen_image21_mobile", "--precision", "w4"],
                         ["--model", "gemma4_31b", "--variant", "fp16", "--set", "adapters=/other"],
                         ["--model", "jev27b", "--set", "verfy=/wrong"]):
                self.assertEqual(cli.main(["run", "--workspace", str(self.root), *args]), 1)
            start.assert_not_called()
        self.assertEqual(registry.lookup("gemma4_31b").choose(precision="fp16").file, "recipe-fp16.json")
        model = registry.lookup("qwen3_06b")
        bindings = self.root / "bindings.json"
        bindings.write_text('{"adapters": "unexpected"}')
        with self.assertRaisesRegex(PipelineError, "constants"):
            bind(Workflow(model, model.select()), self.root, self.root / "lock", bindings, {})

    def test_index_and_readme_are_reproducible_and_checked_for_drift(self):
        records = catalog.inventory()
        catalog.sync(records, check=True)
        catalog.sync(records, check=False, directory=self.root)
        for name, expected in catalog.render(records).items():
            path = self.root / name
            self.assertEqual(path.read_bytes(), expected)
            self.assertNotIn(str(registry.ROOT).encode(), expected)
            path.write_text("stale")
            with self.assertRaisesRegex(PipelineError, "Stale"):
                catalog.sync(records, check=True, directory=self.root)
            path.write_bytes(expected)
        catalog.sync(records, check=True, directory=self.root)
        with self.assertRaisesRegex(PipelineError, "guide"):
            catalog.verify_guides(records, self.root)

    def test_affected_tests_follow_shared_adapter_and_fall_back_to_all_on_unknown_changes(self):
        models = list(registry.registered())
        selected = scheduler.affected(models, {registry.TOOL / "adapters/qwen3_tts/source.py"})
        self.assertEqual({m.id for m in selected}, {"qwen3_tts", "qwen3_tts_17b"})
        plans = scheduler.test_commands(models, selected)
        modules = [arg for _, cmd in plans for arg in cmd]
        self.assertEqual(modules.count("test_qwen3_tts"), 1)
        self.assertIn("test_pipeline", modules)
        self.assertNotIn("test_teleocr", modules)
        for file in ("core/cache.py", "components/tokenizer.py", "unclassified.py"):
            self.assertEqual(scheduler.affected(models, {registry.TOOL / file}), models)
        self.assertEqual(scheduler.test_commands(models, []), [])

    def test_shared_pin_and_converter_changes_select_the_dependent_suites(self):
        models = list(registry.registered())
        selected = scheduler.affected(models, {registry.TOOL / "adapters/pinned.py"})
        self.assertLessEqual({"qwen3_06b", "chronos2", "embeddinggemma2", "gemma4_31b", "jev27b"},
                             {m.id for m in selected})
        commands = scheduler.test_commands(models, [registry.lookup("gemma4_31b")])
        exports = [cmd for _, cmd in commands if "export_gemma4_31b_model" in cmd]
        self.assertEqual(len(exports), 1)
        self.assertTrue(exports[0][0].endswith("upstream-gemma4-31b/coreai-models/.venv/bin/python"))
        self.assertIn("test_gemma4_31b_layers", exports[0])
        self.assertLessEqual({p.stem for p in (registry.TOOL / "tests").glob("export_*.py")}, set(exports[0]))

    def test_registered_alternate_inputs_still_match_the_explicit_recipe(self):
        values = dict(snapshot="/example/snapshot", upstream="/example/exporter",
                      fixture="/different/inputs.json", criteria="/different/gates.json")
        model = registry.lookup("qwen3_06b")
        workflow = Workflow(model, model.select())
        resolved = bind(workflow, self.root, self.root / "lock", None, values)
        self.assertEqual(resolved, load_recipe(workflow.path, values, registry.ROOT))
        with self.assertRaisesRegex(PipelineError, "separate bindings"), patch.object(cli, "run") as runner:
            cli.dispatch(cli.arguments(["setup", "--model", "jev27b", "--variant", "last-token",
                                       "--workspace", str(self.root)]))
        runner.assert_not_called()
        self.assertFalse(list(self.root.iterdir()))

    def test_a_shared_file_selects_different_pinned_interpreters(self):
        models = list(registry.registered())
        selected = scheduler.affected(models, {registry.TOOL / "adapters/pinned.py"})
        commands = scheduler.test_commands(models, selected, self.root)
        def interpreters(module):
            return [Path(cmd[0]).relative_to(self.root).as_posix() for _, cmd in commands if module in cmd]
        self.assertEqual(interpreters("test_chronos2_wrapper"), ["chronos2/.venv/bin/python"])
        self.assertEqual(interpreters("test_jev27b_merge"), ["jev27b/.venv/bin/python"])
        self.assertEqual(interpreters("test_jev27b_backbone"), ["upstream-jev27b/coreai-models/.venv/bin/python"])
        with patch("subprocess.run") as run, contextlib.redirect_stdout(io.StringIO()), self.assertRaises(PipelineError):
            scheduler.run_tests(models, selected, False, self.root)
        run.assert_not_called()

    def test_skipped_and_empty_test_runs_return_nonzero(self):
        worker = self.root / "test_sample.py"
        command = [sys.executable, "-B", "-m", "Tools.Conversion.core.suite", "test_sample"]
        for code, outcome in (("raise unittest.SkipTest('missing converter')", 1),
                              ("class Suite(unittest.TestCase):\n    @unittest.skip('missing converter')\n    def test_record(self): pass", 1),
                              ("", 1), ("class Suite(unittest.TestCase):\n    def test_record(self): pass", 0)):
            worker.write_text("import unittest\n" + code)
            result = subprocess.run(command, cwd=self.root, capture_output=True,
                                    env=dict(os.environ, PYTHONPATH=str(registry.ROOT)))
            self.assertEqual(result.returncode, outcome, result.stderr)

    def test_a_draft_is_exclusive_and_has_no_source_identity_or_quality_claim(self):
        original = registry.lookup("qwen3_tts")
        target = initialize(original, "new_tts", directory=self.root)
        draft = read_json(target / "model.draft.json")
        self.assertNotIn("report", draft)
        self.assertIsNone(read_json(target / "recipes/model.json")["revision"])
        self.assertEqual(draft["family"], original.family)
        self.assertFalse((target / "model.json").exists())
        for name in ("", "bad/target", "../escape", "/tmp/outside", "name-with-dashes"):
            with self.assertRaises(PipelineError):
                initialize(original, name, directory=self.root)
        with self.assertRaises(FileExistsError):
            initialize(original, "new_tts", directory=self.root)
        self.assertEqual(read_json(target / "model.draft.json"), draft)

    def test_validate_does_not_require_the_converter_or_numpy(self):
        python = "/usr/bin/python3" if sys.platform == "darwin" else sys.executable
        subprocess.run([python, "-B", "-S", "-m", "Tools.Conversion", "validate"], cwd=registry.ROOT,
                       stdout=subprocess.PIPE, check=True, env={k: v for k, v in os.environ.items() if k != "PYTHONPATH"})

    def test_pack_sources_and_synthetic_fixtures_survive_a_git_checkout_without_weights(self):
        tool = self.root / "Tools/Conversion"
        pack = tool / "models/example/recipes"
        (pack / "fixtures").mkdir(parents=True)
        shutil.copyfile(registry.ROOT / ".gitignore", self.root / ".gitignore")
        shutil.copyfile(registry.TOOL / ".gitignore", tool / ".gitignore")
        for file in ["worker.py", "fixtures/tokens.json", "weights.safetensors", "fixtures/weights.safetensors"]:
            (pack / file).write_text("synthetic")
        subprocess.run(["git", "init", "-q"], cwd=self.root, check=True)
        names = subprocess.check_output(["git", "ls-files", "--others", "--exclude-standard"],
                                        cwd=self.root, text=True).splitlines()
        self.assertIn("Tools/Conversion/models/example/recipes/worker.py", names)
        self.assertIn("Tools/Conversion/models/example/recipes/fixtures/tokens.json", names)
        self.assertFalse(any("weights" in name for name in names))

    def test_synthetic_model_joins_the_cli_without_an_engine_edit(self):
        package = self.root / "Tools/Conversion"
        prefix = [sys.executable, "-B", "-m", "Tools.Conversion"]
        shutil.copytree(registry.TOOL, package, ignore=shutil.ignore_patterns("__pycache__", ".venv", "generated"))
        def call(*args, expected=0):
            result = subprocess.run([*prefix, *args], cwd=self.root, text=True, capture_output=True,
                                    env={k: v for k, v in os.environ.items() if k != "PYTHONPATH"})
            self.assertEqual(result.returncode, expected, result.stderr)
            return result
        def invoke(action):
            return call(action, "--model", "example", "--workspace", str(workspace))
        call("init", "--model", "example", "--from", "qwen3_tts")
        call("show", "--model", "example", expected=1)
        model = package / "models/example"
        draft = model / "model.draft.json"
        draft.rename(model / "model.json")
        pack = model / "recipes"
        (pack / "model.json").write_text(json.dumps({"model_id": "testing/example", "revision": "a" * 40}))
        script = pack / "worker.py"
        script.write_text("import sys\nfrom pathlib import Path\nPath(sys.argv[1], 'result').write_text('pass')")
        step = {"id": "prepare", "role": "prepare", "inputs": ["$recipe_dir/worker.py"],
                "command": ["$python", "$recipe_dir/worker.py", "$out"], "outputs": ["result"]}
        (pack / "recipe.json").write_text(json.dumps({"name": "example", "version": 1, "steps": [step]}))
        workspace = self.root / "workspace"
        workspace.mkdir()
        (workspace / "example.paths.json").write_text(json.dumps({"python": sys.executable}))
        self.assertEqual(json.loads(invoke("plan").stdout)["recipe"], "example")
        self.assertFalse((workspace / "work").exists())
        self.assertIn("executing", invoke("run").stdout)
        self.assertIn("reused", invoke("run").stdout)
        self.assertFalse((workspace / "work/qwen3_tts").exists())
