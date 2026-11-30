"""Check that quantized GPU strip metadata conservatively covers each frame."""
import json
import math
import os
import sys

import bpy
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from build_metadata import metadata_rows
from geometry import blend_frames, uv_to_direction, plane_vertical_bounds

folder = sys.argv[sys.argv.index('--') + 1]
with open(os.path.join(folder, 'manifest.json')) as f:
    manifest = json.load(f)
rows = metadata_rows(manifest)
size = manifest['tileSize']
checked = 0

def selected_plane(u, v):
    direction = uv_to_direction(float(u), float(v))
    cosine = max(math.hypot(direction[0], direction[1]), 0.05)
    selected = blend_frames(float(u), float(v), manifest['grid'])
    frames = []
    for col, row, weight in selected:
        index = row * manifest['grid'] + col
        root_y = rows[index * 2 + 1][0][1] / 255
        z = rows[index * 2 + 1][7][0] / 255
        frames.append((root_y, math.sqrt(max(0, 1 - z * z)), weight))
    return cosine, selected, plane_vertical_bounds(frames, cosine)

# The RealityKit mesh's conservative local bounds extend to +/- 3 scales.
# Check these separately on a finer grid than the expensive pixel sweep.
for v in np.linspace(0, 1, 129):
  for u in np.linspace(0, 1, 129):
    _, _, (bottom, top) = selected_plane(u, v)
    assert bottom >= -3 and top <= 3, ((u, v), 'outside RealityKit mesh bounds', bottom, top)

frame_pixels = []
for index, frame in enumerate(manifest['frames']):
    image = bpy.data.images.load(os.path.join(folder, 'frame_%02d_%02d.png' % (frame['row'], frame['col'])), check_existing=False)
    pixels = np.asarray(image.pixels[:]).reshape(size, size, 4)
    bpy.data.images.remove(image)
    ys, xs = np.where(pixels[:, :, 3] > 0.05)
    root = np.asarray(rows[index * 2 + 1][0][:2], dtype=np.float64) / 255
    frame_pixels.append((xs, ys, root))

for v in np.linspace(0, 1, 17):
  for u in np.linspace(0, 1, 17):
    cosine, selected, (bottom, top) = selected_plane(u, v)
    height = top - bottom
    for col, row, weight in selected:
        if weight <= 0.00001:
            continue
        index = row * manifest['grid'] + col
        xs, ys, root = frame_pixels[index]
        z = rows[index * 2 + 1][7][0] / 255
        ratio = math.sqrt(max(0, 1 - z * z)) / cosine
        assert ratio > 0, (index, 'zero reprojection ratio')
        py = ((ys + 0.5) / size - root[1]) / ratio
        px = (xs + 0.5) / size - root[0]
        bands = np.floor((py - bottom) * 8 / height).astype(int)
        assert np.all((bands >= 0) & (bands < 8)), (index, (u, v), 'outside plane Y')
        for band in range(8):
            active = bands == band
            if not np.any(active):
                continue
            y0 = bottom + band * height / 8
            y1 = y0 + height / 8
            first = max(0, math.floor((y0 * ratio + root[1]) * 8))
            last = min(7, math.floor((y1 * ratio + root[1]) * 8))
            bounds = [rows[index * 2][i][:2] for i in range(first, last + 1)
                      if rows[index * 2][i][0] <= rows[index * 2][i][1]]
            assert bounds, (index, band, 'missing bounds')
            lo = min(x[0] / 255 - root[0] for x in bounds) - 1 / size
            hi = max(x[1] / 255 - root[0] for x in bounds) + 1 / size
            assert np.all((px[active] >= lo) & (px[active] <= hi)), (index, band, 'clipped')
        checked += len(xs)
print('GPU REPROJECTED BOUNDS VERIFIED 17x17 directions,', checked,
      'pixels; mesh extents checked on 129x129 directions', flush=True)
