# Depth and transparency checks

The GPU surface shader applies its alpha threshold and discards uncovered
fragments, while its material writes depth. This allows the remaining card
fragments to occlude objects drawn afterwards without writing rectangular depth
over the empty parts of the card. The shader still represents a tree as a
camera-facing surface: it does not reconstruct the depth of its leaves.

## Reproduce on macOS

Build `TreeImpostorMac` and set `APP` to the executable inside that app bundle.
Choose an output directory outside the checkout; the process writes PNGs and
exits after the captures. A timeout returns an error if a snapshot is unavailable.

```sh
APP=/path/to/TreeImpostorMac.app/Contents/MacOS/TreeImpostorMac
OUT=/path/to/empty-output-directory
"$APP" --forest-snapshots "$OUT/forest" --snapshot-mode gpu
"$APP" --forest-snapshots "$OUT/depth-on" --snapshot-mode occlusion --snapshot-step 0
"$APP" --forest-snapshots "$OUT/depth-off" --snapshot-mode occlusion --snapshot-step 0 --snapshot-no-depth-writes
```

The forest captures five fixed camera angles. The occlusion fixture draws a
foreground tree before a contrasting panel behind it. With depth writes on,
the tree covers the panel and the panel remains visible around its silhouette;
with depth writes off, the later-drawn panel covers the tree. Inspect both
images: a successful process exit alone does not validate rendering. Optional
`--occlusion-hide-panel` and `--occlusion-panel-first` provide controls.

## Observed

On an Apple M4 Pro Mac, a Debug build produced the expected A/B occlusion
images and five GPU forest snapshots, including the angle that previously showed
rectangular gaps. This is visual evidence for those poses on that Mac, not a
guarantee for every camera direction, object arrangement, OS, or GPU. The
change compiled for generic iOS; it has not been visually checked on iPhone or
benchmarked since enabling depth writes and fragment discard.
