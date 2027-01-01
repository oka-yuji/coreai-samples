from __future__ import annotations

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
    script_root: Path | None = None
    reason: str = "dynamic_import"
    external_aliases: frozenset[str] = frozenset()

    @property
    def direct(self):
        return self.script_root is not None


def catches_import(handler):
    return handler.type is None or any(
        isinstance(t, ast.Name) and t.id in ("ImportError", "ModuleNotFoundError", "Exception", "BaseException")
        for t in ast.walk(handler.type)
    )


@lru_cache(maxsize=512)
def imports(source: bytes, package: str):
    tree = ast.parse(source)
    aliases = set()
    complete = True
    required = set()
    guarded = set()
    dynamic = {"import_module", "__import__", "exec_module", "run_module", "run_path"}
    system_names = {"sys"}
    for node in ast.walk(tree):
        if isinstance(node, ast.Try) and any(catches_import(h) for h in node.handlers):
            for statement in node.body:
                guarded.update(ast.walk(statement))
        if isinstance(node, ast.If) and any(
            isinstance(t, ast.Attribute) and t.attr in ("platform", "version_info", "name", "TYPE_CHECKING")
            or isinstance(t, ast.Name) and t.id == "TYPE_CHECKING" for t in ast.walk(node.test)
        ):
            for statement in node.body + node.orelse:
                guarded.update(ast.walk(statement))
        if isinstance(node, ast.Import):
            system_names.update(alias.asname for alias in node.names if alias.name == "sys" and alias.asname)
        if isinstance(node, ast.ImportFrom):
            dynamic.update(alias.asname for alias in node.names if alias.name in dynamic and alias.asname)
            if node.module == "sys" and any(alias.name == "path" for alias in node.names):
                complete = False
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
            if node.value.id in system_names:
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
    names, assigned = set(), set()
    tree = ast.parse(source)
    for node in tree.body:
        if isinstance(node, ast.Assign):
            assigned.update(t.id for t in node.targets if isinstance(t, ast.Name))
        elif isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            assigned.add(node.name)
    for node in ast.walk(tree):
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.ClassDef)):
            names.add(node.name)
        elif isinstance(node, ast.Name) and isinstance(node.ctx, ast.Store):
            names.add(node.id)
        elif isinstance(node, ast.alias):
            names.add(node.asname or node.name.split(".")[0])
    return names, assigned


def entry_points(stage, variables, tool):
    command = [Template(v).safe_substitute(variables) for v in stage["command"]]
    cwd = Path(Template(stage.get("cwd", "$out")).safe_substitute(variables))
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
        if path.is_absolute() and not any(v in {"-I", "-P"} for v in command[:index]):
            parent = path.parent.resolve()
            yield parent / path.name, parent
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
        if alias and not required and last and index and (directory / "__init__.py").is_file():
            exported, assigned = package_exports((directory / "__init__.py").read_bytes())
            if part in assigned:
                return None
            if not base.is_dir() and not module.is_file() and part not in exported and not exported.intersection({"*", "__getattr__"}):
                raise PipelineError(f"Missing conversion dependency: {name}")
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
            if required and index:
                raise PipelineError(f"Missing conversion dependency: {name}")
            return None
        directory = base
    return None


def dependencies(stage, variables):
    root = Path(variables["repo"])
    tool = root / "Tools/Conversion"
    code = scan(list(entry_points(stage, variables, tool)), root)
    for arg in stage["command"]:
        if arg.endswith(".py") or arg == "-m":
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
    directory = pending[0][1] if pending else None
    files, external, candidates = set(), set(), set()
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
                    if (script_root / top).is_dir() or name in optional:
                        complete = False
                    elif not (script_root / (top + ".py")).is_file():
                        external.add(name)
                elif alias and name.rpartition(".")[0] in external:
                    candidates.add(name)
    return Dependencies(frozenset(files), complete, frozenset(external), directory, external_aliases=frozenset(candidates))


def library_paths(executable, environment):
    prefix = Path(executable).parent.parent
    paths = environment.get("PYTHONPATH", "").split(os.pathsep)
    paths.extend([sysconfig.get_path("stdlib"), sysconfig.get_config_var("DESTSHARED")])
    if Path(executable) == Path(sys.executable):
        sites = {Path(sysconfig.get_path(key)) for key in ("platlib", "purelib")}
    else:
        sites = set((prefix / "lib").glob("python*/site-packages"))
    inherited = set()
    config = prefix / "pyvenv.cfg"
    if config.is_file():
        settings = {}
        for line in config.read_text().splitlines():
            key, _, value = line.partition("=")
            settings[key.strip().lower()] = value.strip()
        if settings.get("include-system-site-packages", "").lower() == "true":
            host = Path(settings["home"]).parent if "home" in settings else Path(sys.base_prefix)
            inherited.update((host / "lib").glob("python*/site-packages"))
    for site in [*sorted(sites), *sorted(inherited - sites)]:
        paths.append(str(site))
        for pth in sorted(site.glob("*.pth")):
            for line in pth.read_text(errors="replace").splitlines():
                if line and not line.startswith(("#", "import ", "import\t")):
                    paths.append(str(site / line.rstrip()))
    return [path for path in paths if path and os.path.isabs(path)], sites


def installed_chain(name, paths):
    chain = []
    prefix = []
    for part in name.split("."):
        prefix.append(part)
        spec = PathFinder.find_spec(".".join(prefix), paths) if paths else None
        if spec is None:
            return []
        chain.append(spec)
        paths = spec.submodule_search_locations
    return chain


def potential_shadows(root):
    for child in root.iterdir():
        if child.suffix == ".py" and child.stem.isidentifier() and child.is_file():
            yield child
        elif child.name.isidentifier() and (child / "__init__.py").is_file():
            yield from child.rglob("*.py")


def check_external(code, executable, environment, python, sources, repo):
    if environment.get("PYTHONSAFEPATH") or environment.get("PYTHONPATH"):
        code = replace(code, complete=False, reason="custom_python_path")
    standard = set(sys.builtin_module_names) | set(getattr(sys, "stdlib_module_names", ()))
    required = {name for name in code.external if name.partition(".")[0] not in standard}
    if not required:
        return code
    paths, sites = library_paths(executable, environment)
    tracked = sites if python and Path(python) == executable else set()
    strict = code.complete
    pending = set(required)
    pending.update(name for name in code.external_aliases
                   if name.rpartition(".")[0] in required and installed_chain(name, paths))
    visited, inspected = set(), set()
    files = set(code.files)
    opaque = False
    while pending:
        name = min(pending)
        pending.remove(name)
        if name in visited:
            continue
        visited.add(name)
        chain = installed_chain(name, paths)
        if not chain:
            if name in required and strict:
                raise PipelineError(f"Missing conversion dependency: {name}")
            opaque = True
        for spec in chain:
            if spec.name in inspected:
                continue
            inspected.add(spec.name)
            if not spec.origin or not any(Path(spec.origin).is_relative_to(p) for p in (*tracked, *sources)):
                code = replace(code, complete=False, reason="untracked_import")
            if not code.complete or opaque:
                continue
            path = Path(spec.origin)
            if path.suffix != ".py" or len(inspected) > 64 or path.stat().st_size > 512 * 1024:
                opaque = True
                continue
            try:
                names, optional, aliases, static = imports(path.read_bytes(), spec.parent)
            except (ImportError, SyntaxError, ValueError):
                opaque = True
                continue
            if not static or optional:
                opaque = True
                continue
            for target in sorted(names | aliases):
                top = target.partition(".")[0]
                if top in sys.builtin_module_names:
                    continue
                local = local_module(code.script_root, target, False, False)
                if local:
                    if local in files:
                        continue
                    related = scan([(local, code.script_root)], repo)
                    files.update(related.files)
                    if not related.complete:
                        code = replace(code, complete=False)
                    for item in related.external:
                        if item.partition(".")[0] not in standard:
                            required.add(item)
                            pending.add(item)
                    pending.update(item for item in related.external_aliases if installed_chain(item, paths))
                elif top not in standard:
                    if target in names:
                        required.add(target)
                        pending.add(target)
                    elif installed_chain(target, paths):
                        pending.add(target)
    if opaque and code.complete:
        for path in potential_shadows(code.script_root):
            if path.is_symlink() or path.resolve() != path:
                return replace(code, complete=False, reason="untracked_import")
            files.add(path)
    return replace(code, files=frozenset(files))


def engine_identity(tool):
    files = [*tool.glob("*.py"), *(tool / "core").rglob("*.py")]
    return {p.relative_to(tool).as_posix(): file_hash(p) for p in sorted(files)}
