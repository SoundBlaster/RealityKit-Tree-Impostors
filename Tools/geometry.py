"""Hemioctahedral coordinates and conservative horizontal silhouette strips.

Coordinates are independent of any specific engine: Z is up, direction points
from the tree toward the camera, and texture U/V both increase from 0 to 1.
"""
import math


def direction_to_uv(direction):
    x, y, z = direction
    if z < 0 or abs(x) + abs(y) + abs(z) < 1e-12:
        raise ValueError('direction must be nonzero and in the upper hemisphere')
    scale = abs(x) + abs(y) + z
    return ((x + y) / scale * 0.5 + 0.5, (x - y) / scale * 0.5 + 0.5)


def uv_to_direction(u, v):
    if not (0 <= u <= 1 and 0 <= v <= 1):
        raise ValueError('UV must lie inside the atlas')
    a, b = 2 * u - 1, 2 * v - 1
    x, y = (a + b) * 0.5, (a - b) * 0.5
    z = max(0.0, 1.0 - abs(x) - abs(y))
    length = math.sqrt(x * x + y * y + z * z)
    return x / length, y / length, z / length


def blend_frames(u, v, grid):
    """Three barycentric frame weights on the atlas's center-sampled grid."""
    if not (0 <= u <= 1 and 0 <= v <= 1 and grid >= 2):
        raise ValueError('expected atlas UV and grid >= 2')
    gx, gy = u * grid - 0.5, v * grid - 0.5
    ix, iy = math.floor(gx), math.floor(gy)
    fx, fy = gx - ix, gy - iy
    if fx + fy <= 1:
        vertices = [(ix, iy, 1 - fx - fy), (ix + 1, iy, fx), (ix, iy + 1, fy)]
    else:
        vertices = [(ix + 1, iy + 1, fx + fy - 1), (ix, iy + 1, 1 - fx), (ix + 1, iy, 1 - fy)]
    return [(max(0, min(grid - 1, x)), max(0, min(grid - 1, y)), w) for x, y, w in vertices]


def strip_bounds(rows, count=8, threshold=0):
    if not rows or not rows[0] or count < 1 or any(len(row) != len(rows[0]) for row in rows):
        raise ValueError('expected nonempty rectangular rows and positive count')
    height, width = len(rows), len(rows[0])
    result = []
    for strip in range(count):
        y0, y1 = strip * height // count, (strip + 1) * height // count
        xs = [x for row in rows[y0:y1] for x in range(width) if row[x] > threshold]
        result.append((min(xs), max(xs) + 1) if xs else None)
    return result
