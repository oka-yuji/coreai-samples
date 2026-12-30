from ...components.image_setup import setup
from ...core.registry import Family


FAMILY = Family(("teleocr",), ("test_teleocr*.py",), setup=setup)
