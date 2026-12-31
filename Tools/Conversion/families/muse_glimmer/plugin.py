from ...core.registry import Family, ROOT
from ...storage import PipelineError, read_json


def check_pack(pack):
    source = read_json(pack / "model.json")
    pinned = read_json(ROOT / "Tools/MuseLab/Recipe/pinned.json")
    if source["revision"] != pinned["revision"] or source["model_id"] != "meta-models/Muse-Glimmer-1.5-30B":
        raise PipelineError("Muse Glimmer must use the pinned offline source")


FAMILY = Family(("Tools/MuseLab/Recipe",), ("Tools/MuseLab/Recipe/test_convert.py",), check_pack=check_pack, parameters=("depth",))
