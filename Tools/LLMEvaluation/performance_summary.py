import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import unicodedata

from Tools.LLMEvaluation import items, performance

ROLES = ("fp16", "w8", "w4")
ELIGIBILITY = ("eligible", "preliminary")
MODES = ("greedy", "sampling")
ROUNDS, SHIFT, PRIMARY, LIMIT = 3, 3, 4096, 2 ** 63
TIMES = ("prefill_seconds", "ttft_seconds", "decode_seconds_per_token", "total_seconds")
PARTS = ("drafter", "verification", "copy")
MEMORY = ("resident_size", "phys_footprint", "max_resident_size", "lifetime_peak_footprint")
COPIED = ("cold", "seed", "commit", "build", "os_build", "machine", "model_revision", "sampler", "loads", "memory")
READING = ("The leading candidates are the target with the smallest primary metric and every other target whose raw "
           "range overlaps its range as closed intervals. Overlaps among the other targets are not followed: the "
           "contract and the plan do not define the leading candidates further for three or more targets.")
NOTE = "Every configuration is treated as eligible here. This is a reference, not a selection."


def seconds(value):
    return type(value) in (int, float) and 0 <= value < LIMIT


def positive(value):
    return seconds(value) and value > 0


def fits(value, kind):
    if isinstance(kind, tuple):
        return any(fits(value, option) for option in kind)
    if isinstance(kind, dict):
        return isinstance(value, dict) and all(key in value and fits(value[key], part) for key, part in kind.items())
    if kind is None:
        return value is None
    if kind is int:
        return type(value) is int and 0 <= value < LIMIT
    return type(value) is kind if isinstance(kind, type) else kind(value)


def known(value, kind):
    if isinstance(kind, tuple):
        kind = next(option for option in kind if fits(value, option))
    return {key: known(value[key], part) for key, part in kind.items()} if isinstance(kind, dict) else value


IDENTITY = {"main_hash": str, "drafter_hash": (str, None), "draft_count": int}
LOAD = {"cached": bool, "specialize_seconds": seconds, "total_seconds": seconds}
SCHEMAS = {
    "conversation": {
        "plan_version": str, "plan_sha256": str, "configuration": IDENTITY, "seed": (int, None), "position": int,
        "discarded": bool, "input_sha256": str, "input_tokens": int, "output_tokens": int, "output_sha256": str,
        "kv_capacity_start": int, "kv_capacity_end": int, **{key: (positive, None) for key in TIMES},
        "first_stop": ({"position": int, "seconds": seconds, "tokens_after": int, "rounds_after": (int, None),
                        "drafted_after": (int, None), "accepted_after": (int, None)}, None),
        "speculation": ({"rounds": int, "drafted_tokens": int, "accepted_tokens": int,
                         **{f"{part}_seconds": seconds for part in PARTS}}, None),
        "steps": ({"count": int, "seconds": seconds}, None), "error": (str, None)},
    "process": {
        "plan_version": str, "plan_sha256": str, "configuration": IDENTITY, "seed": (int, None), "cold": bool,
        **{key: str for key in ("commit", "build", "os_build", "machine", "model_revision")},
        "sampler": (str, None), "loads": {"main": LOAD, "drafter": (LOAD, None)},
        "memory": {key: (int, None) for key in MEMORY}}}
LISTED = {"name": str, "main_hash": str, "role": str, "drafter_hash": (str, None), "draft_count": int,
          "eligibility": str}


def refuse(constant):
    raise ValueError(f"{constant} is not a JSON value")


def identity(configuration):
    return configuration["main_hash"], configuration["drafter_hash"], configuration["draft_count"]


def load(root=items.ROOT):
    root = Path(root)
    plan = items.read_json(root / performance.PLAN)
    data = (root.parents[1] / plan["document"]).read_bytes()
    pinned = dict(re.findall(r"^\| `([^`]+)` \| `([0-9a-f]{64})` \|$", data.decode("utf-8"), re.MULTILINE))
    for name in (performance.PLAN, performance.FIXED):
        if pinned.get(f"Tools/LLMEvaluation/{name}") != items.sha256(root / name):
            raise ValueError(f"{name} differs from its SHA-256 in {plan['document']}")
    fixed = items.read_json(root / performance.FIXED)["items"]
    return {"plan": plan, "sha256": hashlib.sha256(data).hexdigest(), "inputs": {item["id"]: item for item in fixed},
            "bases": {length: [item["id"] for item in fixed if item["length"] == length] for length in plan["lengths"]}}


def configurations(path):
    data = Path(path).read_bytes()
    found = json.loads(data.decode("utf-8"), parse_constant=refuse)
    if not isinstance(found, list) or not found or any(
            not fits(entry, LISTED) or entry["role"] not in ROLES or entry["eligibility"] not in ELIGIBILITY
            or not entry["name"].strip() or not entry["name"].isprintable() or set(entry["name"]) & set("`|")
            or not entry["main_hash"]
            or entry["drafter_hash"] == "" or (entry["drafter_hash"] is None) != (entry["draft_count"] == 0)
            for entry in found):
        raise ValueError("The configuration list must be a JSON array of objects with name, main_hash, role (fp16, w8 "
                         "or w4), drafter_hash, draft_count (0 exactly when drafter_hash is null) and eligibility "
                         "(eligible or preliminary)")
    if len({entry["name"] for entry in found}) != len(found) or len({identity(entry) for entry in found}) != len(found):
        raise ValueError("Each configuration needs its own name and its own assets and draft count")
    return [known(entry, LISTED) for entry in found], hashlib.sha256(data).hexdigest()


def read(paths):
    names = [Path(path).name for path in paths]
    if len(set(names)) != len(names):
        raise ValueError("Record files must have different names: the summary names them by file name only")
    files, lines = [], []
    for path, name in zip(paths, names):
        data = Path(path).read_bytes()
        rows = [(f"{name}:{number}", line) for number, line in enumerate(data.decode("utf-8").split("\n"), 1)
                if line.strip()]
        files.append({"name": name, "sha256": hashlib.sha256(data).hexdigest(), "rows": len(rows)})
        lines += rows
    return files, lines


def rotated(order, number):
    start = SHIFT * (number - 1) % len(order)
    return order[start:] + order[:start]


def placed(order, numbers):
    return {(number, position): turn[max(position, 1) - 1] for number in numbers
            for turn in [rotated(order, number)] for position in range(len(turn) + 1)}


def layouts(bases):
    return {**{f"greedy-{length}": placed(order, range(1, ROUNDS + 1)) for length, order in bases.items()},
            "sampling": placed(bases[PRIMARY], [1]), "cold": {(0, 1): bases[PRIMARY][0]}}


def covered(mode, number, layout):
    if mode == "sampling":
        return ["sampling"]
    return ["cold"] if number == 0 else [name for name in layout if name.startswith("greedy-")]


def identify(row, inputs, layout):
    if (not isinstance(row, dict) or row.get("record") not in ("conversation", "process")
            or row.get("mode") not in MODES or type(row.get("round")) is not int):
        return None
    records = covered(row["mode"], row["round"], layout)
    if row["record"] == "process":
        return records
    if type(row.get("input_id")) is not str or row["input_id"] not in inputs:
        return None
    length = f"greedy-{inputs[row['input_id']]['token_count']}"
    return [length] if length in records else records


def unshaped(row, entry, tokens):
    speculative = entry["draft_count"] > 0
    if row["record"] == "process":
        return [] if (row["loads"]["drafter"] is not None) == speculative else ["loads"]
    stop, found = row["first_stop"], []
    if stop is not None and any((stop[key] is not None) != speculative
                                for key in ("rounds_after", "drafted_after", "accepted_after")):
        found.append("first_stop")
    if row["output_tokens"] == tokens and row["error"] is None:
        found += [key for key, wanted in (("speculation", speculative), ("steps", not speculative))
                  if (row[key] is not None) != wanted]
        found += [key for key in TIMES if row[key] is None]
        part, count = ("speculation", "rounds") if speculative else ("steps", "count")
        if row[part] is not None and row[part][count] == 0:
            found.append(part)
    return found


def unreached(rows, inputs):
    found = []
    for length in sorted({inputs[row["input_id"]]["token_count"] for _, row in rows}):
        here = [(location, row) for location, row in rows if inputs[row["input_id"]]["token_count"] == length]
        ends = [(location, row["kv_capacity_end"]) for location, row in here
                if row["discarded"] and not row["position"]]
        later = [location for location, row in here if len(ends) == 1 and row["position"] and not row["discarded"]
                 and row["kv_capacity_start"] != ends[0][1]]
        if later:
            found.append((length, ", ".join([ends[0][0], *later])))
    return found


def spread(rows, key, numbers):
    values = [row[key] for row in rows]
    middles = [statistics.median([row[key] for row in rows if row["round"] == number]) for number in numbers]
    return {"median": statistics.median(values), "min": min(values), "max": max(values), "rounds": middles,
            "rounds_min": min(middles), "rounds_max": max(middles)}


def stopped(rows, speculative):
    stops = [row for row in rows if row["first_stop"] is not None]
    found = {"conversations": len(stops),
             **{f"{key}_median": statistics.median([row["first_stop"][key] for row in stops]) if stops else None
                for key in ("seconds", "tokens_after")}}
    if speculative:
        accepted, drafted = (sum(row["first_stop"][key] for row in stops)
                             for key in ("accepted_after", "drafted_after"))
        before = [sum(row["speculation"][key] for row in stops) - after
                  for key, after in (("accepted_tokens", accepted), ("drafted_tokens", drafted))]
        found["acceptance_before"] = before[0] / before[1] if before[1] else None
        found["acceptance_after"] = accepted / drafted if drafted else None
    return found


def described(rows, entry, numbers):
    found = {"conversations": len(rows), **{key: spread(rows, key, numbers) for key in TIMES},
             "prefill_rate_median": statistics.median([row["input_tokens"] / row["prefill_seconds"] for row in rows]),
             "first_stop": stopped(rows, entry["draft_count"] > 0)}
    if entry["draft_count"] > 0:
        found["speculation"] = {
            "tokens_per_round_median": statistics.median([row["output_tokens"] / row["speculation"]["rounds"]
                                                          for row in rows]),
            **{f"{part}_seconds_per_round_median": statistics.median(
                [row["speculation"][f"{part}_seconds"] / row["speculation"]["rounds"] for row in rows])
               for part in PARTS}}
    else:
        found["steps"] = {"seconds_per_step_median": statistics.median([row["steps"]["seconds"] / row["steps"]["count"]
                                                                        for row in rows])}
    return found


def choose(configurations, metrics, names, complete):
    found = {"complete": complete, "targets": names, "leader": None, "overlapping": [], "chosen": None, "rule": None}
    if not complete or not names:
        return found
    order = {entry["name"]: (place, entry) for place, entry in enumerate(configurations)}
    rank = {name: (ROLES.index(order[name][1]["role"]), order[name][1]["draft_count"] > 0) for name in names}
    leader = min(names, key=lambda name: (metrics[name]["median"], order[name][0]))
    low, high = metrics[leader]["min"], metrics[leader]["max"]
    overlapping = [name for name in names
                   if name != leader and metrics[name]["min"] <= high and low <= metrics[name]["max"]]
    pool = [leader, *overlapping]
    chosen = min(pool, key=lambda name: (*rank[name], metrics[name]["median"], order[name][0]))
    peers = [rank[name] for name in pool if rank[name][0] == rank[chosen][0]]
    rule = ("higher_precision" if len(pool) > 1 and len(peers) == 1 else
            "no_speculation" if len(pool) > 1 and peers.count(rank[chosen]) == 1 else "smallest_primary_metric")
    return {**found, "leader": leader, "overlapping": overlapping, "chosen": chosen, "rule": rule}


def differences(configurations, rows_of, order):
    found = {}
    for entry in configurations:
        if not entry["draft_count"]:
            continue
        base = next((other for other in configurations
                     if not other["draft_count"] and other["main_hash"] == entry["main_hash"]), None)
        found[entry["name"]] = {"baseline": base and base["name"], "inputs": None, "positive": None}
        pair = [rows_of.get((f"greedy-{PRIMARY}", side["name"])) for side in (entry, base or entry)]
        if base is None or None in pair:
            continue
        totals = [{(row["input_id"], row["round"]): row["total_seconds"] for row in rows} for rows in pair]
        inputs = {}
        for input_id in order:
            rounds = [totals[0][input_id, number] - totals[1][input_id, number] for number in range(1, ROUNDS + 1)]
            inputs[input_id] = {"rounds": rounds, "median": statistics.median(rounds)}
        found[entry["name"]].update(inputs=inputs, positive=sum(value["median"] > 0 for value in inputs.values()))
    return found


def summarize(context, configurations, lines, files):
    plan, inputs, layout = context["plan"], context["inputs"], layouts(context["bases"])
    assets = {identity(entry): entry for entry in configurations}
    reasons = {record: [] for record in layout}
    present, groups, processes, starts = {}, {}, {}, []

    def flag(records, name, check, where):
        for record in records:
            reasons[record].append({"configuration": name, "check": check, "where": where})

    for location, text in lines:
        try:
            row = json.loads(text, parse_constant=refuse)
        except ValueError:
            row = None
        records = identify(row, inputs, layout)
        if records is None:
            flag(layout, None, "malformed", location)
            continue
        wrong = [key for key, kind in SCHEMAS[row["record"]].items() if key not in row or not fits(row[key], kind)]
        entry = None if "configuration" in wrong else assets.get(identity(row["configuration"]))
        name = entry and entry["name"]
        if entry is None and not wrong:
            flag(records, None, "unknown_configuration", location)
            continue
        wrong = wrong or unshaped(row, entry, plan["max_new_tokens"])
        if wrong:
            flag(records, name, "malformed", f"{location}: {', '.join(wrong)}")
            continue
        if (row["plan_version"], row["plan_sha256"]) != (plan["version"], context["sha256"]):
            flag(records, name, "plan_differs", location)
        process = (name, row["mode"], row["round"])
        if row["record"] == "process":
            processes.setdefault(process, []).append((location, row))
            continue
        groups.setdefault(process, []).append((location, row))
        item, record, key = inputs[row["input_id"]], records[0], (row["round"], row["position"])
        for check, failed in (("input_differs", (row["input_sha256"], row["input_tokens"])
                               != (item["input_sha256"], item["token_count"])),
                              ("output_tokens", row["output_tokens"] != plan["max_new_tokens"]),
                              ("error", row["error"] is not None)):
            if failed:
                flag(records, name, check, location)
        if row["position"] and not row["discarded"]:
            starts.append((record, name, row["kv_capacity_start"]))
        if layout[record].get(key) != row["input_id"] or row["discarded"] != (row["position"] == 0):
            flag(records, name, "order", location)
        else:
            present.setdefault((record, name, key), []).append((location, row))

    for record, places in layout.items():
        mode = "sampling" if record == "sampling" else "greedy"
        for entry in configurations:
            name = entry["name"]
            for (number, position), input_id in places.items():
                found = present.get((record, name, (number, position)), [])
                if len(found) != 1:
                    flag([record], name, "duplicate" if found else "missing",
                         ", ".join(location for location, _ in found)
                         or f"round {number}, position {position}: {input_id}")
            for number in sorted({number for number, _ in places}):
                found = processes.get((name, mode, number), [])
                if len(found) != 1:
                    flag([record], name, "process",
                         ", ".join(location for location, _ in found) or f"round {number}: no process record")
        capacities = {}
        for row_record, name, start in starts:
            if row_record == record:
                capacities.setdefault(name, set()).add(start)
        if len(set().union(*capacities.values())) > 1:
            flag([record], None, "kv_capacity", "; ".join(f"{name}: {', '.join(map(str, sorted(found)))}"
                                                          for name, found in capacities.items()))
    for (name, mode, number), rows in processes.items():
        records = covered(mode, number, layout)
        for location, row in rows:
            loads = [row["loads"]["main"], *([row["loads"]["drafter"]] if row["loads"]["drafter"] else [])]
            if (row["cold"] != (number == 0) or any(load["cached"] == (number == 0) for load in loads)
                    or not any(key[0] == number for key in layout[records[0]])):
                flag(records, name, "process", location)
    for (name, mode, number), rows in groups.items():
        steps = [(inputs[row["input_id"]]["token_count"], row["position"]) for _, row in rows]
        broken = [location for (location, _), before, after in zip(rows[1:], steps, steps[1:]) if after <= before]
        if broken:
            flag(covered(mode, number, layout), name, "order", ", ".join(broken))
        if mode == "sampling" or number:
            for length, where in unreached(rows, inputs):
                flag(["sampling" if mode == "sampling" else f"greedy-{length}"], name, "kv_capacity_reached", where)

    values, rows_of = {record: {} for record in layout}, {}
    for record, places in layout.items():
        numbers = sorted({number for number, _ in places})
        for entry in configurations:
            name = entry["name"]
            if any(reason["configuration"] == name for reason in reasons[record]):
                values[record][name] = None
                continue
            rows = rows_of[record, name] = [present[record, name, key][0][1] for key in places if key[1]]
            values[record][name] = described(rows, entry, numbers)
    greedy = values[f"greedy-{PRIMARY}"]
    for name, value in values["sampling"].items():
        if value is not None:
            value["ratio_to_greedy"] = greedy[name] and {key: value[key]["median"] / greedy[name][key]["median"]
                                                         for key in TIMES}
    for name, value in values["cold"].items():
        if value is not None:
            value["loads"] = known(processes[name, "greedy", 0][0][1]["loads"], SCHEMAS["process"]["loads"])

    records = {record: {"complete": not reasons[record], "reasons": reasons[record], "configurations": values[record]}
               for record in layout}
    primary = {"complete": records[f"greedy-{PRIMARY}"]["complete"], "length": PRIMARY, "configurations": {
        entry["name"]: {"role": entry["role"], "eligibility": entry["eligibility"],
                        **{key: greedy[entry["name"]] and greedy[entry["name"]]["total_seconds"][key]
                           for key in ("median", "min", "max")}} for entry in configurations}}
    metrics, every = primary["configurations"], [entry["name"] for entry in configurations]
    eligible = [entry["name"] for entry in configurations if entry["eligibility"] == "eligible"]
    order = {name: place for place, name in enumerate(every)}
    return {"plan": {"version": plan["version"], "document": plan["document"], "sha256": context["sha256"]},
            "files": files, "configurations": configurations, "records": records, "primary": primary,
            "selection": {**choose(configurations, metrics, eligible, primary["complete"]), "reading": READING},
            "if_all_eligible": {**choose(configurations, metrics, every, primary["complete"]), "note": NOTE},
            "differences": differences(configurations, rows_of, context["bases"][PRIMARY]),
            "processes": [{"configuration": name, "mode": mode, "round": number,
                           **{key: known(row[key], SCHEMAS["process"][key]) for key in COPIED}}
                          for (name, mode, number), rows in sorted(processes.items(), key=lambda pair: (
                              order[pair[0][0]], pair[0][1], pair[0][2])) for _, row in rows]}


def number(value, digits=3, scale=1):
    return "–" if value is None else f"{value * scale:.{digits}f}"


def cell(stats, digits=3, scale=1):
    if stats is None:
        return "–"
    return (f"{number(stats['median'], digits, scale)} "
            f"[{number(stats['min'], digits, scale)}–{number(stats['max'], digits, scale)}]")


def decided(found):
    if not found["complete"]:
        return "nothing is selected, because the comparison is incomplete (see Checks)."
    if found["chosen"] is None:
        return "nothing is selected, because no configuration is eligible."
    overlapping = ", ".join(f"`{name}`" for name in found["overlapping"]) or "none"
    return (f"`{found['chosen']}` is selected by the rule `{found['rule']}`. The smallest primary metric is that of "
            f"`{found['leader']}`; the targets whose range overlaps its range: {overlapping}.")


def table(head, rows):
    return ["| " + " | ".join(head) + " |", "|" + "---|" * len(head), *("| " + " | ".join(row) + " |" for row in rows)]


def timing(value):
    return (cell(value["prefill_seconds"]), cell(value["ttft_seconds"]),
            cell(value["decode_seconds_per_token"], 2, 1000), cell(value["total_seconds"]))


def markdown(summary):
    plan, files, records = summary["plan"], summary["files"], summary["records"]
    greedy = [name for name in records if name.startswith("greedy-")]
    text = ["# Gemma 4 31B performance summary", "",
            f"- Plan `{plan['version']}`: `{plan['document']}`, SHA-256 `{plan['sha256']}`",
            *[f"- Records `{entry['name']}`: {entry['rows']} rows, SHA-256 `{entry['sha256']}`"
              for entry in files["records"]],
            f"- Configurations `{files['configurations']['name']}`: SHA-256 `{files['configurations']['sha256']}`",
            "", "## Configurations", "",
            *table(("Configuration", "Role", "Main asset", "Drafter asset", "Drafts", "Eligibility"), [
                (f"`{entry['name']}`", f"`{entry['role']}`", f"`{entry['main_hash']}`",
                 f"`{entry['drafter_hash']}`" if entry["drafter_hash"] else "–", str(entry["draft_count"]),
                 entry["eligibility"]) for entry in summary["configurations"]]),
            "", "## Checks", ""]
    for name, record in records.items():
        text.append(f"- `{name}`: {'complete' if record['complete'] else 'incomplete'}")
        text += [f"  - `{reason['configuration'] or '(all)'}` `{reason['check']}`: {reason['where']}"
                 for reason in record["reasons"]]
    text += ["", f"## Primary metric: total seconds, greedy, {PRIMARY} input tokens", "",
             "The median, raw minimum and raw maximum of the 24 conversations. The values of preliminary "
             "configurations are preliminary values and are not used for the selection.", "",
             *table(("Configuration", "Eligibility", "Median", "Minimum", "Maximum"), [
                 (f"`{name}`", value["eligibility"], *(number(value[key]) for key in ("median", "min", "max")))
                 for name, value in summary["primary"]["configurations"].items()]),
             "", "## Selection", "", "Eligible configurations: " + decided(summary["selection"]) + " " + READING, "",
             "Reference, not a selection, with every configuration treated as eligible: "
             + decided(summary["if_all_eligible"]), "",
             "## Times by length, greedy", "",
             "Median [raw minimum–maximum], the per-round medians of the total, and the median prefill rate.", "",
             *table(("Configuration", "Input tokens", "Prefill (s)", "TTFT (s)", "Decode (ms/token)", "Total (s)",
                     "Total per-round medians (s)", "Prefill rate (tokens/s)"), [
                 (f"`{name}`", record.split("-")[1], *(("–",) * 6 if value is None else (
                     *timing(value), ", ".join(map(number, value["total_seconds"]["rounds"])),
                     number(value["prefill_rate_median"], 1))))
                 for record in greedy for name, value in records[record]["configurations"].items()])]
    for name, found in summary["differences"].items():
        text += ["", f"## `{name}` minus `{found['baseline'] or 'none'}`, total seconds, {PRIMARY} input tokens", ""]
        if found["inputs"] is None:
            text.append("Not available: no configuration without speculation on the same main asset, or a record "
                        "is incomplete.")
            continue
        text += [*table(("Input", "Round 1", "Round 2", "Round 3", "Median"), [
                     (f"`{input_id}`", *map(number, value["rounds"]), number(value["median"]))
                     for input_id, value in found["inputs"].items()]),
                 "", f"Inputs whose median difference is positive (slower with speculation): {found['positive']} of "
                     f"{len(found['inputs'])}."]
    text += ["", f"## Sampling, {PRIMARY} input tokens, one round", "",
             *table(("Configuration", "Prefill (s)", "TTFT (s)", "Decode (ms/token)", "Total (s)", "Decode ÷ greedy",
                     "Total ÷ greedy"), [
                 (f"`{name}`", *(("–",) * 6 if value is None else (
                     *timing(value), *(number(value["ratio_to_greedy"] and value["ratio_to_greedy"][key])
                                       for key in ("decode_seconds_per_token", "total_seconds")))))
                 for name, value in records["sampling"]["configurations"].items()]),
             "", "## Cold", "",
             *table(("Configuration", "Main specialization (s)", "Main load (s)", "Drafter specialization (s)",
                     "Drafter load (s)", "Prefill (s)", "TTFT (s)", "Total (s)"), [
                 (f"`{name}`", *(("–",) * 7 if value is None else (
                     *(number(load and load[key]) for load in (value["loads"]["main"], value["loads"]["drafter"])
                       for key in ("specialize_seconds", "total_seconds")),
                     *(number(value[key]["median"]) for key in ("prefill_seconds", "ttft_seconds", "total_seconds")))))
                 for name, value in records["cold"]["configurations"].items()]),
             "", "## Memory per process, GiB", "",
             *table(("Configuration", "Mode", "Round", "Cold", "RSS", "Footprint", "Maximum RSS",
                     "Lifetime peak footprint"), [
                 (f"`{entry['configuration']}`", entry["mode"], str(entry["round"]), str(entry["cold"]).lower(),
                  *(number(entry["memory"][key], 2, 2 ** -30) for key in MEMORY)) for entry in summary["processes"]])]
    return "\n".join(text) + "\n"


def same_file(first, second):
    first, second = Path(first).absolute(), Path(second).absolute()
    if unicodedata.normalize("NFC", first.name).casefold() != unicodedata.normalize("NFC", second.name).casefold():
        return False
    try:
        return os.path.samefile(first.parent, second.parent)
    except OSError:
        return first.parent.resolve() == second.parent.resolve()


def run(records, configurations_path, output, markdown_path=None):
    if markdown_path is not None and same_file(output, markdown_path):
        raise ValueError(f"The JSON and Markdown outputs must be different files: {output}, {markdown_path}")
    outputs = [Path(path) for path in (output, markdown_path) if path is not None]
    for path in outputs:
        if path.is_symlink():
            raise ValueError(f"Output must not be a symbolic link, also one without a target: {path}")
        if path.exists():
            raise FileExistsError(f"Output must be a new file: {path}")
    context = load()
    listed, listed_sha256 = configurations(configurations_path)
    files, lines = read(records)
    found = summarize(context, listed, lines, {"records": files, "configurations": {
        "name": Path(configurations_path).name, "sha256": listed_sha256}})
    texts = [json.dumps(found, indent=2, allow_nan=False) + "\n", markdown(found)]
    for path, text in zip(outputs, texts):
        with path.open("x", encoding="utf-8", errors="backslashreplace") as stream:
            stream.write(text)
    return {"complete": found["primary"]["complete"], "chosen": found["selection"]["chosen"],
            "records": {name: record["complete"] for name, record in found["records"].items()}}
