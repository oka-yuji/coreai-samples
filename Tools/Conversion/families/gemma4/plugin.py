from ...core.registry import Family, TestEnvironment


def setup(workspace, recipe, snapshot, lock):
    from ...adapters.gemma4_31b.setup import setup as prepare

    return prepare(workspace, recipe, snapshot, lock)


FAMILY = Family(
    ("gemma4_31b",), ("test_gemma4_31b*.py",), setup=setup,
    test_python="gemma4_31b/.venv/bin/python",
    additional_tests=(TestEnvironment("upstream-gemma4-31b/coreai-models/.venv/bin/python",
                                      ("export_gemma4_31b_*.py", "test_gemma4_31b_layers.py")),),
)
