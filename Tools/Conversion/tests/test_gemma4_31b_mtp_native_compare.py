import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import signal
import sys
import threading
import unittest
from unittest import mock

try:
    import numpy as np
    import safetensors
    import torch
except ImportError:
    np = safetensors = torch = None

from Tools.Conversion.adapters.gemma4_31b import mtp, mtp_native_compare
from Tools.Conversion.adapters.pinned import sha256
from Tools.Conversion.storage import read_json, write_json
from Tools.Conversion.tests.test_gemma4_31b_mtp import FIXED, FIXTURE_RECORDS
from Tools.Conversion.tests.test_gemma4_31b_mtp_native import ARRAYS, NUMPY, ROWS, STEPS, Folder, toy_drafter
from Tools.Conversion.tests.test_gemma4_31b_native import (interrupt_when_waiting, kill_recorded, recorded,
                                                           recorded_numbers, vanished, watched_children)

DEPENDENCIES = np is not None and safetensors is not None and torch is not None
CONTRACT = Path(__file__).resolve().parents[2] / "LLMEvaluation/contract.json"
SCHEMA = "gemma4-31b-mtp-native-comparison/1"
VOCABULARY, HIDDEN = 301, 48
HELD = {"tensors": 49, "elements": 74372, "elements_by_dtype": {"torch.float16": 74372}, "quantized_layouts": 0}
INPUTS = {"input_ids": {"dtype": "int32", "shape": [1, 1]}, "hidden_states": {"dtype": "float16", "shape": [1, 1, 48]},
          "position_ids": {"dtype": "int32", "shape": [1, 1]},
          "k_sliding": {"dtype": "float16", "shape": [1, 1, 2, None, 16]},
          "v_sliding": {"dtype": "float16", "shape": [1, 1, 2, None, 16]},
          "k_full": {"dtype": "float16", "shape": [1, 1, 1, None, 32]},
          "v_full": {"dtype": "float16", "shape": [1, 1, 1, None, 32]}}
ASSETS = {"verification": ("verification.aimodel", "verify_step",
                           {"logits": {"dtype": "float16", "shape": [1, 1, 301]},
                            "post_projection": {"dtype": "float16", "shape": [1, 1, 48]}}),
          "distribution": ("distribution.aimodel", "draft_3", {"draft_tokens": {"dtype": "int32", "shape": [1, 3]}})}
GOOD = {"verification": {"problems": [], "checks": {"finite": True, "probability_error": True, "top1": True},
                         "verifier": None, "non_finite": 0, "max_probability_error": 0.0, "kl": 0.0,
                         "top1_match": True, "near_tie": False},
        "distribution": {"problems": [], "checks": {"sequence": True}, "verifier": None, "outcome": "match",
                         "first_difference": None}}


def softmax(values):
    wide = np.asarray(values, dtype=np.float64)
    wide = np.exp(wide - wide.max())
    return wide / wide.sum()


def distances(reference, observed):
    p, q = softmax(reference), softmax(np.asarray(observed, dtype="<f2").astype(np.float64))
    return float(np.abs(p - q).max()), float((p * (np.log(p) - np.log(q))).sum())


def logit_for(probability):
    return float(np.log(probability / (1 - probability) * 300))


def pair_for(gap, top=5.0):
    first = np.exp(top)
    return top, float(np.log((first * (1 - gap) - 299 * gap) / (1 + gap)))


FAKE = """#!PYTHON
import hashlib, json, os, subprocess, sys, time
from pathlib import Path
import numpy as np

plan = json.loads(Path(__file__).with_suffix(".json").read_text())
pairs = dict(zip(sys.argv[2::2], sys.argv[3::2]))
asset, number = Path(pairs["--model"]).name.split(".")[0], int(Path(pairs["--inputs"]).parent.name)
change = plan["changes"].get(f"{asset}/{number}", {})
with Path(plan["calls"]).open("a") as calls:
    calls.write(json.dumps(sys.argv[1:]) + "\\n")
Path(plan["calls"] + ".argv0").write_text(sys.argv[0])
if change.get("hang"):
    parent_file, child_file = change["hang"]
    Path(child_file).write_text(str(subprocess.Popen(["sleep", "600"]).pid))
    Path(parent_file).write_text(str(os.getpid()))
    time.sleep(600)
folder, inputs = Path(pairs["--inputs"]).parent, []
for entry in json.loads((folder / "inputs.json").read_text())["inputs"]:
    data = (folder / entry["file"]).read_bytes()
    inputs.append({"name": entry["name"], "dtype": entry["dtype"], "shape": entry["shape"], "bytes": len(data),
                   "sha256": hashlib.sha256(data).hexdigest()})
inputs = inputs[:len(inputs) - change.get("drop_inputs", 0)]
reference = Path(plan["reference"])
if asset == "verification":
    logits = np.fromfile(reference / "logits.bin", dtype="<f4").reshape(plan["rows"], plan["vocab"])[number].copy()
    for position, value in change.get("set", []):
        logits[position] = value
    if change.get("swap"):
        first, second = change["swap"]
        logits[[first, second]] = logits[[second, first]]
    for position in change.get("nan", []):
        logits[position] = np.nan
    for position in change.get("inf", []):
        logits[position] = np.inf
    outputs = {"logits": (logits.astype("<f2"), "float16", [1, 1, plan["vocab"]]),
               "post_projection": (np.zeros(plan["hidden"], dtype="<f2"), "float16", [1, 1, plan["hidden"]])}
else:
    tokens = np.fromfile(reference / "drafts.bin", dtype="<i4").reshape(plan["rows"], plan["steps"])[number].copy()
    for step, token in change.get("tokens", []):
        tokens[step] = token
    outputs = {"draft_tokens": (tokens.astype("<i4"), "int32", [1, plan["steps"]])}
output, entries = Path(pairs["--output"]), []
output.mkdir()
for name, (array, dtype, shape) in outputs.items():
    data = array.tobytes()
    entry = {"name": name, "dtype": dtype, "shape": shape, "bytes": len(data),
             "sha256": hashlib.sha256(data).hexdigest(), "file": name + ".bin"}
    if change.get("truncate") == name:
        data = data[:-1]
    if change.get("corrupt") == name:
        data = bytes([data[0] ^ 1]) + data[1:]
    if change.get("missing") != name:
        (output / (name + ".bin")).write_bytes(data)
    entry.update(change.get("output_entries", {}).get(name, {}))
    entries.append(entry)
if change.get("extra_output"):
    entries.append(dict(entries[0], name="extra", file="extra.bin"))
record = {"record": "function", "byte_order": "little", "main_hash": plan["main_hashes"][asset],
          "function": pairs["--function"], "inputs": inputs, "outputs": entries, "requested_compute": "automatic",
          "expect_frequent_reshapes": True, "cached": number > 0, "specialize_s": 2.5 if number == 0 else 0.0,
          "load_s": 0.25, "call_s": [0.5, 0.25, 0.125], "repeat_identical": True, "repeat_differing_calls": []}
record.update(change.get("record", {}))
for key in change.get("drop", []):
    record.pop(key)
(output / "function.json").write_text(json.dumps(record))
print(change.get("stdout", json.dumps(record)))
sys.exit(change.get("exit", 0))
"""


def edited(path, change):
    saved = Path(path).read_bytes()

    @contextlib.contextmanager
    def swapped():
        Path(path).write_bytes(change(saved))
        try:
            yield
        finally:
            Path(path).write_bytes(saved)

    return swapped()


def altered(keys, action):
    def change(data):
        record = found = json.loads(data)
        for key in keys:
            found = found[key]
        action(found)
        return json.dumps(record).encode()

    return change


def setting(keys, value):
    return altered(keys[:-1], lambda found: found.__setitem__(keys[-1], value))


def removing(keys, name):
    return altered(keys, lambda found: found.pop(name))


def dropping(keys):
    return altered(keys, lambda found: found.pop())


def appended(keys):
    return altered(keys, lambda found: found.append(dict(found[0])))


def flipped(data):
    return bytes([data[0] ^ 1]) + data[1:]


def shortened(data):
    return data[:-1]


def good(found, asset, row, output):
    return json.loads(json.dumps(GOOD[asset]))


class Case(Folder):
    def setUp(self):
        for name, value in (("SUBSET", FIXED), ("RECORDS", FIXTURE_RECORDS), ("class_drafter", toy_drafter)):
            patcher = mock.patch.object(mtp, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        super().setUp()
        self.reference = self.output
        self.write()
        self.export, self.verifier, self.calls = self.folder / "export", self.folder / "verifier", self.folder / "calls"
        self.hashes = self.write_export()
        self.write_fake()

    def write_export(self):
        self.export.mkdir()
        hashes, assets = {}, {}
        for name, (directory, function, outputs) in ASSETS.items():
            asset, main = self.export / directory, f"the main of {name}".encode()
            asset.mkdir()
            (asset / "main.mlirb").write_bytes(main)
            (asset / "main.hash").write_bytes(hashlib.sha256(main).digest())
            (asset / "metadata.json").write_text("x")
            hashes[name] = hashlib.sha256(main).hexdigest()
            files = {f"{directory}/{item}": {"bytes": (asset / item).stat().st_size, "sha256": sha256(asset / item)}
                     for item in ("main.hash", "main.mlirb", "metadata.json")}
            assets[name] = {"folder": directory, "functions": [function], "weights": HELD, "files": files,
                            "asset": {"functions": {function: {"inputs": INPUTS, "outputs": outputs, "states": {}}},
                                      "output_order": {function: list(outputs)}},
                            "bytes": sum(entry["bytes"] for entry in files.values()), "main_hash": hashes[name],
                            "timing": {}, "problems": []}
        write_json(self.export / "export.json", {
            "schema": "gemma4-31b-mtp-export-weights/1", "steps": STEPS, "context": 2000,
            "model": {"contract_sha256": sha256(self.contract)},
            "assistant": {"contract_sha256": sha256(self.assistant_contract)}, "assets": assets, "problems": [],
            "passed": True})
        return hashes

    def write_fake(self, changes=None):
        self.verifier.write_text(FAKE.replace("PYTHON", sys.executable, 1))
        self.verifier.chmod(0o755)
        self.verifier.with_suffix(".json").write_text(json.dumps({
            "reference": str(self.reference), "rows": len(ROWS), "vocab": VOCABULARY, "hidden": HIDDEN,
            "steps": STEPS, "main_hashes": self.hashes, "calls": str(self.calls), "changes": changes or {}}))

    def arguments(self):
        return (self.contract, self.assistant_contract, self.reference, self.records, self.inputs, self.outputs,
                self.export, self.verifier, STEPS)

    def run_compare(self, changes=None, label="out"):
        self.write_fake(changes)
        return mtp_native_compare.compare(*self.arguments(), self.folder / label)

    def array(self, name):
        dtype, shape = ARRAYS[name]
        return np.fromfile(self.reference / f"{name}.bin", dtype=NUMPY[dtype]).reshape(shape)

    def rewrite(self, name, array):
        data = np.ascontiguousarray(array, dtype=NUMPY[ARRAYS[name][0]]).tobytes()
        (self.reference / f"{name}.bin").write_bytes(data)
        record = read_json(self.reference / "record.json")
        record["arrays"][name]["sha256"] = hashlib.sha256(data).hexdigest()
        write_json(self.reference / "record.json", record)

    def problems(self, result, asset):
        return {number: row[asset]["problems"] for number, row in enumerate(result["rows"]) if row[asset]["problems"]}

    def entries(self, result, asset):
        return [row[asset] for row in result["rows"]]


@unittest.skipUnless(DEPENDENCIES, "NumPy, PyTorch and safetensors are required for the folders")
class RunTests(Case, unittest.TestCase):
    def test_matching_outputs_pass_and_every_run_gets_its_asset_function_inputs_and_new_output_folder(self):
        result = self.run_compare()
        out = self.folder / "out"
        self.assertTrue(result["passed"], result)
        self.assertEqual(read_json(out / "comparison.json"), result)
        self.assertEqual((result["schema"], result["steps"]), (SCHEMA, STEPS))
        self.assertFalse((out / "failure.json").exists())
        expected = [["function", "--model", str(self.export / directory), "--function", function, "--inputs",
                     str(self.reference / "rows" / f"{row:03d}" / "inputs.json"), "--output",
                     str(out / name / f"{row:03d}"), "--repeat", "3"]
                    for name, (directory, function, _) in ASSETS.items() for row in range(len(ROWS))]
        self.assertTrue([json.loads(line) for line in self.calls.read_text().splitlines()] == expected)
        self.assertEqual([(row["row"], row["id"], row["category"], row["anchor"], row["output_index"], row["sliding"],
                           row["full"]) for row in result["rows"]],
                         [(number, name, category, anchor, index, sliding, anchor)
                          for number, (name, category, anchor, index, sliding) in enumerate(ROWS)])
        for asset in ASSETS:
            for number, entry in enumerate(self.entries(result, asset)):
                self.assertEqual((entry["problems"], entry["passed"], entry["verifier"]),
                                 ([], True, {"cached": number > 0, "specialize_s": 2.5 if number == 0 else 0.0,
                                             "load_s": 0.25, "call_s": [0.5, 0.25, 0.125]}))
        self.assertEqual(result["assets"], {asset: {"function": function, "main_hash": self.hashes[asset]}
                                            for asset, (_, function, _) in ASSETS.items()})
        self.assertEqual(result["sources"], {
            "model_contract": sha256(self.contract), "assistant_contract": sha256(self.assistant_contract),
            "reference": sha256(self.reference / "record.json"), "export": sha256(self.export / "export.json"),
            "verifier": sha256(self.verifier)})
        self.assertEqual(result["summary"]["verification"]["rows"], len(ROWS))
        self.assertEqual(result["summary"]["distribution"], {"rows": len(ROWS), "matches": len(ROWS), "near_ties": 0,
                                                              "mismatches": 0, "first_differences": {}})
        self.assertEqual(result["criteria"], {"max_probability_error": 0.03, "near_tie_probability_margin": 0.01,
                                              "contract": {"version": "G31-QC-v1", "sha256": sha256(CONTRACT)}})
        saved = (out / "comparison.json").read_text()
        for text in (str(self.folder), str(Path.home()), "/Users", "/private", "/var/folders"):
            self.assertNotIn(text, saved)
        self.assertEqual(sorted(path.name for path in out.iterdir()),
                         ["comparison.json", "distribution", "verification"])
        listed = sorted([f"{row:03d}" for row in range(len(ROWS))] + [f"{row:03d}.log" for row in range(len(ROWS))])
        for asset in ASSETS:
            self.assertEqual(sorted(path.name for path in (out / asset).iterdir()), listed)

    def test_the_rows_are_made_again_by_choosing_the_first_item_of_each_category_as_the_writer_does(self):
        real, calls = mtp.first_per_category, []

        def choosing(record):
            calls.append(record)
            return real(record)

        with mock.patch.object(mtp, "first_per_category", choosing):
            self.run_compare()
        self.assertEqual(len(calls), 4)

    def test_numbers_outside_the_limits_fail_only_their_own_row_and_asset(self):
        logits, top = self.array("logits").copy(), 5.0
        shifted = pair_for(0.02)[1]
        edits = {1: {"set": [[5, 4.0]]}, 2: {"set": [[3, shifted], [7, top]]}, 3: {"swap": [3, 7]},
                 4: {"nan": [11]}, 5: {"set": [[3, logit_for(0.527)]]}, 6: {"set": [[3, logit_for(0.533)]]},
                 7: {"inf": [13]}}
        for row in edits:
            logits[row] = 0.0
        logits[1][5], logits[5][3], logits[6][3] = top, logit_for(0.5), logit_for(0.5)
        logits[2][3], logits[2][7] = pair_for(0.0099)
        logits[3][3], logits[3][7] = pair_for(0.0101)
        self.rewrite("logits", logits)
        result = self.run_compare({f"verification/{row}": edit for row, edit in edits.items()})
        entries = self.entries(result, "verification")
        observed = {number: logits[number].copy() for number in (1, 2, 3, 5, 6)}
        observed[1][5], observed[5][3], observed[6][3] = 4.0, logit_for(0.527), logit_for(0.533)
        observed[2][3], observed[2][7] = shifted, top
        observed[3][3], observed[3][7] = logits[3][7], logits[3][3]
        for number, values in observed.items():
            error, divergence = distances(logits[number], values)
            self.assertAlmostEqual(entries[number]["max_probability_error"], error, places=12)
            self.assertAlmostEqual(entries[number]["kl"], divergence, places=10)
        self.assertEqual([(entry["top1_match"], entry["near_tie"]) for entry in entries],
                         [(True, False), (True, False), (False, True), (False, False), (None, None), (True, False),
                          (True, False), (None, None)])
        self.assertEqual([entry["checks"] for entry in entries], [
            {"finite": True, "probability_error": True, "top1": True},
            {"finite": True, "probability_error": False, "top1": True},
            {"finite": True, "probability_error": True, "top1": True},
            {"finite": True, "probability_error": True, "top1": False},
            {"finite": False, "probability_error": False, "top1": False},
            {"finite": True, "probability_error": True, "top1": True},
            {"finite": True, "probability_error": False, "top1": True},
            {"finite": False, "probability_error": False, "top1": False}])
        self.assertEqual([(entry["non_finite"], entry["passed"]) for entry in entries],
                         [(0, True), (0, False), (0, True), (0, False), (1, False), (0, True), (0, False),
                          (1, False)])
        self.assertLess(entries[0]["max_probability_error"], 0.001)
        self.assertTrue(0.026 < entries[5]["max_probability_error"] < 0.028)
        self.assertTrue(0.032 < entries[6]["max_probability_error"] < 0.034)
        self.assertEqual((entries[4]["max_probability_error"], entries[4]["kl"], entries[7]["max_probability_error"],
                          entries[7]["kl"]), (None, None, None, None))
        self.assertEqual(self.problems(result, "distribution"), {})
        summary, finite = result["summary"]["verification"], [entry for entry in entries if not entry["non_finite"]]
        errors = [entry["max_probability_error"] for entry in finite]
        self.assertEqual((result["passed"], summary["rows"], summary["compared"], summary["non_finite"],
                          summary["significant_mismatches"], summary["near_tie_mismatches"], summary["top1_matches"]),
                         (False, 8, 6, 2, 1, 1, 4))
        self.assertEqual(summary["max_probability_error"], max(errors))
        self.assertAlmostEqual(summary["mean_probability_error"], sum(errors) / len(errors), places=12)
        self.assertEqual(summary["kl_max"], max(entry["kl"] for entry in finite))

    def test_token_lists_are_matches_near_ties_or_mismatches_by_their_first_difference(self):
        drafts, top2_ids = self.array("drafts"), self.array("top2_ids").copy()
        top2_probabilities = np.tile(np.array([0.6, 0.2]), (len(ROWS), STEPS, 1))
        top2_ids[:, :, 0], top2_ids[:, :, 1] = drafts, (drafts + 1) % VOCABULARY
        for row, step, gap in ((1, 1, 0.005), (4, 0, 0.005), (5, 1, 0.0099), (6, 0, 0.0101), (7, 1, 0.005)):
            top2_probabilities[row, step] = [0.30, 0.30 - gap]
        self.rewrite("top2_ids", top2_ids)
        self.rewrite("top2_probabilities", top2_probabilities)
        second = lambda row, step: int(top2_ids[row, step, 1])
        other = lambda row, step: (int(drafts[row, step]) + 5) % VOCABULARY
        result = self.run_compare({"distribution/1": {"tokens": [[1, second(1, 1)], [2, 7]]},
                                   "distribution/2": {"tokens": [[0, second(2, 0)]]},
                                   "distribution/3": {"tokens": [[2, other(3, 2)]]},
                                   "distribution/4": {"tokens": [[0, second(4, 0)], [2, 7]]},
                                   "distribution/5": {"tokens": [[1, second(5, 1)]]},
                                   "distribution/6": {"tokens": [[0, second(6, 0)]]},
                                   "distribution/7": {"tokens": [[1, other(7, 1)]]}})
        entries = self.entries(result, "distribution")
        self.assertEqual([(entry["outcome"], entry["first_difference"], entry["passed"]) for entry in entries],
                         [("match", None, True), ("near_tie", 1, True), ("mismatch", 0, False),
                          ("mismatch", 2, False), ("near_tie", 0, True), ("near_tie", 1, True),
                          ("mismatch", 0, False), ("mismatch", 1, False)])
        summary = result["summary"]["distribution"]
        self.assertEqual((result["passed"], summary["rows"], summary["matches"], summary["near_ties"],
                          summary["mismatches"], summary["first_differences"]),
                         (False, 8, 1, 3, 4, {"0": 3, "1": 3, "2": 1}))
        self.assertEqual(self.problems(result, "verification"), {})
        self.assertNotIn("tokens", json.dumps(result["rows"]))
    def test_a_record_or_file_that_does_not_correspond_fails_only_its_own_run(self):
        other = {"verification": self.hashes["distribution"], "distribution": self.hashes["verification"]}
        cases = {"verification": [
            ({"record": {"main_hash": other["verification"]}}, "other main_hash than expected"),
            ({"exit": 3}, "the verifier exited with 3"), ({"stdout": "not a record"}, "one JSON object"),
            ({"drop_inputs": 1}, "other inputs than expected"),
            ({"record": {"repeat_identical": False, "repeat_differing_calls": [2]}}, "repeated calls [2] differ"),
            ({"record": {"call_s": [0.5]}}, "recorded 1 calls, not 3"),
            ({"record": {"repeat_identical": False}}, "repeated calls [] differ"),
            ({"record": {"repeat_differing_calls": [2]}}, "repeated calls [2] differ"),
            ({"record": {"repeat_differing_calls": ["x"]}}, "malformed (repeat_differing_calls)"),
            ({"drop": ["main_hash"]}, "malformed (main_hash)"),
            ({"record": {"main_hash": other["verification"]}, "corrupt": "logits"}, "other main_hash than expected",
             "output:"),
            ({"record": {"outputs": [{"name": "logits", "dtype": "float16", "shape": [1, 1, 301], "bytes": "x",
                                      "sha256": "0", "file": "logits.bin"}]}}, "malformed (outputs)"),
            ({"record": {"inputs": [["name", "dtype", "shape", "bytes", "sha256"]]}}, "malformed (inputs)"),
            ({"truncate": "logits"}, "the logits output: logits.bin is not a regular file of the recorded size"),
            ({"corrupt": "post_projection"}, "the post_projection output: post_projection.bin differs from the SHA"),
            ({"output_entries": {"logits": {"shape": [1, 1, 300]}}}, "other outputs than expected"),
            ({"record": {"outputs": 5}}, "malformed (outputs)"),
            ({"record": {"inputs": [{"name": "input_ids"}]}}, "malformed (inputs)")],
            "distribution": [
                ({"record": {"main_hash": other["distribution"]}}, "other main_hash than expected"),
                ({"output_entries": {"draft_tokens": {"dtype": "float16"}}}, "other outputs than expected"),
                ({"record": {"call_s": 5}}, "malformed (call_s)"),
                ({"record": {"function": "draft_4"}}, "other function than expected"),
                ({"extra_output": True}, "other outputs than expected"),
                ({"record": {"cached": 1}}, "malformed (cached)"),
                ({"missing": "draft_tokens"}, "the draft_tokens output: draft_tokens.bin is not a regular file"),
                ({"corrupt": "draft_tokens"}, "the draft_tokens output: draft_tokens.bin differs from the SHA-256"),
                ({"record": {"byte_order": "big"}}, "other byte_order than expected"),
            ({"record": {"record": "other"}}, "other record than expected")]}
        for asset, listed in cases.items():
            other_asset = "distribution" if asset == "verification" else "verification"
            judged = ("non_finite", "max_probability_error", "kl", "top1_match", "near_tie") \
                if asset == "verification" else ("outcome", "first_difference")
            for start in range(0, len(listed), len(ROWS)):
                batch, label = listed[start:start + len(ROWS)], f"deviations-{asset}-{start}"
                with self.subTest(asset=asset, start=start):
                    changes = {f"{asset}/{number}": change for number, (change, *_) in enumerate(batch)}
                    result = self.run_compare(changes, label=label)
                    found = self.problems(result, asset)
                    self.assertEqual(sorted(found), list(range(len(batch))))
                    for number, (_, message, *absent) in enumerate(batch):
                        entry = result["rows"][number][asset]
                        self.assertTrue(any(message in problem for problem in found[number]), (message, found[number]))
                        self.assertFalse(any(text in problem for text in absent for problem in found[number]))
                        self.assertFalse(entry["passed"])
                        self.assertEqual((entry["checks"], [entry[key] for key in judged]), ({}, [None] * len(judged)))
                    self.assertEqual((result["passed"], self.problems(result, other_asset)), (False, {}))
                    self.assertTrue((self.folder / label / "comparison.json").exists())
                    self.assertFalse((self.folder / label / "failure.json").exists())

    def test_a_verifier_that_does_not_finish_in_time_fails_only_its_run_and_is_stopped_with_its_child(self):
        parent_file, child_file, limit = Path(f"{self.verifier}.pid"), Path(f"{self.verifier}.child"), 5.0
        self.write_fake({"distribution/5": {"hang": [str(parent_file), str(child_file)]}})
        self.addCleanup(kill_recorded, parent_file, child_file)
        out, printed, forced, finished = self.folder / "timed-out", io.StringIO(), [], threading.Event()
        names = ("model", "assistant", "reference", "records", "inputs", "outputs", "export", "verifier")
        arguments = ["compare", *[item for name, value in zip(names, self.arguments()) for item in (
            f"--{name}", str(value))], "--steps", str(STEPS), "--output", str(out)]

        def stop_if_kept():
            if not finished.wait(60):
                forced.append(True)
                kill_recorded(parent_file, child_file)

        watchdog = threading.Thread(target=stop_if_kept, daemon=True)
        watchdog.start()
        try:
            with mock.patch.object(mtp_native_compare, "TIMEOUT_S", limit), mock.patch.object(
                    sys, "argv", arguments), contextlib.redirect_stdout(printed):
                code = mtp_native_compare.main()
        finally:
            finished.set()
            watchdog.join(10)
        saved = read_json(out / "comparison.json")
        self.assertEqual(self.problems(saved, "distribution"), {5: [f"the verifier did not finish within {limit} s"]})
        self.assertEqual((code, saved["passed"], forced), (1, False, []))
        self.assertEqual(self.problems(saved, "verification"), {})
        self.assertFalse((out / "failure.json").exists())
        self.assertEqual(len(self.calls.read_text().splitlines()), 2 * len(ROWS))
        found = recorded_numbers(parent_file, child_file)
        self.assertEqual([len(found), [vanished(number) for number in found]], [2, [True, True]])
        self.assertEqual(json.loads(printed.getvalue())["passed"], False)

    def test_a_run_that_cannot_be_compared_is_recorded_and_the_other_runs_are_still_compared(self):
        real, calls = mtp_native_compare.measure, []
        stand_ins = {("distribution", 3): {**GOOD["distribution"], "checks": {}},
                     ("distribution", 5): {**GOOD["distribution"], "problems": ["a problem"]},
                     ("distribution", 4): {**GOOD["distribution"], "outcome": float("nan")}}

        def measuring(found, asset, row, output):
            calls.append((asset, row["row"]))
            if (asset, row["row"]) == ("verification", 2):
                raise RuntimeError("a failure with details")
            return stand_ins.get((asset, row["row"])) or real(found, asset, row, output)

        with mock.patch.object(mtp_native_compare, "measure", side_effect=measuring):
            result = self.run_compare()
        self.assertEqual(len(calls), 2 * len(ROWS))
        self.assertEqual(self.problems(result, "verification"), {2: ["the run could not be compared (RuntimeError)"]})
        self.assertEqual(self.problems(result, "distribution"),
                         {4: ["the run could not be compared (ValueError)"], 5: ["a problem"]})
        self.assertEqual((result["rows"][3]["distribution"]["problems"], result["rows"][3]["distribution"]["passed"]),
                         ([], False))
        self.assertEqual((result["passed"], result["rows"][2]["verification"]["passed"],
                          result["rows"][4]["distribution"]["passed"], result["rows"][5]["distribution"]["passed"]),
                         (False, False, False, False))
        self.assertNotIn("a failure with details", (self.folder / "out" / "comparison.json").read_text())

    def test_a_read_that_keeps_its_bytes_is_bounded_by_the_expected_size_and_every_other_read_only_hashes(self):
        real, calls = mtp_native_compare.regular_file, []

        def spying(path, size=None, keep=False, limit=None):
            calls.append((Path(path).name, size, keep, limit))
            return real(path, size, keep, limit)

        with mock.patch.object(mtp_native_compare, "regular_file", spying):
            self.run_compare()
        self.assertEqual({call for call in calls if call[2]}, {
            ("main.hash", 32, True, 64), ("logits.bin", 9632, True, 9632), ("drafts.bin", 96, True, 96),
            ("top2_ids.bin", 192, True, 192), ("top2_probabilities.bin", 384, True, 384),
            ("logits.bin", 602, True, 602), ("post_projection.bin", 96, True, 96), ("draft_tokens.bin", 12, True, 12)})
        hashed = [call for call in calls if not call[2]]
        self.assertEqual({call[0] for call in hashed if call[3] is None},
                         {"inputs.json", "main.mlirb", "metadata.json", "verifier"})
        self.assertEqual({call[0] for call in hashed if call[3] is not None}, {
            "input_ids.bin", "hidden_states.bin", "position_ids.bin", "k_sliding.bin", "v_sliding.bin", "k_full.bin",
            "v_full.bin"})
        self.assertTrue(all(call[1] == call[3] for call in hashed if call[3] is not None))
        self.assertEqual([call for call in calls if call[0] == "verifier"], [("verifier", None, False, None)] * 2)

    def test_the_verifier_is_started_by_the_absolute_path_that_was_hashed(self):
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(self.folder)
        relative = Path(os.path.relpath(self.verifier, self.folder))
        mtp_native_compare.compare(*self.arguments()[:7], relative, STEPS, self.folder / "relative")
        self.assertEqual(Path(f"{self.calls}.argv0").read_text(), str(self.verifier.resolve()))
        saved = read_json(self.folder / "relative" / "comparison.json")
        self.assertEqual(saved["sources"]["verifier"], sha256(self.verifier))


@unittest.skipUnless(DEPENDENCIES, "NumPy, PyTorch and safetensors are required for the folders")
class RefusalTests(Case, unittest.TestCase):
    def refused(self, messages):
        output = self.folder / "refused"
        with self.assertRaises(ValueError) as raised:
            mtp_native_compare.compare(*self.arguments(), output)
        for message in [messages] if isinstance(messages, str) else messages:
            self.assertIn(message, str(raised.exception))
        self.assertFalse(output.exists())
        self.assertFalse(self.calls.exists())

    def refused_with(self, cases):
        for messages, path, change in cases:
            with self.subTest(case=messages), edited(path, change):
                self.refused(messages)

    def test_an_export_that_does_not_correspond_is_refused_before_the_output_is_made(self):
        record, first, second = self.export / "export.json", self.export / "verification.aimodel", \
            self.export / "distribution.aimodel"
        asset, definition = ["assets", "verification"], "the verification asset differs from the fixed definition"
        main = "main.hash of the verification asset"
        self.refused_with([
            ("the export did not pass", record, setting(["passed"], False)),
            ("the export did not pass", record, setting(["passed"], 1)),
            ("the export did not pass", record, setting(["schema"], "other/1")),
            ("the export did not pass", record, setting(["problems"], ["a problem"])),
            ("the export is of other steps", record, setting(["steps"], STEPS + 1)),
            ("the export is of other steps", record, setting(["steps"], float(STEPS))),
            (definition, record, setting([*asset, "asset", "functions", "verify_step", "outputs", "logits", "shape"],
                                         [1, 1, 300])),
            (definition, record, setting([*asset, "asset", "output_order", "verify_step"],
                                         ["post_projection", "logits"])),
            (definition, record, setting([*asset, "folder"], "other.aimodel")),
            (definition, record, setting([*asset, "functions"], ["other"])),
            ("the verification asset recorded problems", record, setting([*asset, "problems"], ["a problem"])),
            ("the export was made from another model contract", record,
             setting(["model", "contract_sha256"], "0" * 64)),
            ("the export was made from another assistant contract", record,
             setting(["assistant", "contract_sha256"], "0" * 64)),
            ([f"{main} is not the SHA-256 of its main.mlirb", f"{main} differs from the export record"], record,
             setting([*asset, "main_hash"], "0" * 64)),
            ("verification.aimodel/main.mlirb differs from the SHA-256 in the export record", first / "main.mlirb",
             flipped),
            ("verification.aimodel/metadata.json differs from the SHA-256 in the export record",
             first / "metadata.json", flipped),
            ("verification.aimodel/main.hash is not a regular file of the recorded size", first / "main.hash",
             shortened),
            ("verification.aimodel/metadata.json is recorded as another size", record,
             setting([*asset, "files", "verification.aimodel/metadata.json", "bytes"], True)),
            ("distribution.aimodel/main.mlirb is not a regular file of the recorded size", second / "main.mlirb",
             shortened),
            ("the verification asset record does not list exactly its files", record,
             removing([*asset, "files"], "verification.aimodel/metadata.json")),
            ("the export record does not hold exactly the verification and distribution assets", record,
             removing(["assets"], "distribution")),
            ("the export record is unreadable or malformed", record, setting([*asset, "weights"], "not an object"))])
        for label, make in (("an extra file", lambda: (first / "extra").write_text("x")),
                            ("an extra folder", lambda: (first / "extra").mkdir())):
            make()
            with self.subTest(case=label):
                self.refused("the folder holds")
            if (first / "extra").is_dir():
                (first / "extra").rmdir()
            else:
                (first / "extra").unlink()
        saved = record.read_bytes()
        record.unlink()
        with self.subTest(case="no record"):
            self.refused("the export record is unreadable or malformed (FileNotFoundError)")
        record.write_bytes(saved)

    def test_an_output_of_the_writer_that_does_not_correspond_is_refused_before_the_output_is_made(self):
        record, rows, rewritten = self.reference / "record.json", self.reference / "rows", \
            "the rows of the reference differ from the rows made again from the records"
        entry = ["rows", 3, "files", "k_full"]
        self.refused_with([
            ("the reference did not pass", record, setting(["passed"], False)),
            ("the reference did not pass", record, setting(["passed"], 1)),
            ("the reference did not pass", record, setting(["schema"], "other/1")),
            ("the reference did not pass", record, setting(["problems"], ["a problem"])),
            ("the reference is of other steps", record, setting(["steps"], STEPS + 1)),
            ("the reference is of other steps", record, setting(["steps"], float(STEPS))),
            (rewritten, record, dropping(["rows"])), (rewritten, record, appended(["rows"])),
            (rewritten, record, setting(["rows", 3, "id"], "other-0001")),
            (rewritten, record, setting(["rows", 3, "anchor"], 99)),
            (rewritten, record, setting(["rows", 3, "output_index"], 99)),
            (rewritten, record, setting(["rows", 5, "sliding"], 1024)),
            (rewritten, record, setting(["rows", 5, "full"], 1)),
            ("the reference was made from other records", record, setting(["records", "subset_sha256"], "0" * 64)),
            ("the reference was made from another model contract", record,
             setting(["model", "contract_sha256"], "0" * 64)),
            ("the reference was made from another assistant contract", record,
             setting(["assistant", "contract_sha256"], "0" * 64)),
            ("rows/003/k_full.bin is recorded as another type", record, setting([*entry, "dtype"], "float32")),
            ("rows/003/k_full.bin is recorded as another shape", record, setting([*entry, "shape"], [1, 1, 1, 27, 32])),
            ("rows/003/k_full.bin is recorded as another size", record, setting([*entry, "bytes"], 12)),
            ("logits.bin is recorded as another shape", record, setting(["arrays", "logits", "shape"], [8, 300])),
            ("drafts.bin is recorded as another type", record, setting(["arrays", "drafts", "dtype"], "int64")),
            ("rows/003 does not list its inputs", record, setting(["rows", 3, "files"], {})),
            ("rows/003/k_full.bin differs from the SHA-256 in the reference record", rows / "003" / "k_full.bin",
             flipped),
            ("rows/004/v_sliding.bin is not a regular file of the recorded size", rows / "004" / "v_sliding.bin",
             shortened),
            ("rows/001/inputs.json differs from the SHA-256 in the reference record", rows / "001" / "inputs.json",
             flipped),
            ("top2_ids.bin differs from the SHA-256 in the reference record", self.reference / "top2_ids.bin",
             flipped),
            ("logits.bin is not a regular file of the recorded size", self.reference / "logits.bin", shortened),
            ("the reference record is unreadable or malformed", record, removing([], "arrays"))])
        for name, position, value in (("logits", (2, 9), np.nan), ("top2_probabilities", (1, 0, 0), np.inf)):
            array = self.array(name).copy()
            array[position] = value
            self.rewrite(name, array)
            with self.subTest(array=name):
                self.refused(f"{name} holds 1 values that are not finite")

    def test_contracts_records_frozen_files_and_the_verifier_that_cannot_be_used_are_refused(self):
        self.refused_with([("cannot be read", self.records / "subset.json", flipped),
                           ("The input or output records differ from the SHA-256 that subset.json records",
                            self.inputs, flipped)])
        saved = self.contract.read_bytes()
        self.contract.unlink()
        with self.subTest(case="a missing contract"):
            self.refused("the contracts and the rows made again from the records cannot be read")
        self.contract.write_bytes(saved)
        with self.subTest(case="frozen files"), mock.patch.object(mtp_native_compare.checks, "problems",
                                                                  return_value=["a problem"]):
            self.refused("the frozen evaluation files do not validate")
        self.verifier.rename(self.folder / "elsewhere")
        with self.subTest(case="a missing verifier"):
            self.refused("the verifier is unreadable (FileNotFoundError)")
        self.verifier.mkdir()
        with self.subTest(case="a folder"):
            self.refused("the verifier is unreadable (ValueError)")

    def test_an_existing_output_and_a_bad_number_of_steps_are_refused_before_anything_is_read(self):
        (self.folder / "existing").mkdir()
        with mock.patch.object(mtp_native_compare, "sources") as read:
            with self.assertRaises(FileExistsError):
                mtp_native_compare.compare(*self.arguments(), self.folder / "existing")
            for steps in (0, -1, True, 1.0, None, "3", 16):
                with self.subTest(steps=steps), self.assertRaises(ValueError):
                    mtp_native_compare.compare(*self.arguments()[:-1], steps, self.folder / "steps")
            read.assert_not_called()
        self.assertFalse((self.folder / "steps").exists())
        self.assertFalse(self.calls.exists())


@unittest.skipUnless(DEPENDENCIES, "NumPy, PyTorch and safetensors are required for the folders")
class FailureTests(Case, unittest.TestCase):
    def setUp(self):
        super().setUp()
        patcher = mock.patch.object(mtp_native_compare, "measure", side_effect=good)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.out = self.folder / "result"

    def compare(self, output=None):
        return mtp_native_compare.compare(*self.arguments(), output or self.out)

    def names(self, output):
        return sorted(path.name for path in output.iterdir())

    def failure(self, output):
        return read_json(output / "failure.json")

    def second_check_raises(self, effect):
        real, calls = mtp_native_compare.sources, []

        def checking(*items):
            calls.append(items)
            if len(calls) == 2:
                raise effect
            return real(*items)

        return mock.patch.object(mtp_native_compare, "sources", checking)

    def guarded(self):
        def terminated(number, frame):
            raise RuntimeError("SIGTERM reached the handler that was set before the command")

        def interrupted(number, frame):
            raise KeyboardInterrupt("the handler that was set before the command")

        for number, handler in ((signal.SIGTERM, terminated), (signal.SIGINT, interrupted)):
            self.addCleanup(signal.signal, number, signal.signal(number, handler))
        return terminated, interrupted

    def test_the_record_is_the_last_file_written_and_a_failed_run_leaves_only_the_name_of_the_error(self):
        writes, real = [], mtp_native_compare.write_json

        def logged(path, value):
            writes.append((Path(path).name, self.names(self.out)))
            real(path, value)

        with mock.patch.object(mtp_native_compare, "write_json", logged):
            result = self.compare()
        self.assertEqual(writes, [("comparison.json", ["distribution", "verification"])])
        self.assertEqual(read_json(self.out / "comparison.json"), result)
        self.assertTrue(result["passed"])
        for label, effect in {"RuntimeError": RuntimeError("details"), "KeyboardInterrupt": KeyboardInterrupt(),
                              "SystemExit": SystemExit(3), "MemoryError": MemoryError()}.items():
            output = self.folder / label
            with self.subTest(error=label), self.second_check_raises(effect), self.assertRaises(type(effect)):
                self.compare(output)
            self.assertEqual(self.names(output), ["distribution", "failure.json", "verification"])
            self.assertEqual(self.failure(output), {"schema": SCHEMA, "failure": label})

    def test_a_signal_in_each_section_is_held_until_the_section_ends_and_leaves_a_failure_record(self):
        self.guarded()
        real_mkdir, real_write = Path.mkdir, mtp_native_compare.write_json
        for label, number in (("SIGINT", signal.SIGINT), ("SIGTERM", signal.SIGTERM)):
            made, output = [], self.folder / label

            def mkdir(path, *items, output=output, made=made, number=number, **keywords):
                real_mkdir(path, *items, **keywords)
                if path == output and not made:
                    made.append(path)
                    signal.raise_signal(number)

            with self.subTest(section="mkdir", signal=label), mock.patch.object(Path, "mkdir", mkdir), \
                    self.assertRaises(KeyboardInterrupt):
                self.compare(output)
            self.assertEqual(self.names(output), ["failure.json"])
            self.assertEqual(self.failure(output)["failure"], "KeyboardInterrupt")
            for section, name in (("record", "comparison.json"), ("failure", "failure.json")):
                events, output = [], self.folder / f"{label}-{section}"

                def logged(path, value, name=name, events=events, number=number):
                    if Path(path).name == name:
                        events.append("signal")
                        signal.raise_signal(number)
                    real_write(path, value)
                    events.append(Path(path).name)

                failing = self.second_check_raises(RuntimeError("details")) if section == "failure" \
                    else contextlib.nullcontext()
                with self.subTest(section=section, signal=label), mock.patch.object(
                        mtp_native_compare, "write_json", logged), failing, self.assertRaises(KeyboardInterrupt):
                    self.compare(output)
                self.assertEqual(events, ["signal", "failure.json"] if section == "failure"
                                 else ["signal", "comparison.json", "failure.json"])
                self.assertEqual(self.names(output), ["distribution", "failure.json", "verification"])
                self.assertEqual(self.failure(output)["failure"],
                                 "RuntimeError" if section == "failure" else "KeyboardInterrupt")

    def test_a_signal_outside_the_sections_is_an_interruption_and_the_handlers_are_set_again(self):
        terminated, interrupted = self.guarded()
        for label, number in (("SIGINT", signal.SIGINT), ("SIGTERM", signal.SIGTERM)):
            seen, output = {}, self.folder / label

            def send(*items, number=number, seen=seen):
                seen["handler"] = signal.getsignal(signal.SIGTERM)
                signal.raise_signal(number)

            with self.subTest(signal=label), mock.patch.object(mtp_native_compare, "measure", side_effect=send), \
                    self.assertRaises(KeyboardInterrupt):
                self.compare(output)
            self.assertIsNot(seen["handler"], terminated)
            self.assertEqual(self.failure(output)["failure"], "KeyboardInterrupt")
            self.assertEqual((signal.getsignal(signal.SIGTERM), signal.getsignal(signal.SIGINT)),
                             (terminated, interrupted))
        with mock.patch.object(mtp_native_compare, "sources", side_effect=lambda *items: signal.raise_signal(
                signal.SIGTERM)), self.assertRaises(KeyboardInterrupt):
            self.compare(self.folder / "checking")
        self.assertFalse((self.folder / "checking").exists())
        self.compare(self.folder / "again")
        self.assertEqual((signal.getsignal(signal.SIGTERM), signal.getsignal(signal.SIGINT)), (terminated, interrupted))

    def test_a_signal_while_the_handlers_are_set_again_leaves_a_failure_record_only_when_the_output_was_made(self):
        real = signal.signal
        for label, number in (("SIGINT", signal.SIGINT), ("SIGTERM", signal.SIGTERM)):
            for case in ("finished", "refused"):
                terminated, _ = self.guarded()
                fired, output = [], self.folder / f"{label}-{case}"
                if case == "refused":
                    output.mkdir()

                def setting_again(signum, handler, number=number, fired=fired):
                    if signum == signal.SIGTERM and handler is terminated and not fired:
                        fired.append(True)
                        signal.raise_signal(number)
                    return real(signum, handler)

                with self.subTest(signal=label, case=case), mock.patch.object(signal, "signal", setting_again), \
                        self.assertRaises(KeyboardInterrupt):
                    self.compare(output)
                if case == "finished":
                    self.assertEqual(self.names(output), ["distribution", "failure.json", "verification"])
                    self.assertEqual(self.failure(output)["failure"], "KeyboardInterrupt")
                else:
                    self.assertEqual(self.names(output), [])

    def test_an_output_that_another_process_made_after_the_check_gets_no_record(self):
        real, fired = Path.mkdir, []

        def raced(path, *items, **keywords):
            if path == self.out and not fired:
                fired.append(path)
                real(path)
                (path / "theirs").write_text("x")
            return real(path, *items, **keywords)

        with mock.patch.object(Path, "mkdir", raced), self.assertRaises(FileExistsError):
            self.compare()
        self.assertEqual(self.names(self.out), ["theirs"])

    def test_a_file_that_changes_while_the_verifier_runs_leaves_only_a_failure_record(self):
        changing_files = {
            "an asset": (self.export / "verification.aimodel" / "main.mlirb", b"x", "the outputs cannot be compared"),
            "a row file": (self.reference / "rows" / "007" / "k_full.bin", b"x", "the outputs cannot be compared"),
            "the reference record": (self.reference / "record.json", b" ", "changed while the verifier ran"),
            "the export record": (self.export / "export.json", b" ", "changed while the verifier ran"),
            "a contract": (self.contract, b" ", "the outputs cannot be compared"),
            "the verifier": (self.verifier, b"\n", "changed while the verifier ran")}
        for label, (path, extra, message) in changing_files.items():
            saved, output, calls = path.read_bytes(), self.folder / label.replace(" ", "-"), []

            def changing(found, asset, row, folder, path=path, extra=extra, calls=calls):
                if not calls:
                    path.write_bytes(path.read_bytes() + extra)
                calls.append(asset)
                return good(found, asset, row, folder)

            with self.subTest(file=label), mock.patch.object(mtp_native_compare, "measure", side_effect=changing), \
                    self.assertRaises(ValueError) as raised:
                self.compare(output)
            path.write_bytes(saved)
            self.assertIn(message.lower(), str(raised.exception).lower())
            self.assertEqual(self.names(output), ["distribution", "failure.json", "verification"])
            self.assertEqual(self.failure(output)["failure"], "ValueError")

    def test_the_files_are_checked_before_the_runs_and_again_before_the_record_is_written(self):
        events, real_sources, real_write = [], mtp_native_compare.sources, mtp_native_compare.write_json

        def checking(*items):
            events.append("check")
            return real_sources(*items)

        def measuring(found, asset, row, output):
            events.append(asset)
            return good(found, asset, row, output)

        def written(path, value):
            events.append(Path(path).name)
            real_write(path, value)

        with mock.patch.object(mtp_native_compare, "sources", checking), mock.patch.object(
                mtp_native_compare, "measure", measuring), mock.patch.object(mtp_native_compare, "write_json", written):
            self.compare()
        self.assertEqual(events, ["check", *["verification"] * len(ROWS), *["distribution"] * len(ROWS), "check",
                                  "comparison.json"])


@unittest.skipUnless(DEPENDENCIES, "NumPy, PyTorch and safetensors are required for the folders")
class CommandTests(Case, unittest.TestCase):
    def test_the_command_stopped_by_sigterm_while_it_waits_for_the_verifier_stops_the_verifier_and_its_child(self):
        parent_file, child_file = Path(f"{self.verifier}.pid"), Path(f"{self.verifier}.child")
        self.verifier.write_text('#!/bin/sh\n[ -e "$0.pid" ] && exit 3\nsleep 600 &\necho $! > "$0.child"\n'
                                 'echo $$ > "$0.pid"\nwait\n')
        self.verifier.chmod(0o755)
        out, forced, spare, finished, gone = self.folder / "interrupted", [], [], threading.Event(), []
        names = ("model", "assistant", "reference", "records", "inputs", "outputs", "export", "verifier")
        arguments = ["compare", *[item for name, value in zip(names, self.arguments()) for item in (
            f"--{name}", str(value))], "--steps", str(STEPS), "--output", str(out)]
        self.addCleanup(signal.signal, signal.SIGTERM, signal.signal(signal.SIGTERM, lambda number, frame: spare.append(
            number)))
        with watched_children() as (started, entered):
            thread = threading.Thread(target=interrupt_when_waiting, daemon=True, args=(
                signal.SIGTERM, entered, finished, lambda: recorded(parent_file, child_file),
                lambda: kill_recorded(parent_file, child_file), forced))
            thread.start()
            try:
                with mock.patch.object(sys, "argv", arguments), self.assertRaises(KeyboardInterrupt):
                    mtp_native_compare.main()
                gone = [vanished(found) for found in recorded_numbers(parent_file, child_file)]
            finally:
                finished.set()
                thread.join(10)
                kill_recorded(parent_file, child_file)
        self.assertEqual((forced, spare, gone), ([], [], [True, True]))
        self.assertEqual(sorted(path.name for path in out.iterdir()), ["distribution", "failure.json", "verification"])
        self.assertEqual(read_json(out / "failure.json"),
                         {"schema": SCHEMA, "failure": "KeyboardInterrupt"})


class ArgumentTests(unittest.TestCase):
    OPTIONS = ("model", "assistant", "reference", "records", "inputs", "outputs", "export", "verifier", "output")

    def command(self, extra=()):
        return ["compare", *[item for name in self.OPTIONS for item in (f"--{name}", f"{name}.path")], "--steps", "7",
                *extra]

    def test_the_command_passes_its_arguments_prints_the_summary_and_exits_with_one_unless_the_run_passed(self):
        for passed in (True, False):
            result = {"passed": passed, "rows": [{}, {}, {}], "summary": {"verification": {"rows": 3}}}
            printed = io.StringIO()
            with self.subTest(passed=passed), mock.patch.object(sys, "argv", self.command()), mock.patch.object(
                    mtp_native_compare, "compare", return_value=result) as compare, contextlib.redirect_stdout(printed):
                self.assertEqual(mtp_native_compare.main(), 0 if passed else 1)
            compare.assert_called_once_with(*[Path(f"{name}.path") for name in self.OPTIONS[:8]], 7,
                                            Path("output.path"))
            self.assertEqual(json.loads(printed.getvalue()), {"passed": passed, "rows": 3,
                                                              "summary": {"verification": {"rows": 3}}})

    def test_the_command_refuses_arguments_that_it_does_not_have_and_misses_none_of_its_own(self):
        without = lambda *names: [item for item in self.command() if item not in names]
        for label, arguments in {"an option that chooses the implementation":
                                 self.command(["--implementation", "class"]),
                                 "a missing steps": without("--steps", "7"),
                                 "a missing output": without("--output", "output.path"),
                                 "a steps that is not a number": [*self.command()[:-2], "--steps", "many"]}.items():
            with self.subTest(case=label), mock.patch.object(sys, "argv", arguments), mock.patch.object(
                    mtp_native_compare, "compare") as compare, mock.patch("sys.stderr", new_callable=io.StringIO), \
                    self.assertRaises(SystemExit) as raised:
                mtp_native_compare.main()
            self.assertEqual(raised.exception.code, 2)
            compare.assert_not_called()


if __name__ == "__main__":
    unittest.main()
