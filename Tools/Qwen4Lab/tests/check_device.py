import json
import subprocess
import sys
from pathlib import Path

exe, graph, rows, fixture, target, entry = sys.argv[1:]
root = Path(__file__).resolve().parents[1]
subprocess.run([sys.executable, root / 'compare.py', *sys.argv[1:]], check=True)
report = json.loads((Path(target) / 'comparison.json').read_bytes())
if report['passed'] != 30 or len(report['scores']) != 30:
    raise ValueError("Output divergence")
invalid = subprocess.run([exe, graph, rows, fixture, Path(target) / 'invalid', 'unknown-entry'],
                         stderr=subprocess.PIPE, timeout=420)
if invalid.returncode != 1 or b'Unknown or incompatible entry' not in invalid.stderr:
    raise ValueError("Missing entry was not rejected")
print('Device contract passed')
