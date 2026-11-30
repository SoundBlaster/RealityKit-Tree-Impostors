"""Check coverage and normalized depth in a Blender-generated depth atlas.

Usage: blender -b --python-exit-code 1 -P verify_depth_bake.py -- BAKE_DIR
"""
import json
import os
import sys

import bpy
import numpy as np


def pixels(path):
    image = bpy.data.images.load(path, check_existing=False)
    image.colorspace_settings.name = 'Non-Color'
    width, height = image.size
    data = np.asarray(image.pixels[:], dtype=np.float32).reshape(height, width, 4)
    bpy.data.images.remove(image)
    return data


folder = sys.argv[sys.argv.index('--') + 1]
with open(os.path.join(folder, 'manifest.json')) as f:
    manifest = json.load(f)
grid, size = manifest['grid'], manifest['tileSize']
color = pixels(os.path.join(folder, 'atlas.png'))
depth = pixels(os.path.join(folder, 'depth_atlas.png'))
expected = (grid * size, grid * size, 4)
if color.shape != expected or depth.shape != expected:
    raise ValueError(f'expected color and depth dimensions {expected}')

tile_ious = []
for row in range(grid):
    for col in range(grid):
        sl = np.s_[row * size:(row + 1) * size, col * size:(col + 1) * size]
        color_mask, depth_mask = color[sl][:, :, 3] > 0.5, depth[sl][:, :, 3] > 0.5
        union = np.count_nonzero(color_mask | depth_mask)
        if not union:
            raise ValueError(f'empty color and depth tile {row},{col}')
        iou = np.count_nonzero(color_mask & depth_mask) / union
        if iou < 0.98:
            raise ValueError(f'depth coverage differs from color at {row},{col}: {iou:.4f}')
        tile_ious.append(float(iou))

valid = (color[:, :, 3] > 0.95) & (depth[:, :, 3] > 0.95)
values = depth[:, :, 0][valid]
if len(values) == 0 or not np.isfinite(values).all() or float(np.std(values)) < 0.01:
    raise ValueError('depth contains no valid variation')
print('DEPTH_BAKE_VERIFIED', json.dumps({
    'frames': len(tile_ious), 'minCoverageIoU': min(tile_ious),
    'depthMin': float(values.min()), 'depthMax': float(values.max()),
    'depthStd': float(values.std()), 'coveredPixels': len(values),
}), flush=True)
