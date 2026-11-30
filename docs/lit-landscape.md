# Mixed landscape with baked light

This optional macOS scene combines two external CC0 Poly Haven fixtures:
[Fir Tree 01](fir-tree-fixture.md) and [Tree Small 02](rich-tree-fixture.md).
Their source files are downloaded separately, verified by the existing fixture
scripts, and are not distributed in this repository. The landscape plants a
deterministic mixture of 80% fir and 20% broadleaf. `--landscape-extent` changes
the terrain size independently of tree count; the default remains 420 units.

The optional `--bake-lighting` mode preserves glTF PBR colors and renders each
view with a fixed sun and sky fill in Blender. It captures some self-shadowing,
but the atlas is not dynamically relit in RealityKit. `--ground-shadows` creates
a fixed, soft per-tree approximation in a terrain texture; it does not trace
actual tree silhouettes, react to moving lights, or constitute a shadow map.
These options are an appearance experiment and do not change the default bake
or benchmark scene. They have their own loading, memory and GPU costs.
An earlier live flythrough showed broad bright bands on clearings; a rougher
ground material greatly reduced them in a fixed phase-55 capture. Full-orbit
visual quality has not been established. Some tree roots show dark flat
artifacts with or without ground shadows.

First prepare the two fixtures and the fir reference USDZ as described in the
linked fixture notes. Then create separate lit atlases; paths must point outside
the checkout. The Metal switch requires a compatible Blender Cycles device and
is optional if using the CPU.

```sh
FIR=/path/to/fir-tree-01
BROADLEAF=/path/to/tree-small-02
blender -b --factory-startup --python-exit-code 1 -P Tools/bake.py -- \
  --gltf "$FIR/fir_tree_01_a_24pct.gltf" --object fir_tree_01_a_LOD0 \
  --alpha-mask fir_tree_01_twig "$FIR/textures/fir_tree_01_twig_alpha_1k.png" \
  --out "$FIR/lit-sun-512" --grid 8 --size 512 --bake-lighting --samples 8 --cycles-metal
python3 Tools/build_metadata.py "$FIR/lit-sun-512"
blender -b --factory-startup --python-exit-code 1 -P Tools/bake.py -- \
  --gltf "$BROADLEAF/tree_small_02_1k.gltf" --out "$BROADLEAF/lit-sun-512" \
  --grid 8 --size 512 --bake-lighting --samples 8 --cycles-metal
python3 Tools/build_metadata.py "$BROADLEAF/lit-sun-512"

"$APP" --fixture-dir "$FIR/lit-sun-512" --fixture-reference "$FIR/fir-reference.usdz" \
  --secondary-fixture-dir "$BROADLEAF/lit-sun-512" --landscape \
  --landscape-count 100000 --landscape-extent 1200 --ground-shadows --focused-view
```

Use the existing 1 billboard / 8 strips and camera controls in this scene. The
previous [100k and 200k measurements](benchmarks.md) use one unlit species on
the smaller 420-unit terrain; they cannot be attributed to the mixed scene.
