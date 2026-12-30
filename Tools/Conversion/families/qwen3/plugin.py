from ...storage import PipelineError, directory_lock, read_json, write_json
from ...core.registry import Family


def setup(workspace, recipe, snapshot, lock):
    from ...local import build_upstream, check_workspace_paths, default_lock, default_snapshot, load_contract

    contract_path = recipe.parent / "model.json"
    contract = read_json(contract_path)
    snapshot = (snapshot or default_snapshot(contract)).expanduser().resolve()
    if not snapshot.is_dir():
        raise PipelineError(
            f"Download the pinned input first: hf download {contract['model_id']} --revision {contract['revision']}"
        )
    load_contract(contract_path, snapshot)
    upstream = workspace / "upstream/coreai-models"
    check_workspace_paths(workspace, upstream)
    with directory_lock(workspace / "setup.lock", {"operation": "setup"}), \
            directory_lock(lock or default_lock(), {"operation": "conversion-setup"}):
        build_upstream(upstream, contract["upstream_revision"])
        bindings = workspace / f"{recipe.parent.name}.paths.json"
        write_json(bindings, {"upstream": str(upstream), "snapshot": str(snapshot)})
        print(f"Local bindings: {bindings}")


FAMILY = Family(("pinned.py", "export_llm.py", "reference_llm.py", "verify_llm.py"), ("test_adapters.py",), setup=setup,
                parameters=("fixture", "criteria"),
                test_python="upstream/coreai-models/.venv/bin/python")
