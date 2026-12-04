"""Reclassify saved analysis inputs into a new dataset without re-downloading."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil

import numpy as np
from PIL import Image
from landcover import classify


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('out', type=Path)
    args = parser.parse_args()
    if args.out.exists() and any(args.out.iterdir()):
        raise FileExistsError(args.out)
    args.out.mkdir(parents=True, exist_ok=True)
    for name in ('satellite.png', 'elevation.f32', 'analysis-indices.npz', 'recent-display.png', 'recent-sources.json'):
        shutil.copy2(args.source / name, args.out / name)
    with np.load(args.out / 'analysis-indices.npz') as inputs:
        classes = classify(inputs['worldcover'], inputs['previous_ndvi'], inputs['current_ndvi'], inputs['clear'])
    Image.fromarray(classes).save(args.out / 'landcover.png', optimize=True)
    manifest = json.loads((args.source / 'manifest.json').read_text())
    manifest['labels']['5'] = 'possible loss 2025-2026'
    manifest['labels']['6'] = 'historical tree cover, open appearance 2026'
    manifest['sha256']['landcover.png'] = hashlib.sha256((args.out / 'landcover.png').read_bytes()).hexdigest()
    manifest['analysis_indices_sha256'] = hashlib.sha256((args.out / 'analysis-indices.npz').read_bytes()).hexdigest()
    (args.out / 'manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print('RECLASSIFY COMPLETE', args.out, flush=True)


if __name__ == '__main__':
    main()
