"""Select the first Poly Haven fir and scale it for the fixed-size lab scene."""
import argparse
import json
from pathlib import Path


def prepare(document):
    matches = [i for i, node in enumerate(document['nodes']) if node.get('name') == 'fir_tree_01_a_LOD0']
    if len(matches) != 1:
        raise ValueError('expected one fir_tree_01_a_LOD0 node')
    node = document['nodes'][matches[0]]
    if any(key in node for key in ('scale', 'matrix', 'translation', 'rotation')):
        raise ValueError('unexpected source node transform; inspect the source before preparing it')
    document['scenes'][document.get('scene', 0)]['nodes'] = matches
    node['scale'] = [0.24, 0.24, 0.24]
    return document


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--fixture', required=True, help='directory with the original downloaded glTF')
    args = parser.parse_args()
    directory = Path(args.fixture)
    source = directory / 'fir_tree_01_1k.gltf'
    target = directory / 'fir_tree_01_a_24pct.gltf'
    data = json.dumps(prepare(json.loads(source.read_text())), indent=2) + '\n'
    if target.exists() and json.loads(target.read_text()) != json.loads(data):
        raise ValueError(f'refusing to overwrite a different file: {target}')
    if not target.exists():
        with target.open('x') as output:
            output.write(data)
    print('PREPARED', target, flush=True)


if __name__ == '__main__':
    main()
