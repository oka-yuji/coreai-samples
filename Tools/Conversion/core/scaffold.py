import shutil
from string import Template

from .registry import TOOL, identifier, regular
from ..storage import PipelineError, read_json, write_json


def initialize(source, name, *, directory=TOOL / "models"):
    target = directory / identifier(name)
    if not directory.is_dir() or directory.resolve() != directory:
        raise PipelineError("Expected a regular models directory")
    reference = read_json(regular(TOOL / "models" / source.id / "model.json"))
    reference.update(id=name, layout="nested", setup="manual")
    reference.pop("report", None)
    reference.pop("legacy_default", None)
    template = Template(regular(TOOL / "templates/model.md.in").read_text())
    text = template.substitute(name=name, source=source.id, family=source.family)
    target.mkdir()
    pack = target / "recipes"
    pack.mkdir()
    write_json(pack / "model.json", {"model_id": None, "revision": None})
    for variant in source.variants:
        data = read_json(source.path(variant))
        data["name"] = name + "_" + variant.id.replace("-", "_")
        data.pop("description", None)
        write_json(pack / variant.file, data)
    for file in ("uv.lock", "requirements.lock", "pyproject.toml"):
        original = source.pack / file
        if original.exists():
            shutil.copyfile(regular(original), pack / file)
    (pack / "README.md").write_text(text)
    write_json(target / "model.draft.json", reference)
    return target
