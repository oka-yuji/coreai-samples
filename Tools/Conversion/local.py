import argparse
import os
from pathlib import Path
import subprocess
import sys

from .adapters.pinned import load_contract
from .core.registry import lookup
from .components.workspace import (
    UPSTREAM, check_checkout, check_workspace_paths, command, default_lock, default_snapshot,
)
from .storage import PipelineError


ROOT = Path(__file__).resolve().parents[2]
TOOL = Path(__file__).resolve().parent


def recipe_path(name, precision=None):
    model = lookup(name)
    return model.path(model.select(precision, legacy=True))


def build_upstream(upstream, revision):
    if not upstream.exists():
        upstream.parent.mkdir(parents=True, exist_ok=True)
        command("git", "clone", "--no-checkout", "--", UPSTREAM, upstream)
        command("git", "-C", upstream, "checkout", "--detach", revision)
    check_checkout(upstream, revision)
    command("uv", "sync", "--project", upstream, "--frozen", "--no-dev", "--package", "coreai-models",
            "--python", "3.11", env={"UV_PROJECT_ENVIRONMENT": str(upstream / ".venv")})
    command("swift", "build", "--package-path", upstream, "-c", "release", "--product", "llm-runner",
            "--disable-automatic-resolution")
    check_checkout(upstream, revision)
    python = upstream / ".venv/bin/python"
    runner = upstream / ".build/release/llm-runner"
    if not python.is_file() or not runner.is_file():
        raise PipelineError("Setup did not produce the Python environment and Swift runner")
    return python, runner


def selection(recipe):
    model = lookup(recipe.parent.parent.name if recipe.parent.name == "recipes" else recipe.parent.name)
    variant = next((v for v in model.variants if v.file == recipe.name), None)
    if variant is None or model.path(variant) != recipe:
        raise PipelineError("Use a registered recipe")
    return model, variant


def setup(workspace, recipe, snapshot, lock=None):
    model, variant = selection(recipe)
    if variant.binding_suffix:
        raise PipelineError(f"{variant.id} needs separate bindings. Prepare the default first and see {model.pack}/README.md")
    if model.setup != "managed":
        raise PipelineError(f"Use the pinned environment and local bindings in {model.pack}/README.md")
    return model.plugin.setup(workspace, recipe, snapshot, lock)


def pipeline_command(action, recipe, workspace, lock, refresh):
    model, variant = selection(recipe)
    bindings = workspace / f"{model.id}{variant.binding_suffix}.paths.json"
    if not bindings.is_file():
        raise PipelineError("Run setup or supply the local bindings for this recipe first")
    result = [sys.executable, "-m", "Tools.Conversion", action, str(recipe), "--bindings", str(bindings)]
    if model.plugin.shared_lock:
        result += ["--set", f"heavy_lock={lock}"]
    if action == "run":
        result += ["--work-dir", str(workspace / "work" / (model.id + variant.work_suffix)), "--lock-dir", str(lock)]
        if refresh:
            result.append("--refresh")
    elif refresh:
        raise PipelineError("--refresh is only available for run")
    return result


def main():
    parser = argparse.ArgumentParser(description="Prepare and use the maintainer's local conversion workspace.")
    parser.add_argument("action", choices=("setup", "plan", "run"))
    parser.add_argument("--recipe", default="qwen3_06b")
    parser.add_argument("--precision")
    parser.add_argument("--workspace", type=Path, default=ROOT / ".local/conversion")
    parser.add_argument("--snapshot", type=Path)
    parser.add_argument("--lock-dir", type=Path, default=default_lock())
    parser.add_argument("--refresh", action="store_true")
    args = parser.parse_args()
    try:
        recipe = recipe_path(args.recipe, args.precision)
        model = lookup(args.recipe)
        if model.plugin.check_workspace:
            model.plugin.check_workspace(args.workspace)
        workspace = args.workspace.expanduser().resolve()
        if args.action == "setup":
            if args.refresh:
                raise PipelineError("--refresh is only available for run")
            setup(workspace, recipe, args.snapshot, args.lock_dir.expanduser().absolute())
            return 0
        if args.snapshot:
            raise PipelineError("--snapshot belongs to setup")
        executable = pipeline_command(args.action, recipe, workspace, args.lock_dir.expanduser().absolute(), args.refresh)
        os.chdir(ROOT)
        os.execv(sys.executable, executable)
    except (PipelineError, OSError, ValueError, subprocess.CalledProcessError) as error:
        print(f"Conversion workspace error: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == "__main__":
    sys.exit(main())
