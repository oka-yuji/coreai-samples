import argparse
import json
from pathlib import Path
import signal
import subprocess
import sys

from .components.workspace import default_lock
from .core import catalog, scheduler
from .core.cache import dependencies
from .core.pipeline import Workflow, bind
from .core.registry import ROOT, lookup, registered
from .core.scaffold import initialize
from .recipe import expand, load_recipe, preflight, source_paths
from .runner import run
from .storage import PipelineError, cleanup_failure, read_json


def selector(parser):
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--variant", help="Exact variant ID from show")
    target.add_argument("--precision", help="A unique declared precision")
    workspace(parser)


def workspace(parser):
    parser.add_argument("--workspace", type=Path, default=ROOT / ".local/conversion")
    parser.add_argument("--lock-dir", type=Path, help="Shared machine lock for model jobs")


def arguments(argv):
    parser = argparse.ArgumentParser(description="Discover, verify and run Core AI conversions.")
    commands = parser.add_subparsers(dest="action", required=True)
    for name in ("list", "search"):
        sub = commands.add_parser(name, help="Find registered workflows without opening any model")
        sub.add_argument("query", nargs="?", default="")
        sub.add_argument("--family", "--architecture", default="")
        sub.add_argument("--task")
        sub.add_argument("--json", action="store_true")
    commands.add_parser("show", help="Print source, variants, bindings and checks").add_argument("--model", required=True)
    commands.add_parser("catalog", help="Regenerate the tracked catalog and compatibility table")
    validate = commands.add_parser("validate", help="Check registrations, source files, recipe graphs and generated files")
    validate.add_argument("--guide", type=Path, help="Optional local guide root for checking topic IDs")
    new = commands.add_parser("init", help="Create a disabled model draft")
    new.add_argument("--from", dest="source", required=True)
    new.add_argument("--model", required=True)
    tests = commands.add_parser("test", help="Run all, model-specific or affected tests")
    group = tests.add_mutually_exclusive_group()
    group.add_argument("--model")
    group.add_argument("--affected", action="store_true")
    tests.add_argument("--workspace", type=Path, default=ROOT / ".local/conversion")
    tests.add_argument("--base", default="origin/main")
    tests.add_argument("--dry-run", action="store_true")
    setup = commands.add_parser("setup", help="Prepare a managed local environment")
    setup.add_argument("--model", required=True)
    selector(setup)
    setup.add_argument("--snapshot", type=Path)
    for name in ("plan", "run"):
        sub = commands.add_parser(name, help="Check the local plan" if name == "plan" else "Run a conversion")
        target = sub.add_mutually_exclusive_group(required=True)
        target.add_argument("recipe", nargs="?", type=Path, help="Explicit trusted recipe JSON")
        target.add_argument("--model")
        selector(sub)
        sub.add_argument("--bindings", type=Path, help="JSON object of local path variables")
        sub.add_argument("--set", action="append", default=[], metavar="NAME=VALUE")
        sub.add_argument("--work-dir", type=Path)
        sub.add_argument("--refresh", action="store_true", help="Re-execute without accepting cached results")
    return parser.parse_args(argv)


def print_json(data):
    print(json.dumps(data, indent=2, allow_nan=False))


def discover(args):
    if args.action == "show":
        print_json(catalog.describe(lookup(args.model)))
        return
    rows = []
    for model in registered():
        if args.family.lower() not in model.family.lower() or args.task and args.task != model.task:
            continue
        row = {"id": model.id, "family": model.family, "task": model.task, "default": model.default,
               "variants": [v.id for v in model.variants], "guides": list(model.guides)}
        if args.query.casefold() in " ".join([model.id, model.family, model.task, *row["variants"],
                                               *model.guides]).casefold():
            rows.append(row)
    if args.json:
        print_json(rows)
    else:
        for row in rows:
            print(f"{row['id']:24} {row['family']:16} {row['task']:10} default={row['default']} "
                  f"({len(row['variants'])} variants)")


def resolve(args):
    overrides = {}
    for item in args.set:
        key, separator, value = item.partition("=")
        if not key or not separator:
            raise PipelineError("--set requires NAME=VALUE")
        overrides[key] = value
    if args.model:
        model = lookup(args.model)
        selected = Workflow(model, model.choose(args.variant, args.precision))
        if model.plugin.check_workspace:
            model.plugin.check_workspace(args.workspace)
        folder = args.workspace.expanduser().resolve()
        lock = (args.lock_dir or default_lock()).expanduser().absolute()
        recipe = bind(selected, folder, lock, args.bindings, overrides)
        return recipe, args.work_dir or selected.work(folder), lock
    if args.variant is not None or args.precision is not None:
        raise PipelineError("--variant requires --model")
    values = read_json(args.bindings) if args.bindings else {}
    if not isinstance(values, dict):
        raise PipelineError("Bindings must be a JSON object")
    recipe = load_recipe(args.recipe, {**values, **overrides}, ROOT)
    return recipe, args.work_dir, args.lock_dir


def dispatch(args):
    if args.action in ("list", "search", "show"):
        return discover(args)
    if args.action in ("validate", "catalog"):
        records = catalog.inventory()
        if args.action == "validate" and args.guide:
            catalog.verify_guides(records, args.guide.expanduser())
        catalog.sync(records, check=args.action == "validate")
        print(f"{args.action}: {len(records)} models, {sum(len(m['variants']) for m in records)} workflows")
        return
    if args.action == "init":
        directory = initialize(lookup(args.source), args.model)
        print(f"Draft created in {directory.relative_to(ROOT)}. See recipes/README.md before registration.")
        return
    if args.action == "test":
        models = list(registered())
        if args.model:
            selected = [lookup(args.model)]
        elif args.affected:
            selected = scheduler.affected(models, scheduler.changed(args.base))
        else:
            selected = models
        return scheduler.run_tests(models, selected, args.dry_run, args.workspace)
    if args.action == "setup":
        from .local import setup

        model = lookup(args.model)
        if model.plugin.check_workspace:
            model.plugin.check_workspace(args.workspace)
        setup(args.workspace.expanduser().resolve(), model.path(model.choose(args.variant, args.precision)), args.snapshot,
              (args.lock_dir or default_lock()).expanduser().absolute())
        return
    recipe, work, lock = resolve(args)
    if args.action == "plan":
        if args.refresh:
            raise PipelineError("--refresh is only available for run")
        preflight(recipe)
        stages = []
        for stage in recipe["steps"]:
            values = {**recipe["variables"], **{d: f"<artifact:{d}>" for d in stage["depends"]},
                      "out": "<new-stage-output>", "scratch": "<temporary>"}
            code = dependencies(stage, recipe["variables"])
            inputs = set(source_paths(stage, recipe["variables"])) | code.files
            stages.append({**expand(stage, values), "cache": stage["cache"] and code.complete,
                           "resolved_inputs": [str(p) for p in sorted(inputs)]})
        print_json({"recipe": recipe["name"], "stages": stages})
        return
    if work is None:
        raise PipelineError("run requires --work-dir")

    def stop(_signum, _frame):
        raise KeyboardInterrupt("Termination requested")

    previous = signal.signal(signal.SIGTERM, stop)
    try:
        run(recipe, work, lock_dir=lock, refresh=args.refresh)
    finally:
        signal.signal(signal.SIGTERM, previous)


def main(argv=None):
    args = arguments(argv)
    try:
        dispatch(args)
        return 0
    except BaseException as error:
        cleanup = cleanup_failure(error)
        if cleanup is not None:
            print(f"Pipeline cleanup incomplete; inspect retained locks: {cleanup}", file=sys.stderr)
            return 130 if isinstance(cleanup.primary, KeyboardInterrupt) else 1
        if isinstance(error, KeyboardInterrupt):
            print("Pipeline cancelled; incomplete results will not be reused.", file=sys.stderr)
            return 130
        if isinstance(error, (PipelineError, OSError, ValueError, TypeError, KeyError, subprocess.CalledProcessError)):
            print(f"Pipeline error: {error}", file=sys.stderr)
            return 1
        raise


if __name__ == "__main__":
    sys.exit(main())
