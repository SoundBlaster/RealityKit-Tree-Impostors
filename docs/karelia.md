# Karelia satellite landscape research pilot

The pilot area is a 100,000 × 100,000 m square centred at **63.631949° N,
33.997222° E**, calculated in UTM zone 36N (EPSG:32636). A square in a
projected CRS is intentional: longitude and latitude degrees do not have the
same physical length. The generated manifest records the actual bounds.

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
The overview mesh samples the DEM every 800 m; procedural fir trees use the same
mesh surface for their roots. The renderer samples eligible forest cover across
the camera's region, including the complete dataset at overview scale, rather
than restricting trees to one fixed kilometre. It caps each sampling plan at
120,000 candidate positions and increases spacing as the view expands. At wide
scales, the satellite texture represents the forest between sampled trees; this
is not a complete inventory or a measurement of forest density. Sampling is
anchored to the world grid, but a scale change can replace the sample set.
To reduce 50 m raster stair-steps, a deterministic per-tree threshold feathers
forest cover inward from class boundaries using interpolated nearby cells.
Trees remain excluded from non-forest classes, including water and possible
forest-loss cells. This visual approximation does not change the raster, area
legend, satellite imagery, or the accuracy of the source boundaries.
