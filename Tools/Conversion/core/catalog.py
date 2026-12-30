import json
from pathlib import Path
import re

from .pipeline import Workflow, inspect_workflow, validate_model
from .registry import ROOT, TOOL, registered
from .scheduler import locations, tests
from ..storage import PipelineError, file_hash, write_bytes


def describe(model):
    source, revision = validate_model(model)
    variants = []
    for variant in model.variants:
        workflow = Workflow(model, variant)
        row = inspect_workflow(workflow)
        row["sha256"] = file_hash(workflow.path)["sha256"]
        row["bindings"] = workflow.bindings(Path(".local/conversion")).as_posix()
        row["run"] = f"python3 -m Tools.Conversion run --model {model.id} --variant {variant.id}"
        variants.append(row)
    return {
        "id": model.id, "family": model.family, "task": model.task, "source": source,
        "revision": revision, "default": model.default, "guides": list(model.guides),
        "setup": model.setup,
        "readme": (model.pack / "README.md").relative_to(ROOT).as_posix(),
        "contract": (model.pack / "model.json").relative_to(ROOT).as_posix(),
        "contract_sha256": file_hash(model.pack / "model.json")["sha256"],
        "environment": [p.relative_to(ROOT).as_posix() for p in sorted(model.pack.glob("*.lock"))],
        "tests": [p.relative_to(ROOT).as_posix() for p in sorted(tests(model))],
        "test_python": model.plugin.test_python,
        "additional_tests": [{"python": e.python, "patterns": list(e.tests), "dedicated": e.dedicated}
                             for e in model.plugin.additional_tests],
        "adapters": [p.relative_to(ROOT).as_posix() for p in locations(model)],
        "report": f"docs/model-reports/records/{model.report}.json" if model.report else None,
        "variants": variants,
    }


def inventory():
    models = list(registered())
    legacy = {p for p in (TOOL / "recipes").iterdir() if p.is_dir() and not p.name.startswith(".")}
    if missing := legacy - {model.pack for model in models}:
        raise PipelineError(f"Unregistered recipe directories: {sorted(p.name for p in missing)}")
    if not models:
        raise PipelineError("Missing model registrations")
    return [describe(model) for model in models]


def verify_guides(records, folder):
    by_chapter = {}
    for key in sorted({k for record in records for k in record["guides"]}):
        chapter = key if key.isnumeric() else key[1:3]
        if chapter not in by_chapter:
            files = sorted((folder / "guide").glob(f"{chapter}-*.md"))
            by_chapter[chapter] = "\n".join(p.read_text() for p in files)
        content = by_chapter[chapter]
        if not content or not key.isnumeric() and not re.search(r"(?<!\w)" + re.escape(key) + r"(?!\d)", content):
            raise PipelineError(f"Unknown guide reference: {key}")


def render(records):
    rows = ["# Conversion catalog", "",
            "Generated from model registrations. Run `python3 -m Tools.Conversion catalog` to refresh.",
            "Each link opens the environment and verification instructions. A listed workflow is not a validation result.",
            "See [machine-readable commands](catalog.json) and [workflow coverage](compatibility.json).", "",
            "| Model | Family | Task | Default | Variants | Setup | Guide keys |",
            "|---|---|---|---|---:|---|---|"]
    compatibility = []
    for item in records:
        rows.append(f"| [{item['id']}](../../../{item['readme']}) | {item['family']} | {item['task']} | "
                    f"`{item['default']}` | {len(item['variants'])} | {item['setup']} | {', '.join(item['guides'])} |")
        for v in item["variants"]:
            compatibility.append({"model": item["id"], "variant": v["id"], "precision": v["precision"],
                                  "export_stages": len(v["exports"]), "verification_stages": len(v["verification"])})
    rows.extend(["", "## Workflows", "",
                 "Use the exact variant ID. Counts describe declared stages. A reference check can run without an export.",
                 "", "| Model | Variant | Precision | Exports | Verification stages |",
                 "|---|---|---|---:|---:|"])
    for item in records:
        for v in item["variants"]:
            rows.append(f"| {item['id']} | [{v['id']}](../../../{v['recipe']}) | {v['precision']} | "
                        f"{len(v['exports'])} | {len(v['verification'])} |")
    def encode(name, items):
        lines = [json.dumps(obj, sort_keys=True, allow_nan=False) for obj in items]
        return ('{\n  "version": 1,\n  "' + name + '": [\n    ' + ',\n    '.join(lines) + '\n  ]\n}\n').encode()
    return {"catalog.json": encode("models", records), "compatibility.json": encode("workflows", compatibility),
            "README.md": ("\n".join(rows) + "\n").encode()}


def sync(records, *, check, directory=TOOL / "generated"):
    if directory.is_symlink():
        raise PipelineError("Refusing a linked catalog directory")
    for name, contents in render(records).items():
        path = directory / name
        if path.is_symlink():
            raise PipelineError(f"Refusing linked output: {name}")
        if check:
            if not path.is_file() or path.read_bytes() != contents:
                raise PipelineError(f"Stale {name}. Run python3 -m Tools.Conversion catalog")
        else:
            write_bytes(path, contents)
