import argparse
import json

from ...core.registry import Family, TOOL
from ...storage import PipelineError, read_json, write_bytes


SOURCE = TOOL / "recipes/qwen3_tts/recipe.json"
TARGET = TOOL / "recipes/qwen3_tts_17b/recipe.json"


def large_recipe():
    data = read_json(SOURCE)
    data["name"] = "qwen3_tts_17b_fp32"
    for stage in data["steps"]:
        stage["min_free_bytes"] = 24_000_000_000
    return data


def check_pack(pack):
    if pack == TARGET.parent and read_json(TARGET) != large_recipe():
        raise PipelineError("Regenerate the 1.7B workflow from the Qwen3-TTS recipe")


FAMILY = Family(("qwen3_tts",), ("test_qwen3_tts*.py",), check_pack=check_pack,
                test_python="qwen3_tts/.venv/bin/python")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true")
    if parser.parse_args().write:
        write_bytes(TARGET, (json.dumps(large_recipe(), indent=2) + "\n").encode())
    check_pack(TARGET.parent)
