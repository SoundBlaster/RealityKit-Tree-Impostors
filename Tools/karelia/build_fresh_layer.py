"""Build a cloud-masked recent visual mosaic with clearly recorded fallback dates."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image
import rasterio
from rasterio.transform import from_origin
from rasterio.warp import Resampling

from build_dataset import mosaic, search


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    args = parser.parse_args()
    output = args.dataset / 'recent-display.png'
    source_info = args.dataset / 'recent-sources.json'
    if output.exists() or source_info.exists():
        raise FileExistsError('recent layer output already exists')
    manifest = json.loads((args.dataset / 'manifest.json').read_text())
    bounds, bbox = manifest['bounds_m'], manifest['bbox_lonlat']
    shape = tuple(manifest['shape'])
    transform = from_origin(bounds[0], bounds[3], manifest['pixel_size_m'], manifest['pixel_size_m'])
    image = np.asarray(Image.open(args.dataset / 'satellite.png').convert('RGB')).copy()
    selected = np.zeros(shape, dtype=np.uint8)
    records = []
    with rasterio.Env(GDAL_DISABLE_READDIR_ON_OPEN='EMPTY_DIR', CPL_VSIL_CURL_ALLOWED_EXTENSIONS='.tif',
                      GDAL_HTTP_TIMEOUT='60', GDAL_HTTP_MAX_RETRY='3'):
        for index, (day, platform) in enumerate((('2026-11-06', 'S2B'), ('2026-10-22', 'S2C')), start=1):
            scenes = search(day, bbox, platform=platform)
            print('mosaic recent', day, 'scenes', len(scenes), flush=True)
            def read(name, **kwargs):
                return mosaic([(f['id'], f['assets'][name]['href']) for f in scenes],
                              transform=transform, shape=shape, bounds=bounds, **kwargs)
            rgb = read('visual', count=3, dtype='uint8', resampling=Resampling.bilinear)
            scl = read('scl', dtype='uint8')
            use = (selected == 0) & np.isin(scl, (4, 5, 6, 7)) & np.any(rgb != 0, axis=0)
            image[use] = np.moveaxis(rgb, 0, -1)[use]
            selected[use] = index
            records.append({'date': day, 'platform': platform, 'pixel_count': int(use.sum()),
                            'scenes': [{'id': f['id'], 'datetime': f['properties']['datetime'],
                                        'cloud_cover': f['properties'].get('eo:cloud_cover'),
                                        'assets': {k: f['assets'][k]['href'] for k in ('visual', 'scl')}}
                                       for f in scenes]})
    gamma = np.rint(np.power(image.astype(np.float32) / 255, .7) * 255).clip(0, 255).astype(np.uint8)
    Image.fromarray(gamma).save(output, optimize=True)
    records.append({'date': '2026-08-28/29', 'platform': 'S2B/S2A', 'pixel_count': int((selected == 0).sum()),
                    'note': 'fallback to original summer composite; may include cloud'})
    source_info.write_text(json.dumps({'method': 'latest clear pixel, autumn fallback, then summer',
                                      'pixel_count': int(selected.size), 'sources': records}, indent=2) + '\n')
    print('RECENT LAYER COMPLETE', [(r['date'], r['pixel_count']) for r in records], flush=True)


if __name__ == '__main__':
    main()
