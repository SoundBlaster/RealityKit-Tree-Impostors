"""Colour the existing categorical land-cover raster for an explicit map layer."""
import argparse
from pathlib import Path
import numpy as np
from PIL import Image

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('dataset', type=Path)
args = parser.parse_args()
path = args.dataset / 'cover-map.png'
if path.exists():
    raise FileExistsError(path)
classes = np.asarray(Image.open(args.dataset / 'landcover.png'))
if classes.max() > 6:
    raise ValueError('unexpected land-cover class')
palette = np.array([[90, 90, 90], [48, 119, 170], [43, 110, 59],
                    [135, 105, 153], [184, 165, 105], [244, 93, 30], [240, 194, 39]], dtype=np.uint8)
Image.fromarray(palette[classes]).save(path, optimize=True)
print('COVER MAP COMPLETE', path)
