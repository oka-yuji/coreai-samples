from functools import lru_cache
from pathlib import Path
import re

from ..storage import PipelineError, read_json


@lru_cache(maxsize=1)
def model_schema():
    return read_json(Path(__file__).resolve().parents[1] / "schemas/model.schema.json")


def check(value, schema, location):
    supported = {"$schema", "title", "type", "required", "additionalProperties", "properties",
                 "minItems", "uniqueItems", "items", "enum", "pattern"}
    if extra := schema.keys() - supported:
        raise PipelineError(f"Unsupported schema keywords: {sorted(extra)}")
    kind = schema["type"]
    types = {"string": str, "integer": int, "object": dict, "array": list}
    if type(value) is not types[kind]:
        raise PipelineError(f"{location}: expected {kind}")
    if "enum" in schema and value not in schema["enum"]:
        raise PipelineError(f"{location}: expected one of {schema['enum']}")
    if "pattern" in schema and not re.fullmatch(schema["pattern"], value):
        raise PipelineError(f"{location}: invalid value")
    if kind == "object":
        if missing := set(schema["required"]) - value.keys():
            raise PipelineError(f"{location}: missing {sorted(missing)}")
        if schema["additionalProperties"] is not False:
            raise PipelineError(f"{location}: expected a closed object schema")
        for key, child in value.items():
            if key not in schema["properties"]:
                raise PipelineError(f"{location}: unknown property {key}")
            check(child, schema["properties"][key], f"{location}.{key}")
    if kind == "array":
        if len(value) < schema["minItems"]:
            raise PipelineError(f"{location}: too few entries")
        for index, child in enumerate(value):
            check(child, schema["items"], f"{location}[{index}]")
            if schema["uniqueItems"] and child in value[:index]:
                raise PipelineError(f"{location}: duplicate entry")
