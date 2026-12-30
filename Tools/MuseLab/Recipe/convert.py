import argparse
from contextlib import chdir
import hashlib
import json
import os
import re
import sys
from importlib.metadata import version
import subprocess
from pathlib import Path

import yaml


PIN = Path(__file__).with_name("pinned.json")
REVISION = "4bc2b4050e6e7ea0d989131dbe55d7eb5b1a72aa"
APPLE = "492209850e7031aff65ab5e98b4a5694552a4ea4"
MODEL = "meta-models/Muse-Glimmer-1.5-30B"
GATES = frozenset(range(1, 18)) | {31} | frozenset(range(38, 45))
PROJECTIONS = (
    "mlp.gate_proj", "mlp.up_proj", "mlp.down_proj", "self_attn.q_proj",
    "self_attn.k_proj", "self_attn.v_proj", "self_attn.o_proj", "self_attn.gate_proj",
)


def weight(bits):
    return {
        "op_state_spec": {
            "weight": {
                "dtype": f"int{bits}",
                "qscheme": "symmetric_with_clipping",
                "granularity": {"type": "per_block", "block_size": 32, "axis": 1},
            }
        },
        "op_input_spec": None,
        "op_output_spec": None,
    }


def settings(recipe, depth):
    if recipe not in ("int8", "mixed") or depth not in (4, 52):
        raise ValueError("Invalid compression recipe")
    modules = {r"model\.embed_tokens": weight(8), "lm_head": weight(8)}
    for layer in range(depth):
        for path in PROJECTIONS:
            four = recipe == "mixed" and layer in GATES and path == "mlp.gate_proj"
            modules[re.escape(f"model.layers.{layer}.{path}")] = weight(4 if four else 8)
    return {
        "coreai_models": {"calibrate_activations": False},
        "quantization_config": {
            "execution_mode": "eager", "global_config": None, "module_name_configs": modules,
        },
    }


def verify(directory, records):
    for name, item in records.items():
        path = directory / name
        if Path(name).name != name or name in ("", ".", "..") or not path.is_file():
            raise ValueError(f"Missing or invalid file: {name}")
        if path.stat().st_size != item["size"]:
            raise ValueError(f"Size mismatch: {name}")
        with path.open("rb") as stream:
            if hashlib.file_digest(stream, "sha256").hexdigest() != item["sha256"]:
                raise ValueError(f"Digest mismatch: {name}")


def verify_tokenizer(bundle, records):
    verify(bundle / "tokenizer", {k: records[k] for k in ("tokenizer.json", "chat_template.jinja")})


def reserve(source, output):
    if output.resolve().is_relative_to(source.resolve()):
        raise ValueError("Use an output outside the source snapshot")
    output.mkdir(mode=0o700)


def arguments(recipe, depth, output):
    if recipe not in ("fp16", "int8", "mixed") or depth not in (4, 52):
        raise ValueError("Unsupported export")
    options = ["--compression", "none"] if recipe == "fp16" else [
        "--compression-config", str(output / "weights.yaml")
    ]
    command = [
        MODEL, "--experimental", "--compute-precision", "float16", *options,
        "--max-context-length", "8192", "--output-dir", str(output),
        "--output-name", f"muse{depth}{recipe}",
    ]
    return command + (["--num-layers", "4"] if depth == 4 else [])


def check_environment(entrypoint, cache):
    from huggingface_hub import constants

    if not constants.HF_HUB_OFFLINE or Path(constants.HF_HUB_CACHE).resolve() != cache.resolve():
        raise ValueError("Unexpected Hub configuration")
    versions = {
        "coreai-core": "1.0.0b3", "coreai-torch": "0.4.3", "coreai-opt": "0.5.0",
        "torch": "2.9.0", "transformers": "5.12.1", "huggingface-hub": "1.27.0",
        "tokenizers": "0.22.2", "safetensors": "0.7.0",
    }
    for name, expected in versions.items():
        if version(name) != expected:
            raise ValueError(f"Unexpected version of {name}")
    actual = Path(entrypoint).resolve()
    command = ["git", "-C", str(actual.parent)]
    root = Path(subprocess.check_output(command + ["rev-parse", "--show-toplevel"], text=True).strip())
    expected = root / "python/src/coreai_models/llm/export.py"
    if actual != expected or subprocess.check_output(
        command + ["rev-parse", "HEAD"], text=True
    ).strip() != APPLE:
        raise ValueError("Use the pinned editable coreai-models checkout")
    subprocess.run(["git", "-C", root, "ls-files", "--error-unmatch", "--",
                    "python/src/coreai_models/llm/export.py"], stdout=subprocess.DEVNULL, check=True)
    if subprocess.check_output(["git", "-C", root, "status", "--porcelain", "-uall", "--",
                                "python/src", "python/pyproject.toml", "pyproject.toml", "uv.lock"]):
        raise ValueError("The converter checkout has local changes")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("recipe", choices=["fp16", "int8", "mixed"])
    parser.add_argument("--depth", type=int, choices=[4, 52], default=4)
    parser.add_argument("--plan", action="store_true")
    parser.add_argument("--scratch", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    output = args.output.absolute()
    source = args.source.resolve(strict=True)
    record = json.loads(PIN.read_text())
    if record["revision"] != REVISION:
        raise ValueError("Wrong revision")
    if args.scratch is not None:
        args.scratch = args.scratch.resolve(strict=True)
        if args.scratch.is_relative_to(source) or args.scratch.is_relative_to(output.resolve()):
            raise ValueError("Scratch must be separate from the snapshot and output")
    reserve(source, output)
    verify(source, record["files"])
    with chdir(output):
        export_verified(args, output, source, record)


def export_verified(args, output, source, record):
    cache = (args.scratch or output) / "offline"
    repo = cache / "hub" / ("models--" + MODEL.replace("/", "--"))
    view = repo / "snapshots" / REVISION
    view.mkdir(parents=True)
    (repo / "refs").mkdir()
    (repo / "refs/main").write_text(REVISION)
    for name in record["files"]:
        (view / name).symlink_to(source / name)
    for name in list(os.environ):
        if name.startswith(("HF_", "HUGGINGFACE_", "TRANSFORMERS_", "GIT_")) or name == "PYTHONPATH":
            os.environ.pop(name)
    os.environ.update(
        HF_HOME=str(cache), HF_HUB_CACHE=str(cache / "hub"), HF_HUB_OFFLINE="1",
        HF_HUB_DISABLE_IMPLICIT_TOKEN="1", HF_HUB_DISABLE_TELEMETRY="1",
        TRANSFORMERS_OFFLINE="1", OMP_NUM_THREADS="9",
    )
    from coreai_models.llm import export

    check_environment(export.__file__, cache / "hub")
    if args.recipe != "fp16":
        (output / "weights.yaml").write_text(yaml.safe_dump(settings(args.recipe, args.depth)))
    command = arguments(args.recipe, args.depth, output)
    config = export._resolve_export_config(export.build_parser().parse_args(command))
    export._print_dry_run(config)
    if args.plan:
        return
    bundle = Path(export.export_model(config))
    verify_tokenizer(bundle, record["files"])
    manifest = {}
    for path in sorted(bundle.rglob("*")):
        if path.is_file():
            with path.open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            manifest[str(path.relative_to(bundle))] = {"size": path.stat().st_size, "sha256": digest}
    with (output / "files.json").open("x") as stream:
        json.dump(manifest, stream, indent=2)
    print(bundle.name)


if __name__ == "__main__":
    if not sys.flags.isolated:
        os.execv(sys.executable, [sys.executable, "-I", "-B", str(Path(__file__).resolve()), *sys.argv[1:]])
    main()
