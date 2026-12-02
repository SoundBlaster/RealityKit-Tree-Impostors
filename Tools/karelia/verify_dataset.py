"""Check package alignment and provenance without judging geographic truth."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image
from pyproj import Transformer

from landcover import all_candidate_components, georeference_candidates


def verify_shore_relief(root, manifest, regional):
    metadata_path, raster_path = root / 'shore-relief.json', root / 'shore-elevation.f32'
    if metadata_path.exists() != raster_path.exists():
        raise ValueError('shore raster and metadata must be present together')
    if not metadata_path.exists():
        return
    meta = json.loads(metadata_path.read_text())
    data = raster_path.read_bytes()
    if (meta['crs'] != manifest['crs'] or meta['vertical_datum'] != 'EGM2008' or
            meta['base_sha256'] != manifest['sha256']['elevation.f32'] or
            hashlib.sha256(data).hexdigest() != meta['sha256']):
        raise ValueError('shore relief reference or checksum mismatch')
    side, cells, step = meta['side'], meta['cells'], meta['step']
    x, y = meta['column'], meta['row']
    coarse = regional[y:y + cells + 1, x:x + cells + 1]
    if (min(x, y) < 0 or min(cells, step) <= 0 or side < 2 or coarse.shape != (cells + 1, cells + 1) or
            (side - 1) * step != cells * manifest['height_step_m'] or len(data) != 4 * side * side):
        raise ValueError('shore grid does not align with the regional grid')
    fine = np.frombuffer(data, '<f4').reshape(side, side)
    if not np.isfinite(fine).all():
        raise ValueError('shore relief has missing heights')
    coordinates = np.arange(side) * step
    knots = np.arange(cells + 1) * manifest['height_step_m']
    edges = [(fine[0], coarse[0]), (fine[-1], coarse[-1]),
             (fine[:, 0], coarse[:, 0]), (fine[:, -1], coarse[:, -1])]
    for edge, values in edges:
        if not np.allclose(edge, np.interp(coordinates, knots, values), rtol=0, atol=1e-4):
            raise ValueError('shore mesh has a discontinuous edge')


def verify_waterline(root, manifest):
    names = ('shore-water.json', 'shore-water.u8', 'shore-summer.png')
    present = [(root / name).is_file() for name in names]
    if not any(present):
        return
    if not all(present):
        raise ValueError('summer shoreline needs its metadata, water mask and colour image')
    meta = json.loads((root / names[0]).read_text())
    relief = json.loads((root / 'shore-relief.json').read_text())
    step = manifest['height_step_m']
    origin = [relief[key] * step - manifest['extent_m']/2 for key in ('column', 'row')]
    if (meta['origin'] != origin or meta['crs'] != manifest['crs'] or
            meta['span_m'] != step * relief['cells'] or meta['side'] * meta['display_step_m'] != meta['span_m'] or
            meta['datetime'][:10] != manifest['current_date']):
        raise ValueError('summer shoreline reference does not match the shore pilot')
    for name in names[1:]:
        if hashlib.sha256((root / name).read_bytes()).hexdigest() != meta['sha256'][name]:
            raise ValueError(f'shoreline checksum mismatch: {name}')
    if (root / names[1]).stat().st_size != meta['side'] ** 2:
        raise ValueError('incorrect shoreline raster length')
    with Image.open(root / names[2]) as photo:
        if photo.width != photo.height or photo.width * meta['source_step_m'] != meta['span_m']:
            raise ValueError('summer image and water mask extents differ')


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
    canopy_path = root / 'canopy-density.u8'
    canopy_metadata_path = root / 'canopy-density.json'
    if canopy_path.exists() != canopy_metadata_path.exists():
        raise ValueError('canopy data and provenance must be present together')
    if canopy_path.exists():
        canopy_meta = json.loads(canopy_metadata_path.read_text())
        if (canopy_meta['shape'] != manifest['shape'] or canopy_meta['bounds_m'] != manifest['bounds_m']
                or canopy_meta['pixel_size_m'] != manifest['pixel_size_m'] or canopy_meta['crs'] != manifest['crs']):
            raise ValueError('canopy grid does not align with dataset')
        canopy_bytes = canopy_path.read_bytes()
        if hashlib.sha256(canopy_bytes).hexdigest() != canopy_meta['sha256']:
            raise ValueError('canopy hash mismatch')
        canopy = np.frombuffer(canopy_bytes, dtype=np.uint8)
        if canopy.size != raw.size or np.any((canopy > 100) & (canopy != 255)):
            raise ValueError('invalid canopy density values')
        known_fraction = float(np.mean(canopy != 255))
        if abs(known_fraction - canopy_meta['known_fraction']) > 1e-9:
            raise ValueError('canopy coverage does not match provenance')
    for name in ('satellite.png', 'satellite-display.png', 'candidate-overlay.png',
                 'cover-map.png', 'recent-display.png'):
        with Image.open(root / name) as image:
            if image.size != (shape[1], shape[0]):
                raise ValueError(f'image dimensions mismatch: {name}')
    heights = np.fromfile(root / 'elevation.f32', dtype='<f4')
    if heights.size != np.prod(manifest['height_shape']) or not np.isfinite(heights).all():
        raise ValueError('elevation dimensions or values invalid')
    if (heights <= 0).any():
        raise ValueError('unexpected zero or negative height in the inland Karelia pilot')
    verify_shore_relief(root, manifest, heights.reshape(manifest['height_shape']))
    verify_waterline(root, manifest)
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
