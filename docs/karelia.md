# Karelia satellite landscape research pilot

The pilot area is a 100,000 × 100,000 m square centred at **63.631949° N,
33.997222° E**, calculated in UTM zone 36N (EPSG:32636). A square in a
projected CRS is intentional: longitude and latitude degrees do not have the
same physical length. The generated manifest records the actual bounds.

## Free camera

Choose **К берегу** to start above the lakeshore, or **К деревьям** for a low
forest view. Drag on the scene to look around. Hold **W / ↑** to fly along the
view direction, including pitch. **S / ↓** flies back along the same axis.
**A / ←** and **D / →** strafe horizontally. **Q / E** lower and raise the
camera vertically. Hold **Shift** for 4× speed. Travel speed scales with height
above ground and the camera stays at least 1.7 m above the active terrain mesh.

Double-click a point on the map on macOS, or tap it once on iOS, to fly towards it.
The camera centers the selected ground or lake surface and approaches within
60 m, closer for short hops. Duration grows with travel distance up to 2 s.
Select another point to redirect the flight, or take over with drag or flight
controls. Selecting the sky keeps the current camera and route.

Keyboard movement and drag input follow the RealityKit frame callback. A drag
can span multiple display updates when pointer events arrive more slowly. The
camera consumes the exact reported displacement over at most one input
interval (capped at 1/45 s), subject to the display cadence. Turning in place reuses resident
tree tiles and the existing camera-position uniforms. During movement and
mouse or touch look, the summer lake holds the nearest baked wave frame for
each active band. Reflections still respond to the viewing angle. The wave
clock resumes after 0.2 s at rest. A tap starts preparing the destination's
tree instances as soon as the flight begins. Selecting another point cancels
that preparation. During free flight, the local tree page can be displayed
as soon as it is ready. Ground details, distant tiles and shadows use a separate
worker. While travelling, the renderer reuses the previous world-aligned shadow
mask within its footprint.

On iPhone or iPad, hold a point on the terrain for a third of a second to fly
straight towards it at the current viewing angle. Keep holding to get closer.
Lift your finger to stop immediately. Drag with one finger to look. Slide two fingers together to
strafe or change altitude. Spread them to fly forward along the view direction,
or pinch them together to fly back. The initial motion selects pan or zoom until a finger lifts. **Карта** opens the map controls,
including **Обзор** to return to the full map.

## Roads and settlements

Choose **Поселения → Сегежа**, **Надвоицы** or a village to move to its mapped location.
On the satellite layers, distant views show major roads and settlement symbols. At ground level
road ribbons follow the mapped centrelines at illustrative widths. Their meshes are split at DEM triangle edges and streamed in 2 km chunks near the camera. Asphalt is dark
grey, dirt and gravel have warm wheel tracks, other mapped hard surfaces are light grey, and
unknown surfaces are grey-beige. Tunnels, proposed roads, footpaths and area geometries are
excluded. Water crossings follow the mapped line at terrain elevation. Bridge decks and
interchanges have no separate vertical geometry.

The offline Geofabrik extract dated 2026-12-01 contains 4,019 eligible OSM ways intersecting
the regional square. Of these, 591 are tagged asphalt, 1,135 have a recognised unpaved
surface, 9 have other recognised hard surfaces and 2,284 have unspecified or unclassified
surfaces. The 43 named places are mapped OSM nodes. The 7,719 schematic buildings are
oriented rectangles derived from closed building ways. Dimensions and sites follow their
footprints; colours, roofs and window patterns are illustrative. Storeys use mapped values
where available. The source is incomplete, particularly for remote settlements. Buildings and
roads suppress procedural vegetation locally without changing the land-cover statistics.

The derived database is distributed under ODbL 1.0. The four data files and their source
are listed in [OSM-LICENSE.txt](../Resources/Karelia/OSM-LICENSE.txt).
[© OpenStreetMap contributors](https://www.openstreetmap.org/copyright).

To regenerate, install Python packages `osmium`, `shapely`, `pyproj` and `Pillow`. Use a
Geofabrik OSM PBF containing the entire region and the existing UTM manifest.

```sh
python Tools/karelia/build_transport.py northwestern-fed-district-261201.osm.pbf Resources/Karelia \
  --source https://download.geofabrik.de/russia/northwestern-fed-district/northwestern-fed-district-261201.osm.pbf
```

## Evidence and limits

- Copernicus Sentinel-2 L2A scenes from 28 August 2026 (with 29 August S2A
  scenes filling missing swath coverage) are paired with 12 September 2025.
  The tool stores every source scene, date, URL and tile-level cloud metadata;
  cloud percentage for a whole tile does not prove that the area itself is clear.
- A separate recent visual mosaic prefers 6 November 2026 (91.82% of the
  sampled area), falls back to 22 October (3.44%), then to the August composite
  (4.74%). The fallback creates visible seasonal seams, and some cloud remains
  in the August portion. `recent-sources.json` records the scene URLs and
  selection counts. The recent layer is not the input to the NDVI comparison.
- Sentinel-2 bands are acquired at 10 m and 20 m, but the demo output is
  resampled; its `pixel_size_m` records the actual output resolution. At 100 m
  per output cell, an individual cell covers one hectare and smaller clearings
  may disappear. Trees in the renderer are procedural illustrations, not
  observed individual trees.
- ESA WorldCover v200 is a **2021** land-cover estimate, used to identify a
  historical tree-cover baseline, water and herbaceous wetland. It does not
  establish current forest or reliably distinguish every bog from grassland.
- Copernicus DEM GLO-30 is a digital **surface** model, not bare-earth terrain;
  its values may include vegetation and structures. The pilot samples it on a
  200 m grid. Lake surface flattening and bathymetry are not inferred.
- The change detector is a deliberately simple research heuristic: a 2021
  tree-cover cell with valid observations on both dates, NDVI ≥ 0.55 before,
  NDVI ≤ 0.40 after, and a drop ≥ 0.20 is labelled a **possible forest-loss
  candidate**. Drought, seasonal changes, shadows, clouds, classification errors
  and other causes may create false positives; regrowth and small clearings can
  create false negatives. Candidates are not verified logging, dates of harvest,
  or evidence of legality or illegality. Visual and independent ground-truth
  validation are required before using them as an inventory.
- Historical tree-cover cells with current NDVI ≤ 0.40 are shown in yellow
  even without a recent loss flag; they are not automatically planted with
  trees. This may indicate older clearings or classification/season errors.
  The current dataset contains 349 recent candidate groups (809 cells) and
  3,170 older-baseline groups (4,976 cells) at 50 × 50 m, not verified clearcuts.
- The app groups touching candidate pixels for navigation and reports the
  projected pixel-centroid transformed to WGS84. The displayed coordinate is
  approximate; the approximate highlighted area is a count of 50 m cells, not
  a surveyed parcel boundary.
- The coverage legend counts the actual raster cells and divides by all cells
  in the projected 100 × 100 km square, including unknown cells. Its seven
  classes are mutually exclusive; the two change categories are not counted
  again as forest. Two decimal places prevent small categories rounding to zero;
  they do not imply that the classification or area is that accurate.

## Sources and attribution

### Forest structure research sources

- [Meta / WRI CHMv2](https://registry.opendata.aws/dataforgood-fb-forestsv2/)
  ([method and limitations](https://www.nature.com/articles/s41597-026-07882-0)):
  modeled canopy height in approximately meter-resolution cloud-optimized
  GeoTIFFs, CC BY 4.0; acquisition dates differ by location. The 2026 release is
  not a 2026 measurement. For the pilot centre, source metadata reports
  2018-07-29. Sparse and cloudy data, shadows, slope, and model errors limit
  local accuracy. Satellite-predicted height is not an inventory of trunks.
- [GLC_FCS10](https://zenodo.org/records/14729665): 2023 global 10 m broad
  land-cover classes including coniferous, broadleaf, mixed forest and shrub;
  CC BY 4.0. Classification errors and historical changes apply. This is a
  possible future vegetation-type source, not currently used for species.
- [Copernicus CGLS-LC100](https://developers.google.com/earth-engine/datasets/catalog/COPERNICUS_Landcover_100m_Proba-V-C3_Global):
  global 2015–2019 100 m tree-cover fraction and broad forest classes, free and
  open. Percent canopy cover is not the number of individual trees.
- [ForestPaths tree genus map](https://zenodo.org/records/13341104): 2020,
  early access, 10 m classes including spruce, pine and larch, CC BY 4.0. Its
  tile grid did not include the pilot centre in our 2026-12-02 check; coverage
  elsewhere in the 100 km area has not been verified. Not used in this demo.
- [ETH global canopy height 2020](https://www.nature.com/articles/s41559-023-02206-6):
  Sentinel-2-derived modeled 10 m canopy height, CC BY 4.0; an alternative
  historical baseline, not direct measurements of individual trees.

Meta/WRI CHMv2 tiles intersecting the pilot bounding rectangle were checked for
availability on 2026-12-02 (49 HTTP 200 responses); this does not establish
validity of every pixel. One 128×128 pixel window at the centre was read. The
dataset's projected pixel spacing is about 1.19 m in EPSG:3857; the approximate
ground spacing at the pilot latitude is 0.53 m. This is sampling, not a claim
that individual crowns or heights are known to that accuracy.

- [Sentinel-2 COG registry](https://registry.opendata.aws/sentinel-2-l2a-cogs/),
  accessed via Earth Search STAC. Contains modified Copernicus Sentinel data
  (2025, 2026).
- [ESA WorldCover data and licence](https://esa-worldcover.org/en/data-access):
  © ESA WorldCover project 2021 / Contains modified Copernicus Sentinel data
  (2021) processed by ESA WorldCover consortium. CC BY 4.0.
- [Copernicus DEM licence](https://documentation.dataspace.copernicus.eu/APIs/SentinelHub/Data/DEM/resources/license/License-COPDEM-30.pdf):
  produced using Copernicus WorldDEM-30 © DLR e.V. 2010-2014 and © Airbus
  Defence and Space GmbH 2014-2018 provided under COPERNICUS by the European
  Union and ESA; all rights reserved. The organisations in charge of the
  Copernicus programme by law or by delegation do not incur any liability for
  any use of the Copernicus WorldDEM-30. The demo is not endorsed by them.

The imagery in the user's map screenshots is a visual reference; this pipeline
does not extract Yandex imagery from those screenshots.
The visualised fir is [Fir Tree 01](https://polyhaven.com/a/fir_tree_01),
Rico Cilliers / Poly Haven, CC0; its size and procedural positions are invented
for the illustration and are not individually detected trees.

## Preparation

Use Python with numpy, rasterio, pyproj and Pillow. Choose a new output directory
on a suitable data volume; the program refuses to overwrite a nonempty one.
The 50 m default makes a 2000 × 2000 output grid; 100 m is a quicker pilot.

```sh
python Tools/karelia/build_dataset.py --out /path/to/new/karelia --pixel-size 100
python Tools/karelia/build_overlay.py /path/to/new/karelia
python Tools/karelia/build_cover_map.py /path/to/new/karelia
python Tools/karelia/build_candidates.py /path/to/new/karelia
python Tools/karelia/build_fresh_layer.py /path/to/new/karelia
python Tools/karelia/verify_dataset.py /path/to/new/karelia
```

Inputs are read as bounded COG windows with overviews. `satellite.png` preserves
the source true-colour rendition; `satellite-display.png` is gamma-adjusted for
viewing. `candidate-overlay.png` adds a coloured visualisation to that adjusted
image; neither is used as the spectral input. `landcover.png` and
`landcover.u8` hold class IDs; `elevation.f32` holds little-endian float32
heights north-to-south. The renderer must preserve unknown cells and label the
estimated changes, imagery dates, source and resolution.
`analysis-indices.npz` preserves the input NDVI arrays, mask and 2021 classes in
the external generated dataset; it is not required in the app bundle.
The `KareliaMac` and `KareliaIOS` Xcode schemes use the same bundled dataset.
The regional terrain mesh uses the stored 200 m DEM sampling grid. The shoreline
pilot below replaces part of that mesh at close range. Procedural trees, rocks,
ground details, shadows and the camera sample the active triangular surface.
Within 32 m the fir uses a shared procedural mesh with a tapered trunk, radial
branches and two-sided needle sprays textured from the CC0 Fir Tree 01 twig
sheet. It shares each stem's location and scale with the atlas. Between 32 m
and 50 m a complementary screen-space mask switches to the billboard.
At local flight scales the billboard uses eight fitted strips and blends
three views from the atlas. When the camera is below the crown centre the
strips stay vertical and sample the horizon at the observer's azimuth.
Above the crown centre the facing direction follows the camera elevation.
The atlas contains no views from underneath the branches.
At ground level, a stable per-tree threshold and a screen-space dither gradually
thin the stand across 390–540 m. For this density transition the vertical
separation counts at half its length, so the full stand remains visible longer
under an ascending camera. One 4 m site in each 12 m cell can continue as a
single quad with one atlas sample. One of every eight middle-range sites can
continue to the horizon. The middle band fades out by 2.2 km and the outer
band by 7.2 km of eye-to-tree distance. Both levels reuse
the original tree's coordinates, elevation, height and width. **Дальний лес**
switches the two extended bands on or off for a same-camera comparison.

The renderer streams 960 m tiles nearest first, in batches of up to four,
with a 256 m preload margin. It retains overlapping buffers during movement.
Distant trees remain visible below the camera until the detailed page covering
their roots has been installed. Tile residency is anchored to the eye, so a
turn in place leaves it unchanged. The regional overview independently samples
up to 120,000 candidate sites. The photographic layers also use the mapped
forest cover to shade distant stands while individual tree pages stream in.
This shading fades into the satellite image as the map is reduced on screen.
The procedural trees use the forest mask and historical canopy-density proxy.
The map legend and area statistics use the original raster.

Along a mapped forest/clearing boundary, a fixed pattern of thickets and
gaps spans up to 24 m on either side. The forest side contains groups of
smaller firs among mature trees of varying height and crown width. Shrubs
follow the same patches onto the clearing and become sparse toward its
interior. Tree sizes and undergrowth are illustrative.

At close range the normal imagery layers receive an illustrative generated moss
and forest-floor texture, and a bounded, world-anchored scatter adds grass,
shrubs and stones on terrestrial classes. Stumps appear only on the two
possible-change/open classes; they are fictional decoration and do not verify
tree felling or any individual feature. Details are hidden on the diagnostic
change and land-cover layers, and disappear at wide scales. These additions do
not alter the classification, terrain data or reported percentages. No source
here maps individual rock outcrops, boulders, shrubs or stumps.
`ground-moss.png`, `ground-grass-cutout.png` and `ground-shrub-cutout.png`
were generated for this demo;
`ground-stone.jpg` is reused from the owner's procedural Zeusus terrain kit.

The close ground shader samples the same moss tile twice, at roughly 8.3 m
and 12.3 m per repeat on different axes. A smoothly interpolated offset on
a 23 m grid shifts the samples and varies their blend weight. All three
scales use map coordinates so the pattern stays fixed during a flyover.
The overview samples the satellite image directly.

On the two imagery layers, **Тени** switches local canopy shadows on or off.
The demo takes the alpha silhouette from the existing fir atlas view nearest
the baked sun, anchors it at each rendered trunk and adjusts the footprint for
tree size and local DEM slope. A 1024 × 1024 transmittance mask covers a
768 m square around the camera target. The ground shader fades its border and
blends back to the satellite image as the camera retreats. Turning the camera
at a fixed location reuses the same mask. This is illustrative fixed lighting
on the ground; it does not reconstruct illumination at the time of acquisition.

### Summer lake surface

The summer imagery layer renders wind waves on water classified in the bundled
50 m grid. The material combines three periodic bands with peak wavelengths of
14.5 m, 2.8 m and 0.56 m. The offline NumPy bake uses seeded directional
spectra and deep-water dispersion to reconstruct the slopes and heights over
64 frames per band. The one-pixel wrapped borders and looping harmonics let
Metal interpolate across tile and frame boundaries. It filters bands by their
projected pixel size and fades back to the source photograph at overview scale.

The shader uses wave normals for a sky gradient, Fresnel reflection and a sun
highlight aligned with the fir lighting. The shoreline mask comes from land
cover. Surface relief is optical, and water depth, actual wind and lake ice
are unknown. The November composite and the two thematic layers retain their
own presentation. The bake can be reproduced with
`python Tools/karelia/bake_lake.py Resources/Karelia/lake-waves.png`.

The three-band approach was inspired by Directed Ocean (MIT). Its WebGPU
solver evaluates FFT waves at runtime. Karelia uses an independently written,
precomputed atlas, shared by its macOS and iOS targets.
[Directed Ocean at the reviewed revision](https://github.com/directed-games/directed-ocean/tree/d667dafa296478fa00912642ff32e2e1ddb115b9)

For this pilot `canopy-density.u8` is aligned with the 50 m land-cover grid.
It stores a proxy for the share of canopy at least 3 m high: four-by-four
samples per cell from historical CHMv2, using GDAL nearest-neighbour sampling
and available overviews. Values 0–100 are percentages of valid samples, 255 is
missing; cells with less than 75% valid samples are missing. This is not an
exact aggregation of all original pixels, a tree count, or current measured
canopy cover. A deterministic thinning probability of `0.15 + 0.85 × cover`
guides tree placement in cells already classified as forest; the 15% floor
allows possible regrowth after older imagery. Missing canopy cells retain the
previous density. At close range the candidate grid uses 4 m rather than 8 m,
still subject to the global sampling budget. Raster values are interpolated
for rendering; current water and possible loss classes remain excluded.

Rebuild the density separately on the data volume, then install both output
files into `Resources/Karelia` and run `verify_dataset.py`:

```sh
python Tools/karelia/build_canopy_density.py Resources/Karelia --out /path/to/new/density
```

The JSON companion records source, sample settings, tile keys, geospatial
alignment, missing-data fraction and the byte raster's SHA-256. The copied data
is derived from Meta and World Resources Institute CHMv2, CC BY 4.0, based on
Vantor imagery; attribution and provenance remain in the demo.

### Rocky shores and summer bogs

The close view places low shelves, rounded boulders and cobbles along the
half-coverage contour of the lake mask. The local mask gradient provides the
shore direction. Placement uses metre-scale world coordinates, so revisiting
a location restores the same rocks. Wider shelves follow the shore, with some
rock submerged on the water side. Wetland and unknown shores are excluded.
The 50 m raster locates the approximate shore. The type, size and position of
each rock are illustrative. Mapped herbaceous wetlands have grassy interiors
and low shrub patches along forest edges. A separate summer wetland mask
blends olive sedge and moss tones into the satellite surface at close range.

Three CC0 scans supply the geometry and diffuse maps. Coast Land Rocks 02 is by
Rob Tuytel and Rico Cilliers. Boulder 01 is by Rico Cilliers. The low slab
uses Namaqualand Boulder 05 by Jenelle van Heerden and Dario Barresi.
The desktop and mobile targets share the same instanced meshes. The slab
uses 720 triangles, the grouped rock formation 1,600 and individual stones 250.
[Coast Land Rocks 02](https://polyhaven.com/a/coast_land_rocks_02) ·
[Boulder 01](https://polyhaven.com/a/boulder_01) ·
[Namaqualand Boulder 05](https://polyhaven.com/a/namaqualand_boulder_05) ·
[Poly Haven asset license](https://polyhaven.com/license)

To rebuild the meshes, unpack each Poly Haven 1K glTF and its companion files,
then run the converter in background Blender. Copy the corresponding diffuse
JPEG to the resource folder as `shore-slab.jpg`, `shore-outcrop.jpg` or
`shore-boulder.jpg`
(1,024 px long edge).

```sh
blender -b --python-exit-code 1 -P Tools/karelia/prepare_shore_scan.py -- \
  /path/to/coast_land_rocks_02.gltf Resources/Karelia/shore-outcrop.usdc 1600
blender -b --python-exit-code 1 -P Tools/karelia/prepare_shore_scan.py -- \
  /path/to/boulder_01.gltf Resources/Karelia/shore-boulder.usdc 250
blender -b --python-exit-code 1 -P Tools/karelia/prepare_shore_scan.py -- \
  /path/to/namaqualand_boulder_05.gltf Resources/Karelia/shore-slab.usdc 720
```

## Shoreline topography pilot

**К берегу** opens the summer shore at 63.93437° N, 34.45746° E. Switch
**Рельеф 2 м** on and off to compare the same horizontal camera position,
azimuth and zoom. The camera height follows the active surface. The elevation
readout reports the grid spacing at the point the camera is looking at.

The inset covers 2 × 2 km in UTM zone 36N. It contains 1,001 × 1,001 height
samples at 2 m spacing. At close range, 25 tiles replace the corresponding
10 × 10 cells in the regional mesh. A 100 m transition around the perimeter
brings the inset onto the regional surface. The tallest and lowest vertices
of the bundled inset differ by 36.6 m. Regional imagery and land-cover masks have 50 m pixels.
The summer inset also has a local shoreline and colour image, described below. Individual rocks and their positions are illustrative.

The optical stereo mosaic is a digital surface model. The importer subtracts
the local EGM2008 geoid undulation (15.65–15.68 m) to match the Copernicus
vertical datum. In forest cells it attenuates crown peaks toward a smoothed local 25th
percentile within a 30 m radius. It retains at least 35% of each positive
deviation from this lower surface to preserve rounded hilltops. Terrain below the canopy is an approximation. The regional build
also recovered 113 missing height samples from the original Copernicus tiles.
These inland nodes previously contained zeros; their source elevations range
from 62.5 to 176.2 m.

- Porter et al. (2023), *ArcticDEM, Version 4.1*, Polar Geospatial Center.
  The app redistributes a reprojected, filtered and edge-blended subset of
  mosaic tile 35_69_2_1 under CC BY 4.0. Accessed 2026-12-02.
  [Dataset and citation](https://doi.org/10.7910/DVN/3VDC4W) ·
  [PGC product guide and licensing](https://www.pgc.umn.edu/guides/stereo-derived-elevation-models/pgc-dem-products-arcticdem-rema-and-earthdem/)
- The vertical conversion uses the NGA EGM2008 2.5 arc-minute grid distributed
  by PROJ. [Geoid grid](https://cdn.proj.org/us_nga_egm08_25.tif)
- Neuenschwander et al. (2025), ICESat-2 ATL08 v7, provides independent
  laser profiles. On 2026-12-02 the NASA service returned 33 valid terrain
  estimates centred within the inset, from ground tracks 807 and 952 on
  February 5 and 14, 2026. We converted heights to EGM2008 and sampled each
  rendered mesh at the segment centres. Median absolute differences were
  **0.59 m for the regional grid** and **1.71 m for the inset**. These are
  100 m winter segments on two tracks, with different acquisition dates and
  spatial sampling from the optical mosaic. They provide a local cross-check.
  [ATL08 v7](https://doi.org/10.5067/ATLAS/ATL08.007) ·
  [NASA segment layer](https://gis.earthdata.nasa.gov/portal/rest/services/C3565574177-NSIDC_CPRD/beta_atl08_100m_land_segment_icesat2_v7/FeatureServer/0)

To rebuild, stage the four output files and copy them together into the bundled
dataset. The verifier checks both raster checksums, the common grid and datum,
and every sample along the four outer edges. The optional last command repeats
the independent profile comparison against the live NASA service.

```sh
python Tools/karelia/relief.py Resources/Karelia --out /path/to/staged/shore
cp /path/to/staged/shore/{manifest.json,elevation.f32,shore-relief.json,shore-elevation.f32} Resources/Karelia/
python Tools/karelia/verify_dataset.py Resources/Karelia
python Tools/karelia/check_shore_lidar.py Resources/Karelia
```

## Summer shoreline

At **К берегу**, toggle **Берег 10 м** on the summer layer to compare the same
viewpoint with the regional 50 m water mask. The shoreline switch is independent
of terrain resolution. Water shading, the local colour photograph, procedural
shore rocks, and wet/dry ground placement all switch together. The analytical
land-cover layer and its area legend continue to report the regional dataset.

The 2 × 2 km inset uses Sentinel-2B L2A tile 36VWR acquired on 28 August 2026.
The green (B03) and near-infrared (B08) bands and true-colour image have 10 m
spacing. All 40,000 source cells passed the clear-pixel mask (SCL classes 4, 5
and 6, with both bands and imagery present). The estimator uses the green–NIR
zero crossing. Near SCL water it also accepts locally dark NIR reflectance:
some dark lake water has more NIR than green. Clear interior lake and bank
samples yield a local NIR cutoff of 0.02961. [Scene record and assets](https://earth-search.aws.element84.com/v1/collections/sentinel-2-l2a/items/S2B_36VWR_20260828_0_L2A)
· [Copernicus Sentinel-2 documentation](https://documentation.dataspace.copernicus.eu/Data/SentinelMissions/Sentinel2.html).

The renderer samples a signed-distance-derived coverage mask on a 2 m display
grid. A deterministic perturbation in UTM metres combines noise with 8 m and
19 m spatial periods. Its amplitude is bounded by 1.25 m and tapers to zero
10 m from the estimated contour. This is illustrative subpixel variation.
Ground placement reads the same baked bytes as Metal. The image and mask
feather onto the regional layers over the outer 50 m of the inset. Cloudy or
invalid areas fall back to the regional data.

The new display contour encloses 33.15% water in this cropped square, compared
with 34.22% for the regional mask sampled at the same points. Different input
sources and grid spacings contribute to this difference. To rebuild with
NumPy, SciPy, Rasterio and Pillow, stage the outputs, copy all three and run
the package verifier.

```sh
python Tools/karelia/build_waterline.py Resources/Karelia --out /path/to/staged/waterline
cp /path/to/staged/waterline/{shore-water.json,shore-water.u8,shore-summer.png} Resources/Karelia/
python Tools/karelia/verify_dataset.py Resources/Karelia
```

### Northern taiga vegetation

The canopy mixes Scots pine, Norway spruce and downy birch. Each world cell
gets a stable illustrative species from its coordinates. The intended mix is
48% pine, 36% spruce and 16% birch across forest sites. These proportions
are an art choice. Satellite land cover and canopy density still determine
where trees may grow. Wetland shrubs use dwarf birch, other shrub patches
use common heather. Individual stems and shrub species are procedural.

Within 32 m the renderer uses instanced TreeGen meshes. Between 32 and 50 m
it blends into an eight-by-eight upper-hemisphere impostor per species. The
three atlases share one texture and conservative strip bounds computed from
the union of their alpha masks. Shrubs use separate side and overhead renders.

Assets were generated with ProcThreeTree 2.27.0 at revision
`1f01a078431417b9f16c0e23292354a81f133fa9`. Species and seeds are in
`Tools/karelia/bake_taiga.mjs`. To regenerate, use a prepared TreeGen lab
with the source in `source/`, its commit in `revision.txt` and Chrome installed. From the repository root run

```sh
npm install --prefix "$TREEGEN_LAB" --save-exact three@0.187.0 playwright-core@1.56.1 fflate@0.8.4 esbuild@0.28.2 lucide@1.90.0 @comfyorg/fbx-exporter-three@1.0.2
node Tools/karelia/bake_taiga.mjs "$TREEGEN_LAB" "$SCRATCH"
python3 Tools/karelia/pack_taiga.py "$SCRATCH" Resources/Karelia
python3 Tools/karelia/bake_stands.py
```

The packer uses Pillow, NumPy and Apple's usdcat. It normalizes each mesh to
unit height at its planting pivot, then the renderer applies the stand's
existing height and width variation.

### Shared forest rendering defaults

KareliaMac and KareliaIOS enable GridContract, directional canopy LOD and
the opaque horizon core without launch arguments. For comparisons,
`-KareliaDisableGridForest` restores instanced distant transforms and skips
both canopy passes. `-KareliaDisableCanopyLOD` keeps the grid and skips the
directional canopy and its core. `-KareliaDisableCanopyCore` skips only the core.

Local tree impostors use an opaque material with shader alpha rejection
and dithered transitions. A background worker orders transforms in 32 m
rings around the local page center, once per page. This approximates
front-to-back ordering for any heading without a per-frame sort.
The original tree list remains in generation order for shadows.

With GridContract, `-KareliaHorizonSites 2` (default) assigns two of eight
candidate locations in each 4 × 2 block to the horizon atlas (27 trees,
up to 7.2 km). The remaining locations use the middle atlas (6 trees,
up to 2.2 km). Values 1, 2, 4 and 8 select nested subsets before cover
filtering. Use 1 to match the legacy renderer's site selection. This
controls candidate density, not the number of visible trees. Grid quads
crop transparent margins on horizontal views. Run the stand baker to
validate the crop against regenerated atlases.

For the directional canopy impostor, each 24 m cell picks the
horizon stand with the largest height scale. The two low width bits encode
fade (0), isolated (1) or group representative (2) for horizon records only.
Middle stands and nonrepresentatives fade over 680–1400 m with world-stable
jitter. Dense representatives widen by up to 22% and use the existing
27-tree atlas. This experiment reduces raster work but still submits the
grid vertices. It does not build an occlusion buffer. Check sparse areas
where middle sites can outnumber eligible horizon sites.

The canopy core adds an opaque depth-writing draw on horizon tiles. It shares the grid mesh, record texture,
tree atlas and orientation with the alpha-tested layer. For each horizontal
view it draws a coplanar inner rectangle using the same colour without
discard. The normal layer still supplies edges and holes. Empty records,
nonhorizontal views, near-page distances and fading cards have no core.
The goal is hardware depth rejection of covered fragments. This still submits
all tiles and adds a draw per populated horizon tile.

After rebaking stands, run `python3 Tools/karelia/canopy_core.py`. It finds
a maximum-area solid rectangle within a central window per view across six
modelled alpha mip levels. The safety margin accounts for quantization, but
the offline box filter is an approximation of device-generated mipmaps.
`make karelia-check` verifies the checked-in Metal table against the atlas.

Each occupied site uses two adjacent RGBA8 linear texels in a 128-pixel-wide
texture. StandPosition stores unsigned tile-local X/Z in 1/64 m units, low
byte first. StandShape stores elevation in 1/32 m units biased by 512 m,
then width and height in 1/128 units. Height zero marks row padding.
Each quad encodes its record column and row in the integer parts of UV0
and its corner in the fractional parts. The geometry modifier reconstructs
the root relative to the tile entity, scale and view-facing quad. Meshes
are shared in eight-row buckets. The shader rejects excess rows before
reading the texture.

When changing the channel order regenerate Sources/Shared/StandRecords.h
with `MetalHeader.render([StandPosition.metalRecord, StandShape.metalRecord])`.
For a visual comparison, start each mode at the same map location, select
«К деревьям» and zoom out five times. Wait for the full tile set before
comparing coverage. Record bytes exclude reusable geometry, texture
allocation overhead and transient CPU data.
