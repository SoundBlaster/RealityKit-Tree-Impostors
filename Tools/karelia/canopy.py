"""Turn sampled historical canopy heights into a coarse visual density hint."""
import numpy as np


def coverage_percent(heights, samples=4, minimum_height=3, nodata=255):
    """Percent of valid sub-samples >= 3 m; 255 when too few are valid.

    This is a sampling-based canopy proxy, not a tree count or an exact
    fraction of the source's full-resolution pixels.
    """
    heights = np.asarray(heights, dtype=np.uint8)
    if heights.ndim != 2 or samples < 1 or any(s % samples for s in heights.shape):
        raise ValueError('height grid must be 2D and divisible by samples')
    h, w = heights.shape
    blocks = heights.reshape(h // samples, samples, w // samples, samples)
    valid = blocks != nodata
    count = valid.sum(axis=(1, 3))
    occupied = ((blocks >= minimum_height) & valid).sum(axis=(1, 3))
    out = np.full(count.shape, 255, dtype=np.uint8)
    enough = count >= (samples * samples * 3 + 3) // 4
    out[enough] = np.rint(100 * occupied[enough] / count[enough]).astype(np.uint8)
    return out
