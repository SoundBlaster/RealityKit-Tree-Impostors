"""Check a measured trunk-base cross-section against a glTF bake pivot.

Runs inside Blender. The material and bottom-band width are fixture-specific;
the check does not infer the pivot for arbitrary assets.
"""
import argparse
import json
import math
import os
import sys

import bpy
import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from bake import gltf_source

parser = argparse.ArgumentParser()
parser.add_argument('--gltf', required=True)
parser.add_argument('--material', required=True)
parser.add_argument('--pivot-xy', type=float, nargs=2, default=(0.0, 0.0))
parser.add_argument('--band', type=float, default=0.03)
parser.add_argument('--max-error', type=float, default=0.03)
args = parser.parse_args(sys.argv[sys.argv.index('--') + 1:])
if args.band <= 0 or args.max_error <= 0:
    raise ValueError('band and max-error must be positive')
bpy.ops.object.select_all(action='SELECT')
bpy.ops.object.delete(use_global=False)
objects, _, _ = gltf_source(args.gltf, args.pivot_xy)
sections = []
for obj in objects:
    slots = {i for i, slot in enumerate(obj.material_slots)
             if slot.material and slot.material.name.split('.')[0] == args.material}
    vertices = {index for polygon in obj.data.polygons if polygon.material_index in slots
                for index in polygon.vertices}
    sections.extend(tuple(obj.matrix_world @ obj.data.vertices[index].co) for index in vertices)
if not sections:
    raise ValueError('no vertices for the requested trunk material')
points = np.asarray(sections, dtype=np.float64)
bottom_z = float(np.min(points[:, 2]))
bottom = points[points[:, 2] <= bottom_z + args.band]
median = np.median(bottom[:, :2], axis=0)
error = float(math.hypot(*median))
print('GROUND_PIVOT', json.dumps({'measuredTrunkXY': median.tolist(), 'trunkBottomZ': bottom_z, 'errorMeters': error,
                                  'bandMeters': args.band, 'vertices': len(bottom),
                                  'maxErrorMeters': args.max_error}), flush=True)
if error > args.max_error or abs(bottom_z) > args.max_error:
    raise ValueError('trunk base is not aligned with the chosen pivot')
