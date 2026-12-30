import os
from pathlib import Path
import subprocess

from ..recipe import ENVIRONMENT
from ..storage import PipelineError


UPSTREAM = "https://github.com/apple/coreai-models.git"


def default_lock():
    override = os.environ.get("COREAI_HEAVY_JOB_LOCK")
    return Path(override).expanduser() if override else Path.home() / "Library/Caches/coreai-samples/heavy-job"


def default_snapshot(contract):
    home = Path(os.environ.get("HF_HOME", Path.home() / ".cache/huggingface"))
    hub = Path(os.environ.get("HF_HUB_CACHE", home / "hub"))
    return hub / ("models--" + contract["model_id"].replace("/", "--")) / "snapshots" / contract["revision"]


def command(*args, **kwargs):
    environment = {key: os.environ[key] for key in ENVIRONMENT if key in os.environ}
    environment.update({"PYTHONNOUSERSITE": "1", "PYTHONDONTWRITEBYTECODE": "1"})
    environment.update(kwargs.pop("env", {}))
    kwargs["env"] = environment
    return subprocess.run([str(arg) for arg in args], check=True, **kwargs)


def check_checkout(path, revision):
    if path.is_symlink():
        raise PipelineError("Use a dedicated checkout, not a symlink")
    origin = command("git", "-C", path, "remote", "get-url", "origin", capture_output=True, text=True).stdout.strip()
    head = command("git", "-C", path, "rev-parse", "HEAD", capture_output=True, text=True).stdout.strip()
    dirty = command("git", "-C", path, "status", "--porcelain", "--untracked-files=no",
                    capture_output=True, text=True).stdout.strip()
    if origin != UPSTREAM or head != revision or dirty:
        raise PipelineError("Existing exporter must be a clean checkout of the recipe's public revision")


def check_workspace_paths(workspace, upstream):
    for path in (upstream, upstream / ".venv", upstream / ".build"):
        if path.is_symlink() or not path.resolve().is_relative_to(workspace.resolve()):
            raise PipelineError("Exporter, Python and build directories must belong to this workspace")
