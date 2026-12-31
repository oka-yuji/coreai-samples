import ctypes
import errno
import os
import shutil
import sys
import tempfile
from pathlib import Path
from string import Template

from .registry import TOOL, identifier, regular
from ..storage import PipelineError, read_json, write_json


def publish_draft(staging, target):
    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin" and hasattr(libc, "renamex_np"):
        rename_excl = 0x00000004
        rename = libc.renamex_np
        rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        result = rename(os.fsencode(staging), os.fsencode(target), rename_excl)
    elif sys.platform == "linux" and hasattr(libc, "renameat2"):
        at_fdcwd = -100
        rename_noreplace = 1
        rename = libc.renameat2
        rename.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
        result = rename(at_fdcwd, os.fsencode(staging), at_fdcwd, os.fsencode(target), rename_noreplace)
    else:
        raise PipelineError("This platform does not support exclusive directory publication")
    if result != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), target)


def initialize(source, name, *, directory=TOOL / "models"):
    target = directory / identifier(name)
    if not directory.is_dir() or directory.resolve() != directory:
        raise PipelineError("Expected a regular models directory")
    if os.path.lexists(target):
        raise FileExistsError(errno.EEXIST, os.strerror(errno.EEXIST), target)
    with tempfile.TemporaryDirectory(prefix=f".init-{name}-", dir=directory) as temporary:
        staging = Path(temporary) / name
        write_draft(source, staging)
        publish_draft(staging, target)
    return target


def write_draft(source, target):
    name = target.name
    reference = read_json(regular(TOOL / "models" / source.id / "model.json"))
    reference.update(id=name, layout="nested", setup="manual")
    reference.pop("report", None)
    reference.pop("legacy_default", None)
    template = Template(regular(TOOL / "templates/model.md.in").read_text())
    text = template.substitute(name=name, source=source.id, family=source.family)
    target.mkdir()
    pack = target / "recipes"
    pack.mkdir()
    write_json(pack / "model.json", {"model_id": None, "revision": None})
    for variant in source.variants:
        data = read_json(source.path(variant))
        data["name"] = name + "_" + variant.id.replace("-", "_")
        data.pop("description", None)
        write_json(pack / variant.file, data)
    for file in ("uv.lock", "requirements.lock", "pyproject.toml"):
        original = source.pack / file
        if original.exists():
            shutil.copyfile(regular(original), pack / file)
    (pack / "README.md").write_text(text)
    write_json(target / "model.draft.json", reference)
