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

The glTF bake places the authored ground pivot at world X/Y zero and the lowest
bounds on Z=0. The capture orbit is centered on this pivot, not the center of
an asymmetric crown; the capture radius still encloses the whole bounding box.
If the authored origin is not the desired trunk pivot, pass the same
`--pivot-xy X Y` (imported Blender world coordinates) to both bake and reference
export. Their source color is emitted unlit, matching the existing cypress bake
approach. For a directly connected JPEG alpha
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

The screenshots and measurements in the following two subsections were made
before the ground-pivot correction; they illustrate the earlier fixture and
are not evidence of the corrected anchor.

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

### Higher resolution and forest diagnostics

A second bake used 512×512 pixels per view, so its complete 8×8 atlas is
4096×4096 rather than 2048×2048. All 64 frames passed the color and depth-mask
checks, and the GPU strip-bounds check covered a 17×17 direction grid. This
quadruples the number of atlas pixels; actual GPU memory depends on the loaded
texture formats and mip allocation and has not been measured.

The optional `--nearest-view` mode uses one nearest angular sample rather than
blending three. In the observed close-up, it shows some branches more distinctly
but still differs substantially from the source; a nearest sample can pop when
the selected view changes. Static screenshots do not establish the extent of
that temporal artifact. At steps 0, 6, 7, 10 and 14, the rough dark-pixel IoU
against the reference was respectively 0.5713, 0.6431, 0.5574, 0.6061 and
0.6779 (three-view blend, 256-pixel baseline: 0.5979, 0.6598, 0.5741, 0.6175,
0.6983). This proxy is sensitive to the different fine-leaf coverage and does
not measure perceived sharpness. [Example nearest-view capture](rich-tree/nearest-512-step-0.png).

The GPU forest no longer depends on the source USD hierarchy: the observed
macOS [GPU forest](rich-tree/gpu-forest-step-0.png) contains 400 impostors.
The earlier instanced high-detail source produced a blank image even though the
snapshot operation completed. The current [source forest](rich-tree/source-forest-step-0.png)
uses 16 recursive source clones to preserve the imported hierarchy and
materials. The counts, camera framing and submission methods differ, so these
screenshots are not a performance comparison. The model is still unsuitable
for an unqualified 400-instance high-detail preview.

### Ground pivot diagnosis

The initial fixture centered the crown bounds around the origin. Measuring the
median X/Y coordinates of the lowest 3 cm of the `tree_small_02_trunk` material
showed its base 0.786 m from that origin. With the authored pivot (0, 0), the
same fixture-specific measurement is 0.0129 m from the origin, within the
0.03 m check tolerance. The source tree is about 4.56 m tall. The check is a
measurement of a modeled trunk cross-section, not a universal rule for choosing
pivots in arbitrary imported trees. Reproduce it with:

```sh
blender -b --factory-startup --python-exit-code 1 -P Tools/verify_ground_pivot.py -- \
  --gltf "$FIXTURE/tree_small_02_1k.gltf" --material tree_small_02_trunk
```

Existing pre-correction baked atlases and USDZ files must be regenerated as a
pair; this change does not modify the source model or the bundled cypress.

The regenerated 512-pixel fixture exposed a separate high-elevation clipping
case in the fixed-height strip plane. The GPU geometry now expands its vertical
range to conservatively include the selected atlas tiles. With the corrected
fixture, the CPU model of the shader checked 11,601,953 covered pixels over a
17×17 direction grid and mesh extents over a 129×129 grid. The bundled cypress
metadata was also checked over a 129×129 grid for those mesh extents. These are
sampled mathematical checks, not proof for every possible imported asset or a
performance measurement. A larger conservative RealityKit mesh bound may
reduce culling efficiency; its effect has not been benchmarked.

### Orbit transition experiment

`--focused-view` squares and renormalizes the three blend weights. This
emphasizes the dominant view while keeping the weights continuous across
triangle boundaries. It is an experimental compromise: alpha cutouts, view
blending and atlas resolution can still produce artifacts, and temporal
stability is not guaranteed for every camera path. `--nearest-view` remains a
diagnostic for the abrupt one-view method.

One controlled test captured 16 frames with `--snapshot-dense`,
`--snapshot-angle-start 0.845` and `--snapshot-angle-step 0.001`, crossing an
observed nearest-view selection boundary. On that adjacent-frame pair, dark-mask
symmetric difference divided by union was 0.4559 for nearest and 0.0150 for
focused. The proxy also includes camera motion, rasterization, and alpha cutoff;
it is not a perceptual rating or a guarantee for other viewpoints. The
comparison uses `Tools/analyze_orbit_transition.py`; see
[an example focused capture](rich-tree/focused-512-transition.png).

### Canopy density experiment

When views of sparse foliage are blended, different leaves from adjacent
frames can survive the same hard alpha cutoff. The canopy then appears denser
between samples, even though the blend weights change continuously. The macOS
demo offers these opt-in diagnostics for the corrected 512-pixel fixture:

```sh
"$APP" --fixture-dir "$FIXTURE/bake" --fixture-reference "$FIXTURE/reference.usdz" \
  --focused-view --opacity-threshold 0.4
"$APP" --fixture-dir "$FIXTURE/bake" --fixture-reference "$FIXTURE/reference.usdz" \
  --focused-view --alpha-dither
"$APP" --fixture-dir "$FIXTURE/bake" --fixture-reference "$FIXTURE/reference.usdz" \
  --focused-view --alpha-blend
```

The last two experiments require `--focused-view` and do not support depth
reprojection. Dither uses a card-local spatial pattern to approximate partial
coverage; alpha blend writes partial opacity and retains depth writes. These
are diagnostics, not accepted default rendering modes.

On macOS Debug, 16 equally spaced views of the fixture were compared against
the source at matched camera poses. The dark-mask coverage ratio averaged
1.209 at cutoff 0.25, 1.071 at 0.4 and 0.972 at 0.5. These ratios depend on
different source/imported materials, background and threshold: equal pixel
counts do not establish matching silhouettes or perceptual quality. Mean mask
IoU decreased from 0.598 at 0.25 to 0.587 at 0.4 and 0.573 at 0.5.

On a separate 16-frame section of an orbit (start 0.845 rad, step 0.001 rad),
the mean adjacent-frame dark-mask XOR/union was 0.0146 at cutoff 0.25, 0.0206
at 0.4, and 0.0192 at 0.5; the worst pair for 0.4 reached 0.0437. The dither
experiment reached 0.1296 on average and showed stippling; alpha blending
averaged 0.0225 and looked translucent and blurred at close range. This proxy
mixes camera motion and rasterization and is especially sensitive to partial
opacity. A five-view GPU forest snapshot confirmed that trees were visible
with alpha blending, but does not establish correct transparency ordering.
No experiment was promoted to the default, and GPU cost was not measured.
Reproduce area comparisons using `Tools/analyze_canopy_coverage.py`.
