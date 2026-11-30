"""Compare adjacent-frame dark-pixel mask changes in fixed orbit snapshots.

Run inside Blender. This coarse proxy includes camera motion, rasterization and
alpha cutout effects; it is not a perceptual flicker or GPU timing metric.
"""
import argparse
import json
import os
import sys

import bpy
import numpy as np


def masks(folder, count, threshold):
    for step in range(count):
        path = os.path.join(folder, f'detail-step-{step}.png')
        image = bpy.data.images.load(path, check_existing=False)
        image.colorspace_settings.name = 'Non-Color'
        width, height = image.size
        pixels = np.asarray(image.pixels[:], dtype=np.float32).reshape(height, width, 4)
        bpy.data.images.remove(image)
        yield np.max(pixels[:, :, :3], axis=2) < threshold


def transitions(folder, count, threshold):
    previous = None
    result = []
    for current in masks(folder, count, threshold):
        if previous is not None:
            if previous.shape != current.shape:
                raise ValueError('snapshot dimensions differ')
            union = np.count_nonzero(previous | current)
            if not union:
                raise ValueError('adjacent dark masks are empty')
            result.append(float(np.count_nonzero(previous ^ current) / union))
        previous = current
    return result


parser = argparse.ArgumentParser()
parser.add_argument('--nearest', required=True)
parser.add_argument('--focused', required=True)
parser.add_argument('--count', type=int, default=16)
parser.add_argument('--threshold', type=float, default=0.68)
args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
if args.count < 2:
    raise ValueError('at least two frames are required')
print('ORBIT_TRANSITION_PROXY', json.dumps({
    'threshold': args.threshold,
    'nearest': transitions(args.nearest, args.count, args.threshold),
    'focused': transitions(args.focused, args.count, args.threshold),
}), flush=True)
