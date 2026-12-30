from dataclasses import dataclass
import glob
from pathlib import Path
import re

from .cache import dependencies
from .registry import Model, ROOT, Variant, regular
from ..recipe import expand, identifiers, load_recipe
from ..storage import PipelineError, read_json


@dataclass(frozen=True)
class Workflow:
    model: Model
    variant: Variant

    @property
    def path(self):
        return self.model.path(self.variant)

    @property
    def key(self):
        return f"{self.model.id}/{self.variant.id}"

    def bindings(self, workspace):
        return workspace / f"{self.model.id}{self.variant.binding_suffix}.paths.json"

    def work(self, workspace):
        return workspace / "work" / (self.model.id + self.variant.work_suffix)


def names(value):
    if isinstance(value, str):
        yield from identifiers(value)
    elif isinstance(value, dict):
        for child in value.values():
            yield from names(child)
    elif isinstance(value, list):
        for child in value:
            yield from names(child)


def external_variables(data):
    if not isinstance(data, dict) or not isinstance(data.get("steps"), list) or not all(
        isinstance(step, dict) and isinstance(step.get("id"), str) for step in data["steps"]
    ):
        raise PipelineError("Expected a recipe with named stages")
    variables = data.get("variables", {})
    if not isinstance(variables, dict):
        raise PipelineError("Expected recipe variables to be an object")
    provided = {"repo", "recipe_dir", "out", "scratch", *(step["id"] for step in data["steps"])}
    provided.update(k for k, v in variables.items() if k not in set(names(v)))
    return sorted(set(names(data)) - provided)


def validate_model(model):
    contract = read_json(regular(model.pack / "model.json"))
    if not isinstance(contract, dict) or not isinstance(contract.get("model", contract), dict):
        raise PipelineError(f"{model.id}: missing model contract")
    source = contract.get("model", contract)
    identifier = source.get("model_id") or source.get("id")
    revision = source.get("revision")
    if not re.fullmatch(r"[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+", identifier or "") or not re.fullmatch(
        r"[0-9a-f]{40}", revision or ""
    ):
        raise PipelineError(f"{model.id}: pin a repository ID and a full source revision")
    regular(model.pack / "README.md")
    if model.report:
        regular(ROOT / "docs/model-reports/records" / (model.report + ".json"))
    if model.plugin.check_pack:
        model.plugin.check_pack(model.pack)
    listed = {v.file for v in model.variants}
    for path in model.pack.glob("*.json"):
        if path.name not in listed:
            obj = read_json(regular(path))
            if path.name.startswith("recipe") or isinstance(obj, dict) and "steps" in obj:
                raise PipelineError(f"Unregistered recipe: {path}")
    return identifier, revision


def inspect_workflow(workflow):
    data = read_json(workflow.path)
    inputs = external_variables(data)
    variables = {k: "/external/" + k for k in inputs}
    recipe = load_recipe(workflow.path, variables, ROOT)
    stages = recipe["steps"]
    for stage in stages:
        dependencies(stage, recipe["variables"])
        for value in expand(stage["inputs"], recipe["variables"]):
            if Path(value).is_relative_to(ROOT) and not glob.glob(value, recursive=True):
                raise PipelineError(f"{workflow.key}/{stage['id']}: missing repository input {value}")
    return {
        "id": workflow.variant.id,
        "precision": workflow.variant.precision,
        "recipe": workflow.path.relative_to(ROOT).as_posix(),
        "inputs": inputs,
        "stages": len(stages),
        "exports": [s["id"] for s in stages if s["role"] == "export"],
        "verification": [s["id"] for s in stages if s["role"] == "verify"],
        "min_free_bytes": max(s.get("min_free_bytes", 0) for s in stages) or None,
    }


def bind(workflow, workspace, lock, file, overrides):
    model = workflow.model
    validate_model(model)
    path = file or workflow.bindings(workspace)
    bindings = read_json(path) if file or path.exists() else {}
    if not isinstance(bindings, dict):
        raise PipelineError("Bindings must be a JSON object")
    data = read_json(workflow.path)
    required = set(external_variables(data))
    fixed = set(data.get("variables", {})) - required - set(model.plugin.parameters)
    if overwritten := bindings.keys() & fixed:
        raise PipelineError(f"Bindings replace recipe constants: {sorted(overwritten)}")
    for key, value in overrides.items():
        if key not in required and key not in model.plugin.parameters:
            raise PipelineError(f"Unknown or fixed parameter: {key}")
        bindings[key] = value
    if model.plugin.shared_lock:
        bindings["heavy_lock"] = str(lock)
    if missing := required - bindings.keys():
        raise PipelineError(f"{workflow.key}: missing {sorted(missing)} in {path} or --set")
    return load_recipe(workflow.path, bindings, ROOT)
