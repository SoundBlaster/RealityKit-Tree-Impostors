"""Conservative, explicitly provisional land-cover and loss candidates."""
import numpy as np


def normalized_difference(a, b):
    a, b = np.asarray(a, dtype=np.float32), np.asarray(b, dtype=np.float32)
    den = a + b
    out = np.full(np.broadcast_shapes(a.shape, b.shape), np.nan, dtype=np.float32)
    np.divide(a - b, den, out=out, where=np.isfinite(den) & (np.abs(den) > 1e-7))
    return out


def classify(worldcover, previous_ndvi, current_ndvi, clear):
    """0 unknown, 1 water, 2 trees, 3 wetland, 4 open, 5 recent candidate, 6 older candidate.

    WorldCover is from 2021; candidates mean spectral change since the selected
    previous date, not verified forestry operations or evidence of illegality.
    """
    worldcover = np.asarray(worldcover)
    before, after = np.asarray(previous_ndvi), np.asarray(current_ndvi)
    usable = np.asarray(clear, dtype=bool) & np.isfinite(before) & np.isfinite(after)
    out = np.zeros(worldcover.shape, dtype=np.uint8)
    out[usable & (worldcover == 80)] = 1
    out[usable & (worldcover == 10)] = 2
    # Do not plant historic tree-cover cells that currently look sparsely vegetated.
    out[usable & (worldcover == 10) & (after <= .4)] = 6
    out[usable & (worldcover == 90)] = 3
    out[usable & np.isin(worldcover, (20, 30, 40, 50, 60, 70, 95, 100))] = 4
    changed = usable & (worldcover == 10) & (before >= .55) & (after <= .4) & ((before - after) >= .2)
    out[changed] = 5
    return out


def candidate_components(classes):
    """Group adjacent candidate pixels; centroids are image pixel coordinates."""
    coords = np.argwhere(np.asarray(classes) == 5)
    remaining = {tuple(map(int, pair)) for pair in coords}
    result = []
    while remaining:
        pending = [remaining.pop()]
        total_x = total_y = count = 0
        while pending:
            y, x = pending.pop()
            total_x += x + .5
            total_y += y + .5
            count += 1
            for dy in (-1, 0, 1):
                for dx in (-1, 0, 1):
                    neighbor = (y + dy, x + dx)
                    if neighbor in remaining:
                        remaining.remove(neighbor)
                        pending.append(neighbor)
        result.append({'x': total_x / count, 'y': total_y / count, 'pixels': count})
    return sorted(result, key=lambda c: (-c['pixels'], c['y'], c['x']))


def all_candidate_components(classes):
    """Keep recent and older candidate categories separate during grouping."""
    classes = np.asarray(classes)
    recent = [{**item, 'class_id': 5} for item in candidate_components(classes)]
    older = [{**item, 'class_id': 6} for item in candidate_components(np.where(classes == 6, 5, 0))]
    return recent + older


def georeference_candidates(components, bounds, shape, to_lonlat):
    """Convert image-centred components to WGS84 using the supplied transformer."""
    left, bottom, right, top = bounds
    height, width = shape
    if width <= 0 or height <= 0 or not (left < right and bottom < top):
        raise ValueError('invalid projected grid')
    result = []
    for item in components:
        east = left + item['x'] / width * (right - left)
        north = top - item['y'] / height * (top - bottom)
        lon, lat = to_lonlat(east, north)
        result.append({**item, 'lat': round(lat, 6), 'lon': round(lon, 6)})
    return result
