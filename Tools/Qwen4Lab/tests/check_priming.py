import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from compare import experiment

if not experiment(*sys.argv[1:], prime=True):
    raise ValueError('Priming changed the distribution')
data = json.loads((Path(sys.argv[5]) / 'comparison.json').read_text())
for trial in (data, data['reverse'], data['control']):
    if not all(item['equal'] for item in trial['scores'].values()):
        raise ValueError('Priming changed a vocabulary value')
print('All 30 prompt and continuation vectors were bit-identical in both orders')
