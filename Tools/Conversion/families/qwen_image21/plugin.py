from ...components.image_setup import setup
from ...core.registry import Family


def check_pack(pack):
    if pack.name == "qwen_image21_mobile":
        from ...adapters.qwen_image21.mobile_recipe import generate

        generate(pack, check=True)


FAMILY = Family(("qwen_image21",), ("test_image*.py",), setup=setup, shared_lock=True, check_pack=check_pack,
                test_python="qwen_image21/.venv/bin/python")
