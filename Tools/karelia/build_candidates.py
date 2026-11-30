"""Generate a deterministic navigation index, without changing mask boundaries."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image
from pyproj import Transformer

from landcover import all_candidate_components, georeference_candidates


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    parser.add_argument('--output', type=Path, help='new destination; defaults to dataset/candidate-centers.json')
    args = parser.parse_args()
    output = args.output or args.dataset / 'candidate-centers.json'
    if output.exists():
        raise FileExistsError(output)
    manifest = json.loads((args.dataset / 'manifest.json').read_text())
    transform = Transformer.from_crs(manifest['crs'], 'EPSG:4326', always_xy=True)
    components = all_candidate_components(np.asarray(Image.open(args.dataset / 'landcover.png')))
    result = georeference_candidates(components, manifest['bounds_m'], manifest['shape'], transform.transform)
    output.write_text(json.dumps(result, separators=(',', ':')) + '\n')
    print('CANDIDATES COMPLETE', len(result), output)


if __name__ == '__main__':
    main()
