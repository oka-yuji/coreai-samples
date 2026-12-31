from ...core.registry import Family


def reject_links(workspace):
    from ...adapters.chronos2.artifacts import reject_links as check

    return check(workspace)


def setup(workspace, recipe, snapshot, lock):
    from ...adapters.chronos2.setup import setup as prepare

    return prepare(workspace, recipe, snapshot, lock)


FAMILY = Family(("chronos2",), ("test_chronos2*.py",), setup=setup, check_workspace=reject_links,
                test_python="chronos2/.venv/bin/python")
