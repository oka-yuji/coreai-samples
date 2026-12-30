from ..storage import PipelineError, directory_lock, read_json, write_json


def setup(workspace, recipe, snapshot, lock):
    from ..local import ROOT, check_workspace_paths, command, default_lock, default_snapshot
    import hashlib
    import uuid

    contract = read_json(recipe.parent / "model.json")
    snapshot = (snapshot or default_snapshot(contract)).expanduser().resolve()
    if not snapshot.is_dir():
        raise PipelineError(f"Download the pinned input first: {contract['model_id']}@{contract['revision']}")
    profile = workspace / recipe.parent.name
    check_workspace_paths(workspace, profile)
    environment_paths = [recipe.parent / name for name in ("pyproject.toml", "uv.lock")]
    environment = [hashlib.sha256(path.read_bytes()).hexdigest() for path in environment_paths]
    with directory_lock(workspace / "setup.lock", {"operation": "setup"}), \
            directory_lock(lock or default_lock(), {"operation": "image-setup"}):
        profile.mkdir(parents=True, exist_ok=True)
        command("uv", "sync", "--project", recipe.parent, "--frozen", "--no-dev", "--python", "3.11",
                env={"UV_PROJECT_ENVIRONMENT": str(profile / ".venv")})
        python = profile / ".venv/bin/python"
        validation = profile / "setup" / uuid.uuid4().hex
        command(python, "-m", f"Tools.Conversion.adapters.{contract['model_type']}.prepare", "--snapshot", snapshot,
                "--model", recipe.parent / "model.json", "--output", validation, cwd=ROOT)
        if environment != [hashlib.sha256(path.read_bytes()).hexdigest() for path in environment_paths]:
            raise PipelineError("Environment inputs changed during setup")
        bindings = workspace / f"{recipe.parent.name}.paths.json"
        write_json(bindings, {"python": str(python), "snapshot": str(snapshot),
                              "heavy_lock": str(lock or default_lock())})
        print(f"Local bindings: {bindings}")
