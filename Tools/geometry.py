"""Hemioctahedral coordinates and conservative horizontal silhouette strips.

Coordinates are independent of any specific engine: Z is up, direction points
from the tree toward the camera, and texture U/V both increase from 0 to 1.
"""
import math


def ground_center_offset(lower, upper):
    """Translate a Z-up bounding box to the ground and center it horizontally."""
    return (-(lower[0] + upper[0]) / 2, -(lower[1] + upper[1]) / 2, -lower[2])


def ground_pivot_offset(lower_z, pivot_xy):
    """Place an authored horizontal pivot at the origin and the bounds on Z=0."""
    if len(pivot_xy) != 2 or not all(math.isfinite(x) for x in (lower_z, *pivot_xy)):
        raise ValueError('ground and pivot coordinates must be finite')
    return (-pivot_xy[0], -pivot_xy[1], -lower_z)


def anchor_camera_frame(lower, upper):
    """Center the capture orbit on the grounded pivot, enclosing every corner."""
    center = (0, 0, (lower[2] + upper[2]) / 2)
    radius = math.sqrt(max(abs(lower[0]), abs(upper[0])) ** 2 +
                       max(abs(lower[1]), abs(upper[1])) ** 2 +
                       ((upper[2] - lower[2]) / 2) ** 2)
    return center, radius


def plane_vertical_bounds(frames, cosine):
    """Conservatively cover the selected atlas tiles after elevation reprojection."""
    bottom, top = -0.5, 1.0
    for root_y, frame_cosine, weight in frames:
        if weight <= 0.00001:
            continue
        ratio = max(frame_cosine / cosine, 0.00001)
        bottom = min(bottom, -root_y / ratio)
        top = max(top, (1.0 - root_y) / ratio)
    return bottom, top


def focused_weights(weights):
    """Emphasize the strongest sample while retaining continuous transitions."""
    squared = tuple(max(0.0, weight) ** 2 for weight in weights)
    total = sum(squared)
    if total <= 0:
        raise ValueError('weights must include a positive value')
    return tuple(weight / total for weight in squared)


def reproject_depth(xy, view_direction, frame_direction, root_uv, sample_depth, iterations=2):
    """Project a view-plane ray into a baked frame using normalized depth.

    Both directions point from the object toward the camera in Z-up space;
    depth is the frame-direction dot product relative to the object origin,
    measured in the same units as xy. Sampling outside the texture is the
    caller's responsibility.
    """
    def dot(a, b):
        return sum(x * y for x, y in zip(a, b))

    def unit(vector):
        length = math.sqrt(dot(vector, vector))
        if length < 1e-12:
            raise ValueError('view directions must be nonzero')
        return tuple(x / length for x in vector)

    def basis(direction):
        x, y, _ = direction
        length = math.hypot(x, y)
        right = (-y / length, x / length, 0) if length > 1e-8 else (1, 0, 0)
        up = (direction[1] * right[2] - direction[2] * right[1],
              direction[2] * right[0] - direction[0] * right[2],
              direction[0] * right[1] - direction[1] * right[0])
        return right, up

    view, frame = unit(view_direction), unit(frame_direction)
    view_right, view_up = basis(view)
    frame_right, frame_up = basis(frame)
    point = tuple(xy[0] * r + xy[1] * u for r, u in zip(view_right, view_up))
    denominator = dot(view, frame)
    if denominator <= 0.05:
        raise ValueError('view and frame directions are too far apart')
    distance = 0.0
    for _ in range(iterations):
        position = tuple(p + distance * d for p, d in zip(point, view))
        uv = (root_uv[0] + dot(position, frame_right), root_uv[1] + dot(position, frame_up))
        distance = (sample_depth(uv) - dot(point, frame)) / denominator
    position = tuple(p + distance * d for p, d in zip(point, view))
    return root_uv[0] + dot(position, frame_right), root_uv[1] + dot(position, frame_up)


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
