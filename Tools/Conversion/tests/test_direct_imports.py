import contextlib
import io
import json
import os
from pathlib import Path
import py_compile
import subprocess
import sys
import tempfile
import unittest
import venv

from Tools.Conversion import runner
from Tools.Conversion.recipe import load_recipe, preflight
from Tools.Conversion.storage import PipelineError, read_json


class DirectImportTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.pack = self.root / "Tools/Conversion/models/sample/recipes"
        self.pack.mkdir(parents=True)
        (self.pack.parent / "model.json").write_text("{}")
        self.worker = self.pack / "worker.py"
        self.helper = self.pack / "helper.py"
        self.helper.write_text("VALUE = 1\n")
        self.write_worker("from helper import VALUE")
        self.path = self.pack / "recipe.json"
        self.work = self.root / "work"
        self.stage = {
            "id": "convert", "role": "export",
            "command": [sys.executable, "$recipe_dir/worker.py", "$out"],
            "inputs": ["$recipe_dir/worker.py"], "outputs": ["value"],
        }
        self.data = {"name": "demo", "version": 1, "steps": [self.stage]}

    def write_worker(self, source, value="VALUE"):
        self.worker.write_text(
            source + "\nimport sys\nfrom pathlib import Path\n"
            + f"Path(sys.argv[1], 'value').write_text(str({value}))\n"
        )

    def recipe(self):
        self.path.write_text(json.dumps(self.data))
        return load_recipe(self.path, {}, self.root)

    def execute(self):
        with contextlib.redirect_stdout(io.StringIO()):
            report = read_json(runner.run(self.recipe(), self.work))
        row = report["stages"][-1]
        return row["status"], (Path(row["artifacts"]) / "value").read_text()

    def test_direct_import_recomputes_on_a_same_size_same_timestamp_edit(self):
        bytecode = Path(py_compile.compile(str(self.helper), doraise=True))
        previous = bytecode.read_bytes()
        self.assertEqual(self.execute(), ("executed", "1"))
        self.assertEqual(self.execute(), ("reused", "1"))
        stat = self.helper.stat()
        self.helper.write_text("VALUE = 2\n")
        os.utime(self.helper, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        self.assertEqual(self.execute(), ("executed", "2"))
        self.assertEqual(self.execute(), ("reused", "2"))
        self.assertEqual(bytecode.read_bytes(), previous)

    def test_imports_keep_the_entry_directory_across_packages_and_cycles(self):
        package = self.pack / "helpers"
        package.mkdir()
        init = package / "__init__.py"
        init.write_text("from . import inner\nOFFSET = 1\n")
        (package / "inner.py").write_text("import helpers\nfrom helper import VALUE\n")
        (package / "helper.py").write_text("VALUE = 999\n")
        self.write_worker("import helpers.inner as child\nfrom helpers import OFFSET", "child.VALUE + OFFSET")
        self.assertEqual(self.execute(), ("executed", "2"))
        (package / "helper.py").write_text("VALUE = 4\n")
        (self.pack / "unused.py").write_text("raise RuntimeError\n")
        self.assertEqual(self.execute(), ("reused", "2"))
        self.helper.write_text("VALUE = 5\n")
        self.assertEqual(self.execute(), ("executed", "6"))
        init.write_text("from . import inner\nOFFSET = 2\n")
        self.assertEqual(self.execute(), ("executed", "7"))

    def test_a_missing_transitive_dependency_stops_before_any_worker(self):
        first = self.pack / "first.py"
        first.write_text("from pathlib import Path\nPath('value').write_text('first')\n")
        self.data["steps"].insert(0, dict(self.stage, id="first", command=[sys.executable, str(first)],
                                           inputs=[str(first)]))
        self.stage["depends"] = ["first"]
        self.helper.write_text("from absent_conversion_helper import VALUE\n")
        with self.assertRaisesRegex(PipelineError, "absent_conversion_helper"):
            self.execute()
        self.assertFalse(self.work.exists())

    def test_missing_sibling_cannot_reuse_a_previous_success(self):
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.unlink()
        with self.assertRaisesRegex(PipelineError, "helper"):
            preflight(self.recipe())
        self.stage["inputs"].append("$recipe_dir/helper.py")
        with self.assertRaises(PipelineError):
            preflight(self.recipe())

    def test_an_ordinary_local_import_takes_precedence_over_a_standard_library_module(self):
        local = self.pack / "colorsys.py"
        self.write_worker("import colorsys as c", "getattr(c, 'VALUE', 0)")
        self.assertEqual(self.execute(), ("executed", "0"))
        local.write_text("VALUE = 4\n")
        self.assertEqual(self.execute(), ("executed", "4"))
        local.write_text("VALUE = 7\n")
        self.assertEqual(self.execute(), ("executed", "7"))

    def test_installed_dependencies_are_checked_in_the_selected_environment_without_importing_them(self):
        env = self.root / "venv"
        venv.create(env, with_pip=False)
        site = next((env / "lib").glob("python*/site-packages"))
        marker = self.root / "imported"
        self.stage["command"][0] = str(env / "bin/python")
        self.data["python"] = self.stage["command"][0]
        external = site / "fixture_convert_lib.py"
        external.write_text(f"from pathlib import Path\nPath({str(marker)!r}).touch()\nVALUE=5\n")
        self.write_worker("from fixture_convert_lib import VALUE")
        preflight(self.recipe())
        self.assertFalse(marker.exists())
        self.assertEqual(self.execute(), ("executed", "5"))
        self.assertTrue(marker.is_file())
        local = self.pack / "fixture_convert_lib.py"
        local.write_text("VALUE=6\n")
        self.assertEqual(self.execute(), ("executed", "6"))
        self.assertEqual(self.execute(), ("reused", "6"))
        local.unlink()
        external.unlink()
        with self.assertRaisesRegex(PipelineError, "fixture_convert_lib"):
            preflight(self.recipe())

    def test_explicit_and_implicit_inputs_agree_and_edits_during_execution_are_not_cached(self):
        self.stage["inputs"].append("$recipe_dir/helper.py")
        self.assertEqual(self.execute(), ("executed", "1"))
        self.assertEqual(self.execute(), ("reused", "1"))
        self.stage["inputs"].pop()
        self.write_worker("import helper\nfrom pathlib import Path\nPath(helper.__file__).write_text('VALUE = 4')",
                          "helper.VALUE")
        with self.assertRaisesRegex(PipelineError, "changed during execution"):
            self.execute()
        self.write_worker("import helper", "helper.VALUE")
        self.assertEqual(self.execute(), ("executed", "4"))

    def test_a_dynamic_sibling_import_disables_reuse(self):
        self.helper.write_text("from importlib import import_module as get\nVALUE = get('leaf').VALUE\n")
        (self.pack / "leaf.py").write_text("VALUE = 10")
        self.assertEqual(self.execute(), ("executed", "10"))
        self.assertEqual(self.execute(), ("executed", "10"))
        (self.pack / "leaf.py").write_text("VALUE = 20")
        self.assertEqual(self.execute(), ("executed", "20"))

    def test_the_parent_directory_can_be_reached_by_an_alias(self):
        alias = self.root / "alias"
        alias.symlink_to(self.pack, target_is_directory=True)
        self.stage["command"][1] = str(alias / "worker.py")
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.write_text("VALUE = 8")
        self.assertEqual(self.execute(), ("executed", "8"))

    def test_relative_entry_uses_its_working_directory_and_does_not_follow_links(self):
        self.stage.update(command=[sys.executable, "worker.py", "$out"], cwd="$recipe_dir")
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.write_text("VALUE = 8\n")
        self.assertEqual(self.execute(), ("executed", "8"))
        self.helper.unlink()
        self.helper.symlink_to(self.worker)
        with self.assertRaises(PipelineError):
            preflight(self.recipe())

    def test_an_undeclared_interpreter_with_installed_code_never_reuses_a_result(self):
        env = self.root / "venv"
        venv.create(env, with_pip=False)
        self.stage["command"][0] = str(env / "bin/python")
        external = next((env / "lib").glob("python*/site-packages")) / "external_value.py"
        external.write_text("VALUE = 1")
        self.write_worker("from external_value import VALUE")
        self.assertEqual(self.execute(), ("executed", "1"))
        external.write_text("VALUE = 2")
        self.assertEqual(self.execute(), ("executed", "2"))

    def test_preflight_inspects_local_modules_without_executing_them(self):
        marker = self.root / "marker"
        self.helper.write_text(f"from pathlib import Path\nPath({str(marker)!r}).touch()\nVALUE = 3")
        preflight(self.recipe())
        self.assertFalse(marker.exists())
        self.assertEqual(self.execute(), ("executed", "3"))
        self.assertTrue(marker.is_file())

    def test_script_and_helper_in_the_same_folder_are_distinct_from_an_unrelated_package(self):
        package = self.pack / "helper"
        package.mkdir()
        (package / "__init__.py").write_text("from .leaf import VALUE")
        leaf = package / "leaf.py"
        leaf.write_text("VALUE = 7")
        self.assertEqual(self.execute(), ("executed", "7"))
        self.helper.write_text("VALUE = 9")
        self.assertEqual(self.execute(), ("reused", "7"))
        leaf.unlink()
        with self.assertRaisesRegex(PipelineError, "helper.leaf"):
            preflight(self.recipe())

    def test_plan_and_reuse_follow_the_package_export_and_a_named_submodule(self):
        package = self.pack / "bundle"
        package.mkdir()
        (package / "__init__.py").write_text("OFFSET = 9")
        part = package / "part.py"
        part.write_text("from helper import VALUE")
        self.write_worker("from bundle import part, OFFSET", "part.VALUE + OFFSET")
        self.recipe()
        command = [sys.executable, "-B", "-m", "Tools.Conversion", "plan", str(self.path)]
        plan = json.loads(subprocess.check_output(command, cwd=Path(__file__).parents[3]))
        inputs = set(plan["stages"][0]["resolved_inputs"])
        self.assertLessEqual({str(self.worker), str(self.helper), str(part), str(package / "__init__.py")}, inputs)
        self.assertEqual(self.execute(), ("executed", "10"))
        self.helper.write_text("VALUE = 2")
        self.assertEqual(self.execute(), ("executed", "11"))
        part.unlink()
        with self.assertRaisesRegex(PipelineError, "bundle.part"):
            preflight(self.recipe())

    def test_failed_verification_after_a_helper_change_is_not_cached(self):
        self.stage.update(role="verify", checks=[{"file": "value", "key": [], "equals": 1}])
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.write_text("VALUE = 0")
        for _ in range(2):
            with self.assertRaises(PipelineError):
                self.execute()
        self.assertEqual(len(list((self.work / "index").glob("*.json"))), 1)
        self.helper.write_text("VALUE = 1\n")
        self.assertEqual(self.execute(), ("reused", "1"))

    def test_optional_import_may_be_absent_but_changes_when_a_local_file_appears(self):
        self.write_worker("try:\n    from optional_helper import VALUE\nexcept ImportError:\n    VALUE = 5")
        self.assertEqual(self.execute(), ("executed", "5"))
        (self.pack / "optional_helper.py").write_text("VALUE = 6\n")
        self.assertEqual(self.execute(), ("executed", "6"))

    def test_namespace_packages_and_search_path_changes_do_not_claim_a_complete_graph(self):
        package = self.pack / "namespace_example"
        package.mkdir()
        leaf = package / "part.py"
        leaf.write_text("VALUE = 10")
        self.write_worker("from namespace_example.part import VALUE")
        self.assertEqual(self.execute(), ("executed", "10"))
        self.assertEqual(self.execute(), ("executed", "10"))
        extra = self.pack / "extra"
        extra.mkdir()
        (extra / "helper.py").write_text("VALUE = 11")
        self.write_worker("import sys\nsys.path.insert(0, " + repr(str(extra)) + ")\nfrom helper import VALUE")
        self.assertEqual(self.execute(), ("executed", "11"))
        (extra / "helper.py").write_text("VALUE = 12")
        self.assertEqual(self.execute(), ("executed", "12"))

    def test_explicit_recipe_elsewhere_tracks_the_script_directory(self):
        self.worker = self.root / "reference.py"
        self.helper = self.root / "helper.py"
        self.helper.write_text("VALUE=1")
        self.write_worker("from helper import VALUE")
        self.stage.update(command=[sys.executable, "$repo/reference.py", "$out"], inputs=["$repo/reference.py"])
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.write_text("VALUE=2")
        self.assertEqual(self.execute(), ("executed", "2"))

    def installed(self):
        env = self.root / "env"
        venv.create(env, with_pip=False)
        self.data["python"] = self.stage["command"][0] = str(env / "bin/python")
        return next((env / "lib").glob("python*/site-packages"))

    def test_dotted_external_target_is_checked_without_importing_its_parent(self):
        package = self.installed() / "example_source"
        package.mkdir()
        (package / "__init__.py").write_text("raise AssertionError('imported during preflight')")
        target = package / "export.py"
        target.write_text("VALUE = 4")
        self.write_worker("import runpy\nVALUE = runpy.run_module('example_source.export')['VALUE']")
        preflight(self.recipe())
        target.unlink()
        with self.assertRaisesRegex(PipelineError, "example_source.export"):
            preflight(self.recipe())

    def test_an_installed_package_can_import_an_adjacent_helper(self):
        package = self.installed() / "example_suite"
        package.mkdir()
        (package / "__init__.py").write_text("from .bridge import VALUE")
        (package / "bridge.py").write_text("from helper import VALUE")
        self.write_worker("from example_suite import VALUE")
        self.assertEqual(self.execute(), ("executed", "1"))
        (self.pack / "unused.py").write_text("x = 7")
        self.assertEqual(self.execute(), ("reused", "1"))
        self.helper.write_text("VALUE = 2")
        self.assertEqual(self.execute(), ("executed", "2"))
        self.helper.unlink()
        with self.assertRaisesRegex(PipelineError, "helper"):
            preflight(self.recipe())

    def test_an_installed_submodule_can_also_load_a_sibling(self):
        package = self.installed() / "example_suite"
        package.mkdir()
        (package / "__init__.py").write_text("")
        (package / "bridge.py").write_text("from helper import VALUE")
        self.write_worker("from example_suite import bridge", "bridge.VALUE")
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.write_text("VALUE = 3")
        self.assertEqual(self.execute(), ("executed", "3"))

    def test_inherited_site_packages_are_available_but_not_fingerprinted(self):
        site = self.installed()
        base = self.root / "base"
        parent_site = base / "lib" / site.parent.name / "site-packages"
        parent_site.mkdir(parents=True)
        (parent_site / "inherited_lib.py").write_text("raise AssertionError")
        (self.root / "env/pyvenv.cfg").write_text(f"home = {base}/bin\ninclude-system-site-packages = true\n")
        self.write_worker("from inherited_lib import VALUE")
        inspected = preflight(self.recipe())
        self.assertFalse(inspected["convert"].complete)

    def test_optional_import_in_an_exception_tuple_can_be_missing(self):
        self.write_worker("try:\n    import absent_choice\nexcept (OSError, ImportError):\n    from helper import VALUE")
        self.assertEqual(self.execute(), ("executed", "1"))

    def test_alias_search_path_changes_prevent_reuse_and_allow_explicit_inputs(self):
        extra = self.pack / "extra"
        extra.mkdir()
        replacement = extra / "helper.py"
        replacement.write_text("VALUE = 2")
        self.write_worker("import sys as runtime\nruntime.path.insert(0, " + repr(str(extra)) + ")\n"
                          "from helper import VALUE")
        self.assertEqual(self.execute(), ("executed", "2"))
        self.assertEqual(self.execute(), ("executed", "2"))
        self.helper.unlink()
        self.stage["cache"] = False
        self.stage["inputs"].append("$recipe_dir/extra")
        replacement.write_text("VALUE = 3")
        self.assertEqual(self.execute(), ("executed", "3"))

    def test_a_defined_package_attribute_wins_over_an_unimported_module(self):
        package = self.pack / "config"
        package.mkdir()
        (package / "__init__.py").write_text("VALUE = 4")
        other = package / "VALUE.py"
        other.write_text("raise AssertionError")
        self.write_worker("from config import VALUE")
        self.assertEqual(self.execute(), ("executed", "4"))
        other.write_text("raise RuntimeError")
        self.assertEqual(self.execute(), ("reused", "4"))

    def test_ignore_environment_flag_does_not_hide_same_timestamp_edits(self):
        self.stage["command"].insert(1, "-E")
        py_compile.compile(str(self.helper), doraise=True)
        stat = self.helper.stat()
        self.assertEqual(self.execute(), ("executed", "1"))
        self.helper.write_text("VALUE = 9\n")
        os.utime(self.helper, ns=(stat.st_atime_ns, stat.st_mtime_ns))
        self.assertEqual(self.execute(), ("executed", "9"))
