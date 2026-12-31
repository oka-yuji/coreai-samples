from __future__ import annotations

from dataclasses import dataclass
from importlib import import_module
from pathlib import Path
import re
from typing import Callable, Protocol

from ..storage import PipelineError, read_json
from .schema import check, model_schema


TOOL = Path(__file__).resolve().parents[1]
ROOT = TOOL.parents[1]
IDENTIFIER = re.compile(r"[a-z][a-z0-9_]{0,63}")


class Setup(Protocol):
    def __call__(self, workspace: Path, recipe: Path, snapshot: Path | None, lock: Path | None) -> object: ...


@dataclass(frozen=True)
class TestEnvironment:
    python: str
    tests: tuple[str, ...]
    dedicated: bool = False


@dataclass(frozen=True)
class Family:
    adapters: tuple[str, ...]
    tests: tuple[str, ...]
    setup: Setup | None = None
    check_workspace: Callable[[Path], object] | None = None
    check_pack: Callable[[Path], None] | None = None
    shared_lock: bool = False
    nested_setup: bool = False
    parameters: tuple[str, ...] = ()
    test_python: str | None = None
    additional_tests: tuple[TestEnvironment, ...] = ()
    fallback_test_python: Callable[[frozenset[str]], str | None] | None = None


@dataclass(frozen=True)
class Variant:
    id: str
    file: str
    precision: str
    work_suffix: str = ""
    binding_suffix: str = ""


@dataclass(frozen=True)
class Model:
    id: str
    family: str
    task: str
    guides: tuple[str, ...]
    pack: Path
    default: str
    variants: tuple[Variant, ...]
    plugin: Family
    report: str | None
    legacy_default: str | None
    setup: str

    def select(self, name=None, *, legacy=False):
        if name is None or (legacy and self.legacy_default == name):
            name = self.default
        for variant in self.variants:
            if variant.id == name:
                return variant
        raise PipelineError(f"Unsupported variant for {self.id}: {name}. Choose from: "
                            + ", ".join(v.id for v in self.variants))

    def choose(self, variant=None, precision=None):
        if precision is None:
            return self.select(variant)
        choices = [v for v in self.variants if v.precision == precision]
        if len(choices) != 1:
            raise PipelineError(f"Unknown or ambiguous precision for {self.id}: {precision}. Specify --variant")
        return choices[0]

    def path(self, variant):
        return regular(self.pack / variant.file)


def regular(path):
    if path.is_symlink() or not path.is_file() or path.resolve() != path:
        raise PipelineError(f"Expected a regular file without symlinks: {path}")
    return path


def identifier(name):
    if not IDENTIFIER.fullmatch(name):
        raise PipelineError(f"Invalid model identifier: {name!r}")
    return name


def family(name):
    folder = TOOL / "families" / identifier(name)
    expected = regular(folder / "plugin.py")
    module = import_module(f"Tools.Conversion.families.{name}.plugin")
    if Path(module.__file__).resolve() != expected or not isinstance(getattr(module, "FAMILY", None), Family):
        raise PipelineError(f"Invalid family plugin: {name}")
    return module.FAMILY


def registration(path):
    data = read_json(regular(path))
    check(data, model_schema(), path.parent.name)
    if path.parent.name != data["id"]:
        raise PipelineError(f"Model ID does not match its directory: {path}")
    variants = tuple(Variant(**v) for v in data["variants"])
    for field in ("id", "file"):
        keys = {getattr(v, field) for v in variants}
        if len(keys) != len(variants):
            raise PipelineError(f"Duplicate variant {field}: {path}")
    pack = TOOL / "recipes" / data["id"] if data["layout"] == "legacy" else path.parent / "recipes"
    model = Model(data["id"], data["family"], data["task"], tuple(data["guides"]), pack,
                  data["default"], variants, family(data["family"]), data.get("report"), data.get("legacy_default"), data["setup"])
    if model.setup == "managed" and (not model.plugin.setup or data["layout"] == "nested" and not model.plugin.nested_setup):
        raise PipelineError(f"Use explicit bindings unless the family owns this workspace: {model.id}")
    model.select()
    if model.legacy_default in {v.id for v in variants}:
        raise PipelineError(f"Legacy selector shadows a variant: {model.id}")
    return model


def lookup(name):
    folder = TOOL / "models" / identifier(name)
    if (folder / "model.draft.json").exists():
        raise PipelineError(f"Unfinished model draft: {name}")
    return registration(folder / "model.json")


def registered():
    for path in sorted((TOOL / "models").iterdir()):
        if path.is_dir() and not path.name.startswith((".", "__")):
            if (path / "model.draft.json").exists() and not (path / "model.json").exists():
                continue
            yield lookup(path.name)
