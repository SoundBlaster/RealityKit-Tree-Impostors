# Satoyama impostor reference

A user supplied a post by KANA (@KanaWorks_AI) describing a Godot satoyama
scene. The account reports 103,453 trees and compares a single billboard with
eight silhouette strips. Its reported 51.4 ms versus 33.7 ms and transparent
pixel counts are the author's measurements, not results reproduced here.
Different engines, assets, cameras and hardware make direct comparisons invalid.
No source code or original measurements were available for this comparison.

The post says its conifers use CC0 fir assets from Poly Haven as stand-ins for
Japanese cedar. [Fir Tree 01](https://polyhaven.com/a/fir_tree_01) is one
possible research fixture, but we have not verified that it is the tree in the
post. Review the asset and [Poly Haven's license](https://polyhaven.com/license)
before incorporating it; no asset is added by this note.

| Technique in the supplied post | Current experiment | Possible follow-up |
| --- | --- | --- |
| 12×12 hemisphere views, 4× supersampling | 8×8, with a 512-pixel-per-view research bake | Compare view count and supersampling with matched atlas memory and camera paths. |
| Three-view barycentric blend, reject inconsistent views | Three-view blend; optional focused weights | Measure temporal ghosting and test rejection without introducing angular popping. |
| Depth march with coarse mip then binary refinement | Experimental one- or two-sample depth reprojection | Treat ray marching as a separate quality and GPU-cost experiment, not as an established improvement. |
| Eight silhouette strips with optimized height boundaries and cross-view bounds | Eight equal-height horizontal bands, with per-view bounds and selected-view union | Compare optimized boundaries against current bands, including perspective and conservative coverage. |
| Separate tightly fitted shadow impostor | No shadow reconstruction | Investigate only if the target scene needs and can measure shadows. |
| Card placed at the tree's front | Camera-facing card centered at the tree | Test perspective overlap and popping before adopting a different placement. |

The author's pivot and camera setup are not specified in enough detail to
infer the cause of this project's trunk drift. That drift was traced separately
to the imported fixture's crown-centered origin; see
[the ground pivot diagnosis](rich-tree-fixture.md#ground-pivot-diagnosis).
Compare variants on the same scene, viewport, device and camera path, after
shader compilation, while actually rendering. Record GPU frame time, visual
quality, memory and overdraw where supported. CPU update cadence alone is not
a GPU benchmark.
