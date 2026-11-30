# Complex tree fixture

The optional **Tree Small 02** fixture by Rico Cilliers is from
[Poly Haven](https://polyhaven.com/a/tree_small_02), under
[CC0 1.0](https://creativecommons.org/publicdomain/zero/1.0/). The model and
its textures are not bundled with this repository. The pinned glTF 1K download
has 2,062,487 triangles and is a high-detail research reference, not a mobile
forest asset or a game-ready LOD. The original cypress remains the default.

`Tools/tree_small_02_source.json` records URLs, file sizes and SHA-256 hashes.
The fetcher checks every file and refuses to overwrite an existing file that
does not match the pinned content. Choose an output directory outside the
checkout; the downloaded binary mesh alone is around 95 MB.

```sh
FIXTURE=/path/to/tree-small-02
python3 Tools/fetch_tree_fixture.py --out "$FIXTURE"
blender -b --factory-startup --python-exit-code 1 -P Tools/bake.py -- \
  --gltf "$FIXTURE/tree_small_02_1k.gltf" --out "$FIXTURE/bake" \
  --grid 8 --size 256 --depth
python3 Tools/build_metadata.py "$FIXTURE/bake"
blender -b --factory-startup --python-exit-code 1 -P Tools/export_gltf_reference.py -- \
  --gltf "$FIXTURE/tree_small_02_1k.gltf" --out "$FIXTURE/reference.usdz"
blender -b --python-exit-code 1 -P Tools/verify_bake.py -- "$FIXTURE/bake"
blender -b --python-exit-code 1 -P Tools/verify_depth_bake.py -- "$FIXTURE/bake"
```

The glTF bake centers the source's world-space bounding box horizontally and
places its minimum Z on the ground. Its source color is emitted unlit, matching
the existing cypress bake approach. The reference USDZ goes through the same
normalization and material preparation. For a directly connected JPEG alpha
output, which is constant because JPEG has no alpha channel, the exporter uses
opaque alpha instead. This is needed for the imported leaves to remain visible
in the tested RealityKit renderer; it does not replace actual alpha textures.

The macOS app can load these files outside its bundle. Use the same build,
fixture, camera steps and snapshot settings in all three modes:

```sh
"$APP" --fixture-dir "$FIXTURE/bake" --fixture-reference "$FIXTURE/reference.usdz" \
  --forest-snapshots /path/to/reference --snapshot-mode reference
"$APP" --fixture-dir "$FIXTURE/bake" --fixture-reference "$FIXTURE/reference.usdz" \
  --forest-snapshots /path/to/baseline --snapshot-mode detail --snapshot-isolate-gpu
"$APP" --fixture-dir "$FIXTURE/bake" --fixture-reference "$FIXTURE/reference.usdz" \
  --forest-snapshots /path/to/depth --snapshot-mode detail --snapshot-isolate-gpu --depth-reprojection
```

## Observed macOS experiment

On an Apple M4 Pro with macOS 27 and the Debug macOS target, the 64-view bake
passed color-atlas verification and the depth coverage check (minimum mask IoU
1.0 at alpha > 0.5). The exported source, baseline and two-sample depth modes
were each captured at steps 0, 6, 7, 10 and 14. The source's very fine leaves
look visibly sparser than the baked image at this scale; the importer fix above
was checked on these captures. For step 0: [source](rich-tree/reference-step-0.png),
[baseline](rich-tree/baseline-step-0.png), [depth](rich-tree/depth-step-0.png).

The dark-pixel proxy at threshold 0.68 gave baseline/depth IoU respectively:
0.5979/0.5995, 0.6598/0.6605, 0.5741/0.5755, 0.6175/0.6175, and 0.6983/0.6986.
No consistent substantial improvement is established at these five poses.
The source and impostor have different fine-leaf coverage and material paths,
so these values must not be interpreted as exact physical silhouette accuracy.

The snapshots are a visual experiment, not proof of temporal stability or
production performance. If comparing silhouettes numerically, the existing
`Tools/compare_silhouettes.py` is a coarse dark-pixel proxy affected by lighting
and background; inspect the images and do not treat it as a ghosting metric.
No benchmark of this fixture or physical iPhone validation was performed.
