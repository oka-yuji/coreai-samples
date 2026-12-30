from ...storage import PipelineError, directory_lock, read_json, write_json
from ...core.registry import Family, TestEnvironment


def setup(workspace, recipe, snapshot, lock):
    from ...local import build_upstream, check_workspace_paths, command, default_lock
    import time

    from ...adapters.jev27b.prepare import ENVIRONMENT_FILES, check_integrity, load_contract
    from ...adapters.pinned import sha256

    contract = load_contract(recipe.parent / "model.json")
    pins = read_json(recipe.parent / "fixtures/jglue.json")
    sources = {"snapshot": (snapshot or workspace / "models" / contract["model_id"].replace("/", "--")).expanduser().resolve(),
               "base": workspace / "models" / (contract["base_model"]["id"].replace("/", "--") + "-meta"),
               "corpus": workspace / "datasets" / contract["dataset"]["id"].replace("/", "--"),
               "jglue": workspace / "datasets" / pins["repository"].replace("/", "--")}
    for name, repository, revision in (("snapshot", contract["model_id"], contract["revision"]),
                                       ("base", contract["base_model"]["id"], contract["base_model"]["revision"]),
                                       ("corpus", contract["dataset"]["id"], contract["dataset"]["revision"]),
                                       ("jglue", pins["repository"], pins["revision"])):
        check_integrity(sources[name], repository, revision)
    profile = workspace / "jev27b"
    upstream = workspace / "upstream-jev27b/coreai-models"
    check_workspace_paths(workspace, profile)
    check_workspace_paths(workspace, upstream)
    with directory_lock(workspace / "setup.lock", {"operation": "setup"}), \
            directory_lock(lock or default_lock(), {"operation": "jev27b-setup"}):
        started = time.perf_counter()
        inputs = {name: sha256(recipe.parent / name) for name in ENVIRONMENT_FILES}
        (profile / "hf-cache/hub").mkdir(parents=True, exist_ok=True)
        command("uv", "sync", "--project", recipe.parent, "--frozen", "--no-dev", "--python", "3.11",
                env={"UV_PROJECT_ENVIRONMENT": str(profile / ".venv")})
        python = profile / ".venv/bin/python"
        command(python, "-c", "import peft, torch, transformers; assert torch.backends.mps.is_available()")
        reference_s = time.perf_counter() - started
        _, runner = build_upstream(upstream, contract["upstream_revision"])
        if inputs != {name: sha256(recipe.parent / name) for name in ENVIRONMENT_FILES}:
            raise PipelineError("Environment inputs changed during setup")
        record = profile / "setup.json"
        write_json(record, {"upstream_revision": contract["upstream_revision"], "environment_inputs": inputs,
                            "llm_runner_sha256": sha256(runner), "reference_environment_s": round(reference_s, 1),
                            "converter_environment_s": round(time.perf_counter() - started - reference_s, 1)})
        bindings = workspace / "jev27b.paths.json"
        write_json(bindings, {"python": str(python), "upstream": str(upstream), "runner": str(runner),
                              "hf_cache": str(profile / "hf-cache"), "setup_record": str(record),
                              **{name: str(path) for name, path in sources.items()}})
        print(f"Local bindings: {bindings}")


FAMILY = Family(
    ("jev27b",), ("test_jev27b*.py",), setup=setup, test_python="jev27b/.venv/bin/python",
    additional_tests=(TestEnvironment(
        "upstream-jev27b/coreai-models/.venv/bin/python",
        ("test_jev27b_backbone.py", "test_jev27b_last_token.py", "test_jev27b_variant.py"),
        dedicated=True,
    ),),
)
