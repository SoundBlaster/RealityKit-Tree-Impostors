# RealityKit Tree Impostors

An independent technical demo of octahedral tree impostors for Apple RealityKit.
It bakes multiple views of a low-poly cypress into an atlas and uses a Metal
`CustomMaterial` to select and blend three views per tree. The sample compares
that representation with the original instanced 3D mesh. It is a research
prototype, not a production-ready LOD system.

The separate **KareliaMac** and **KareliaIOS** schemes are an experimental
geographic viewer for a 100 × 100 km area in Karelia. They combine open
satellite imagery, a surface-elevation model and a preliminary forest-change
overlay. At the rocky shore, **К берегу** opens a 2 × 2 km ArcticDEM inset.
Toggle **Рельеф 2 м** to compare it with the regional 200 m grid at the same
viewpoint. In the summer layer, **Берег 10 м** switches the shoreline and nearby rocks between the regional mask and the August Sentinel-2 estimate. See [data, dates and accuracy limits](docs/karelia.md): highlighted
areas are candidates, not verified clearcuts.

## 200,000 trees in RealityKit

In a dense forest stress test on an **Apple M4 Pro**, the GPU impostor
prototype rendered **200,000 trees** with median scene-update intervals of
**25.03 / 25.02 ms** across two runs. At 100,000 trees, the corresponding
intervals were **10.45 / 10.51 ms**, versus **57.31 / 56.87 ms** for the
instanced source models.

These are historical Debug measurements from the Zeusus pilot, before the
current transparency fix, at a 1100×630-point window with scale 2. Update
intervals are not GPU timings or guaranteed presented-frame intervals; source
and impostor appearance differ. A separate visible 200,000-tree probe reported
about **39 FPS** in RealityKit's diagnostic overlay, with another viewer briefly
present during warmup. See [benchmark notes](docs/benchmarks.md) for conditions,
limitations, and reproduction commands. iPhone performance has not been measured.

![Source cypress on the left, three-view GPU impostor on the right](docs/demo-comparison.jpg)

The general technique is inspired by the public [octahedral impostor tutorial](https://kvyverse.com/octahedral-tree-impostors).
This implementation and its sample assets are independent; it does not contain
code or art from that tutorial, GTA, or Rockstar Games. Similarity to publicly
discussed techniques is not evidence of their internal implementation.

## Run

1. Open `RealityKitTreeImpostors.xcodeproj` in Xcode with an SDK for macOS 26
   and iOS 26 or newer.
2. Select **TreeImpostorMac** and **My Mac**, then run. The demo was tested on
   macOS 27 with Xcode 27.1.
3. Use **Source forest** and **GPU forest** to switch the same 400-tree scene
   between the 90-triangle source and 16-triangle impostor. **Rotate view**
   and **Slow orbit** move the camera. **Compare** returns to the close-up;
   **GPU blend** switches the right-hand tree to the three-view GPU shader.

**Landscape** generates a 420×420-unit hilly terrain and plants 50,000 GPU
impostors, split into spatial batches. Use **Closer**, **Farther**, **Overview**,
**Ground view**, **Rotate view**, and **Slow orbit** to inspect the scene. Use
**1 billboard / 8 strips** to switch geometry without changing the camera,
terrain, or tree placements. **Loop flight** flies a continuous 70-second
figure-eight over the terrain; press **Stop flight** to return to manual views.
The landscape is a rendering demo, not a terrain LOD or benchmark. For repeatable
variants pass `--landscape --landscape-count 50000 --landscape-seed 42` as
launch arguments (the count is limited to 200,000). Use `--single-billboard` to
render each tree as one fitted rectangle instead of eight strips; both variants
use the same atlas, surface shader, placement, and spatial chunks. For an
instrumented comparison, use `--benchmark-landscape --landscape-preset
ground` (or `overview`) and add `--single-billboard` for the rectangle. The
reported SceneEvents.Update intervals include display synchronization and are
not direct GPU timings or guaranteed presented-frame intervals. Use
`--benchmark-flight --warmup 8 --duration 70` to measure one complete moving
camera route; optional Metal HUD logs can be analyzed with
`Tools/analyze_flight_hud.py`. See [benchmark notes](docs/benchmarks.md) for
measurement conditions and limitations.

For an optional mixed-species landscape with pre-baked sunlight and approximate
static ground shadows, see [the lit landscape setup](docs/lit-landscape.md).
This separate scene uses a larger extent and is not comparable to the benchmark.

The **TreeImpostorIOS** target contains a separate touch-controlled iOS 26+
probe; select three or 400 trees and drag to rotate. A Debug build has been
installed and launched on a physical iPhone Air; visual comparison and
performance measurements on iPhone remain outstanding.
Device signing requires your own development team in Xcode. The checked-in
project was generated from `project.yml` with XcodeGen; XcodeGen is only needed
to regenerate it after changing the project definition.

## How it works

1. `Tools/bake.py` captures 64 views over the upper hemisphere in Blender.
   The checked-in `Resources/atlas.png` is an 8×8 atlas of 256×256 views.
2. `Tools/build_metadata.py` packs per-view roots and eight silhouette-strip
   bounds into a small lossless texture.
3. `Sources/Shared/Impostor.metal` selects neighboring frames, adjusts the
   eight strips, and alpha-blends three samples. RealityKit instances share one
   mesh and material; camera data is updated on the CPU and view selection is
   performed per instance on the GPU.

The source mesh and baked example are included, so running the demo does not
require Blender, another checkout, or asset generation. They originated in the
author's Zeusus project; only the single cypress and its texture are included.

## Tests and baking

The geometry, metadata and bundled-resource checks need Python 3 only:

```sh
make test
```

To regenerate the atlas, use Blender 5.2 with its bundled Python/NumPy and
choose an output directory outside the checkout. This step renders 64 frames:

```sh
blender -b --factory-startup --python-exit-code 1 --python Tools/bake.py -- \
  --kit Resources --out /path/to/output --grid 8 --size 256
PYTHONDONTWRITEBYTECODE=1 python3 Tools/build_metadata.py /path/to/output
```

`Tools/verify_bake.py`, `verify_gpu_bounds.py`, and `analyze_transitions.py`
run inside Blender on that output. The shader and metadata layout are currently
specialized for an 8×8 atlas and eight strips; the shader derives tile size
from the texture. The bundled atlas uses 256-pixel tiles; the optional complex
tree experiment also checks 512-pixel tiles.

An optional macOS depth-reprojection research mode and its validation results
are described in [the experiment notes](docs/depth-reprojection.md). It is
disabled by default because its visual benefit and performance cost are not
yet favourable in the tested dense scene.

The separate [complex CC0 tree fixture](docs/rich-tree-fixture.md) can be
downloaded and baked to investigate a more intricate canopy without adding its
large source mesh to this repository.
An optional [fir fixture](docs/fir-tree-fixture.md) provides a high-detail
conifer and its separate needle opacity map for further experiments.
The [satoyama reference notes](docs/satoyama-reference.md) compare techniques
from a user-supplied Godot experiment with this implementation.

## Performance and limitations

The macOS demo accepts `--benchmark source|gpu --count N --layout fixed-area`
for a fixed-footprint density stress; see [benchmark notes](docs/benchmarks.md)
for commands and measurements. Both modes use `MeshInstancesComponent` and
identical placements. The dense overlap test is intentionally unlike a normal
game map. Update intervals are not direct GPU timings or presented-frame
counts, and a count of submitted triangles does not prove a correct image.

The atlas is unlit; the shader does not reconstruct depth, normals, dynamic
lighting or shadows. It can show blur and ghosting. Atlas gutters, mip-safe
padding, arbitrary instance rotation/scale, orthographic selection and LOD
transitions are not verified. The GPU shader discards fragments below its alpha
cutoff and writes depth for the remaining card fragments. A macOS diagnostic
checks that a later-drawn object is visible through the cutout but occluded by
the tree; see [depth and transparency checks](docs/depth-occlusion.md). This is
the depth of the camera-facing card, not reconstructed per-pixel tree depth.
The change has not been visually validated on iPhone. At extreme loads the
source scene disappeared in one configuration despite reported submitted
triangles. The prototype has not been integrated into a game or
performance-tested on an iPhone.

## License

The code and included cypress example assets are provided under the [MIT License](LICENSE).
