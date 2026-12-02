"""Compare the two rendered grids against ICESat-2 ATL08 segment-centre heights."""
import argparse
import json
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlencode
from urllib.request import urlopen

import numpy as np
import rasterio
from rasterio.transform import from_origin
from rasterio.warp import transform, transform_bounds

from relief import read_nodes, triangle_heights

LAYER = ('https://gis.earthdata.nasa.gov/portal/rest/services/C3565574177-NSIDC_CPRD/'
         'beta_atl08_100m_land_segment_icesat2_v7/FeatureServer/0')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    root = parser.parse_args().dataset
    manifest = json.loads((root / 'manifest.json').read_text())
    inset = json.loads((root / 'shore-relief.json').read_text())
    crs, base_step = manifest['crs'], manifest['height_step_m']
    left, _, _, top = manifest['bounds_m']
    west = left + inset['column'] * base_step
    north = top - inset['row'] * base_step
    side, step = inset['side'], inset['step']
    span = (side - 1) * step
    box = transform_bounds(crs, 'EPSG:4326', west, north - span, west + span, north)
    query = dict(f='json', where='1=1', geometryType='esriGeometryEnvelope', inSR=4326,
                 geometry=','.join(map(str, box)), spatialRel='esriSpatialRelIntersects',
                 returnGeometry='false', outFields='longitude,latitude,datetime,rgt,h_te_best_fit')
    with urlopen(LAYER + '/query?' + urlencode(query), timeout=30) as response:
        data = json.load(response)
    if data.get('exceededTransferLimit') or 'features' not in data:
        raise ValueError('incomplete ATL08 response')
    segments = [f['attributes'] for f in data['features']
                if f['attributes']['h_te_best_fit'] is not None and abs(f['attributes']['h_te_best_fit']) < 10_000]
    if not segments:
        raise ValueError('no ATL08 terrain estimates in the requested window')
    x, y = map(np.asarray, transform('EPSG:4326', crs, [s['longitude'] for s in segments],
                                     [s['latitude'] for s in segments]))
    east, south = x - west, north - y
    inside = (east >= 0) & (south >= 0) & (east <= span) & (south <= span)
    if not inside.any():
        raise ValueError('no segment centres inside the projected inset')
    col, row = east[inside] / step, south[inside] / step
    affine = from_origin(west - step/2, north + step/2, step, step)
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_HTTP_TIMEOUT=30):
        geoid = read_nodes(inset['geoid'], affine, side, src_crs='EPSG:4326')
    selected = [record for record, keep in zip(segments, inside) if keep]
    measured = np.array([s['h_te_best_fit'] for s in selected]) - triangle_heights(geoid, col, row)
    base = np.fromfile(root / 'elevation.f32', '<f4').reshape(manifest['height_shape'])
    fine = np.fromfile(root / 'shore-elevation.f32', '<f4').reshape(side, side)
    base_height = triangle_heights(base, (x[inside]-left)/base_step, (top-y[inside])/base_step)
    fine_height = triangle_heights(fine, col, row)
    passes = {(s['rgt'], datetime.fromtimestamp(s['datetime']/1000, timezone.utc).date()) for s in selected}
    print(f'{len(selected)} segment centres; passes:', ', '.join(f'{r} on {d}' for r, d in sorted(passes)))
    for label, heights in [('regional', base_height), ('inset', fine_height)]:
        difference = heights - measured
        print(f'{label}: median absolute difference {np.median(abs(difference)):.2f} m, '
              f'median signed difference {np.median(difference):+.2f} m')


if __name__ == '__main__':
    main()
