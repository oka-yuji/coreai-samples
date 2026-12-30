from ...core.registry import Family


def setup(workspace, recipe, snapshot, lock):
    from ...adapters.gemma4_31b.setup import setup as prepare

    return prepare(workspace, recipe, snapshot, lock)


FAMILY = Family(("gemma4_31b",), ("test_gemma4_31b*.py",), setup=setup)
