"""Check package alignment and provenance without judging geographic truth."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image
from pyproj import Transformer

from landcover import all_candidate_components, georeference_candidates


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    args = parser.parse_args()
    root = args.dataset
    manifest = json.loads((root / 'manifest.json').read_text())
    for name, expected in manifest['sha256'].items():
        actual = hashlib.sha256((root / name).read_bytes()).hexdigest()
        if actual != expected:
            raise ValueError(f'hash mismatch: {name}')
    shape = tuple(manifest['shape'])
    raw = np.fromfile(root / 'landcover.u8', dtype=np.uint8)
    if raw.size != np.prod(shape):
        raise ValueError('landcover raw dimensions mismatch')
    raw = raw.reshape(shape)
    classified = np.asarray(Image.open(root / 'landcover.png'))
    if not np.array_equal(raw, classified):
        raise ValueError('landcover raw and PNG differ')
    if raw.max() > 6:
        raise ValueError('unknown class ID')
    for name in ('satellite.png', 'satellite-display.png', 'candidate-overlay.png',
                 'cover-map.png', 'recent-display.png'):
        with Image.open(root / name) as image:
            if image.size != (shape[1], shape[0]):
                raise ValueError(f'image dimensions mismatch: {name}')
    heights = np.fromfile(root / 'elevation.f32', dtype='<f4')
    if heights.size != np.prod(manifest['height_shape']) or not np.isfinite(heights).all():
        raise ValueError('elevation dimensions or values invalid')
    candidates = json.loads((root / 'candidate-centers.json').read_text())
    to_lonlat = Transformer.from_crs(manifest['crs'], 'EPSG:4326', always_xy=True)
    expected_candidates = georeference_candidates(all_candidate_components(raw), manifest['bounds_m'],
                                                    manifest['shape'], to_lonlat.transform)
    if candidates != expected_candidates:
        raise ValueError('candidate index disagrees with mask')
    recent = json.loads((root / 'recent-sources.json').read_text())
    if recent['pixel_count'] != raw.size or sum(s['pixel_count'] for s in recent['sources']) != raw.size:
        raise ValueError('recent mosaic pixel counts mismatch')
    print('DATASET VERIFIED', shape, 'candidates', len(candidates), 'coverage', manifest['clear_fraction'])


if __name__ == '__main__':
    main()
