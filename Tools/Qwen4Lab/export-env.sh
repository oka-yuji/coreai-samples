#!/bin/bash
set -euo pipefail
umask 077
lab="$(cd "$(dirname "$0")" && pwd)"
apple="$(cd "$1" && pwd)"
site="$apple/.venv/lib/python3.11/site-packages"
test -d "$apple/python/src/coreai_models"
test -d "$site"
"$apple/.venv/bin/python" -IB -c 'import sys; sys.exit(sys.version_info[:2] != (3, 11))'
mkdir "$2"
new="$(cd "$2" && pwd)"
uv venv --no-project --python "$apple/.venv/bin/python" "$new/env"
uv pip install --python "$new/env/bin/python" --only-binary :all: --no-deps --require-hashes -r "$lab/export-requirements.txt"
printf '%s\n%s\n' "$site" "$apple/python/src" > "$new/env/lib/python3.11/site-packages/parent.pth"
"$new/env/bin/python" -IB - <<'PY'
from importlib.metadata import distribution
from pathlib import Path
import sys
for name, expected in [('coreai-core', '1.0.0'), ('coreai-torch', '0.4.4')]:
    item = distribution(name)
    if item.version != expected or not item.locate_file('').resolve().is_relative_to(Path(sys.prefix).resolve()):
        raise SystemExit('Version mismatch')
    print(name, item.version)
PY
