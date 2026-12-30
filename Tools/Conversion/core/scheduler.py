import os
from pathlib import Path
import subprocess
import sys

from .registry import ROOT, TOOL, regular
from ..storage import PipelineError


def locations(model):
    for item in model.plugin.adapters:
        path = ROOT / item if item.startswith("Tools/") else TOOL / "adapters" / item
        if not path.exists() or path.resolve() != path or not path.is_relative_to(ROOT / "Tools"):
            raise PipelineError(f"Invalid adapter location for {model.id}: {path}")
        yield path


def tests(model):
    result = set()
    for pattern in model.plugin.tests:
        directory = ROOT if pattern.startswith("Tools/") else TOOL / "tests"
        matches = set(directory.glob(pattern))
        if not matches:
            raise PipelineError(f"No tests for {model.id}: {pattern}")
        result.update(matches)
    result.update((TOOL / "models" / model.id / "tests").glob("test_*.py"))
    if not result:
        raise PipelineError(f"No test suite: {model.id}")
    return {regular(p) for p in result}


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
    return [m for m in models if m.id in selected]


def test_commands(models, selected):
    if not selected:
        return []
    covered = set().union(*(tests(m) for m in models))
    shared = set((TOOL / "tests").glob("test_*.py")) - covered
    files = shared.union(*(tests(m) for m in selected))
    groups = {}
    for path in sorted(files):
        groups.setdefault(path.parent, []).append(path.stem)
    return [(directory, [sys.executable, "-B", "-m", "unittest", "-v", *modules])
            for directory, modules in groups.items()]


def run_tests(models, selected, dry_run):
    commands = test_commands(models, selected)
    print("Affected models:", ", ".join(m.id for m in selected) or "none", flush=True)
    for directory, command in commands:
        if dry_run:
            print(directory.relative_to(ROOT), *command[1:])
        else:
            environment = dict(os.environ, PYTHONPATH=str(ROOT), PYTHONDONTWRITEBYTECODE="1")
            subprocess.run(command, cwd=directory, env=environment, check=True)
