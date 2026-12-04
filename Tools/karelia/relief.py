"""Prepare the aligned ArcticDEM shoreline inset and repair gaps in the regional DEM."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
import rasterio
from rasterio.enums import Resampling
from rasterio.transform import from_origin
from rasterio.vrt import WarpedVRT
from rasterio.warp import reproject, transform

CRS = 'EPSG:32636'
ITEM = '35_69_2_1_2m_v4.1'
ARCTIC = f'https://pgc-opendata-dems.s3.us-west-2.amazonaws.com/arcticdem/mosaics/v4.1/2m/35_69/{ITEM}_dem.tif'
GEOID = 'https://cdn.proj.org/us_nga_egm08_25.tif'
# Centre of the comparison camera in local (east, south) metres.
SHORE = (22034.756, -34129.878)


def fill_height_gaps(grid, bounds, sources):
    """The regional mosaic uses zero as its gap sentinel in this inland AOI."""
    rows, cols = np.where((grid == 0) | ~np.isfinite(grid))
    left, bottom, right, top = bounds
    east = left + cols * (right-left) / (grid.shape[1]-1)
    north = top - rows * (top-bottom) / (grid.shape[0]-1)
    pending = np.ones(len(rows), dtype=bool)
    for url in sources:
        if not pending.any():
            break
        with rasterio.open(url) as src:
            x, y = map(np.asarray, transform(CRS, src.crs, east.tolist(), north.tolist()))
            box = src.bounds
            indices = np.flatnonzero(pending & (x >= box.left) & (x < box.right) &
                                     (y > box.bottom) & (y <= box.top))
            for i, sample in zip(indices, src.sample(zip(x[indices], y[indices]), masked=True)):
                if not np.ma.is_masked(sample[0]) and np.isfinite(sample[0]) and sample[0] > 0:
                    grid[rows[i], cols[i]] = sample[0]
                    pending[i] = False
    if pending.any():
        raise ValueError(f'{int(pending.sum())} regional elevation nodes still lack a source sample')
    return len(rows)


def triangle_heights(grid, x, z):
    """Interpolate the (NW, SW, NE) and (NE, SW, SE) mesh triangles."""
    i = np.minimum(x.astype(int), grid.shape[1] - 2)
    j = np.minimum(z.astype(int), grid.shape[0] - 2)
    u, v = x - i, z - j
    a, b = grid[j, i], grid[j, i + 1]
    c, d = grid[j + 1, i], grid[j + 1, i + 1]
    return np.where(u + v <= 1, a + (b-a)*u + (c-a)*v, d + (c-d)*(1-u) + (b-d)*(1-v))


def blend_edges(fine, coarse, step, feather):
    """Match the app's coarse triangle planes at the perimeter and in data voids."""
    n = fine.shape[0]
    x, z = np.meshgrid(np.linspace(0, coarse.shape[1] - 1, n), np.linspace(0, coarse.shape[0] - 1, n))
    base = triangle_heights(coarse, x, z)
    edge = np.minimum(np.arange(n), np.arange(n)[::-1]) * step
    t = np.minimum(1, np.minimum(edge[:,None], edge[None,:]) / feather)
    return (base + np.where(np.isfinite(fine), fine-base, 0) * (t*t*(3-2*t))).astype('<f4')


def read_nodes(url, affine, n, **kwargs):
    with rasterio.open(url) as src, WarpedVRT(src, crs=CRS, transform=affine, width=n, height=n,
            dtype='float32', nodata=-9999, resampling=Resampling.bilinear, **kwargs) as vrt:
        return vrt.read(1, masked=True).filled(np.nan)


def forest_surface(surface, forest):
    # Estimate a soft lower surface under crowns. A square morphological opening
    # produces flat, rectangular terraces even on isolated rounded hills.
    stride = 5  # 10 m samples on the 2 m inset
    small = surface[::stride, ::stride]
    dz, dx = np.ogrid[-3:4, -3:4]
    disk = dx*dx + dz*dz <= 9
    neighbors = np.lib.stride_tricks.sliding_window_view(np.pad(small, 3, mode='edge'), (7, 7))
    lower = np.percentile(neighbors[:, :, disk], 25, axis=-1)
    kernel = np.array([1, 4, 6, 4, 1]) / 16

    def smooth(line):
        return np.convolve(np.pad(line, 2, mode='edge'), kernel, mode='valid')

    for axis in (0, 1):
        lower = np.apply_along_axis(smooth, axis, lower)
    nodes = np.arange(surface.shape[0])

    def expand(line):
        return np.interp(nodes, nodes[::stride], line)

    lower = np.apply_along_axis(expand, 0, np.apply_along_axis(expand, 1, lower))
    return surface - np.maximum(0, surface - lower) * forest * 0.65


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    root, out = args.dataset, args.out
    manifest = json.loads((root/'manifest.json').read_text())
    if (manifest['crs'], manifest['height_step_m'], manifest['extent_m']) != (CRS, 200, 100_000):
        raise ValueError('this shoreline pilot requires the regional Karelia grid')
    base = np.fromfile(root/'elevation.f32', '<f4').reshape(manifest['height_shape'])
    bounds = manifest['bounds_m']
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', GDAL_HTTP_TIMEOUT=35, GDAL_HTTP_MAX_RETRY=2):
        repaired = fill_height_gaps(base, bounds, manifest['dem'])
        half = manifest['extent_m'] / 2
        cells, step, feather = 10, 2, 100
        col, row = [round((p+half)/200) - cells//2 for p in SHORE]
        n = cells * 200 // step + 1
        affine = from_origin(bounds[0]+200*col-step/2, bounds[3]-200*row+step/2, step, step)
        ellipsoid = read_nodes(ARCTIC, affine, n)
        undulation = read_nodes(GEOID, affine, n, src_crs='EPSG:4326')
        if not np.isfinite(undulation).all():
            raise ValueError('incomplete EGM2008 grid')
        valid = np.isfinite(ellipsoid)
        if valid.mean() < 0.95:
            raise ValueError('insufficient ArcticDEM coverage')
        cover = np.fromfile(root/'landcover.u8', dtype=np.uint8).reshape(manifest['shape'])
        forest = np.zeros((n,n),dtype='float32')
        px = manifest['pixel_size_m']
        reproject((cover==2).astype('float32'), forest, src_crs=CRS, dst_crs=CRS,
                  src_transform=from_origin(bounds[0], bounds[3], px, px), dst_transform=affine,
                  resampling=Resampling.bilinear)
        subgrid = base[row:row+cells+1, col:col+cells+1]
        orthometric = ellipsoid - undulation
        if not valid.all():
            # Fill holes before neighborhood filtering; restore the coarse fallback there below.
            orthometric = np.where(valid, orthometric, blend_edges(np.full_like(ellipsoid,np.nan),subgrid,step,feather))
        local = np.where(valid, forest_surface(orthometric,forest), np.nan)
        heights = blend_edges(local, subgrid, step, feather)

    out.mkdir(parents=True, exist_ok=True)
    def write_array(name, array):
        data = array.astype('<f4').tobytes()
        (out/name).write_bytes(data)
        return hashlib.sha256(data).hexdigest()
    manifest['sha256']['elevation.f32'] = write_array('elevation.f32',base)
    metadata = {'column':col, 'row':row, 'cells':cells, 'step':step, 'side':n,
                'focus':list(SHORE),'feather_m':feather,'crs':CRS,'vertical_datum':'EGM2008',
                'source':ARCTIC,'geoid':GEOID,'license':'CC BY 4.0','valid_fraction':float(valid.mean()),
                'geoid_undulation_m':[float(undulation.min()),float(undulation.max())],
                'base_sha256':manifest['sha256']['elevation.f32'],
                'sha256':write_array('shore-elevation.f32',heights)}
    (out/'shore-relief.json').write_text(json.dumps(metadata,indent=2)+'\n')
    (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print('Regional nodes repaired:',repaired,'· valid ArcticDEM nodes:',valid.sum(),'of',n*n)


if __name__ == '__main__':
    main()
