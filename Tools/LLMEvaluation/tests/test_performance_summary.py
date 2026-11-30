import copy
import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

from Tools.LLMEvaluation import __main__ as cli
from Tools.LLMEvaluation import items, performance
from Tools.LLMEvaluation import performance_summary as summary

CONTEXT = summary.load()
PLAN = CONTEXT["plan"]
BASES = CONTEXT["bases"]
INPUTS = CONTEXT["inputs"]
FIRST = BASES[4096][0]
SEED = 20261130
FILES = {"records": [], "configurations": {"name": "configurations.json", "sha256": "0" * 64}}
GREEDY = ("greedy-512", "greedy-4096", "greedy-16384")


def configuration(name, role="w8", drafts=0, eligibility="eligible"):
    return {"name": name, "main_hash": f"main-{role}", "role": role,
            "drafter_hash": f"drafter-{name}" if drafts else None, "draft_count": drafts, "eligibility": eligibility}


N, M = configuration("w8"), configuration("w8-mtp", drafts=7)


def order(length, number):
    base = BASES[length]
    start = 3 * (number - 1) % len(base)
    return base[start:] + base[:start]


def index(input_id):
    return BASES[INPUTS[input_id]["token_count"]].index(input_id)


def identity(entry):
    return {key: entry[key] for key in ("main_hash", "drafter_hash", "draft_count")}


def flat(name, input_id, number, mode):
    return 50.0


def example(name, input_id, number, mode):
    return 50.0 if name == "w8" else 60.0 if index(input_id) < 2 else 40.0


def conversation(entry, input_id, number, position, mode, total):
    length = INPUTS[input_id]["token_count"]
    speculative = entry["draft_count"] > 0
    return {"record": "conversation", "plan_version": PLAN["version"], "plan_sha256": CONTEXT["sha256"],
            "configuration": identity(entry), "mode": mode, "seed": SEED if mode == "sampling" else None,
            "round": number, "position": position, "discarded": position == 0, "input_id": input_id,
            "input_sha256": INPUTS[input_id]["input_sha256"], "input_tokens": length, "output_tokens": 256,
            "output_sha256": "f" * 64,
            "kv_capacity_start": 512 if number == 0 else length if position == 0 else 2 * length,
            "kv_capacity_end": 2 * length, "prefill_seconds": length / 128, "ttft_seconds": length / 128 + 0.5,
            "decode_seconds_per_token": 0.0625, "total_seconds": total(entry["name"], input_id, number, mode),
            "first_stop": None, "unknown_key": [1, 2],
            "speculation": {"rounds": 64, "drafted_tokens": 448, "accepted_tokens": 192, "drafter_seconds": 4.0,
                            "verification_seconds": 16.0, "copy_seconds": 1.0} if speculative else None,
            "steps": None if speculative else {"count": 255, "seconds": 25.5}, "error": None}


def process(entry, number, mode="greedy"):
    cold = number == 0
    load = {"cached": not cold, "specialize_seconds": 300.0 if cold else 2.0, "total_seconds": 360.0 if cold else 20.0}
    return {"record": "process", "plan_version": PLAN["version"], "plan_sha256": CONTEXT["sha256"],
            "configuration": identity(entry), "mode": mode, "seed": SEED if mode == "sampling" else None,
            "round": number, "cold": cold, "commit": "c" * 40, "build": "release", "os_build": "27A1",
            "machine": "Mac", "model_revision": "r1", "sampler": "s1" if mode == "sampling" else None,
            "loads": {"main": load, "drafter": dict(load) if entry["draft_count"] else None},
            "memory": {"resident_size": 2 ** 30, "phys_footprint": 2 ** 29, "max_resident_size": 2 ** 31,
                       "lifetime_peak_footprint": None}}


def records(entries, total=flat):
    rows = []
    for entry in entries:
        rows += [conversation(entry, FIRST, 0, 1, "greedy", total), process(entry, 0)]
    for number in (1, 2, 3):
        for entry in entries if number != 2 else entries[::-1]:
            for length in PLAN["lengths"]:
                turn = order(length, number)
                rows += [conversation(entry, input_id, number, position, "greedy", total)
                         for position, input_id in enumerate([turn[0], *turn])]
            rows.append(process(entry, number))
    for entry in entries:
        turn = order(4096, 1)
        rows += [conversation(entry, input_id, 1, position, "sampling", total)
                 for position, input_id in enumerate([turn[0], *turn])]
        rows.append(process(entry, 1, "sampling"))
    return rows


def lines(rows):
    return [(f"r.jsonl:{number}", row if isinstance(row, str) else json.dumps(row))
            for number, row in enumerate(rows, 1)]


def summarized(entries, rows):
    return summary.summarize(CONTEXT, list(entries), lines(rows), FILES)


def at(rows, entry, number, position, mode="greedy", length=4096):
    return next(place for place, row in enumerate(rows) if isinstance(row, dict) and row["record"] == "conversation"
                and row["configuration"] == identity(entry) and (row["mode"], row["round"], row["position"])
                == (mode, number, position) and INPUTS[row["input_id"]]["token_count"] == length)


def process_at(rows, entry, number, mode="greedy"):
    return next(place for place, row in enumerate(rows) if isinstance(row, dict) and row["record"] == "process"
                and row["configuration"] == identity(entry) and (row["mode"], row["round"]) == (mode, number))


def chosen(entries, total):
    found = summarized(entries, records(entries, total))
    return {key: found["selection"][key] for key in ("complete", "targets", "leader", "overlapping", "chosen", "rule")}


class SelectionTests(unittest.TestCase):
    def test_the_median_of_an_even_count_is_the_mean_of_the_middle_two_and_the_range_is_raw(self):
        def total(name, input_id, number, mode):
            return 100.0 if (index(input_id), number) == (7, 3) else 1.0 + index(input_id) + 8 * max(number - 1, 0)

        found = summarized([N], records([N], total))
        self.assertEqual(found["primary"]["configurations"]["w8"],
                         {"role": "w8", "eligibility": "eligible", "median": 12.5, "min": 1.0, "max": 100.0})
        self.assertEqual(found["records"]["greedy-4096"]["configurations"]["w8"]["total_seconds"]["rounds"],
                         [4.5, 12.5, 20.5])

    def test_the_example_of_the_plan_selects_no_speculation(self):
        found = summarized([N, M], records([N, M], example))
        self.assertEqual(found["primary"]["configurations"]["w8-mtp"],
                         {"role": "w8", "eligibility": "eligible", "median": 40.0, "min": 40.0, "max": 60.0})
        total = found["records"]["greedy-4096"]["configurations"]["w8-mtp"]["total_seconds"]
        self.assertEqual((total["rounds_min"], total["rounds_max"]), (40.0, 40.0))
        self.assertEqual(chosen([N, M], example), {"complete": True, "targets": ["w8", "w8-mtp"], "leader": "w8-mtp",
                                                   "overlapping": ["w8"], "chosen": "w8", "rule": "no_speculation"})
        self.assertEqual(found["selection"]["reading"], summary.READING)

    def test_ranges_that_only_touch_overlap(self):
        def touching(name, input_id, number, mode):
            return 50.0 if name == "w8" or index(input_id) < 2 else 40.0
        self.assertEqual(chosen([N, M], touching)["chosen"], "w8")

    def test_ranges_that_do_not_overlap_select_the_smallest_primary_metric(self):
        def faster(name, input_id, number, mode):
            return 50.0 if name == "w8" else 40.0 + index(input_id) % 6
        self.assertEqual(chosen([N, M], faster), {"complete": True, "targets": ["w8", "w8-mtp"], "leader": "w8-mtp",
                                                  "overlapping": [], "chosen": "w8-mtp",
                                                  "rule": "smallest_primary_metric"})

    def test_overlapping_ranges_prefer_the_higher_precision(self):
        half = configuration("fp16", role="fp16")
        self.assertEqual(chosen([N, half], lambda name, input_id, number, mode: (43.0 if name == "w8" else 48.0)
                                + index(input_id)), {"complete": True, "targets": ["w8", "fp16"], "leader": "w8",
                                                     "overlapping": ["fp16"], "chosen": "fp16",
                                                     "rule": "higher_precision"})
        self.assertEqual(chosen([N, half], lambda name, input_id, number, mode: (40.0 if name == "w8" else 51.0)
                                + index(input_id)), {"complete": True, "targets": ["w8", "fp16"], "leader": "w8",
                                                     "overlapping": [], "chosen": "w8",
                                                     "rule": "smallest_primary_metric"})

    def test_a_preliminary_configuration_is_never_selected(self):
        preliminary = configuration("w8-mtp", drafts=7, eligibility="preliminary")

        def faster(name, input_id, number, mode):
            return 50.0 if name == "w8" else 40.0

        found = summarized([N, preliminary], records([N, preliminary], faster))
        self.assertEqual(found["primary"]["configurations"]["w8-mtp"]["eligibility"], "preliminary")
        self.assertEqual(found["primary"]["configurations"]["w8-mtp"]["median"], 40.0)
        self.assertEqual({key: found["selection"][key] for key in ("targets", "leader", "chosen", "rule")},
                         {"targets": ["w8"], "leader": "w8", "chosen": "w8", "rule": "smallest_primary_metric"})
        self.assertEqual({key: found["if_all_eligible"][key] for key in ("targets", "chosen", "note")},
                         {"targets": ["w8", "w8-mtp"], "chosen": "w8-mtp", "note": summary.NOTE})
        found = summarized([preliminary], records([preliminary], faster))
        self.assertEqual((found["selection"]["complete"], found["selection"]["chosen"]), (True, None))
        self.assertEqual(found["if_all_eligible"]["chosen"], "w8-mtp")

    def test_three_targets_take_only_the_direct_overlaps_of_the_leader(self):
        entries = [configuration("w4", role="w4"), N, configuration("fp16", role="fp16")]
        starts = {"w4": 40.0, "w8": 43.0, "fp16": 49.0}
        widths = {"w4": 4, "w8": 7, "fp16": 11}
        found = chosen(entries, lambda name, input_id, number, mode: starts[name] + index(input_id) * widths[name] / 7)
        self.assertEqual(found, {"complete": True, "targets": ["w4", "w8", "fp16"], "leader": "w4",
                                 "overlapping": ["w8"], "chosen": "w8", "rule": "higher_precision"})

    def test_the_leader_has_the_smallest_median_not_the_smallest_minimum(self):
        entries = [configuration("w4", role="w4"), N, configuration("fp16", role="fp16")]
        values = {"w4": (10.0, 50.0, 60.0), "w8": (40.0, 42.0, 45.0), "fp16": (55.0, 60.0, 70.0)}
        found = chosen(entries, lambda name, input_id, number, mode:
                       values[name][0 if index(input_id) == 0 else 2 if index(input_id) == 7 else 1])
        self.assertEqual(found, {"complete": True, "targets": ["w4", "w8", "fp16"], "leader": "w8",
                                 "overlapping": ["w4"], "chosen": "w8", "rule": "higher_precision"})


class IncompleteTests(unittest.TestCase):
    def assertIncomplete(self, rows, name, check, where, record="greedy-4096", entries=(N, M)):
        found = summarized(entries, rows)
        self.assertFalse(found["records"][record]["complete"])
        self.assertIn({"configuration": name, "check": check, "where": where}, found["records"][record]["reasons"])
        if record == "greedy-4096":
            self.assertFalse(found["primary"]["complete"])
            for key in ("selection", "if_all_eligible"):
                self.assertEqual([found[key][part] for part in ("complete", "chosen", "rule")], [False, None, None])
        return found

    def test_complete_records_have_no_reason(self):
        found = summarized([N, M], records([N, M], example))
        self.assertEqual({name: (record["complete"], record["reasons"]) for name, record in found["records"].items()},
                         {name: (True, []) for name in (*GREEDY, "sampling", "cold")})

    def test_a_missing_or_duplicated_conversation(self):
        rows = records([N, M], example)
        input_id = rows.pop(at(rows, M, 2, 5))["input_id"]
        self.assertIncomplete(rows, "w8-mtp", "missing", f"round 2, position 5: {input_id}")
        rows = records([N, M], example)
        input_id = rows.pop(at(rows, M, 3, 0))["input_id"]
        self.assertIncomplete(rows, "w8-mtp", "missing", f"round 3, position 0: {input_id}")
        rows = records([N, M], example)
        place = at(rows, M, 1, 4)
        rows.insert(place + 1, copy.deepcopy(rows[place]))
        self.assertIncomplete(rows, "w8-mtp", "duplicate", f"r.jsonl:{place + 1}, r.jsonl:{place + 2}")

    def test_an_output_shorter_than_256_tokens_or_an_error(self):
        for key, value, check in (("output_tokens", 255, "output_tokens"), ("error", "stopped", "error")):
            with self.subTest(check):
                rows = records([N, M], example)
                place = at(rows, M, 1, 2)
                rows[place][key] = value
                self.assertIncomplete(rows, "w8-mtp", check, f"r.jsonl:{place + 1}")

    def test_another_input_plan_or_configuration(self):
        for key, value, check in (("input_sha256", "0" * 64, "input_differs"), ("input_tokens", 4095, "input_differs"),
                                  ("plan_version", "G31-PP-v0", "plan_differs"),
                                  ("plan_sha256", "0" * 64, "plan_differs")):
            with self.subTest(key):
                rows = records([N, M], example)
                place = at(rows, N, 2, 7)
                rows[place][key] = value
                self.assertIncomplete(rows, "w8", check, f"r.jsonl:{place + 1}")
        rows = records([N, M], example)
        place = at(rows, M, 2, 7)
        rows[place]["configuration"]["drafter_hash"] = "drafter-other"
        self.assertIncomplete(rows, None, "unknown_configuration", f"r.jsonl:{place + 1}")

    def test_a_different_kv_capacity_at_the_start(self):
        rows = records([N, M], example)
        for position in range(1, 9):
            rows[at(rows, M, 2, position)]["kv_capacity_start"] += 1
        self.assertIncomplete(rows, None, "kv_capacity", "w8: 8192; w8-mtp: 8192, 8193")

    def test_measured_conversations_that_do_not_start_with_the_capacity_the_discarded_one_reached(self):
        rows = records([N, M], example)
        rows[at(rows, M, 2, 0)]["kv_capacity_end"] += 1
        found = self.assertIncomplete(rows, "w8-mtp", "kv_capacity_reached",
                                      ", ".join(f"r.jsonl:{at(rows, M, 2, position) + 1}" for position in range(9)))
        self.assertEqual([name for name, value in found["records"].items() if not value["complete"]], ["greedy-4096"])
        rows = records([N, M], example)
        rows[at(rows, M, 1, 0, "sampling")]["kv_capacity_end"] -= 1
        found = summarized([N, M], rows)
        where = ", ".join(f"r.jsonl:{at(rows, M, 1, position, 'sampling') + 1}" for position in range(9))
        self.assertEqual(found["records"]["sampling"]["reasons"],
                         [{"configuration": "w8-mtp", "check": "kv_capacity_reached", "where": where}])
        self.assertEqual((found["primary"]["complete"], found["selection"]["chosen"]), (True, "w8"))

    def test_positions_and_discarded_conversations_out_of_the_plan_order(self):
        rows = records([N, M], example)
        first, second = at(rows, M, 3, 3), at(rows, M, 3, 4)
        rows[first]["position"], rows[second]["position"] = 4, 3
        found = self.assertIncomplete(rows, "w8-mtp", "order", f"r.jsonl:{first + 1}")
        self.assertIn({"configuration": "w8-mtp", "check": "order", "where": f"r.jsonl:{second + 1}"},
                      found["records"]["greedy-4096"]["reasons"])
        rows = records([N, M], example)
        place = at(rows, M, 2, 0)
        other = order(4096, 2)[1]
        rows[place].update(input_id=other, input_sha256=INPUTS[other]["input_sha256"])
        self.assertIncomplete(rows, "w8-mtp", "order", f"r.jsonl:{place + 1}")
        rows = records([N, M], example)
        place = at(rows, M, 2, 6)
        rows[place]["discarded"] = True
        self.assertIncomplete(rows, "w8-mtp", "order", f"r.jsonl:{place + 1}")
        rows = records([N, M], example)
        rows[at(rows, M, 1, 8)]["round"] = 4
        self.assertIncomplete(rows, "w8-mtp", "order", f"r.jsonl:{at(rows, M, 4, 8) + 1}")

    def test_lengths_that_do_not_ascend_within_a_process(self):
        rows = records([N, M], example)
        start = at(rows, M, 1, 0, length=512)
        block = rows[start:start + 9]
        del rows[start:start + 9]
        rows[start + 9:start + 9] = block
        moved = at(rows, M, 1, 0, length=512)
        for record in GREEDY:
            self.assertIncomplete(rows, "w8-mtp", "order", f"r.jsonl:{moved + 1}", record)

    def test_a_process_record_that_is_missing_or_does_not_match_its_process(self):
        rows = records([N, M], example)
        del rows[process_at(rows, M, 2)]
        for record in GREEDY:
            self.assertIncomplete(rows, "w8-mtp", "process", "round 2: no process record", record)
        for change in (lambda row: row["loads"]["main"].update(cached=False),
                       lambda row: row["loads"]["drafter"].update(cached=False), lambda row: row.update(cold=True)):
            rows = records([N, M], example)
            place = process_at(rows, M, 1)
            change(rows[place])
            self.assertIncomplete(rows, "w8-mtp", "process", f"r.jsonl:{place + 1}")
        rows = records([N, M], example)
        place = process_at(rows, M, 0)
        rows[place]["loads"]["main"]["cached"] = True
        self.assertIncomplete(rows, "w8-mtp", "process", f"r.jsonl:{place + 1}", "cold")
        rows = records([N, M], example)
        place = process_at(rows, M, 1, "sampling")
        rows[place]["round"] = 2
        self.assertIncomplete(rows, "w8-mtp", "process", f"r.jsonl:{place + 1}", "sampling")
        self.assertIncomplete(rows, "w8-mtp", "process", "round 1: no process record", "sampling")

    def test_rows_that_cannot_be_read_are_reasons_and_not_skipped(self):
        for text in ("{", json.dumps({**records([M])[0], "total_seconds": float("nan")}), "[]",
                     json.dumps({**records([M])[0], "mode": "beam"})):
            with self.subTest(text[:20]):
                rows = records([N, M], example)
                broken = at(rows, N, 1, 1, length=512)
                rows[broken] = text
                found = self.assertIncomplete(rows, None, "malformed", f"r.jsonl:{broken + 1}")
                self.assertTrue(all(not record["complete"] for record in found["records"].values()))
        for key, value in (("total_seconds", None), ("total_seconds", -1.0), ("total_seconds", True),
                           ("total_seconds", 10 ** 400), ("kv_capacity_start", 2 ** 63), ("speculation", None),
                           ("steps", {"count": 255, "seconds": 25.5}), ("discarded", 0)):
            with self.subTest(key):
                rows = records([N, M], example)
                place = at(rows, M, 1, 1)
                rows[place][key] = value
                self.assertIncomplete(rows, "w8-mtp", "malformed", f"r.jsonl:{place + 1}: {key}")
        rows = records([N, M], example)
        place = at(rows, M, 1, 1)
        del rows[place]["kv_capacity_end"]
        self.assertIncomplete(rows, "w8-mtp", "malformed", f"r.jsonl:{place + 1}: kv_capacity_end")

    def test_an_incomplete_preliminary_configuration_makes_the_comparison_incomplete(self):
        preliminary = configuration("w8-mtp", drafts=7, eligibility="preliminary")
        rows = records([N, preliminary], example)
        input_id = rows.pop(at(rows, preliminary, 1, 4))["input_id"]
        self.assertIncomplete(rows, "w8-mtp", "missing", f"round 1, position 4: {input_id}",
                              entries=(N, preliminary))

    def test_a_secondary_record_does_not_decide_the_comparison(self):
        for record, place in (("greedy-512", (M, 2, 4, "greedy", 512)), ("greedy-16384", (M, 3, 1, "greedy", 16384)),
                              ("sampling", (M, 1, 3, "sampling")), ("cold", (M, 0, 1))):
            with self.subTest(record):
                rows = records([N, M], example)
                rows[at(rows, *place)]["error"] = "stopped"
                found = summarized([N, M], rows)
                self.assertEqual([name for name, value in found["records"].items() if not value["complete"]], [record])
                self.assertIsNone(found["records"][record]["configurations"]["w8-mtp"])
                self.assertEqual((found["primary"]["complete"], found["selection"]["chosen"]), (True, "w8"))


class SecondaryRecordTests(unittest.TestCase):
    def test_lengths_rounds_and_times(self):
        def total(name, input_id, number, mode):
            length, place = INPUTS[input_id]["token_count"], index(input_id)
            return {512: 10.0 + number + place, 4096: 50.0 + 2 * number + place, 16384: 100.0 + 10 * place}[length]

        rows = records([N], total)
        for number in (1, 2, 3):
            for position in range(1, 9):
                row = rows[at(rows, N, number, position)]
                row.update(prefill_seconds=20.0 + index(row["input_id"]), ttft_seconds=20.5 + index(row["input_id"]),
                           decode_seconds_per_token=0.0625 * number)
        found = summarized([N], rows)["records"]
        self.assertEqual(found["greedy-512"]["configurations"]["w8"]["total_seconds"],
                         {"median": 15.5, "min": 11.0, "max": 20.0, "rounds": [14.5, 15.5, 16.5], "rounds_min": 14.5,
                          "rounds_max": 16.5})
        value = found["greedy-4096"]["configurations"]["w8"]
        self.assertEqual(value["total_seconds"], {"median": 57.5, "min": 52.0, "max": 63.0,
                                                  "rounds": [55.5, 57.5, 59.5], "rounds_min": 55.5, "rounds_max": 59.5})
        self.assertEqual(found["greedy-16384"]["configurations"]["w8"]["total_seconds"],
                         {"median": 135.0, "min": 100.0, "max": 170.0, "rounds": [135.0] * 3, "rounds_min": 135.0,
                          "rounds_max": 135.0})
        self.assertEqual(value["prefill_seconds"], {"median": 23.5, "min": 20.0, "max": 27.0, "rounds": [23.5] * 3,
                                                    "rounds_min": 23.5, "rounds_max": 23.5})
        self.assertEqual(value["ttft_seconds"]["median"], 24.0)
        self.assertEqual(value["decode_seconds_per_token"], {"median": 0.125, "min": 0.0625, "max": 0.1875,
                                                             "rounds": [0.0625, 0.125, 0.1875], "rounds_min": 0.0625,
                                                             "rounds_max": 0.1875})
        self.assertAlmostEqual(value["prefill_rate_median"], (4096 / 24 + 4096 / 23) / 2, places=9)
        self.assertEqual(found["greedy-512"]["configurations"]["w8"]["prefill_rate_median"], 128.0)
        self.assertAlmostEqual(value["steps"]["seconds_per_step_median"], 0.1, places=12)
        self.assertEqual(value["conversations"], 24)

    def test_differences_with_speculation_per_input_and_round(self):
        steps = [[1, -2, 3], [-1, -1, 5], [0, 0, 1], [2, 2, 2], [-3, 4, -1], [0.5, 0.25, 0.75], [-0.5, -0.25, 10],
                 [7, -7, 0]]

        def total(name, input_id, number, mode):
            return 50.0 + (steps[index(input_id)][number - 1] if name == "w8-mtp" and number else 0)

        found = summarized([N, M], records([N, M], total))["differences"]
        medians = [1, -1, 0, 2, -1, 0.5, -0.25, 0]
        inputs = {input_id: {"rounds": steps[place], "median": medians[place]}
                  for place, input_id in enumerate(BASES[4096])}
        self.assertEqual(found, {"w8-mtp": {"baseline": "w8", "positive": 3, "inputs": inputs}})
        half = configuration("fp16", role="fp16")
        found = summarized([half, N, M], records([half, N, M], total))["differences"]
        self.assertEqual((found["w8-mtp"]["baseline"], found["w8-mtp"]["positive"]), ("w8", 3))
        found = summarized([half, M], records([half, M], total))["differences"]
        self.assertEqual(found, {"w8-mtp": {"baseline": None, "inputs": None, "positive": None}})

    def test_sampling_cold_and_memory(self):
        def total(name, input_id, number, mode):
            return 60.0 if mode == "sampling" else 70.0 if number == 0 else 50.0

        rows = records([N, M], total)
        for position in range(1, 9):
            rows[at(rows, N, 1, position, "sampling")]["decode_seconds_per_token"] = 0.078125
        found = summarized([N, M], rows)
        sampling = found["records"]["sampling"]["configurations"]["w8"]
        self.assertEqual(sampling["total_seconds"], {"median": 60.0, "min": 60.0, "max": 60.0, "rounds": [60.0],
                                                     "rounds_min": 60.0, "rounds_max": 60.0})
        self.assertEqual(sampling["conversations"], 8)
        self.assertEqual(sampling["ratio_to_greedy"], {"prefill_seconds": 1.0, "ttft_seconds": 1.0,
                                                       "decode_seconds_per_token": 1.25, "total_seconds": 1.2})
        cold = found["records"]["cold"]["configurations"]["w8-mtp"]
        load = {"cached": False, "specialize_seconds": 300.0, "total_seconds": 360.0}
        self.assertEqual((cold["conversations"], cold["total_seconds"]["median"], cold["loads"]),
                         (1, 70.0, {"main": load, "drafter": load}))
        self.assertEqual([(entry["configuration"], entry["mode"], entry["round"], entry["cold"])
                          for entry in found["processes"]],
                         [(name, mode, number, number == 0) for name in ("w8", "w8-mtp")
                          for mode, number in (("greedy", 0), ("greedy", 1), ("greedy", 2), ("greedy", 3),
                                               ("sampling", 1))])
        copied = ("cold", "seed", "commit", "build", "os_build", "machine", "model_revision", "sampler", "loads",
                  "memory")
        self.assertEqual(found["processes"][-1], {"configuration": "w8-mtp", "mode": "sampling", "round": 1,
                                                  **{key: process(M, 1, "sampling")[key] for key in copied}})

    def test_first_stop_and_speculation(self):
        rows = records([N, M])
        for place, stop in ((at(rows, N, 1, 1), {"position": 99, "seconds": 10.0, "tokens_after": 156}),
                            (at(rows, N, 2, 1), {"position": 199, "seconds": 20.0, "tokens_after": 56})):
            rows[place]["first_stop"] = {**stop, "rounds_after": None, "drafted_after": None, "accepted_after": None}
        for place, after in ((at(rows, M, 1, 1), (30, 100, 20)), (at(rows, M, 3, 8), (40, 100, 30))):
            rows[place]["first_stop"] = {"position": 0, "seconds": 1.0, "tokens_after": 255,
                                         **dict(zip(("rounds_after", "drafted_after", "accepted_after"), after))}
        for number in (1, 2, 3):
            for position in range(1, 9):
                row = rows[at(rows, M, number, position)]
                row["speculation"]["rounds"] = 64 if index(row["input_id"]) < 5 else 32
        found = summarized([N, M], rows)["records"]["greedy-4096"]["configurations"]
        self.assertEqual(found["w8"]["first_stop"], {"conversations": 2, "seconds_median": 15.0,
                                                     "tokens_after_median": 106.0})
        self.assertEqual(found["w8-mtp"]["first_stop"], {"conversations": 2, "seconds_median": 1.0,
                                                         "tokens_after_median": 255, "acceptance_before": 334 / 696,
                                                         "acceptance_after": 0.25})
        self.assertEqual(found["w8-mtp"]["speculation"], {"tokens_per_round_median": 4.0,
                                                          "drafter_seconds_per_round_median": 0.0625,
                                                          "verification_seconds_per_round_median": 0.25,
                                                          "copy_seconds_per_round_median": 0.015625})
        self.assertNotIn("steps", found["w8-mtp"])
        self.assertNotIn("speculation", found["w8"])


class CommandTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.folder = Path(directory.name)
        self.list = self.folder / "configurations.json"
        self.list.write_text(json.dumps([{**N, "folder": str(self.folder)},
                                         configuration("w8-mtp", drafts=7, eligibility="preliminary")]),
                             encoding="utf-8")
        rows = records([N, M], example)
        for row in rows:
            if row["record"] == "process":
                for part in (row, row["loads"]["main"], row["memory"]):
                    part["folder"] = str(self.folder)
        self.paths = [self.folder / "n" / "n.jsonl", self.folder / "m" / "m.jsonl"]
        for path, entry in zip(self.paths, (N, M)):
            path.parent.mkdir()
            path.write_text("".join(json.dumps(row) + "\n" for row in rows if row["configuration"] == identity(entry)),
                            encoding="utf-8")

    def command(self, *extra):
        arguments = ["llm", "performance-summary", "--records", *map(str, self.paths), "--configurations",
                     str(self.list), "--output", str(self.folder / "summary.json"), *extra]
        with mock.patch.object(sys, "argv", arguments), mock.patch("builtins.print"):
            return cli.main()

    def test_the_command_writes_the_summary_and_the_markdown(self):
        self.assertEqual(self.command("--markdown", str(self.folder / "summary.md")), 0)
        found = items.read_json(self.folder / "summary.json")
        self.assertEqual(list(found), ["plan", "files", "configurations", "records", "primary", "selection",
                                       "if_all_eligible", "differences", "processes"])
        self.assertEqual(found["plan"], {"version": PLAN["version"], "document": PLAN["document"],
                                         "sha256": CONTEXT["sha256"]})
        self.assertEqual([entry["name"] for entry in found["files"]["records"]], ["n.jsonl", "m.jsonl"])
        self.assertEqual(found["files"]["configurations"], {"name": "configurations.json",
                                                            "sha256": items.sha256(self.list)})
        self.assertEqual((found["selection"]["chosen"], found["if_all_eligible"]["chosen"]), ("w8", "w8"))
        text = (self.folder / "summary.md").read_text(encoding="utf-8")
        for line in ("| `w8` | eligible | 50.000 | 50.000 | 50.000 |",
                     "| `w8-mtp` | preliminary | 40.000 | 40.000 | 60.000 |",
                     "`w8` is selected by the rule `smallest_primary_metric`.",
                     "| `w8` | 4096 | 32.000 [32.000–32.000] | 32.500 [32.500–32.500] | 62.50 [62.50–62.50] | "
                     "50.000 [50.000–50.000] | 50.000, 50.000, 50.000 | 128.0 |",
                     f"| `{BASES[4096][0]}` | 10.000 | 10.000 | 10.000 | 10.000 |"):
            self.assertIn(line, text)
        for written in (text, (self.folder / "summary.json").read_text(encoding="utf-8")):
            self.assertNotIn(str(self.folder), written)
            self.assertNotIn("input_ids", written)

    def test_the_same_file_for_both_outputs_is_refused(self):
        path = self.folder / "summary.json"
        for other in (path, self.folder / "n" / ".." / "SUMMARY.json", Path(os.path.relpath(path))):
            with self.subTest(str(other)):
                with self.assertRaisesRegex(ValueError, "different files"):
                    self.command("--markdown", str(other))
                self.assertEqual(sorted(entry.name for entry in self.folder.iterdir()),
                                 ["configurations.json", "m", "n"])

    def test_outputs_that_are_symbolic_links_are_refused(self):
        output, markdown, target = (self.folder / name for name in ("summary.json", "summary.md", "target.json"))
        for linked in ([output], [markdown], [output, markdown]):
            with self.subTest([path.name for path in linked]):
                for path in linked:
                    path.symlink_to(target)
                with self.assertRaisesRegex(ValueError, "symbolic link"):
                    self.command("--markdown", str(markdown))
                self.assertFalse(target.exists())
                self.assertEqual([path.name for path in (output, markdown) if path.exists() or path.is_symlink()],
                                 [path.name for path in linked])
                for path in linked:
                    path.unlink()

    def test_an_output_that_appears_before_writing_is_not_followed(self):
        output, target = self.folder / "summary.json", self.folder / "target.json"
        original = summary.markdown

        def racing(found):
            output.symlink_to(target)
            return original(found)

        with mock.patch.object(summary, "markdown", racing), self.assertRaises(FileExistsError):
            self.command("--markdown", str(self.folder / "summary.md"))
        self.assertFalse(target.exists())
        self.assertFalse((self.folder / "summary.md").exists())

    def test_a_configuration_list_that_is_not_utf8_is_refused(self):
        for encoding in ("utf-16", "utf-32"):
            with self.subTest(encoding):
                self.list.write_bytes(json.dumps([N, M]).encode(encoding))
                with self.assertRaises(UnicodeDecodeError):
                    self.command()
                self.assertFalse((self.folder / "summary.json").exists())

    def test_unreadable_rows_are_reported_with_exit_status_0(self):
        count = len(self.paths[1].read_text(encoding="utf-8").splitlines())
        with self.paths[1].open("a", encoding="utf-8") as stream:
            stream.write("\n  \nnot json\n")
        self.assertEqual(self.command(), 0)
        found = items.read_json(self.folder / "summary.json")
        self.assertEqual(found["records"]["greedy-4096"]["reasons"],
                         [{"configuration": None, "check": "malformed", "where": f"m.jsonl:{count + 3}"}])
        self.assertEqual(found["files"]["records"][1]["rows"], count + 1)

    def test_inputs_that_cannot_be_used_stop_without_writing(self):
        (self.folder / "summary.json").write_text("{}", encoding="utf-8")
        with self.assertRaises(FileExistsError):
            self.command()
        (self.folder / "summary.json").unlink()
        self.paths[1] = self.paths[1].replace(self.paths[1].with_name("n.jsonl"))
        with self.assertRaisesRegex(ValueError, "different names"):
            self.command()
        self.assertFalse((self.folder / "summary.json").exists())
        for entries in ([], {"w8": N}, [{**N, "role": "w16"}], [{**N, "eligibility": "approved"}],
                        [{**N, "draft_count": 7}], [{**M, "draft_count": 0}], [N, {**M, "name": "w8"}],
                        [N, {**N, "name": "w8-copy"}], [{**N, "name": "w8 | w4"}], [{**N, "name": "w8\nw4"}],
                        [{**N, "name": " "}], [{key: value for key, value in N.items() if key != "drafter_hash"}]):
            with self.subTest(entries):
                self.list.write_text(json.dumps(entries), encoding="utf-8")
                with self.assertRaises(ValueError):
                    summary.configurations(self.list)

    def test_fixed_files_that_differ_from_the_plan_are_refused(self):
        root = self.folder / "repository"
        tools = root / "Tools" / "LLMEvaluation"
        (tools / "sets").mkdir(parents=True)
        (root / "docs" / "specs").mkdir(parents=True)
        for name in (performance.PLAN, performance.FIXED):
            shutil.copyfile(items.ROOT / name, tools / name)
        shutil.copyfile(items.ROOT.parents[1] / PLAN["document"], root / PLAN["document"])
        self.assertEqual(summary.load(tools)["sha256"], CONTEXT["sha256"])
        with (tools / performance.FIXED).open("a", encoding="utf-8") as stream:
            stream.write("\n")
        with self.assertRaisesRegex(ValueError, "sets/performance.json"):
            summary.load(tools)


if __name__ == "__main__":
    unittest.main()
