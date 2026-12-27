import argparse
import hashlib
import json
import re
import stat
from pathlib import Path


def inventory(source, expected):
    manifest = source / "SHA256SUMS"
    if not stat.S_ISREG(manifest.lstat().st_mode) or manifest.stat().st_size > 65536:
        raise ValueError("Invalid manifest")
    data = manifest.read_bytes()
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError("Unexpected manifest")
    resource = "CoreAISamplesKit/Sources/ModelLibraryStorage/Resources/muse-mac-files.json"
    reference = json.loads((Path(__file__).resolve().parents[2] / resource).read_text())
    rows = data.decode("ascii").splitlines(keepends=True)
    if len(rows) != len(reference) - 1:
        raise ValueError("Unexpected inventory")
    files = []
    for row, item in zip(rows, reference):
        name = item["path"]
        digest = row[:64]
        if not re.fullmatch("[0-9a-f]{64}", digest) or row != f"{digest}  {name}\n":
            raise ValueError("Unexpected file")
        path = source
        for part in Path(name).parts:
            path = path / part
            if path.is_symlink():
                raise ValueError("Unexpected link")
        if not stat.S_ISREG(path.lstat().st_mode):
            raise ValueError("Expected a regular file")
        entry = dict(path=name, bytes=path.stat().st_size, sha256=digest)
        if name.startswith("tokenizer/") and entry != item:
            raise ValueError("Incompatible tokenizer")
        files.append(entry)
    return files


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--repository", required=True)
    parser.add_argument("--revision", required=True)
    parser.add_argument("--manifest", required=True)
    args = parser.parse_args()
    if not re.fullmatch("[0-9a-f]{40}", args.revision) or not re.fullmatch(
        r"[A-Za-z0-9_-][A-Za-z0-9._-]*/[A-Za-z0-9_-][A-Za-z0-9._-]*", args.repository
    ):
        parser.error("Expected a repository and a fixed revision")
    pin = dict(repository=args.repository, revision=args.revision, manifestSHA256=args.manifest,
               files=inventory(args.source, args.manifest))
    with args.output.open("x") as output:
        json.dump(pin, output)


if __name__ == "__main__":
    main()
