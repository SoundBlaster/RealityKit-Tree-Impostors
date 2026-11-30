"""Compare dark-pixel coverage of equal-camera source and impostor snapshots.

Run inside Blender. Coverage depends on materials, lighting and screenshot
resolution; it is a rough diagnostic, not a perceptual density score.
"""
import argparse
import json
import os
import sys

import bpy
import numpy as np


def mask(path, threshold):
    image = bpy.data.images.load(path, check_existing=False)
    image.colorspace_settings.name = 'Non-Color'
    width, height = image.size
    pixels = np.asarray(image.pixels[:], dtype=np.float32).reshape(height, width, 4)
    bpy.data.images.remove(image)
    return np.max(pixels[:, :, :3], axis=2) < threshold


parser = argparse.ArgumentParser()
parser.add_argument('--reference', required=True)
parser.add_argument('--candidate', required=True)
parser.add_argument('--count', type=int, default=16)
parser.add_argument('--threshold', type=float, default=0.68)
args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
if args.count < 1:
    raise ValueError('at least one snapshot is required')
rows = []
for step in range(args.count):
    ref = mask(os.path.join(args.reference, f'reference-step-{step}.png'), args.threshold)
    image = mask(os.path.join(args.candidate, f'detail-step-{step}.png'), args.threshold)
    if ref.shape != image.shape:
        raise ValueError('snapshot dimensions differ')
    reference = int(np.count_nonzero(ref))
    actual = int(np.count_nonzero(image))
    if not reference:
        raise ValueError('reference mask is empty')
    union = int(np.count_nonzero(ref | image))
    rows.append({'step': step, 'referencePixels': reference, 'impostorPixels': actual,
                 'coverageRatio': actual / reference,
                 'overlapIoU': float(np.count_nonzero(ref & image) / union)})
print('CANOPY_COVERAGE_PROXY', json.dumps({'threshold': args.threshold, 'frames': rows}), flush=True)
