import argparse
import hashlib
import json
import os
from pathlib import Path
import struct

ARRAYS_SHA256 = "91bae4da12ca98bc583bd5a365114fd9ce8e2ff8bed543ec317e545ccfacf20e"
MANIFEST_SHA256 = "db20558697b2f84c4b1d9075b79e0919310a1598a756d68ed74bda54e76ea2b6"
CASES = ("0a67-5", "0a67-10", "1410-5", "1410-10")
IEEE_FLOAT = 3
CHANNELS = 1
RATE = 16000
BITS = 32
BLOCK_ALIGN = CHANNELS * BITS // 8
BYTE_RATE = RATE * BLOCK_ALIGN
HEADER = struct.Struct("<4s I 4s 4s I H H I I H H 4s I")


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def wav(pcm):
    header = HEADER.pack(b"RIFF", HEADER.size - 8 + len(pcm), b"WAVE", b"fmt ", 16, IEEE_FLOAT, CHANNELS, RATE,
                         BYTE_RATE, BLOCK_ALIGN, BITS, b"data", len(pcm))
    return header + pcm


def read_rows(arrays):
    data = (arrays / "cases.json").read_bytes()
    if sha256(data) != ARRAYS_SHA256:
        raise ValueError("cases.json is not the sealed reference array fixture")
    index = json.loads(data)
    if index["precision"] != "float32_le" or tuple(row["id"] for row in index["cases"]) != CASES:
        raise ValueError("cases.json does not list the four float32 reference cases")
    return index["cases"]


def read_pcm(arrays, row):
    entry = row["pcm"]
    if entry["file"] != row["id"] + ".pcm.f32" or entry["bytes"] != row["samples"] * BLOCK_ALIGN:
        raise ValueError(f"{row['id']} does not describe its mono float32 PCM file")
    data = (arrays / entry["file"]).read_bytes()
    if len(data) != entry["bytes"] or sha256(data) != entry["sha256"]:
        raise ValueError(f"{entry['file']} does not match its sealed length and hash")
    return data


def build(arrays):
    files = {}
    cases = []
    for row in read_rows(arrays):
        pcm = read_pcm(arrays, row)
        name = row["id"] + ".wav"
        files[name] = wav(pcm)
        cases.append({"case": row["id"], "file": name, "bytes": len(files[name]), "sha256": sha256(files[name]),
                      "pcm_sha256": sha256(pcm), "rate": RATE, "samples": row["samples"]})
    manifest = (json.dumps({"format": 1, "cases": cases}, sort_keys=True, indent=2) + "\n").encode("ascii")
    if sha256(manifest) != MANIFEST_SHA256:
        raise ValueError("The manifest does not reproduce the fixed digest")
    return files, manifest


def create(path, data):
    with path.open("xb") as handle:
        handle.write(data)


def write(arrays, output):
    if os.path.lexists(output):
        raise FileExistsError("The output already exists")
    files, manifest = build(arrays)
    output.mkdir()
    for name, data in files.items():
        create(output / name, data)
    pending = output / "manifest.json.partial"
    create(pending, manifest)
    if os.path.lexists(output / "manifest.json"):
        raise FileExistsError(output / "manifest.json")
    os.rename(pending, output / "manifest.json")
    return sha256(manifest)


def main():
    parser = argparse.ArgumentParser(description="Write the sealed reference PCM as 16 kHz mono float WAV files.")
    parser.add_argument("--arrays", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    print(write(args.arrays, args.output))


if __name__ == "__main__":
    main()
