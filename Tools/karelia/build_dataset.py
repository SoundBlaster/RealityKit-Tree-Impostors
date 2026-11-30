"""Create a reproducible, approximate 100 km Karelia research dataset on disk.

External inputs are publicly available COGs. The generated mask is a research
candidate, not a forest-inventory product or an allegation of illegal logging.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import urllib.parse
import urllib.request

import numpy as np
from PIL import Image
from pyproj import Transformer
import rasterio
from rasterio.transform import from_origin
from rasterio.windows import Window, from_bounds, transform as window_transform
from rasterio.warp import Resampling, reproject, transform_bounds
from affine import Affine

from landcover import classify, normalized_difference

LAT, LON, EXTENT_METERS = 63.631949, 33.997222, 100_000
CRS = 'EPSG:32636'
EARTH_SEARCH = 'https://earth-search.aws.element84.com/v1/search'
WORLDCOVER = 'https://esa-worldcover.s3.eu-central-1.amazonaws.com/v200/2021/map/ESA_WorldCover_10m_2021_v200_{}_Map.tif'
DEM = ('https://copernicus-dem-30m.s3.amazonaws.com/'
       'Copernicus_DSM_COG_10_N{lat:02d}_00_E{lon:03d}_00_DEM/'
       'Copernicus_DSM_COG_10_N{lat:02d}_00_E{lon:03d}_00_DEM.tif')


def search(day, bbox, platform='S2B'):
    query = {'collections': 'sentinel-2-l2a', 'bbox': ','.join(map(str, bbox)), 'limit': 100,
             'datetime': f'{day}T00:00:00Z/{day}T23:59:59Z'}
    url = EARTH_SEARCH + '?' + urllib.parse.urlencode(query)
    items, seen = [], set()
    while url:
        if url in seen or len(seen) >= 20:
            raise RuntimeError(f'STAC pagination loop or excessive pages for {day}')
        seen.add(url)
        with urllib.request.urlopen(url, timeout=60) as response:
            result = json.load(response)
        items.extend(f for f in result['features'] if f['id'].startswith(platform + '_'))
        url = next((link['href'] for link in result.get('links', [])
                    if link.get('rel') == 'next' and link.get('method', 'GET') == 'GET'), None)
    if not items:
        raise RuntimeError(f'No {platform} scenes for {day}')
    return sorted(items, key=lambda f: f['id'])


def intersects(source, bounds):
    left, bottom, right, top = transform_bounds(source.crs, CRS, *source.bounds, densify_pts=21)
    return left < bounds[2] and right > bounds[0] and bottom < bounds[3] and top > bounds[1]


def mosaic(sources, *, transform, shape, bounds, count=1, dtype='uint16', resampling=Resampling.nearest):
    result = np.zeros((count, *shape), dtype=dtype)
    for name, url in sources:
        print('  opening', name, flush=True)
        with rasterio.open(url) as source:
            if not intersects(source, bounds):
                print('  skipped outside projected bounds', name, flush=True)
                continue
            native_bounds = transform_bounds(CRS, source.crs, *bounds, densify_pts=21)
            left = max(native_bounds[0], source.bounds.left)
            bottom = max(native_bounds[1], source.bounds.bottom)
            right = min(native_bounds[2], source.bounds.right)
            top = min(native_bounds[3], source.bounds.top)
            if left >= right or bottom >= top:
                continue
            window = from_bounds(left, bottom, right, top, source.transform).round_offsets().round_lengths()
            window = window.intersection(Window(0, 0, source.width, source.height))
            resolution = max(abs(source.res[0]), abs(source.res[1]))
            if source.crs.is_geographic:
                resolution *= 111_320  # conservative at northern latitudes
            ratio = abs(transform.a) / max(resolution, 1e-9)
            factors = [f for f in source.overviews(1) if f <= ratio / 1.5]
            factor = max(factors, default=1)
            read_height = max(1, math.ceil(window.height / factor))
            read_width = max(1, math.ceil(window.width / factor))
            print('  window', int(window.width), int(window.height), 'overview', factor, flush=True)
            source_data = source.read(indexes=list(range(1, count+1)), window=window,
                                      out_shape=(count, read_height, read_width), resampling=resampling)
            sampled_transform = window_transform(window, source.transform) * Affine.scale(
                window.width / read_width, window.height / read_height)
            for band in range(count):
                data = np.zeros(shape, dtype=dtype)
                reproject(source=source_data[band], destination=data,
                          src_transform=sampled_transform, src_crs=source.crs,
                          src_nodata=source.nodata if source.nodata is not None else 0,
                          dst_transform=transform, dst_crs=CRS, dst_nodata=0, resampling=resampling)
                np.copyto(result[band], data, where=(result[band] == 0) & (data != 0))
    return result[0] if count == 1 else result


def save_image(array, path):
    Image.fromarray(array).save(path, optimize=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', required=True, help='empty directory outside the source checkout')
    parser.add_argument('--pixel-size', type=int, default=50, help='metres per land-cover pixel')
    parser.add_argument('--reference-date', default='2025-09-12', help='previous Sentinel-2 acquisition date (UTC)')
    parser.add_argument('--current-date', default='2026-08-28', help='current Sentinel-2 acquisition date (UTC)')
    parser.add_argument('--fallback-date', default='2026-08-29', help='S2A date to fill gaps in current imagery')
    args = parser.parse_args()
    if args.pixel_size < 20 or EXTENT_METERS % args.pixel_size:
        parser.error('pixel-size must be at least 20 m and divide 100000 exactly')
    out = Path(args.out)
    if out.exists() and any(out.iterdir()):
        raise FileExistsError(f'output must be empty: {out}')
    out.mkdir(parents=True, exist_ok=True)
    forward = Transformer.from_crs(4326, CRS, always_xy=True)
    inverse = Transformer.from_crs(CRS, 4326, always_xy=True)
    cx, cy = forward.transform(LON, LAT)
    half = EXTENT_METERS / 2
    bounds = (cx-half, cy-half, cx+half, cy+half)
    corners = [inverse.transform(x, y) for x in (bounds[0], bounds[2]) for y in (bounds[1], bounds[3])]
    bbox = (min(x for x, y in corners), min(y for x, y in corners),
            max(x for x, y in corners), max(y for x, y in corners))
    shape = (EXTENT_METERS // args.pixel_size,) * 2
    transform = from_origin(bounds[0], bounds[3], args.pixel_size, args.pixel_size)
    reference = search(args.reference_date, bbox)
    current = search(args.current_date, bbox) + search(args.fallback_date, bbox, platform='S2A')
    print('scenes:', len(reference), 'previous,', len(current), 'current', flush=True)
    all_scenes = reference + current
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', CPL_VSIL_CURL_ALLOWED_EXTENSIONS='.tif',
                      GDAL_HTTP_TIMEOUT='60', GDAL_HTTP_MAX_RETRY='3'):
        def read_scenes(items, name, **kwargs):
            print('mosaic', items[0]['properties']['datetime'][:10], name, flush=True)
            return mosaic([(f['id'], f['assets'][name]['href']) for f in items],
                          transform=transform, shape=shape, bounds=bounds, **kwargs)

        rgb = read_scenes(current, 'visual', count=3, dtype='uint8', resampling=Resampling.bilinear)
        save_image(np.moveaxis(rgb, 0, -1), out / 'satellite.png')
        del rgb
        current_red, current_nir = read_scenes(current, 'red'), read_scenes(current, 'nir')
        current_ndvi = normalized_difference(current_nir, current_red)
        del current_red, current_nir
        current_scl = read_scenes(current, 'scl', dtype='uint8')
        previous_red, previous_nir = read_scenes(reference, 'red'), read_scenes(reference, 'nir')
        previous_ndvi = normalized_difference(previous_nir, previous_red)
        del previous_red, previous_nir
        previous_scl = read_scenes(reference, 'scl', dtype='uint8')
        print('mosaic WorldCover 2021', flush=True)
        world = mosaic([(tile, WORLDCOVER.format(tile)) for tile in ('N63E030', 'N63E033')],
                       transform=transform, shape=shape, bounds=bounds, dtype='uint8')
        clear = np.isin(current_scl, (4, 5, 6, 7)) & np.isin(previous_scl, (4, 5, 6, 7))
        # Preserve analysis inputs so thresholds can be reviewed without another download.
        np.savez_compressed(out / 'analysis-indices.npz', previous_ndvi=previous_ndvi,
                            current_ndvi=current_ndvi, clear=clear, worldcover=world)
        classes = classify(world, previous_ndvi, current_ndvi, clear)
        save_image(classes, out / 'landcover.png')
        clear_fraction = float(np.mean(clear))
        if clear_fraction < .8:
            raise RuntimeError(f'insufficient valid paired coverage: {clear_fraction:.1%}')
        print('mosaic Copernicus DEM', flush=True)
        height_step = 200
        height_shape = (EXTENT_METERS // height_step + 1,) * 2
        height_transform = from_origin(bounds[0]-height_step/2, bounds[3]+height_step/2,
                                       height_step, height_step)
        dem_tiles = [(f'N{lat:02d}E{lon:03d}', DEM.format(lat=lat, lon=lon))
                     for lat in range(math.floor(bbox[1]), math.floor(bbox[3])+1)
                     for lon in range(math.floor(bbox[0]), math.floor(bbox[2])+1)]
        elevation = mosaic(dem_tiles, transform=height_transform, shape=height_shape, bounds=bounds,
                           dtype='float32', resampling=Resampling.bilinear)
        if not np.isfinite(elevation).all() or np.mean(elevation == 0) > .02:
            raise RuntimeError('DEM contains too many missing or invalid heights')
        elevation.astype('<f4').tofile(out / 'elevation.f32')

    manifest = {'center': {'lat': LAT, 'lon': LON}, 'crs': CRS, 'bounds_m': bounds,
                'bbox_lonlat': bbox, 'extent_m': EXTENT_METERS, 'pixel_size_m': args.pixel_size,
                'shape': list(shape), 'height_step_m': height_step, 'height_shape': list(height_shape),
                'reference_date': args.reference_date, 'current_date': args.current_date,
                'fallback_date': args.fallback_date,
                'clear_fraction': clear_fraction,
                'labels': {'0': 'unknown', '1': 'water', '2': '2021 tree cover',
                           '3': '2021 herbaceous wetland', '4': 'other', '5': 'possible loss 2025-2026',
                           '6': 'historical tree cover, open appearance 2026'},
                'warning': 'Spectral candidates are not verified logging and have false positives/negatives.',
                'scenes': [{'id': f['id'], 'datetime': f['properties']['datetime'],
                            'cloud_cover': f['properties'].get('eo:cloud_cover'),
                            'assets': {k: f['assets'][k]['href'] for k in ('red', 'nir', 'scl', 'visual')}}
                           for f in all_scenes],
                'worldcover': [WORLDCOVER.format(t) for t in ('N63E030', 'N63E033')],
                'dem': [url for _, url in dem_tiles],
                'attribution': ['Contains modified Copernicus Sentinel data (2025, 2026)',
                                '© ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data (2021) processed by ESA WorldCover consortium',
                                'produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European Union and ESA; all rights reserved.',
                                'The organisations in charge of the Copernicus programme by law or by delegation do not incur any liability for any use of the Copernicus WorldDEM-30']}
    manifest['sha256'] = {name: hashlib.sha256((out/name).read_bytes()).hexdigest()
                          for name in ('satellite.png', 'landcover.png', 'elevation.f32')}
    (out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print('DATASET COMPLETE', out, 'valid paired fraction', clear_fraction, flush=True)


if __name__ == '__main__':
    main()
