import os
from pathlib import Path
import subprocess
import sys

from .registry import ROOT, TOOL, regular
from .cache import dependencies
from ..components.workspace import default_lock
from ..storage import PipelineError, directory_lock


def locations(model):
    for item in model.plugin.adapters:
        path = ROOT / item if item.startswith("Tools/") else TOOL / "adapters" / item
        if not path.exists() or path.resolve() != path or not path.is_relative_to(ROOT / "Tools"):
            raise PipelineError(f"Invalid adapter location for {model.id}: {path}")
        yield path


def matched_tests(patterns):
    result = set()
    for pattern in patterns:
        directory = ROOT if pattern.startswith("Tools/") else TOOL / "tests"
        matches = set(directory.glob(pattern))
        if not matches:
            raise PipelineError(f"No tests for pattern: {pattern}")
        result.update(matches)
    return {regular(p) for p in result}


def primary_tests(model):
    result = matched_tests(model.plugin.tests)
    result.update((TOOL / "models" / model.id / "tests").glob("test_*.py"))
    if not result:
        raise PipelineError(f"No test suite: {model.id}")
    return {regular(p) for p in result}


def tests(model):
    suites = model.plugin.additional_tests
    return primary_tests(model).union(*(matched_tests(env.tests) for env in suites))


def changed(base):
    def paths(*args):
        result = subprocess.run(["git", *args], cwd=ROOT, stdout=subprocess.PIPE, check=True)
        return {ROOT / os.fsdecode(name) for name in result.stdout.split(b"\0") if name}

    return paths("diff", "--no-renames", "--name-only", "-z", "--merge-base", base, "--") | paths(
        "ls-files", "--others", "--exclude-standard", "-z"
    )


def affected(models, paths):
    ownership = {}
    for model in models:
        roots = [model.pack, TOOL / "models" / model.id, TOOL / "families" / model.family,
                 *locations(model), *tests(model)]
        for path in roots:
            ownership.setdefault(path, set()).add(model.id)
    selected = set()
    for path in paths:
        matches = set().union(*(ownership.get(p, set()) for p in (path, *path.parents)))
        if not matches:
            return models
        selected.update(matches)
    if any(path.is_relative_to(TOOL / "adapters") for path in paths):
        for model in models:
            if model.id in selected:
                continue
            for root in locations(model):
                modules = [root] if root.is_file() else root.rglob("*.py")
                for module in modules:
                    refs = dependencies({"command": [str(module)]}, {"repo": str(ROOT)})
                    if not refs.complete or refs.files.intersection(paths):
                        selected.add(model.id)
                        break
    return [m for m in models if m.id in selected]


def executable(path):
    return Path(path).is_file() and os.access(path, os.X_OK)


def primary_interpreter(plugin, selected_ids, workspace):
    if not plugin.test_python:
        return sys.executable
    primary = workspace / plugin.test_python
    if plugin.fallback_test_python and not executable(primary):
        alternative = plugin.fallback_test_python(selected_ids)
        if alternative and executable(workspace / alternative):
            return workspace / alternative
    return primary


def test_commands(models, selected, workspace=ROOT / ".local/conversion"):
    if not selected:
        return []
    covered = set().union(*(tests(m) for m in models))
    shared = set((TOOL / "tests").glob("test_*.py")) - covered
    groups = {}

    def add(python, files):
        for path in sorted(files):
            groups.setdefault((str(python), path.parent), set()).add(path.stem)

    add(sys.executable, shared)
    selected_ids = frozenset(m.id for m in selected)
    interpreters = {}
    for model in selected:
        primary = primary_tests(model)
        for env in model.plugin.additional_tests:
            files = matched_tests(env.tests)
            if env.dedicated:
                primary -= files
            add(workspace / env.python, files)
        if model.family not in interpreters:
            interpreters[model.family] = primary_interpreter(model.plugin, selected_ids, workspace)
        add(interpreters[model.family], primary)
    return [(directory, [python, "-B", "-m", "Tools.Conversion.core.suite", *sorted(modules)])
            for (python, directory), modules in groups.items()]


def run_tests(models, selected, dry_run, workspace):
    commands = test_commands(models, selected, workspace.expanduser().resolve())
    print("Affected models:", ", ".join(m.id for m in selected) or "none", flush=True)
    if not dry_run:
        for _, command in commands:
            if not executable(command[0]):
                raise PipelineError(f"Missing test interpreter: {command[0]}. Prepare the pinned environment first.")
    for directory, command in commands:
        if dry_run:
            print(directory.relative_to(ROOT), *command)
            continue
        environment = dict(os.environ, PYTHONPATH=str(ROOT), PYTHONDONTWRITEBYTECODE="1")
        if not any(name.startswith("export_") for name in command[4:]):
            subprocess.run(command, cwd=directory, env=environment, check=True)
        else:
            with directory_lock(default_lock(), {"operation": "conversion-tests", "suite": command[-1]}):
                subprocess.run(command, cwd=directory, env=environment, check=True)
