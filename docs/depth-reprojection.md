# Experimental depth reprojection

This macOS-only research mode bakes an extra 16-bit depth atlas and uses it to
estimate where to sample each neighboring view before blending. It shifts atlas
sampling coordinates; it does not write reconstructed per-pixel tree depth.
The existing three-view shader remains the default. The experiment has not been
visually validated on iPhone, and its source and impostor lighting differ.

This is an independent implementation of view reprojection inspired in part by
[SliceImpostor](https://gitlab.com/andreadoria1/SliceImpostor) (reviewed at
revision `3864ebd89a3785de2ac3ae5369300d4eba0516c8`). No source code or assets
from that project are included. Each sampled frame can fall back to the baseline
mapping when its depth sample is outside the tile or has insufficient alpha;
this can itself cause transitions. Conservative strip bounds, near-vertical
views, temporal stability, and runtime texture residency need further work.

## Reproduce

To regenerate the atlas into an output directory outside the checkout:

```sh
blender -b --factory-startup --python-exit-code 1 --python Tools/bake.py -- \
  --kit Resources --out /path/to/bake --grid 8 --size 256 --depth
blender -b --factory-startup --python-exit-code 1 -P Tools/verify_depth_bake.py -- /path/to/bake
```

The checker verifies dimensions, per-tile alpha coverage and depth variation;
it does not validate the geometric correctness of every depth pixel. The
checked-in bake's 64 tiles had a minimum per-tile coverage IoU of 0.994 against
the color bake. Its manifest matched the existing color atlas manifest.

Build `TreeImpostorMac` and set `APP` to its executable. To capture the same
five camera poses and inspect the baseline and two-iteration candidate:

```sh
"$APP" --forest-snapshots /path/to/reference --snapshot-mode reference
"$APP" --forest-snapshots /path/to/baseline --snapshot-mode detail --snapshot-isolate-gpu
"$APP" --forest-snapshots /path/to/candidate --snapshot-mode detail --snapshot-isolate-gpu --depth-reprojection
blender -b --python-exit-code 1 -P Tools/compare_silhouettes.py -- \
  --reference /path/to/reference --baseline /path/to/baseline --candidate /path/to/candidate
```

Add `--depth-fast` alongside `--depth-reprojection` for one depth sample per
view instead of two. The dark-pixel silhouette IoU is a coarse proxy affected
by lighting, threshold, and pose; it does not measure ghosting or overall
visual quality. Capture and inspect the images as well.

For a separate synthetic performance run, use the documented benchmark options
with `--benchmark gpu` and add `--depth-reprojection`, optionally with
`--depth-fast`. A separate `--benchmark-snapshot /path/to/image.png` can check
whether the scene rendered, but the snapshot perturbs that run's timing.

## Exploratory results

On one Apple M4 Pro Mac (24 GB, macOS 27, Debug, 1100×630 points at scale 2),
sequential single runs used a fixed 47.5×47.5-unit area, five seconds of warmup
and ten seconds of measurement. These are median `SceneEvents.Update` intervals
including display synchronization, not GPU time or guaranteed presented frames.
The fast mode was measured in a later build of the same experiment. These are
not repeated or controlled hardware benchmarks. [Raw results and build
hashes](depth-reprojection-results.json) preserve the individual records.

| Configured instances | Baseline | One depth sample | Two depth samples |
| ---: | ---: | ---: | ---: |
| 20,000 | 8.33 ms | 14.97 ms | 20.18 ms |
| 100,000 | 17.04 ms | 97.00 ms | 129.10 ms |

Separate snapshot-bearing diagnostic runs showed rendered content at 100,000
for baseline and one-sample modes, but the extremely dense scene appears nearly solid, so these images
do not establish individual tree visibility. Five isolated-tree views had
dark-pixel silhouette IoU differences from baseline between approximately
-0.003 and +0.001 for either reprojection mode; this proxy showed no meaningful
silhouette gain, but cannot establish whether motion ghosting improves. Avoid
generalizing these numbers to a real map, iPhone, or another GPU.
