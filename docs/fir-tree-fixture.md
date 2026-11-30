# Fir Tree 01 research fixture

[Fir Tree 01](https://polyhaven.com/a/fir_tree_01) is a CC0 model from Poly
Haven, modeled by Rico Cilliers with photography by Rob Tuytel. The user-supplied
satoyama post describes a Poly Haven fir, but does not identify this asset;
this is a candidate, not a verified match. Its source glTF has three tree
variants; the first contains 4,176,819 triangles. It is a high-detail bake
source, not a proposed real-time forest model.

The 1K glTF's twig color is JPEG and supplies no useful alpha. The source also
offers a separate 1K Twig Alpha PNG. This fixture explicitly connects that
grayscale map to the twig material when baking and exporting, so the spaces
between needles are transparent. Source files remain unmodified and are not
included in this repository. The binary mesh download is about 478 MB; all
downloaded files are checked against the SHA-256 manifest.

```sh
FIXTURE=/path/outside/checkout/fir-tree-01
python3 Tools/fetch_tree_fixture.py --manifest Tools/fir_tree_01_source.json --out "$FIXTURE"
python3 Tools/prepare_fir_fixture.py --fixture "$FIXTURE"
blender -b --factory-startup --python-exit-code 1 -P Tools/bake.py -- \
  --gltf "$FIXTURE/fir_tree_01_a_24pct.gltf" --object fir_tree_01_a_LOD0 \
  --alpha-mask fir_tree_01_twig "$FIXTURE/textures/fir_tree_01_twig_alpha_1k.png" \
  --out "$FIXTURE/bake-512" --grid 8 --size 512
python3 Tools/build_metadata.py "$FIXTURE/bake-512"
blender -b --factory-startup --python-exit-code 1 -P Tools/export_gltf_reference.py -- \
  --gltf "$FIXTURE/fir_tree_01_a_24pct.gltf" --object fir_tree_01_a_LOD0 \
  --alpha-mask fir_tree_01_twig "$FIXTURE/textures/fir_tree_01_twig_alpha_1k.png" \
  --out "$FIXTURE/fir-reference.usdz"
```

The prepared glTF selects tree A and uses a 0.24 uniform scale so its height
fits the lab's fixed camera; it is not the original physical size. Use the same
prepared file and mask for both the atlas and the reference. It is not a
12×12, ray-marched recreation of the post. Inspect alpha cutouts, two-sided
foliage, and root placement in RealityKit separately from Blender.

This high-detail source models its needles with geometry. For the reference
view, `--source-twig-opaque` changes its single transparent PBR material to
two-sided opaque while retaining its PBR colors. The option fails if the
loaded reference has anything other than one transparent PBR material; it is
intended for this known fixture, not arbitrary foliage. It does not change the
baked impostor or input USDZ.

```sh
"$APP" --fixture-dir "$FIXTURE/bake-512" --fixture-reference "$FIXTURE/fir-reference.usdz" \
  --focused-view --source-twig-opaque
```

## Observed macOS result

The 64-frame atlas passed the color bake check. A CPU model of the GPU strip
bounds checked 11,488,553 covered pixels on a 17×17 direction grid and mesh
extents on a 129×129 grid. Five focused GPU snapshots completed and showed
the green impostor. These are sampled checks, not a performance or iOS result.

The exported 4,176,819-triangle source reference initially loaded in RealityKit
with extremely sparse needles at the lab's camera distance. The USD
material binds the twig PNG's red channel to opacity. RealityKit reported the
corresponding PBR material as transparent with back-face culling and no opacity
threshold. Two-sided rendering, a cutoff, explicitly rebinding the grayscale
mask, a packed RGBA image, and adding diffuse color did not restore the canopy.
A solid diagnostic material revealed dense needle geometry; keeping the PBR
material and making it opaque restored the green canopy in the macOS reference
view. The opacity setting, rather than missing geometry, was the observed cause
for this model and camera. Five fixed reference and five comparison snapshots
at steps 0, 6, 7, 10, and 14 completed successfully; visible needle geometry
and green PBR shading were inspected, with no obvious opaque card rectangles
at those poses. The impostor still differs in density and silhouette. Source
and impostor use different rasterization paths; screenshots alone are not a
performance comparison, and neither the full orbit nor iOS was validated.
