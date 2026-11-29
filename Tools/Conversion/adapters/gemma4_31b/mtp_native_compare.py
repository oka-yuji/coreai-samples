import argparse
import json
import math
import os
from pathlib import Path
import subprocess
import sys
from types import SimpleNamespace

from Tools.LLMEvaluation import checks, items
from Tools.LLMEvaluation.items import FILES

from ...runner import deferred_interrupts
from ...storage import canonical, write_json
from ..verify_llm import compare as judged
from . import mtp
from .layer1_compare import per_row
from .mtp_native import ARRAYS, INPUTS, LITTLE, SCHEMA as REFERENCE_SCHEMA, TYPES
from .native import RECORD_LIMIT, TIMEOUT_S, printed, read_record, regular_file, run_verifier, valid

SCHEMA = "gemma4-31b-mtp-native-comparison/1"
REPEAT = 3
SETTINGS = ("vocab_size", "num_key_value_heads", "num_global_key_value_heads", "head_dim", "global_head_dim")
CRITERIA = ("max_probability_error", "near_tie_probability_margin")
HEAD = ("row", "id", "category", "anchor", "output_index", "sliding", "full")
OUTPUT_KEYS = ("name", "dtype", "shape", "bytes", "file")
CALLS = ("cached", "specialize_s", "load_s", "call_s")
RECORD = {"record": "text", "byte_order": "text", "main_hash": "text", "function": "text", "requested_compute": "text",
          "expect_frequent_reshapes": "flag", "cached": "flag", "specialize_s": "seconds", "load_s": "seconds",
          "repeat_identical": "flag"}
LISTS = {"call_s": "seconds", "repeat_differing_calls": "count"}
TENSOR = {"name": "text", "dtype": "text", "shape": "shape", "bytes": "count", "sha256": "text"}
TENSORS = {"inputs": TENSOR, "outputs": {**TENSOR, "file": "text"}}


def reason(error):
    return str(error) if type(error) is ValueError else type(error).__name__


def size_of(dtype, shape):
    import numpy as np

    return math.prod(shape) * np.dtype(LITTLE[dtype]).itemsize


def read_entry(base, relative, entry, label, size, keep=False, limit=None):
    if not valid("count", size):
        raise ValueError(f"{relative} is recorded as another size")
    try:
        found, data = regular_file(base / relative, size, keep, limit)
    except (OSError, ValueError) as error:
        raise ValueError(f"{relative} is not a regular file of the recorded size ({type(error).__name__})") from None
    if found["sha256"] != entry.get("sha256"):
        raise ValueError(f"{relative} differs from the SHA-256 in the {label} record")
    return data


def read_typed(base, relative, entry, dtype, shape, keep=False):
    expected = {"dtype": dtype, "shape": shape, "bytes": size_of(dtype, shape)}
    wrong = [f"{relative} is recorded as another {name}" for name, key in
             (("type", "dtype"), ("shape", "shape"), ("size", "bytes"))
             if canonical(entry.get(key)) != canonical(expected[key])]
    if wrong:
        raise ValueError("; ".join(wrong))
    return read_entry(base, relative, entry, "reference", expected["bytes"], keep, expected["bytes"])


def record_problems(label, record, schema, steps, shas):
    problems = []
    if record.get("schema") != schema or record.get("passed") is not True or record.get("problems") != []:
        problems.append(f"the {label} did not pass")
    if canonical(record.get("steps")) != canonical(steps):
        problems.append(f"the {label} is of other steps")
    return problems + [f"the {label} was made from another {name} contract" for name, sha in shas.items()
                       if (record.get(name) or {}).get("contract_sha256") != sha]


def input_shapes(settings, row):
    sliding = [1, 1, settings.num_key_value_heads, row["sliding"], settings.head_dim]
    full = [1, 1, settings.num_global_key_value_heads, row["full"], settings.global_head_dim]
    return dict(zip(INPUTS, ([1, 1], [1, 1, settings.backbone_hidden_size], [1, 1], sliding, sliding, full, full)))


def load_reference(folder, settings, steps, shas, expected):
    import numpy as np

    record, record_sha, _ = read_record(folder / "record.json", RECORD_LIMIT)
    problems = record_problems("reference", record, REFERENCE_SCHEMA, steps, shas)
    if record["records"]["subset_sha256"] != expected["subset"]:
        problems.append("the reference was made from other records")
    if canonical([{key: row[key] for key in HEAD} for row in record["rows"]]) != canonical(expected["rows"]):
        return record, {}, record_sha, problems + [
            "the rows of the reference differ from the rows made again from the records"]
    arrays, count = {}, len(expected["rows"])
    shapes = {"logits": [count, settings.vocab_size], "drafts": [count, steps], "top2_ids": [count, steps, 2],
              "top2_probabilities": [count, steps, 2]}
    try:
        for row, recorded in zip(expected["rows"], record["rows"]):
            base, files = f"rows/{row['row']:03d}", recorded["files"]
            if set(files) != set(INPUTS):
                raise ValueError(f"{base} does not list its inputs")
            for name, shape in input_shapes(settings, row).items():
                read_typed(folder, f"{base}/{name}.bin", files[name], TYPES[name], shape)
            read_entry(folder, f"{base}/inputs.json", recorded["inputs_json"], "reference",
                       recorded["inputs_json"]["bytes"])
        for name, shape in shapes.items():
            data = read_typed(folder, f"{name}.bin", record["arrays"][name], ARRAYS[name], shape, True)
            arrays[name] = np.frombuffer(data, dtype=LITTLE[ARRAYS[name]]).reshape(shape)
    except ValueError as error:
        return record, {}, record_sha, problems + [str(error)]
    for name in ("logits", "top2_probabilities"):
        wrong = int(arrays[name].size - np.isfinite(arrays[name]).sum())
        problems += [f"{name} holds {wrong} values that are not finite"] if wrong else []
    return record, arrays, record_sha, problems


def asset_files(base, name, entry):
    directory, files = mtp.ASSET_FOLDERS[name], entry["files"]
    relatives = [f"{directory}/{item}" for item in mtp.ASSET_ITEMS]
    if set(files) != set(relatives):
        return [f"the {name} asset record does not list exactly its files"]
    problems = mtp.layout_problems(mtp.listing(base / directory), dict.fromkeys(mtp.ASSET_ITEMS, "file"))
    contents = {}
    for item, relative in zip(mtp.ASSET_ITEMS, relatives):
        try:
            contents[item] = read_entry(base, relative, files[relative], "export", files[relative]["bytes"],
                                        item == "main.hash", mtp.MAIN_HASH_LIMIT if item == "main.hash" else None)
        except ValueError as error:
            problems.append(str(error))
    if files[f"{directory}/main.mlirb"]["sha256"] != entry["main_hash"]:
        problems.append(f"main.hash of the {name} asset is not the SHA-256 of its main.mlirb")
    if contents.get("main.hash") is not None and contents["main.hash"].hex() != entry["main_hash"]:
        problems.append(f"main.hash of the {name} asset differs from the export record")
    return problems


def load_export(folder, settings, steps, shas):
    record, record_sha, _ = read_record(folder / "export.json", RECORD_LIMIT)
    problems = record_problems("export", record, mtp.EXPORT_WEIGHTS, steps, shas)
    if set(record["assets"]) != set(mtp.ASSET_FOLDERS):
        return {}, record_sha, problems + [
            "the export record does not hold exactly the verification and distribution assets"]
    expected, assets = mtp.expected_assets(settings, steps), {}
    for name, directory in mtp.ASSET_FOLDERS.items():
        entry, function = record["assets"][name], next(iter(expected[name]))
        found = mtp.asset_problems(entry["asset"], expected[name], entry["weights"])
        if found or entry["folder"] != directory or canonical(entry["functions"]) != canonical([function]):
            problems.append(f"the {name} asset differs from the fixed definition ({'; '.join(found)})")
        if entry["problems"] != []:
            problems.append(f"the {name} asset recorded problems")
        problems += asset_files(folder, name, entry)
        outputs = [{"name": output, "dtype": spec["dtype"], "shape": spec["shape"],
                    "bytes": size_of(spec["dtype"], spec["shape"]), "file": f"{output}.bin"}
                   for output, spec in expected[name][function]["outputs"].items()]
        assets[name] = {"folder": directory, "function": function, "main_hash": entry["main_hash"], "outputs": outputs}
    return assets, record_sha, problems


def guarded(name, problems, load, *arguments):
    try:
        *loaded, listed = load(*arguments)
    except Exception as error:
        problems.append(f"the {name} record is unreadable or malformed ({reason(error)})")
        return None
    problems += listed
    return loaded


def sources(contract_path, assistant_path, reference_folder, records, inputs, outputs, export_folder, verifier, steps):
    problems = []
    try:
        (contract, model_sha), (_, assistant_sha) = mtp.read_contracts(contract_path, assistant_path)
        config = contract["config"]
        settings = SimpleNamespace(backbone_hidden_size=config["hidden_size"], **{key: config[key] for key in SETTINGS})
        subset, subset_sha, _ = mtp.items_of(contract, records, inputs, outputs, mtp.first_per_category)
        chosen = mtp.target_rows(mtp.first_per_category(subset), mtp.layout(config)["window"])
    except Exception as error:
        raise ValueError(f"The outputs cannot be compared: the contracts and the rows made again from the records "
                         f"cannot be read ({reason(error)})") from None
    rows = [{"row": number, "id": entry["id"], "category": entry["category"], "anchor": entry["anchor"],
             "output_index": entry["output_index"], "sliding": entry["window"], "full": entry["anchor"]}
            for number, entry in enumerate(chosen)]
    shas, bundle = {"model": model_sha, "assistant": assistant_sha}, items.load()
    problems += ["the frozen evaluation files do not validate"] if checks.problems(bundle) else []
    reference = guarded("reference", problems, load_reference, Path(reference_folder), settings, steps, shas,
                        {"rows": rows, "subset": subset_sha})
    exported = guarded("export", problems, load_export, Path(export_folder), settings, steps, shas)
    try:
        path = Path(verifier).resolve()
        verifier_sha = regular_file(path)[0]["sha256"]
    except Exception as error:
        problems.append(f"the verifier is unreadable ({type(error).__name__})")
    if problems:
        raise ValueError(f"The outputs cannot be compared: {'; '.join(problems)}")
    rule = bundle["contract"]["layer1"]
    identity = {"version": bundle["contract"]["version"], "sha256": bundle["hashes"][FILES["contract"]]}
    origin = {"model_contract": model_sha, "assistant_contract": assistant_sha, "reference": reference[2],
              "export": exported[1], "verifier": verifier_sha}
    return {"rows": rows, "criteria": {key: rule[key] for key in CRITERIA}, "identity": identity,
            "reference": reference[:2], "assets": exported[0], "verifier": path, "sources": origin,
            "folders": {"reference": Path(reference_folder), "export": Path(export_folder)}}


def blank(asset):
    return {"problems": [], "checks": {}, "verifier": None, **(
        {"non_finite": None, "max_probability_error": None, "kl": None, "top1_match": None, "near_tie": None}
        if asset == "verification" else {"outcome": None, "first_difference": None})}


def validated(record):
    malformed = [key for key, kind in RECORD.items() if key not in record or not valid(kind, record[key])]
    malformed += [key for key, kind in LISTS.items()
                  if not isinstance(record.get(key), list) or not all(valid(kind, value) for value in record[key])]
    return malformed + [key for key, kinds in TENSORS.items() if not isinstance(record.get(key), list) or not all(
        isinstance(item, dict) and set(item) == set(kinds)
        and all(valid(kind, item[name]) for name, kind in kinds.items()) for item in record[key])]


def judge_logits(entry, observed, reference, criteria):
    import numpy as np

    entry["non_finite"] = int(observed.size - np.isfinite(observed).sum())
    if entry["non_finite"]:
        entry["checks"] = dict.fromkeys(("finite", "probability_error", "top1"), False)
        return
    found = judged(reference[None], observed.reshape(1, -1), criteria)
    entry.update(max_probability_error=found["max_probability_error"], top1_match=bool(found["top1_matches"]),
                 kl=float(per_row(reference[None], observed.reshape(1, -1))["kl"][0]),
                 near_tie=bool(found["near_tie_mismatches"]),
                 checks={"finite": True, "probability_error": found["max_probability_error"] <= criteria[CRITERIA[0]],
                         "top1": found["significant_mismatches"] == 0})


def judge_tokens(entry, observed, drafts, ids, probabilities, margin):
    import numpy as np

    differing = np.flatnonzero(observed != drafts)
    step = int(differing[0]) if differing.size else None
    near = step is not None and bool(observed[step] == ids[step][1]
                                     and probabilities[step][0] - probabilities[step][1] <= margin)
    outcome = "match" if step is None else "near_tie" if near else "mismatch"
    entry.update(outcome=outcome, first_difference=step, checks={"sequence": outcome != "mismatch"})


def measure(found, asset, row, output):
    import numpy as np

    entry, number = blank(asset), f"{row['row']:03d}"
    problems, spec = entry["problems"], found["assets"][asset]
    command = [str(found["verifier"]), "function", "--model", str(found["folders"]["export"] / spec["folder"]),
               "--function", spec["function"], "--inputs",
               str(found["folders"]["reference"] / "rows" / number / "inputs.json"), "--output",
               str(output / asset / number), "--repeat", str(REPEAT)]
    try:
        code, stdout = run_verifier(command, TIMEOUT_S, output / asset / f"{number}.log")
    except subprocess.TimeoutExpired:
        problems.append(f"the verifier did not finish within {TIMEOUT_S} s")
        return entry
    problems += [f"the verifier exited with {code}"] if code else []
    record = printed(stdout)
    if record is None:
        problems.append("the verifier did not print one JSON object")
        return entry
    malformed = validated(record)
    problems += [f"the verifier record is malformed ({key})" for key in malformed]
    if malformed:
        return entry
    recorded = found["reference"][0]["rows"][row["row"]]["files"]
    expected = {"record": "function", "byte_order": "little", "function": spec["function"],
                "main_hash": spec["main_hash"], "inputs": [{"name": name, **recorded[name]} for name in INPUTS],
                "outputs": spec["outputs"]}
    shown = {**record, "outputs": [{key: item[key] for key in OUTPUT_KEYS} for item in record["outputs"]]}
    problems += [f"the verifier recorded other {key} than expected" for key, value in expected.items()
                 if canonical(shown[key]) != canonical(value)]
    problems += [f"the verifier recorded {len(record['call_s'])} calls, not {REPEAT}"] \
        if len(record["call_s"]) != REPEAT else []
    problems += [f"the outputs of the repeated calls {record['repeat_differing_calls']} differ from the first call's"] \
        if record["repeat_identical"] is not True or record["repeat_differing_calls"] else []
    entry["verifier"] = {key: record[key] for key in CALLS}
    if problems:
        return entry
    arrays = {}
    for item in record["outputs"]:
        try:
            data = read_entry(output / asset / number, item["file"], item, "verifier", item["bytes"], True,
                              item["bytes"])
        except ValueError as error:
            problems.append(f"the {item['name']} output: {error}")
            continue
        arrays[item["name"]] = np.frombuffer(data, dtype=LITTLE[item["dtype"]])
    if problems:
        return entry
    values, index = found["reference"][1], row["row"]
    if asset == "verification":
        judge_logits(entry, arrays["logits"], values["logits"][index], found["criteria"])
    else:
        judge_tokens(entry, arrays["draft_tokens"], values["drafts"][index], values["top2_ids"][index],
                     values["top2_probabilities"][index], found["criteria"][CRITERIA[1]])
    return entry


def entry_of(found, asset, row, output):
    try:
        entry = measure(found, asset, row, output)
        json.dumps(entry, allow_nan=False)
    except Exception as error:
        entry = {**blank(asset), "problems": [f"the run could not be compared ({type(error).__name__})"]}
    entry["passed"] = not entry["problems"] and bool(entry["checks"]) and all(entry["checks"].values())
    return entry


def summary(rows):
    verification, distribution = ([row[asset] for row in rows] for asset in mtp.ASSET_FOLDERS)
    compared = [entry for entry in verification if entry["max_probability_error"] is not None]
    errors, steps = [entry["max_probability_error"] for entry in compared], {}
    for entry in distribution:
        if entry["first_difference"] is not None:
            steps[str(entry["first_difference"])] = steps.get(str(entry["first_difference"]), 0) + 1
    counts = {name: sum(entry["outcome"] == outcome for entry in distribution)
              for name, outcome in (("matches", "match"), ("near_ties", "near_tie"), ("mismatches", "mismatch"))}
    return {"verification": {
        "rows": len(verification), "compared": len(compared),
        "non_finite": sum(entry["non_finite"] or 0 for entry in verification),
        "top1_matches": sum(entry["top1_match"] is True for entry in verification),
        "near_tie_mismatches": sum(entry["near_tie"] is True for entry in verification),
        "significant_mismatches": sum(entry["top1_match"] is False and not entry["near_tie"] for entry in verification),
        "max_probability_error": max(errors, default=None),
        "mean_probability_error": sum(errors) / len(errors) if errors else None,
        "kl_max": max((entry["kl"] for entry in compared), default=None)},
        "distribution": {"rows": len(distribution), **counts, "first_differences": steps}}


def compare(contract_path, assistant_path, reference, records, inputs, outputs, export, verifier, steps, output):
    output, made = Path(output), False
    arguments = (contract_path, assistant_path, reference, records, inputs, outputs, export, verifier, steps)
    try:
        with mtp.terminating_as_interruption():
            if os.path.lexists(output):
                raise FileExistsError(f"The comparison must be written to a new folder: {output}")
            mtp.check_export_steps(steps)
            found = sources(*arguments)
            with deferred_interrupts():
                output.mkdir(parents=True)
                made = True
            for asset in mtp.ASSET_FOLDERS:
                (output / asset).mkdir()
            entries = {asset: [entry_of(found, asset, row, output) for row in found["rows"]]
                       for asset in mtp.ASSET_FOLDERS}
            if sources(*arguments)["sources"] != found["sources"]:
                raise ValueError("A file that was read changed while the verifier ran")
            rows = [{**row, **{asset: entries[asset][number] for asset in entries}}
                    for number, row in enumerate(found["rows"])]
            result = {"schema": SCHEMA, "passed": all(row[asset]["passed"] for row in rows for asset in entries),
                      "steps": steps, "criteria": {**found["criteria"], "contract": found["identity"]},
                      "sources": found["sources"],
                      "assets": {asset: {key: found["assets"][asset][key] for key in ("function", "main_hash")}
                                 for asset in entries}, "summary": summary(rows), "rows": rows}
            with deferred_interrupts():
                write_json(output / "comparison.json", result)
        return result
    except BaseException as error:
        if made:
            with deferred_interrupts():
                (output / "comparison.json").unlink(missing_ok=True)
                write_json(output / "failure.json", {"schema": SCHEMA, "failure": type(error).__name__})
        raise


def main():
    parser = argparse.ArgumentParser(description="Compare the outputs that coreai-verify writes from the MTP drafter "
                                                 "assets of Gemma 4 31B with the FP32 reference values of the model "
                                                 "class.")
    for option in ("model", "assistant", "reference", "records", "inputs", "outputs", "export", "verifier", "output"):
        parser.add_argument(f"--{option}", type=Path, required=True)
    parser.add_argument("--steps", type=int, required=True)
    args = parser.parse_args()
    result = compare(args.model, args.assistant, args.reference, args.records, args.inputs, args.outputs, args.export,
                     args.verifier, args.steps, args.output)
    print(json.dumps({"passed": result["passed"], "rows": len(result["rows"]), "summary": result["summary"]}),
          flush=True)
    return 0 if result["passed"] else 1


if __name__ == "__main__":
    sys.exit(main())
