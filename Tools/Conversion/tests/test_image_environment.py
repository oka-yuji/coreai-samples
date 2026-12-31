import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

from Tools.Conversion import __main__ as cli
from Tools.Conversion.core import registry, scheduler
from Tools.Conversion.families.qwen_image21 import plugin
from Tools.Conversion.storage import PipelineError


class ImageEnvironmentTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.models = list(registry.registered())
        self.base = registry.lookup("qwen_image21")
        self.mobile = registry.lookup("qwen_image21_mobile")

    def install(self, model):
        path = self.root / model.id / ".venv/bin/python"
        path.parent.mkdir(parents=True)
        path.symlink_to(sys.executable)
        return path

    def image_commands(self, selected):
        return [cmd for _, cmd in scheduler.test_commands(self.models, selected, self.root)
                if "test_image_mobile_pack" in cmd]

    def test_mobile_setup_can_run_the_image_tests_and_the_plan_names_the_same_interpreter(self):
        python = self.install(self.mobile)
        args = ["test", "--model", self.mobile.id, "--workspace", str(self.root)]
        with patch.object(scheduler.subprocess, "run") as run:
            with contextlib.redirect_stdout(io.StringIO()) as plan:
                self.assertEqual(cli.main([*args, "--dry-run"]), 0)
            run.assert_not_called()
            self.assertIn(str(python), plan.getvalue())
            with contextlib.redirect_stdout(io.StringIO()):
                self.assertEqual(cli.main(args), 0)
            image = [c.args[0] for c in run.call_args_list if "test_image_mobile_pack" in c.args[0]]
            self.assertEqual(len(image), 1)
            self.assertEqual(image[0][0], str(python))

    def test_shared_and_mobile_selection_runs_the_image_suite_once_and_prefers_shared(self):
        mobile = self.install(self.mobile)
        selected = [self.base, self.mobile]
        self.assertEqual([cmd[0] for cmd in self.image_commands(selected)], [str(mobile)])
        shared = self.install(self.base)
        for group in ([self.mobile], selected, list(reversed(selected))):
            self.assertEqual([cmd[0] for cmd in self.image_commands(group)], [str(shared)])

    def test_missing_or_inconsistent_environments_stop_before_the_first_command(self):
        with patch.object(scheduler.subprocess, "run") as run, contextlib.redirect_stdout(io.StringIO()):
            with self.assertRaisesRegex(PipelineError, "Missing test interpreter"):
                scheduler.run_tests(self.models, [self.mobile], False, self.root)
            self.install(self.mobile)
            with self.assertRaisesRegex(PipelineError, "Missing test interpreter"):
                scheduler.run_tests(self.models, [self.base], False, self.root)
            with patch.object(plugin, "check_pack", side_effect=ValueError("different pins")):
                with self.assertRaisesRegex(ValueError, "different pins"):
                    scheduler.run_tests(self.models, [self.mobile], False, self.root)
            run.assert_not_called()
