"""Coarse dark-pixel silhouette overlap in fixed RealityKit snapshots.

Run inside Blender; this is a diagnostic proxy, not a ghosting or quality score.
"""
import argparse
import json
import os
import sys

import bpy
import numpy as np


parser = argparse.ArgumentParser()
parser.add_argument('--reference', required=True)
parser.add_argument('--baseline', required=True)
parser.add_argument('--candidate', required=True)
parser.add_argument('--threshold', type=float, default=0.68)
args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])


def dark_mask(path):
    image = bpy.data.images.load(path, check_existing=False)
    image.colorspace_settings.name = 'Non-Color'
    width, height = image.size
    data = np.asarray(image.pixels[:], dtype=np.float32).reshape(height, width, 4)
    bpy.data.images.remove(image)
    return np.max(data[:, :, :3], axis=2) < args.threshold


def overlap(reference, image):
    if reference.shape != image.shape:
        raise ValueError('snapshot dimensions differ')
    union = np.count_nonzero(reference | image)
    if not union:
        raise ValueError('snapshot masks are both empty')
    return float(np.count_nonzero(reference & image) / union)


report = []
for step in (0, 6, 7, 10, 14):
    reference = dark_mask(os.path.join(args.reference, f'reference-step-{step}.png'))
    baseline = dark_mask(os.path.join(args.baseline, f'detail-step-{step}.png'))
    candidate = dark_mask(os.path.join(args.candidate, f'detail-step-{step}.png'))
    report.append({'step': step, 'baselineIoU': overlap(reference, baseline),
                   'candidateIoU': overlap(reference, candidate)})
print('SILHOUETTE_PROXY', json.dumps({'darkThreshold': args.threshold, 'frames': report}), flush=True)
