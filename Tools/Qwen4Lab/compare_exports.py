import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path

from compare import POINTS, compare, read_times


def digest(path):
    with path.open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def verify_records(inventory, encoding):
    weights = inventory['items']
    if len(weights) != 41 or len(encoding) != 40:
        raise ValueError('Incomplete four-layer records')
    if sum(name.endswith('.safetensors') for name in weights) != 33:
        raise ValueError('Unexpected shard count')
    for record in weights.values():
        if record['size'] <= 0 or not re.fullmatch('[0-9a-f]{64}', record['sha256']):
            raise ValueError('Invalid source record')
    for kind, shape, checksum in encoding.values():
        if kind not in (8, 12) or not shape or min(shape) <= 0 or not re.fullmatch('[0-9a-f]{64}', checksum):
            raise ValueError('Invalid encoding record')


def capture(graph, rows, fixture, inventory):
    verify_records(json.loads(inventory.read_bytes()), json.loads((graph / 'encoding.json').read_bytes()))
    manifest = json.loads((graph / 'manifest.json').read_bytes())
    for name in ('metadata.json', 'encoding.json', 'quantization.json'):
        if digest(graph / name) != manifest[name]['sha256']:
            raise ValueError('Stale graph metadata')
    metadata = json.loads((graph / 'metadata.json').read_bytes())
    program = graph / 'tr-qwen4-gg4-l4.aimodel'
    if metadata['assets']['main'] != program.name:
        raise ValueError('Unexpected graph name')
    graph_hash = digest(program / 'main.mlirb')
    if graph_hash != manifest[program.name + '/main.mlirb']['sha256'] or (
            program / 'main.hash').read_bytes().hex() != graph_hash:
        raise ValueError('Graph hash mismatch')
    if digest(program / 'metadata.json') != manifest[program.name + '/metadata.json']['sha256']:
        raise ValueError('Stale producer record')
    return {
        'graph': graph_hash,
        'producer': json.loads((program / 'metadata.json').read_bytes())['producer'],
        'controls': {
            'source': digest(inventory), 'fixture': digest(fixture), 'table': digest(rows / 'ple.iq4'),
            'recipe': digest(rows / 'ple.json'), 'encoded': digest(graph / 'encoding.json'),
            'quantization': digest(graph / 'quantization.json'),
            'format': metadata['tr_format'], 'language': metadata['language'],
        },
    }


def require_match(baseline, candidate):
    expected = {'source', 'fixture', 'table', 'recipe', 'encoded', 'quantization', 'format', 'language'}
    left, right = baseline['controls'], candidate['controls']
    differences = [key for key in expected if key not in left or key not in right or left[key] != right[key]]
    if set(left) - expected or set(right) - expected:
        differences.append('unexpected fields')
    if differences:
        raise ValueError('Mismatched comparison controls: ' + ', '.join(sorted(differences)))


def run(exe, baseline, candidate, rows, fixture, dest):
    dest.mkdir(mode=0o700)
    graphs = {'baseline': baseline, 'candidate': candidate}
    def snapshot():
        return {name: capture(folder / 'model', rows, fixture, folder / 'source-verified.json')
                for name, folder in graphs.items()}

    records = snapshot()
    require_match(**records)
    binary = digest(exe)
    for name, root in graphs.items():
        result = subprocess.run([exe, root / 'model', rows, fixture, dest / name, 'main'],
                                check=True, timeout=420, text=True, stdout=subprocess.PIPE)
        read_times(result.stdout.splitlines())
    if binary != digest(exe) or records != snapshot():
        raise ValueError('Inputs changed during comparison')
    scores = compare(dest / 'baseline', dest / 'candidate')
    scores.update(exports=records, executable=binary)
    with (dest / 'comparison.json').open('x') as output:
        json.dump(scores, output, indent=2, allow_nan=False)
    print('Passing positions:', scores['passed'], 'bit-identical:',
          sum(row['equal'] for row in scores['scores'].values()))
    return scores['passed'] == len(POINTS)


if __name__ == '__main__':
    sys.exit(0 if run(*map(lambda value: Path(value).resolve(), sys.argv[1:])) else 1)
