import hashlib
import json
import random
import re
from types import SimpleNamespace
import unittest

from Tools.LLMEvaluation import items, performance, selection
from Tools.LLMEvaluation.layer1 import tokens_sha256
from Tools.LLMEvaluation.synthetic.generate import generate

BUNDLE = performance.load()
FRAME = BUNDLE["contract"]["generation"]["template"]
SPECIAL = {"<bos>": 2, "<|turn>": 105, "<turn|>": 106, "<|channel>": 100, "<channel|>": 101}
NAMES = {value: key for key, value in SPECIAL.items()}
SPLIT = re.compile("(" + "|".join(map(re.escape, SPECIAL)) + ")")
REPOSITORY = items.ROOT.parents[1]


class Characters:
    def __init__(self, weight):
        self.weight = weight

    def encode(self, text, add_special_tokens=False):
        ids = []
        for part in SPLIT.split(text):
            ids += [SPECIAL[part]] if part in SPECIAL else [1000 + ord(letter) for letter in part
                                                             for _ in range(self.weight)]
        return SimpleNamespace(ids=ids)


class Template:
    def render(self, messages, **arguments):
        return FRAME["prefix"] + messages[0]["content"].strip() + FRAME["suffix"]


def counter(weight=1):
    made = object.__new__(selection.Counter)
    made.tokenizer, made.template, made.frame, made.special = Characters(weight), Template(), FRAME, set(SPECIAL.values())
    made.expected = made.specials(made.tokenizer.encode(FRAME["prefix"] + "x" + FRAME["suffix"]).ids)
    made.versions = {"python": "test", "tokenizers": "test", "jinja2": "test"}
    return made


def decode(ids):
    return "".join(NAMES.get(token) or chr(token - 1000) for token in ids)


def synthetic(marker=""):
    jsquad = {f"a{a}": {"paragraphs": {f"a{a}p{p}": f"題{a} [SEP] {marker}" + "本文の文です。" * (2 + a * p % 5)
                                       for p in range(6)},
                        "questions": {f"a{a}p{p}q0": {"paragraph": f"a{a}p{p}", "question": f"題{a}の段落{p}には何がありますか",
                                                      "answers": ["文"]} for p in range(6)}}
              for a in range(1, 13)}
    return {"jsquad": jsquad,
            "humaneval": {n: {"prompt": f"\ndef task_{n}(x):\n    \"\"\"Return x times {n}.\"\"\"\n"} for n in range(12)},
            "mbpp": {n: {"prompt": f"Write a function that adds {n} to a number."} for n in range(11, 41)}}


DATA = synthetic()


def changed(**plan):
    return {**BUNDLE, "plan": {**BUNDLE["plan"], "lengths": [700, 1100], **plan}}


def unit_text(key):
    if ":" in key:
        name, number = key.split(":")
        return DATA[name][int(number)]["prompt"].strip()
    return DATA["jsquad"][key.split("p")[0]]["paragraphs"][key]


def task_text(row):
    prompts, source = BUNDLE["prompts"], row["task"]
    if row["kind"] == "free-ja":
        return {value["id"]: value["text"] for value in prompts["free-ja"]}[source["instruction"]]
    if row["kind"] == "reading-ja":
        article = DATA["jsquad"][source["article"]]
        question = article["questions"][source["question"]]
        return prompts["ja-reading"].format(context=article["paragraphs"][question["paragraph"]],
                                            question=question["question"])
    if row["kind"] == "code":
        return prompts["code-gen-he"].format(prompt=DATA["humaneval"][source["task"]]["prompt"])
    return extracted(source["index"], source["records"])


def extracted(index, records):
    settings = next(value["generator"] for value in BUNDLE["contract"]["categories"] if value["id"] == "synth-long-4k")
    return generate({"id": "performance:extract", "generator": settings}, index, BUNDLE["plan"]["seed"],
                    BUNDLE["prompts"], BUNDLE["vocabulary"], records)["content"]


def ending(row):
    separator = BUNDLE["plan"]["separators"][BUNDLE["plan"]["kinds"][row["kind"]]]
    return separator + "\n\n" + task_text(row)


class PerformanceInputTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.bundle = changed()
        cls.rows, cls.inputs = performance.build(cls.bundle, DATA, counter())

    def test_every_input_has_exactly_the_target_length(self):
        self.assertEqual([row["id"] for row in self.rows],
                         [f"perf-{kind}-{length}-{number:02d}" for kind in BUNDLE["plan"]["kinds"]
                          for length in (700, 1100) for number in (1, 2)])
        for row, value in zip(self.rows, self.inputs):
            self.assertEqual((row["token_count"], len(value["input_ids"])), (row["length"], row["length"]))
            self.assertEqual(value, {"id": row["id"], "input_ids": value["input_ids"], "max_new_tokens": 256,
                                     "input_sha256": tokens_sha256(value["input_ids"])})
            self.assertEqual(row["input_sha256"], value["input_sha256"])

    def test_the_frame_and_its_control_tokens_are_kept(self):
        for value in self.inputs:
            text = decode(value["input_ids"])
            self.assertTrue(text.startswith(FRAME["prefix"]) and text.endswith(FRAME["suffix"]))
            self.assertEqual([token for token in value["input_ids"] if token < 1000], [2, 105, 106, 105, 100, 101])
        with self.assertRaisesRegex(ValueError, "special tokens outside the recorded frame"):
            performance.build(changed(kinds={"free-ja": "ja"}), synthetic("<turn|>"), counter())

    def test_the_task_part_ends_the_input_uncut_and_only_the_last_unit_is_cut(self):
        for row, value in zip(self.rows, self.inputs):
            texts = [unit_text(key) for key in row["units"]]
            self.assertLessEqual(row["cut"], len(texts[-1]))
            material = "\n\n".join(texts[:-1] + [texts[-1][:row["cut"]]])
            self.assertEqual(decode(value["input_ids"]), FRAME["prefix"] + material + "\n\n" + ending(row) + FRAME["suffix"])
            self.assertEqual(row["task_tokens"], len(counter().tokenizer.encode(FRAME["prefix"] + ending(row)
                                                                                + FRAME["suffix"]).ids))
            if row["kind"] == "reading-ja":
                self.assertNotIn(row["task"]["article"], {key.split("p")[0] for key in row["units"]})
            if row["kind"] == "code":
                self.assertNotIn(f"humaneval:{row['task']['task']}", row["units"])

    def test_the_same_seed_gives_the_same_ids_and_another_seed_does_not(self):
        self.assertEqual(performance.build(self.bundle, DATA, counter()), (self.rows, self.inputs))
        fixed, data = performance.document(self.bundle, self.rows, self.inputs, counter())
        self.assertEqual(fixed["inputs"], {"count": 16, "max_new_tokens": 256, "sha256": hashlib.sha256(data).hexdigest()})
        self.assertEqual(data, "".join(items.canonical(value) + "\n" for value in self.inputs).encode("utf-8"))
        _, others = performance.build(changed(seed=4), DATA, counter())
        self.assertNotEqual([value["input_sha256"] for value in others], [value["input_sha256"] for value in self.inputs])

    def test_a_length_that_cannot_be_reached_stops_with_an_error(self):
        with self.assertRaisesRegex(ValueError, "perf-free-ja-1001-01: no cut in 3 last units reaches 1001 tokens"):
            performance.build(changed(kinds={"free-ja": "ja"}, lengths=[1001], attempts=3), DATA, counter(weight=2))
        with self.assertRaisesRegex(ValueError, "perf-free-ja-40-01: no task part fits 40 tokens"):
            performance.build(changed(lengths=[40]), DATA, counter())

    def test_the_items_of_a_kind_take_different_tasks(self):
        for kind in BUNDLE["plan"]["kinds"]:
            tasks = [json.dumps(row["task"], sort_keys=True) for row in self.rows if row["kind"] == kind]
            self.assertEqual(len(set(tasks)), 4)

    def test_a_task_part_longer_than_the_target_is_passed_over_and_counted(self):
        order = random.Random(f"{BUNDLE['plan']['seed']}:performance:free-ja").sample(["one", "two"], 2)
        bundle = changed(kinds={"free-ja": "ja"}, lengths=[300], per_kind=1)
        bundle["prompts"] = {**BUNDLE["prompts"], "free-ja": [{"id": order[0], "kind": "long", "text": "長" * 400},
                                                              {"id": order[1], "kind": "short", "text": "短い指示です。"}]}
        rows, _ = performance.build(bundle, DATA, counter())
        self.assertEqual((rows[0]["task"], rows[0]["reselected"]), ({"instruction": order[1]}, 1))

    def test_extraction_keeps_the_largest_record_count_within_half_the_target(self):
        count = counter().count
        separator = BUNDLE["plan"]["separators"]["ja"] + "\n\n"
        for row in self.rows:
            if row["kind"] == "extract":
                index, records = row["task"]["index"], row["task"]["records"]
                self.assertLessEqual(count(separator + extracted(index, records)), row["length"] // 2)
                self.assertGreater(count(separator + extracted(index, records + 1)), row["length"] // 2)


def describe(item):
    task = ", ".join(f"{key}: {value}" for key, value in sorted(item["task"].items()))
    return " | ".join([task, str(len(item["units"])), str(item["cut"]), str(item["task_tokens"]), str(item["reselected"]),
                       ", ".join(item["overlap"]) or "–"])


class PlanDocumentTests(unittest.TestCase):
    def test_the_plan_document_agrees_with_its_files(self):
        plan = BUNDLE["plan"]
        text = (REPOSITORY / plan["document"]).read_text(encoding="utf-8")
        self.assertIn(f"| Version | `{plan['version']}` |", text)
        self.assertIn(f"| Frozen | {plan['frozen']} |", text)
        self.assertIn(f"| Quality contract | `{plan['contract_version']}` |", text)
        table = dict(re.findall(r"^\| `([^`]+)` \| `([0-9a-f]{64})` \|$", text, re.MULTILINE))
        self.assertEqual(table, {path: items.sha256(REPOSITORY / path) for path in (
            "docs/specs/gemma4-31b-quality-contract.md", "Tools/LLMEvaluation/contract.json",
            f"Tools/LLMEvaluation/{performance.PLAN}", f"Tools/LLMEvaluation/{performance.FIXED}")})
        fixed = items.read_json(items.ROOT / performance.FIXED)
        self.assertEqual((fixed["plan_version"], fixed["contract_version"]), (plan["version"], plan["contract_version"]))
        rows = re.findall(r"^\| `(perf-[^`]+)` \| (.+) \|$", text, re.MULTILINE)
        self.assertEqual(rows, [(item["id"], describe(item)) for item in fixed["items"]])


if __name__ == "__main__":
    unittest.main()
