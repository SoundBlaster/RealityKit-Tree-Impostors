"""Validate baked alpha coverage and report geometric area, not GPU cost."""
import json
import os
import statistics
import sys

import bpy
import numpy as np

folder = sys.argv[sys.argv.index('--') + 1]
with open(os.path.join(folder, 'manifest.json')) as f:
    manifest = json.load(f)
grid, size = manifest['grid'], manifest['tileSize']
assert len(manifest['frames']) == grid * grid
image = bpy.data.images.load(os.path.join(folder, 'atlas.png'), check_existing=False)
assert tuple(image.size) == (grid * size, grid * size)
atlas = np.asarray(image.pixels[:]).reshape(grid * size, grid * size, 4)
bpy.data.images.remove(image)
area = []
for frame in manifest['frames']:
    name = 'frame_%02d_%02d.png' % (frame['row'], frame['col'])
    image = bpy.data.images.load(os.path.join(folder, name), check_existing=False)
    pixels = np.asarray(image.pixels[:]).reshape(size, size, 4)
    bpy.data.images.remove(image)
    y, x = frame['row'] * size, frame['col'] * size
    assert np.max(np.abs(pixels[:, :, 3] - atlas[y:y + size, x:x + size, 3])) <= 1 / 255 + 1e-6, name + ': atlas tile mismatch'
    assert pixels[:, :, 3].max() > 0.5, name + ': empty image'
    assert all(0 <= x <= 1 for x in frame['rootUV']), name + ': root outside image'
    assert pixels[0, :, 3].max() <= 0.05 and pixels[-1, :, 3].max() <= 0.05, name + ': vertical clipping'
    assert pixels[:, 0, 3].max() <= 0.05 and pixels[:, -1, 3].max() <= 0.05, name + ': horizontal clipping'
    assert len(frame['stripBoundsPixelsBottomUp']) == 8
    covered = 0
    for i, bounds in enumerate(frame['stripBoundsPixelsBottomUp']):
        band = pixels[i * size // 8:(i + 1) * size // 8, :, 3] > 0.05
        xs = np.where(band)[1]
        if not len(xs):
            assert bounds is None, name + ': nonempty bounds for empty strip'
            continue
        assert bounds is not None and bounds[0] <= xs.min() and bounds[1] > xs.max(), name + ': alpha clipped'
        covered += bounds[1] - bounds[0]
    area.append(covered / (size * 8))
report = {'framesVerified': len(area), 'alphaThreshold': 0.05,
          'stripAreaFractionMin': min(area), 'stripAreaFractionMedian': statistics.median(area),
          'stripAreaFractionMax': max(area), 'sourceTriangles': manifest['sourceTriangles'],
          'maxImpostorTriangles': max(sum(s is not None for s in f['stripBoundsPixelsBottomUp']) * 2 for f in manifest['frames'])}
with open(os.path.join(folder, 'verification.json'), 'w') as f:
    json.dump(report, f, indent=2)
print('BAKE VERIFIED', json.dumps(report), flush=True)
