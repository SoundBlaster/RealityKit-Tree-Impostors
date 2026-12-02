"""Sample public Meta/WRI CHMv2 tiles into the pilot's 50 m grid.

Reads only the intersecting raster windows, preserving missing coverage as 255.
This 2010s canopy proxy does not establish current forest or individual trees.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
from pathlib import Path
from threading import Lock
import warnings

import numpy as np
import rasterio
from affine import Affine
from pyproj import Transformer
from rasterio.enums import Resampling
from rasterio.errors import NotGeoreferencedWarning
from rasterio.transform import from_origin
from rasterio.warp import reproject, transform_bounds
from rasterio.windows import Window, from_bounds, transform as window_transform

from canopy import coverage_percent

ROOT = 'https://dataforgood-fb-data.s3.amazonaws.com/forests/v2/global/dinov3_global_chm_v2_ml3/'
REPROJECT_LOCK = Lock()  # GDAL in-memory warp setup is not reliably concurrent.
warnings.filterwarnings('error', category=NotGeoreferencedWarning)


def tile_keys(bbox, zoom=10):
    left, bottom, right, top = bbox
    n = 1 << zoom
    def tx(lon): return int((lon + 180) / 360 * n)
    def ty(lat): return int((1 - math.asinh(math.tan(math.radians(lat))) / math.pi) / 2 * n)
    for x in range(tx(left), tx(right) + 1):
        for y in range(ty(top), ty(bottom) + 1):
            yield ''.join(str(bool(x & (1 << i)) + 2 * bool(y & (1 << i))) for i in range(zoom - 1, -1, -1))


def fetch_tile(key, crs, transform, width, height, bounds):
    url = f'{ROOT}chm/{key}.tif'
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_HTTP_TIMEOUT='60',
                      GDAL_HTTP_MAX_RETRY='3', CPL_VSIL_CURL_ALLOWED_EXTENSIONS='.tif'):
        with rasterio.open(url) as source:
            l, b, r, t = transform_bounds(source.crs, crs, *source.bounds, densify_pts=21)
            l, b, r, t = max(l, bounds[0]), max(b, bounds[1]), min(r, bounds[2]), min(t, bounds[3])
            if l >= r or b >= t:
                return key, None, None
            raw = from_bounds(l, b, r, t, transform)
            x0, y0 = max(0, math.floor(raw.col_off)), max(0, math.floor(raw.row_off))
            x1, y1 = min(width, math.ceil(raw.col_off + raw.width)), min(height, math.ceil(raw.row_off + raw.height))
            window = Window(x0, y0, x1 - x0, y1 - y0)
            # Read a source overview before reprojection. Warping the original
            # meter-scale mosaic directly causes massive network and RAM usage.
            sl, sb, sr, st = transform_bounds(crs, source.crs, l, b, r, t, densify_pts=21)
            sl, sb = max(sl, source.bounds.left), max(sb, source.bounds.bottom)
            sr, st = min(sr, source.bounds.right), min(st, source.bounds.top)
            if sl >= sr or sb >= st:
                return key, None, None
            src_window = from_bounds(sl, sb, sr, st, source.transform).round_offsets().round_lengths()
            src_window = src_window.intersection(Window(0, 0, source.width, source.height))
            if src_window.width <= 0 or src_window.height <= 0:
                return key, None, None
            sx, sy = (sl + sr) / 2, (sb + st) / 2
            to_output = Transformer.from_crs(source.crs, crs, always_xy=True)
            a, b0 = to_output.transform(sx, sy)
            a1, b1 = to_output.transform(sx + source.res[0], sy)
            ground_resolution = math.hypot(a1 - a, b1 - b0)
            ratio = abs(transform.a) / max(ground_resolution, 1e-9)
            factor = max((f for f in source.overviews(1) if f <= ratio), default=1)
            sh = max(1, math.ceil(src_window.height / factor))
            sw = max(1, math.ceil(src_window.width / factor))
            sampled = source.read(1, window=src_window, out_shape=(sh, sw),
                                  masked=True, resampling=Resampling.nearest).filled(255)
            sampled_transform = window_transform(src_window, source.transform) @ Affine.scale(
                src_window.width / sw, src_window.height / sh)
            data = np.full((int(window.height), int(window.width)), 255, dtype=np.uint8)
            with REPROJECT_LOCK:
                reproject(sampled, data, src_transform=sampled_transform, src_crs=source.crs,
                          src_nodata=255, dst_transform=window_transform(window, transform),
                          dst_crs=crs, dst_nodata=255, resampling=Resampling.nearest)
            return key, window, data


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('dataset', type=Path)
    p.add_argument('--out', type=Path, required=True, help='new output directory')
    p.add_argument('--workers', type=int, default=4)
    args = p.parse_args()
    if args.workers < 1 or args.workers > 8:
        p.error('workers must be between 1 and 8')
    if args.out.exists() and any(args.out.iterdir()):
        raise FileExistsError(f'output must be empty: {args.out}')
    args.out.mkdir(parents=True, exist_ok=True)
    manifest = json.loads((args.dataset / 'manifest.json').read_text())
    shape, bounds = manifest['shape'], manifest['bounds_m']
    samples = 4
    h, w = shape[0] * samples, shape[1] * samples
    resolution = manifest['pixel_size_m'] / samples
    transform = from_origin(bounds[0], bounds[3], resolution, resolution)
    heights = np.full((h, w), 255, dtype=np.uint8)
    keys = list(tile_keys(manifest['bbox_lonlat']))
    print('Sampling', len(keys), 'CHMv2 tiles on', resolution, 'm grid', flush=True)
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        # Apply tiles in key order, even when network reads finish out of order.
        # This makes precedence at the rare overlapping edge samples stable.
        results = pool.map(lambda key: fetch_tile(key, manifest['crs'], transform, w, h, bounds), keys)
        for key, window, data in results:
            if data is not None:
                view = heights[int(window.row_off):int(window.row_off + window.height),
                               int(window.col_off):int(window.col_off + window.width)]
                valid = data != 255
                view[valid] = data[valid]
            print('  read', key, flush=True)
    density = coverage_percent(heights, samples=samples)
    data_path = args.out / 'canopy-density.u8'
    density.tofile(data_path)
    known = density != 255
    metadata = {'source': 'Meta/WRI CHMv2', 'source_url': ROOT,
                'license': 'https://creativecommons.org/licenses/by/4.0/',
                'source_dates': 'vary by input imagery; not a current inventory',
                'bounds_m': bounds, 'crs': manifest['crs'], 'shape': shape,
                'pixel_size_m': manifest['pixel_size_m'], 'subsamples_per_axis': samples,
                'subsample_spacing_m': resolution, 'height_threshold_m': 3,
                'minimum_valid_fraction': 0.75, 'missing_value': 255,
                'known_fraction': float(np.mean(known)), 'tiles': keys,
                'sha256': hashlib.sha256(data_path.read_bytes()).hexdigest()}
    (args.out / 'canopy-density.json').write_text(json.dumps(metadata, indent=2) + '\n')
    print('DONE known_fraction', metadata['known_fraction'], 'mean_known', float(density[known].mean()) if known.any() else None, flush=True)


if __name__ == '__main__':
    main()
