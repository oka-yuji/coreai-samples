import ast
from dataclasses import dataclass
from functools import lru_cache
from importlib.util import resolve_name
from pathlib import Path
from string import Template

from ..storage import PipelineError, file_hash


@dataclass(frozen=True)
class Dependencies:
    files: frozenset[Path]
    complete: bool


@lru_cache(maxsize=512)
def imports(source: bytes, package: str):
    tree = ast.parse(source)
    names = set()
    complete = True
    required = set()
    dynamic = {"import_module", "__import__", "exec_module", "run_module", "run_path"}
    for node in ast.walk(tree):
        if isinstance(node, ast.ImportFrom):
            dynamic.update(alias.asname for alias in node.names if alias.name in dynamic and alias.asname)
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            required.update(a.name for a in node.names)
        elif isinstance(node, ast.ImportFrom):
            base = node.module or ""
            if node.level:
                base = resolve_name("." * node.level + base, package)
            required.add(base)
            names.update(base + "." + a.name for a in node.names)
        elif isinstance(node, ast.Call):
            name = getattr(node.func, "id", getattr(node.func, "attr", None))
            if name == "run_module" and node.args and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
                required.add(node.args[0].value)
            elif name in dynamic:
                complete = False
    return names | required, required, complete


def dependencies(stage, variables):
    root = Path(variables["repo"])
    tool = root / "Tools/Conversion"
    command = [Template(v).safe_substitute(variables) for v in stage["command"]]
    pending = []
    for index, value in enumerate(command):
        if index and command[index - 1] == "-m" and value.startswith("Tools.Conversion."):
            pending.append(root.joinpath(*value.split(".")).with_suffix(".py"))
        elif value.endswith(".py") and Path(value).is_relative_to(tool):
            pending.append(Path(value))
    files = set()
    complete = True
    while pending:
        path = pending.pop()
        if path in files:
            continue
        if not path.is_file() or path.resolve() != path or not path.is_relative_to(tool):
            raise PipelineError(f"Unresolved conversion module: {path}")
        files.add(path)
        package = ".".join(path.parent.relative_to(root).parts)
        for parent in path.parents:
            if parent == tool.parent:
                break
            init = parent / "__init__.py"
            if init.is_file():
                pending.append(init)
        try:
            names, required, static = imports(path.read_bytes(), package)
        except (ImportError, SyntaxError, ValueError) as error:
            raise PipelineError(f"Cannot inspect conversion module: {path}") from error
        complete &= static
        for name in names:
            if name.startswith("Tools.Conversion."):
                candidate = root.joinpath(*name.split("."))
            elif path.parent == tool / "adapters" and "." not in name:
                candidate = path.parent / name
            else:
                continue
            module = candidate.with_suffix(".py")
            if module.is_file():
                pending.append(module)
            elif (candidate / "__init__.py").is_file():
                pending.append(candidate / "__init__.py")
            elif name.startswith("Tools.Conversion.") and name in required and not candidate.is_dir():
                raise PipelineError(f"Missing conversion dependency: {name}")
    return Dependencies(frozenset(files), complete)


def engine_identity(tool):
    files = [*tool.glob("*.py"), *(tool / "core").rglob("*.py")]
    return {p.relative_to(tool).as_posix(): file_hash(p) for p in sorted(files)}
