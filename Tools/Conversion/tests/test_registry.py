import copy
import json
from pathlib import Path
import tempfile
import unittest

from Tools.Conversion import local
from Tools.Conversion.core.registry import TOOL, lookup, registered, registration
from Tools.Conversion.storage import PipelineError


class RegistryTests(unittest.TestCase):
    def test_every_existing_workflow_is_reachable_by_the_exact_path(self):
        expected = set()
        for path in (TOOL / "recipes").glob("*/*.json"):
            data = json.loads(path.read_text())
            if isinstance(data, dict) and {"version", "name", "steps"} <= data.keys():
                expected.add(path)
        paths = set()
        for model in registered():
            for variant in model.variants:
                resolved = local.recipe_path(model.id, variant.id)
                self.assertEqual(local.selection(resolved), (model, variant))
                if resolved.is_relative_to(TOOL / "recipes"):
                    paths.add(resolved)
        self.assertEqual(paths, expected)
        self.assertIn(TOOL / "recipes/jev27b/last-token.json", paths)
        self.assertEqual(local.recipe_path("gemma4_31b", "8bit").name, "recipe-8bit.json")
        self.assertEqual(local.recipe_path("gemma4_31b").name, "recipe.json")

    def test_muse_exports_are_uncached_locked_and_keep_the_original_snapshot(self):
        model = lookup("muse_glimmer")
        model.plugin.check_pack(model.pack)
        self.assertEqual({v.id for v in model.variants}, {"mixed", "int8", "fp16"})
        for v in model.variants:
            step = json.loads(model.path(v).read_text())["steps"][0]
            self.assertIn(v.id, step["command"])
            self.assertIn("$scratch", step["command"])
            self.assertTrue(step["heavy"])
            self.assertFalse(step["cache"])

    def test_bad_registrations_cannot_select_another_recipe_or_plugin(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp).resolve() / "qwen3_tts"
            root.mkdir()
            data = json.loads((TOOL / "models/qwen3_tts/model.json").read_text())
            path = root / "model.json"
            for mutation in (
                lambda x: x.update(version=True),
                lambda x: x.update(id="other"),
                lambda x: x.update(family="../qwen3"),
                lambda x: x.update(family="unknown_plugin"),
                lambda x: x.update(default="missing"),
                lambda x: x.update(typo="unknown"),
                lambda x: x["variants"][0].update(file="../recipe.json"),
                lambda x: x["variants"].append(dict(x["variants"][0], file="duplicate.json")),
                lambda x: x["variants"].append(dict(x["variants"][0], id="other")),
            ):
                candidate = copy.deepcopy(data)
                mutation(candidate)
                path.write_text(json.dumps(candidate))
                with self.subTest(data=candidate), self.assertRaises(PipelineError):
                    registration(path)
            path.write_text('{"id": "a", "id": "b"}')
            with self.assertRaises(ValueError):
                registration(path)

    def test_legacy_aliases_do_not_change_the_precision_contract(self):
        with self.assertRaises(PipelineError):
            lookup("qwen3_tts").select("fp16_safe")
        self.assertEqual(local.recipe_path("qwen3_tts", "fp16_safe"), local.recipe_path("qwen3_tts", "fp32"))
        self.assertEqual(lookup("qwen3_tts").plugin, lookup("qwen3_tts_17b").plugin)
        self.assertNotEqual(lookup("qwen3_tts").pack, lookup("qwen3_tts_17b").pack)
