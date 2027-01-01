import ast
from dataclasses import dataclass, replace
from functools import lru_cache
from importlib.machinery import PathFinder
from importlib.util import resolve_name
import os
from pathlib import Path
from string import Template
import sys
import sysconfig

from ..storage import PipelineError, file_hash


@dataclass(frozen=True)
class Dependencies:
    files: frozenset[Path]
    complete: bool
    external: frozenset[str] = frozenset()
    direct: bool = False
    reason: str = "dynamic_import"


@lru_cache(maxsize=512)
def imports(source: bytes, package: str):
    tree = ast.parse(source)
    aliases = set()
    complete = True
    required = set()
    guarded = set()
    dynamic = {"import_module", "__import__", "exec_module", "run_module", "run_path"}
    for node in ast.walk(tree):
        if isinstance(node, ast.Try) and any(
            isinstance(handler.type, ast.Name) and handler.type.id in ("ImportError", "ModuleNotFoundError")
            for handler in node.handlers
        ):
            for statement in node.body:
                guarded.update(ast.walk(statement))
        if isinstance(node, ast.ImportFrom):
            dynamic.update(alias.asname for alias in node.names if alias.name in dynamic and alias.asname)
    optional = set()
    for node in ast.walk(tree):
        targets = optional if node in guarded else required
        if isinstance(node, ast.Import):
            targets.update(a.name for a in node.names)
        elif isinstance(node, ast.ImportFrom):
            base = node.module or ""
            if node.level:
                base = resolve_name("." * node.level + base, package)
            targets.add(base)
            aliases.update(base + "." + a.name for a in node.names)
        elif isinstance(node, ast.Attribute) and node.attr == "path" and isinstance(node.value, ast.Name):
            if node.value.id == "sys":
                complete = False
        elif isinstance(node, ast.Call):
            name = getattr(node.func, "id", getattr(node.func, "attr", None))
            if name == "run_module" and node.args and isinstance(node.args[0], ast.Constant) and isinstance(node.args[0].value, str):
                required.add(node.args[0].value)
            elif name in dynamic:
                complete = False
    return required, optional, aliases, complete


@lru_cache(maxsize=256)
def package_exports(source):
    names = set()
    for node in ast.walk(ast.parse(source)):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            names.add(node.name)
        elif isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store):
            names.add(node.id)
        elif isinstance(node, ast.alias):
            names.add(node.asname or node.name.split(".")[0])
    return names


def entry_points(stage, variables, tool):
    command = [Template(v).safe_substitute(variables) for v in stage["command"]]
    cwd = Path(Template(stage.get("cwd", "$out")).safe_substitute(variables))
    pack = Path(variables["recipe_dir"]) if "recipe_dir" in variables else None
    for index, value in enumerate(command):
        if value == "-m" and index + 1 < len(command):
            name = command[index + 1]
            if name.startswith("Tools.Conversion."):
                yield tool.parents[1].joinpath(*name.split(".")).with_suffix(".py"), None
            return
        if value == "-c":
            return
        if not value.endswith(".py"):
            continue
        path = Path(value)
        if not path.is_absolute() and cwd.is_absolute():
            path = cwd / path
        if path.is_relative_to(tool) or (pack is not None and path.is_relative_to(pack)):
            yield path, path.parent
        return


def local_module(directory, name, required, alias):
    parts = name.split(".")
    for index, part in enumerate(parts):
        if not part.isidentifier():
            return None
        base = directory / part
        package = base / "__init__.py"
        module = directory / (part + ".py")
        last = index == len(parts) - 1
        if base.is_symlink() or package.is_symlink() or module.is_symlink():
            raise PipelineError(f"Linked conversion dependency: {name}")
        if package.is_file():
            if last:
                return package
        elif module.is_file():
            if last:
                return module
            return None
        elif not base.is_dir():
            if alias and last and index and (directory / "__init__.py").is_file():
                exports = package_exports((directory / "__init__.py").read_bytes())
                if part in exports or exports.intersection({"*", "__getattr__"}):
                    return None
                raise PipelineError(f"Missing conversion dependency: {name}")
            if required and index:
                raise PipelineError(f"Missing conversion dependency: {name}")
            return None
        directory = base
    return None


def dependencies(stage, variables):
    root = Path(variables["repo"])
    tool = root / "Tools/Conversion"
    code = scan(list(entry_points(stage, variables, tool)), root)
    if code.direct:
        for arg in stage["command"]:
            if arg.endswith(".py"):
                break
            if arg in ("-E", "-I", "-P", "-S") or "pycache_prefix=" in arg:
                return replace(code, complete=False, reason="custom_python_path")
    return code


def module_dependencies(path, root):
    tool = root / "Tools/Conversion"
    if not path.is_relative_to(tool):
        return Dependencies(frozenset(), True)
    return scan([(path, path.parent if path.parent == tool / "adapters" else None)], root)


def scan(pending, root):
    tool = root / "Tools/Conversion"
    direct = any(directory is not None for _, directory in pending)
    files, external = set(), set()
    complete = True
    while pending:
        path, script_root = pending.pop()
        if path in files:
            continue
        local = script_root is not None and path.is_relative_to(script_root)
        if not path.is_file() or path.resolve() != path or not (local or path.is_relative_to(tool)):
            raise PipelineError(f"Unresolved conversion module: {path}")
        files.add(path)
        package = ".".join(path.parent.relative_to(script_root if local else root).parts)
        for parent in path.parents:
            if parent == (script_root if local else tool.parent):
                break
            init = parent / "__init__.py"
            if init.is_file():
                pending.append((init, script_root))
            elif local:
                complete = False
        try:
            required, optional, aliases, static = imports(path.read_bytes(), package)
        except (ImportError, SyntaxError, ValueError) as error:
            raise PipelineError(f"Cannot inspect conversion module: {path}") from error
        complete &= static
        for name in sorted(required | optional | aliases):
            if name.startswith("Tools.Conversion."):
                candidate = root.joinpath(*name.split("."))
                module = candidate.with_suffix(".py")
                if module.is_file():
                    pending.append((module, script_root))
                elif (candidate / "__init__.py").is_file():
                    pending.append((candidate / "__init__.py", script_root))
                elif name in required and not candidate.is_dir():
                    raise PipelineError(f"Missing conversion dependency: {name}")
            elif script_root is not None:
                top = name.partition(".")[0]
                if top in sys.builtin_module_names:
                    continue
                alias = name in aliases and name.rpartition(".")[0] not in optional
                module = local_module(script_root, name, name in required, alias)
                if module:
                    pending.append((module, script_root))
                elif name in required or name in optional:
                    if (script_root / top).is_dir():
                        complete = False
                    elif name in optional:
                        complete = False
                    elif not (script_root / (top + ".py")).is_file():
                        external.add(top)
    return Dependencies(frozenset(files), complete, frozenset(external), direct)


def library_paths(executable, environment):
    prefix = Path(executable).parent.parent
    paths = [sysconfig.get_path("stdlib"), sysconfig.get_config_var("DESTSHARED")]
    paths.extend(environment.get("PYTHONPATH", "").split(os.pathsep))
    if Path(executable) == Path(sys.executable):
        sites = {Path(sysconfig.get_path(key)) for key in ("platlib", "purelib")}
    else:
        sites = set((prefix / "lib").glob("python*/site-packages"))
    for site in sorted(sites):
        paths.append(str(site))
        for pth in site.glob("*.pth"):
            for line in pth.read_text(errors="replace").splitlines():
                if line and not line.startswith(("#", "import ", "import\t")):
                    paths.append(str(site / line.rstrip()))
    return [path for path in paths if path and os.path.isabs(path)], sites


def check_external(code, executable, environment, python, sources):
    if environment.get("PYTHONSAFEPATH") or environment.get("PYTHONPATH"):
        code = replace(code, complete=False, reason="custom_python_path")
    names = code.external.difference(sys.builtin_module_names, getattr(sys, "stdlib_module_names", ()))
    if not names:
        return code
    paths, sites = library_paths(executable, environment)
    tracked = sites if python and Path(python) == executable else set()
    for name in sorted(names):
        spec = PathFinder.find_spec(name, paths)
        if spec is None:
            raise PipelineError(f"Missing conversion dependency: {name}")
        if not spec.origin or not any(Path(spec.origin).is_relative_to(p) for p in (*tracked, *sources)):
            code = replace(code, complete=False, reason="untracked_import")
    return code


def engine_identity(tool):
    files = [*tool.glob("*.py"), *(tool / "core").rglob("*.py")]
    return {p.relative_to(tool).as_posix(): file_hash(p) for p in sorted(files)}
