"""Bake the pilot's summer waterline and matching Sentinel-2 colour inset."""
import argparse
import hashlib
import json
from pathlib import Path
from urllib.request import urlopen

import numpy as np
import rasterio
from PIL import Image
from rasterio.enums import Resampling
from rasterio.transform import from_origin
from rasterio.vrt import WarpedVRT
from scipy.ndimage import distance_transform_edt, gaussian_filter, map_coordinates

ITEM_ID = 'S2B_36VWR_20260828_0_L2A'
ITEM_URL = 'https://earth-search.aws.element84.com/v1/collections/sentinel-2-l2a/items/' + ITEM_ID
NOISE_METERS = 1.25
EDGE_BLEND_METERS = 50


def smooth(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


def value_noise(east, north, period, seed):
    u, v = east / period, north / period
    x, z = np.floor(u).astype(np.int64), np.floor(v).astype(np.int64)
    u, v = smooth(u-x), smooth(v-z)

    def corner(i, j):
        h = (i.astype(np.uint64) * 1597334677 + j.astype(np.uint64) * 3812015801 + seed) & 0xffffffff
        h = ((h ^ (h >> 16)) * 2246822519) & 0xffffffff
        return (h ^ (h >> 13)) / 2147483647.5 - 1

    a = corner(x,z)*(1-u) + corner(x+1,z)*u
    b = corner(x,z+1)*(1-u) + corner(x+1,z+1)*u
    return a*(1-v) + b*v


def displaced_distance(distance, east, north):
    variation = 0.65 * value_noise(east, north, 19, 37) + 0.35 * value_noise(east, north, 8, 91)
    return distance + NOISE_METERS * variation * (1 - smooth((abs(distance)-3)/7))


def confidence(valid, step):
    rows, cols = valid.shape
    z, x = np.ogrid[:rows, :cols]
    edge = np.minimum(np.minimum(x, cols-1-x), np.minimum(z, rows-1-z)) * step
    weight = smooth(edge / EDGE_BLEND_METERS)
    if not valid.all():
        weight *= smooth(distance_transform_edt(valid) * step / 20)
    return weight


def shoreline_field(signal, valid, regional, step, east, north):
    # Estimate a signed distance on the display grid from the observed zero crossing.
    inside = np.where(valid, signal > 0, regional > 0.5)
    if inside.all() or not inside.any():
        return regional + confidence(valid, step) * (float(inside.all()) - regional)
    distance = (distance_transform_edt(inside) - distance_transform_edt(~inside) -
                np.where(inside, 0.5, -0.5)) * step
    distance = gaussian_filter(distance, 0.9)
    visual = np.clip(0.5 + displaced_distance(distance, east, north) / 20, 0, 1)
    return regional + confidence(valid, step) * (visual - regional)


def summer_water_signal(green, nir, scl, valid):
    # Dark lake water can have more NIR than green. Use clear SCL lake interiors
    # and nearby terrestrial interiors to estimate the local dark-water response.
    water = (scl == 6) & valid
    from_water = distance_transform_edt(~water)
    lake = distance_transform_edt(water) > 2
    bank = valid & np.isin(scl, (4, 5)) & (from_water > 2) & (from_water < 6)
    if lake.sum() < 20 or bank.sum() < 20:
        raise ValueError('insufficient local water or dry-bank reference pixels')
    dark, bright = np.percentile(nir[lake], 90), np.percentile(nir[bank], 10)
    if not 0 < dark < bright:
        raise ValueError('water and bank reference spectra overlap')
    limit = np.sqrt(dark * bright)
    difference = green - nir
    return np.where(from_water <= 3, np.maximum(difference, limit - nir), difference), float(limit)


def read_asset(item, key, transform, side):
    method = Resampling.nearest if key == 'scl' else Resampling.bilinear
    asset = item['assets'][key]
    with rasterio.open(asset['href']) as src, WarpedVRT(src, crs='EPSG:32636', transform=transform,
            width=side, height=side, nodata=0, resampling=method) as vrt:
        data = vrt.read() if key == 'visual' else vrt.read(1)
    return data


def sample(image, coords, order=1):
    return map_coordinates(image.astype(np.float32), coords, order=order, mode='nearest', prefilter=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    root, out = args.dataset, args.out
    manifest = json.loads((root/'manifest.json').read_text())
    relief = json.loads((root/'shore-relief.json').read_text())
    left, _, _, top = manifest['bounds_m']
    coarse = manifest['height_step_m']
    west, north = left + coarse*relief['column'], top - coarse*relief['row']
    span = coarse * relief['cells']
    source_step, visual_step = 10, 2
    n, side = span//source_step, span//visual_step
    with urlopen(ITEM_URL, timeout=30) as response:
        item = json.load(response)
    if item['id'] != ITEM_ID or not item['properties']['datetime'].startswith(manifest['current_date']):
        raise ValueError('unexpected summer Sentinel-2 scene')
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_HTTP_TIMEOUT=30, GDAL_HTTP_MAX_RETRY=2):
        affine = from_origin(west, north, source_step, source_step)
        green, nir, scl, rgb = [read_asset(item, key, affine, n) for key in ('green','nir','scl','visual')]
    valid = np.isin(scl, (4,5,6)) & (green > 0) & (nir > 0) & (rgb.max(axis=0) > 0)
    if valid.mean() < 0.80:
        raise ValueError(f'inadequate clear summer coverage: {valid.mean():.1%}')
    def reflectance(raw, key):
        band = item['assets'][key]['raster:bands'][0]
        # Earth Search applies the BOA offset when publishing this harmonised COG.
        offset = 0 if item['properties'].get('earthsearch:boa_offset_applied') else band.get('offset', 0)
        return raw.astype(np.float32) * band['scale'] + offset
    difference, nir_limit = summer_water_signal(reflectance(green,'green'), reflectance(nir,'nir'), scl, valid)
    # Invalid source samples cannot influence bilinear interpolation on the clear-water side.
    if not valid.all():
        nearest = distance_transform_edt(~valid, return_distances=False, return_indices=True)
        difference = difference[tuple(nearest)]
        rgb = rgb[:,nearest[0],nearest[1]]
    z, x = np.mgrid[:side, :side]
    east, northing = west+(x+.5)*visual_step, north-(z+.5)*visual_step
    px = manifest['pixel_size_m']
    regional_coords = [(top-northing)/px-.5, (east-left)/px-.5]
    cover = np.fromfile(root/'landcover.u8',np.uint8).reshape(manifest['shape'])
    regional = sample(cover==1,regional_coords)
    native = [(z+.5)*visual_step/source_step-.5, (x+.5)*visual_step/source_step-.5]
    water = shoreline_field(sample(difference,native),sample(valid,native,0)>0,regional,
                            visual_step,east,northing)
    raw = np.rint(water*255).clip(0,255).astype('uint8')
    out.mkdir(parents=True,exist_ok=True)
    raw.tofile(out/'shore-water.u8')
    # Match the existing summer display treatment and feather local colour to the regional photo.
    z, x = np.mgrid[:n,:n]
    regional_coords = [(top-north+(z+.5)*source_step)/px-.5, (west-left+(x+.5)*source_step)/px-.5]
    base_rgb = np.asarray(Image.open(root/'satellite-display.png').convert('RGB'))
    regional_rgb = np.stack([sample(base_rgb[:,:,k],regional_coords) for k in range(3)])
    weight = confidence(valid,source_step)
    local_rgb = np.power(rgb.astype(np.float32)/255,0.7)*255
    display = np.moveaxis(regional_rgb + weight * (local_rgb-regional_rgb),0,2)
    Image.fromarray(np.rint(display).clip(0,255).astype('uint8')).save(out/'shore-summer.png')
    hashes = {name:hashlib.sha256((out/name).read_bytes()).hexdigest() for name in ('shore-water.u8','shore-summer.png')}
    meta = dict(item=ITEM_URL, datetime=item['properties']['datetime'], crs=manifest['crs'],
                origin=[west-left-manifest['extent_m']/2,top-north-manifest['extent_m']/2],
                span_m=span, side=side, source_step_m=source_step, display_step_m=visual_step,
                dark_water_nir_limit=nir_limit, noise_max_m=NOISE_METERS, edge_blend_m=EDGE_BLEND_METERS, clear_fraction=float(valid.mean()),
                sha256=hashes, assets={k:item['assets'][k]['href'] for k in ('green','nir','scl','visual')})
    (out/'shore-water.json').write_text(json.dumps(meta,indent=2)+'\n')
    print(f"{item['id']}: {valid.sum()}/{valid.size} clear source pixels; "
          f"water {np.mean(raw>=128):.2%}; regional {np.mean(regional>=.5):.2%}; "
          f"changed {np.mean((raw>=128) != (regional>=.5)):.2%}")


if __name__ == '__main__':
    main()
