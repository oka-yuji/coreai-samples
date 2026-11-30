import hashlib
from pathlib import Path
import random

from Tools.LLMEvaluation import items
from Tools.LLMEvaluation.layer1 import tokens_sha256
from Tools.LLMEvaluation.synthetic.generate import generate

PLAN = "performance-plan.json"
FIXED = "sets/performance.json"
BREAK = "\n\n"
SOURCES = ("jsquad", "humaneval", "mbpp")
WORDING = ("free-ja", "ja-reading", "code-gen-he", "synth-long")
QUALITY = {"free-ja": ("instruction", {"free-ja"}),
           "reading-ja": ("article", {"ja-reading", "long-ja-4k", "long-ja-16k"}),
           "code": ("task", {"code-gen-he", "code-fix"})}


def load(root=items.ROOT):
    bundle = items.load(root)
    bundle["plan"] = items.read_json(Path(root) / PLAN)
    return bundle


def tasks(kind, data, bundle):
    prompts, rng = bundle["prompts"], random.Random(f"{bundle['plan']['seed']}:performance:{kind}")
    if kind == "free-ja":
        texts = {row["id"]: row["text"] for row in prompts["free-ja"]}
        for key in rng.sample(sorted(texts), len(texts)):
            yield {"instruction": key}, texts[key]
    elif kind == "reading-ja":
        usable = {name: sorted(key for key, row in article["questions"].items()
                               if row["question"] == row["question"].strip())
                  for name, article in data["jsquad"].items()}
        names = sorted(name for name, keys in usable.items() if keys)
        for name in rng.sample(names, len(names)):
            key = rng.choice(usable[name])
            row = data["jsquad"][name]["questions"][key]
            context = data["jsquad"][name]["paragraphs"][row["paragraph"]]
            yield {"article": name, "question": key}, prompts["ja-reading"].format(context=context, question=row["question"])
    elif kind == "code":
        for key in rng.sample(sorted(data["humaneval"]), len(data["humaneval"])):
            yield {"task": key}, prompts["code-gen-he"].format(prompt=data["humaneval"][key]["prompt"])
    else:
        raise ValueError(f"Unknown kind: {kind}")


def extract(index, length, separator, bundle, count):
    settings = next(value["generator"] for value in bundle["contract"]["categories"] if value["id"] == "synth-long-4k")
    found = None
    for records in range(2, length):
        try:
            made = generate({"id": "performance:extract", "generator": settings}, index, bundle["plan"]["seed"],
                            bundle["prompts"], bundle["vocabulary"], records)
        except ValueError:
            continue
        if count(separator + made["content"]) > length // 2:
            break
        found = {"index": index, "template": made["template"], "records": records}, made["content"]
    if found is None:
        raise ValueError(f"performance:extract:{index}: no record count fits half of {length} tokens")
    return found


def chosen(name, candidates, length, separator, count):
    passed = 0
    for source, task in candidates:
        if count(separator + task) <= length:
            return source, task, passed
        passed += 1
    raise ValueError(f"{name}: no task part fits {length} tokens")


def units(kind, data):
    if kind == "code":
        return ([(f"humaneval:{key}", row["prompt"].strip()) for key, row in sorted(data["humaneval"].items())]
                + [(f"mbpp:{key}", row["prompt"].strip()) for key, row in sorted(data["mbpp"].items())])
    return sorted((key, text.strip()) for article in data["jsquad"].values() for key, text in article["paragraphs"].items())


def own(kind, source, key):
    return ((kind == "reading-ja" and key.split("p")[0] == source["article"])
            or (kind == "code" and key == f"humaneval:{source['task']}"))


def fit(name, order, ending, length, attempts, count):
    keys, texts, failures = [], [], 0
    for key, text in order:
        tokens = count(BREAK.join(texts + [text]) + BREAK + ending)
        if tokens < length:
            keys.append(key)
            texts.append(text)
            continue
        for cut in [len(text)] if tokens == length else range(len(text) - 1, 0, -1):
            content = BREAK.join(texts + [text[:cut]]) + BREAK + ending
            if count(content) == length:
                return keys + [key], cut, content
        failures += 1
        if failures == attempts:
            raise ValueError(f"{name}: no cut in {attempts} last units reaches {length} tokens")
    raise ValueError(f"{name}: the auxiliary units do not reach {length} tokens")


def overlap(kind, source, bundle):
    if kind not in QUALITY:
        return []
    field, categories = QUALITY[kind]
    return sorted(entry["id"] for name in items.SETS for entry in bundle["sets"][name]["items"]
                  if entry["category"] in categories and entry["source"][field] == source[field])


def build(bundle, data, counter):
    plan, frame = bundle["plan"], counter.frame
    if plan["contract_version"] != bundle["contract"]["version"]:
        raise ValueError("The plan names another contract version")
    rows, inputs = [], []
    for kind, language in plan["kinds"].items():
        separator = plan["separators"][language] + BREAK
        candidates = None if kind == "extract" else tasks(kind, data, bundle)
        pool, index = units(kind, data), 0
        for length in plan["lengths"]:
            for number in range(1, plan["per_kind"] + 1):
                name, seed = f"perf-{kind}-{length}-{number:02d}", f"{plan['seed']}:performance:{kind}:{length}:{number:02d}"
                if candidates is None:
                    source, task = extract(index, length, separator, bundle, counter.count)
                    passed, index = 0, index + 1
                else:
                    source, task, passed = chosen(name, candidates, length, separator, counter.count)
                order = [unit for unit in random.Random(seed).sample(pool, len(pool)) if not own(kind, source, unit[0])]
                keys, cut, content = fit(name, order, separator + task, length, plan["attempts"], counter.count)
                if counter.verify(content) != length or not content.endswith(BREAK + separator + task):
                    raise ValueError(f"{name}: the input lost its length or its task part")
                ids = counter.tokenizer.encode(frame["prefix"] + content + frame["suffix"], add_special_tokens=False).ids
                rows.append({"id": name, "kind": kind, "length": length, "seed": seed, "task": source, "reselected": passed,
                             "task_tokens": counter.count(separator + task), "units": keys, "cut": cut,
                             "token_count": len(ids), "input_sha256": tokens_sha256(ids),
                             "overlap": overlap(kind, source, bundle)})
                inputs.append({"id": name, "input_ids": ids, "input_sha256": tokens_sha256(ids),
                               "max_new_tokens": plan["max_new_tokens"]})
    return rows, inputs


def document(bundle, rows, inputs, counter):
    contract, plan, prompts = bundle["contract"], bundle["plan"], bundle["prompts"]
    data = "".join(items.canonical(value) + "\n" for value in inputs).encode("utf-8")
    files = contract["model"]["files"]
    return {"plan_version": plan["version"], "contract_version": contract["version"],
            "selected_with": {**counter.versions, "tokenizer_sha256": files["tokenizer.json"]["sha256"],
                              "chat_template_sha256": files["chat_template.jinja"]["sha256"]},
            "sources": {name: contract["sources"][name]["sha256"] for name in SOURCES},
            "wording": {**{f"separator:{key}": items.digest(text) for key, text in plan["separators"].items()},
                        **{key: items.digest(prompts[key]) for key in WORDING}},
            "inputs": {"count": len(inputs), "max_new_tokens": plan["max_new_tokens"],
                       "sha256": hashlib.sha256(data).hexdigest()},
            "items": rows}, data


def make(bundle, datasets, counter):
    rows, inputs = build(bundle, items.Sources(bundle["contract"], datasets), counter)
    return document(bundle, rows, inputs, counter)
