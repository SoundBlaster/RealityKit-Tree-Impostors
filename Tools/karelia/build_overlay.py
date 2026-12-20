"""Create an inspectable overlay without modifying the satellite or class data."""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    args = parser.parse_args()
    classes = np.asarray(Image.open(args.dataset / 'landcover.png'))
    with Image.open(args.dataset / 'satellite.png') as source:
        rgb = np.asarray(source.convert('RGB')).copy()
    if classes.shape != rgb.shape[:2]:
        raise ValueError('landcover and satellite dimensions differ')
    overlay = args.dataset / 'candidate-overlay.png'
    display = args.dataset / 'satellite-display.png'
    raw_classes = args.dataset / 'landcover.u8'
    stats = args.dataset / 'landcover-counts.json'
    if any(path.exists() for path in (overlay, display, raw_classes, stats)):
        raise FileExistsError('overlay output already exists')
    classes.astype(np.uint8).tofile(raw_classes)
    # Presentation only: source imagery and spectral inputs remain unchanged.
    rgb = np.rint(np.power(rgb.astype(np.float32) / 255, .7) * 255).clip(0, 255).astype(np.uint8)
    Image.fromarray(rgb).save(display, optimize=True)
    candidates = classes == 5
    rgb[candidates] = (rgb[candidates].astype(np.float32) * .55 + np.array([255, 76, 15]) * .45).astype(np.uint8)
    older = classes == 6
    rgb[older] = (rgb[older].astype(np.float32) * .55 + np.array([255, 205, 40]) * .45).astype(np.uint8)
    Image.fromarray(rgb).save(overlay, optimize=True)
    values, counts = np.unique(classes, return_counts=True)
    stats.write_text(json.dumps({str(int(v)): int(c) for v, c in zip(values, counts)}, indent=2) + '\n')
    print('OVERLAY COMPLETE', overlay, 'candidate pixels', int(candidates.sum()))


if __name__ == '__main__':
    main()
