"""Analyze nearest-frame changes along the viewer's fixed-elevation orbit.

Run under Blender to read the 64 baked PNG alpha channels. Adjacent-image IoU
is a geometric proxy at atlas resolution, not a perceptual or gameplay score.
"""
import json
import math
import os
import statistics
import sys

import bpy
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from geometry import direction_to_uv

folder = sys.argv[sys.argv.index('--') + 1]
with open(os.path.join(folder, 'manifest.json')) as f:
    manifest = json.load(f)
grid, size = manifest['grid'], manifest['tileSize']
images = {}


def image_mask(key):
    if key not in images:
        row, col = key
        image = bpy.data.images.load(os.path.join(folder, 'frame_%02d_%02d.png' % (row, col)), check_existing=False)
        pixels = np.asarray(image.pixels[:]).reshape(size, size, 4)
        images[key] = pixels[:, :, 3] > 0.1
        bpy.data.images.remove(image)
    return images[key]


def sample(degrees):
    angle = math.radians(degrees)
    # Matches ImpostorLab.updateView, including the impostor's x=2.2 anchor.
    direction = (math.sin(angle) * 14 - 2.2, -math.cos(angle) * 14, 7.5)
    uv = direction_to_uv(direction)
    key = (min(grid - 1, int(uv[1] * grid)), min(grid - 1, int(uv[0] * grid)))
    frame = manifest['frames'][key[0] * grid + key[1]]
    magnitude = math.sqrt(sum(x * x for x in direction))
    dot = sum(direction[i] / magnitude * frame['direction'][i] for i in range(3))
    return key, math.degrees(math.acos(max(-1, min(1, dot))))


switches = []
errors = []
previous, _ = sample(0)
for n in range(1, 1441):
    deg = n * 0.25
    key, error = sample(deg)
    errors.append(error)
    if key != previous:
        a, b = image_mask(previous), image_mask(key)
        union = int(np.count_nonzero(a | b))
        iou = int(np.count_nonzero(a & b)) / union if union else 1
        switches.append({'degrees': deg, 'from': previous, 'to': key, 'alphaIoU': iou})
    previous = key
report = {'stepDegrees': 0.25, 'camera': 'ImpostorLab fixed elevation orbit',
          'switchCount360': len(switches), 'maxViewDirectionErrorDegrees': max(errors),
          'medianViewDirectionErrorDegrees': statistics.median(errors),
          'medianAdjacentFrameAlphaIoU': statistics.median(s['alphaIoU'] for s in switches),
          'minimumAdjacentFrameAlphaIoU': min(s['alphaIoU'] for s in switches),
          'alphaThreshold': 0.1, 'switches': switches,
          'limits': 'Unshifted baked alpha masks; neither a native rendered comparison nor a perceptual metric.'}
with open(os.path.join(folder, 'transition-report.json'), 'w') as f:
    json.dump(report, f, indent=2)
print('TRANSITION REPORT', json.dumps({k: v for k, v in report.items() if k != 'switches'}), flush=True)
