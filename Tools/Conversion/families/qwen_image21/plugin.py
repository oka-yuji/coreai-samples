from ...components.image_setup import setup
from ...core.registry import Family, TOOL


def check_pack(pack):
    if pack.name == "qwen_image21_mobile":
        from ...adapters.qwen_image21.mobile_recipe import generate

        generate(pack, check=True)


def mobile_test_python(selected):
    if "qwen_image21_mobile" not in selected:
        return None
    check_pack(TOOL / "recipes/qwen_image21_mobile")
    return "qwen_image21_mobile/.venv/bin/python"


FAMILY = Family(("qwen_image21",), ("test_image*.py",), setup=setup, shared_lock=True, check_pack=check_pack,
                test_python="qwen_image21/.venv/bin/python", fallback_test_python=mobile_test_python)
