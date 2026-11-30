# Dense forest stress test

This is a synthetic stress test, not a prediction for a specific game or
iPhone. Trees are intentionally packed into a fixed 47.5×47.5-unit square,
creating heavy overlap. Both variants use the same camera and placements,
with up to 16,384 instances in each `MeshInstancesComponent`. The source is
a 90-triangle PBR mesh; the impostor is a 16-triangle unlit card with a
three-view GPU shader. The lighting, alpha, geometry and appearance differ.

## Reproduce

Run the executable from the macOS app bundle after building it, replacing the
path below with the actual build product:

```sh
APP=/path/to/TreeImpostorMac.app/Contents/MacOS/TreeImpostorMac
"$APP" --benchmark source --layout fixed-area --count 40000 --warmup 5 --duration 10
"$APP" --benchmark gpu --layout fixed-area --count 40000 --warmup 5 --duration 10
```

`--count` accepts 1–1,000,000, `--warmup` and `--duration` accept 5–60
seconds, and `--batch-size` accepts 1–65,536. `--statistics` shows RealityKit's
diagnostic overlay. The executable prints one `BENCHMARK_JSON` object; use
sequential runs and verify the scene is actually visible. These are
`SceneEvents.Update` intervals with display synchronization, not GPU execution
times or guaranteed presented-frame intervals. The camera makes a small pulse
to keep requesting updates, not an orbit.

## Observed on one Mac

On an Apple M4 Pro Mac with 24 GB RAM and macOS 27.0, a 1100×630-point window at
scale 2 was measured in Debug. Two runs per mode used five seconds of warmup
and ten seconds of samples. Values below are median **update intervals** in
milliseconds; a lower number is not by itself a GPU-time measurement.
These are historical results from the Zeusus pilot checkout, not a rerun of
this standalone repository's binary. [Individual records](benchmark-results.json)
include the measured Swift/Metal library hashes and mark the invalid run.
They also predate the GPU card alpha-cutoff, fragment-discard and depth-write
changes; the performance impact of those changes has not been measured.

| Configured trees | Source | GPU impostor |
| ---: | ---: | ---: |
| 20,000 | 13.21 / 12.89 | 8.33 / 8.33 |
| 25,000 | 15.99 / 16.11 | 8.33 / 8.33 |
| 30,000 | 17.06 / 17.17 | — |
| 40,000 | 24.80 / 24.79 | 8.33 / 8.33 |
| 60,000 | 33.57 / 33.59 | 8.33 / 8.33 |
| 100,000 | 57.31 / 56.87 | 10.45 / 10.51 |
| 125,000 | — | 16.17 / 16.00 |
| 150,000 | — | 17.15 / 17.09 |
| 200,000 | invalid: scene disappeared | 25.03 / 25.02 |

Using a 16.67 ms **median** interval as a rough threshold brackets the source
between 25k–30k and the impostor between 125k–150k in this particular scene.
That does not guarantee steady 60 FPS: p95 was about 19.7 ms at 25k source and
19.0–19.3 ms at 125k impostors. The 8.33 ms medians are near the display
refresh cap. iOS and actual GPU durations have not been measured.

In separate diagnostic-overlay observations, 100,000 source models were visible
at about 16.7 FPS with about 9 million triangles submitted, and 100,000
impostors at about 80 FPS with 1.6 million triangles. Both reported nine draw
calls. These are single observations with the statistics overlay enabled, not
the repeated runs in the table. At 200,000 source trees the scene went blank
despite the overlay reporting submitted geometry; the cause is unknown and
that source result is excluded. A visible 200,000-impostor probe reported
about 39 FPS, but another viewer was briefly present during its warmup.

## Landscape: one rectangle versus eight strips (30 November 2026)

The procedural landscape uses the same terrain, fixed seed, 64 spatial chunks,
focused view selection, surface shader, opacity threshold and Poly Haven fir
fixture in both variants. The single-rectangle geometry encloses the union of
strip bounds; the strip variant uses eight fitted rectangles. Each view was
measured serially in an unminimized 1100×590-point window at scale 2 on the
Apple M4 Pro, macOS 27.0, Debug build, after 8 s warmup and for 15 s. A very
small identical camera pulse kept the scene active. Ground and overview are the
same presets as the interactive demo. The 200k case packs four times as many
instances into the same 420×420-unit area and is a stress case.

The table records each run; slash-separated values are individual runs, not
averages. Cadence is the number of `SceneEvents.Update` samples divided by the
measurement duration. These are neither GPU times nor guaranteed presented
FPS; display sync, frame pacing, shader compilation and other system workload
can affect them.

| Configured trees and view | Geometry | Median interval, ms | p95 interval, ms | Updates/s |
| --- | --- | --- | --- | --- |
| 50k ground | single | 8.33 / 8.33 | 11.34 / 9.84 | 114.5 / 119.7 |
| 50k ground | eight strips | 8.33 / 8.33 | 9.65 / 9.39 | 119.7 / 119.9 |
| 50k overview | single | 8.33 / 8.51 / 8.33 | 9.89 / 17.98 / 17.79 | 119.6 / 95.9 / 101.2 |
| 50k overview | eight strips | 8.33 / 8.33 / 11.74 | 10.17 / 9.49 / 23.16 | 119.0 / 118.5 / 73.8 |
| 200k ground stress | single | 15.03 / 22.66 | 21.28 / 32.32 | 68.4 / 45.5 |
| 200k ground stress | eight strips | 14.25 / 21.30 | 21.55 / 28.98 | 70.8 / 48.5 |

Both 50k ground medians hit approximately the 120 Hz display interval. The
200k strip medians were lower in both runs, but the large drift across runs
and variability in the overview measurements prevent a reliable general
speedup claim. The cause of the drift was not measured. GPU time and overdraw
counters are needed to attribute it or compare the techniques independently of
frame pacing. A visual check of same-angle ground snapshots showed no obvious
clipping, and RGB PSNR was 51–53 dB; this is not proof of identical motion at
all angles.

[Raw records](landscape-comparison-results.json) preserve all 14 runs,
including the slow runs and measured binary/library hashes. The old logger
erroneously labeled landscape chunks as batchSize 16384; actual chunks had
variable sizes, and the logger was corrected after collecting these records.
To reproduce, use the fixture documented in [the fir notes](fir-tree-fixture.md)
and run `--benchmark-landscape --focused-view --landscape-preset ground`
with and without `--single-billboard`. Set `--landscape-count 200000` for the
stress case, and use `--warmup 8 --duration 15`. Repeat in alternating order;
do not minimize the window or run the variants concurrently.

## Moving camera: full-route comparison (30 November 2026)

The same 50k fir landscape was tested with one rectangle and eight strips, on a
70-second terrain-following route with a phase reset after eight seconds of
warmup. Four serial runs used ABBA order (strips, single, single, strips), with
RealityKit statistics and the Metal Performance HUD both enabled. The window
was 1100×590 points at scale 2, on an Apple M4 Pro with macOS 27.0, Debug.
Thermal-state raw values were 0 at both ends of every run. Per-10-second
RealityKit intervals and the exact command-buffer hashes are in the [records](flight-comparison-results.json).

| Order | Geometry | Scene updates/s | Scene interval p95 | HUD FPS | Mean HUD GPU time | Estimated HUD coverage |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 | eight strips | 118.6 | 9.48 ms | 119.75 | 5.716 ms | 78.3% |
| 2 | single | 85.8 | 31.24 ms | 119.75 | 6.170 ms | 37.9% |
| 3 | single | 119.6 | 9.14 ms | 119.67 | 5.975 ms | 98.3% |
| 4 | eight strips | 119.4 | 9.52 ms | 119.47 | 5.789 ms | 98.4% |

The slow single run was not reproduced by the next run. Its cause was not
established. `SceneEvents.Update` cadence is not guaranteed displayed FPS;
the Metal HUD data describes presented-frame intervals and GPU command-buffer
time only for logged frames. The HUD log has gaps in the first two runs: the
low-coverage FPS and GPU figures are **partial samples**, not full-route
averages, and cannot explain the slow scene updates. In the two near-complete
HUD samples both variants were display-limited around 120 FPS; strips averaged
0.186 ms less GPU time. With one near-complete sample per variant, this is an
observation rather than a reliable speedup claim or an overdraw measurement.

HUD logs were collected with `MTL_HUD_ENABLED=1 MTL_HUD_LOG_ENABLED=1` and
summarized with `Tools/analyze_flight_hud.py`. To avoid including warmup or
post-measurement frames, the analyzer discards the first and last HUD batches
inside the measurement markers. Coverage is estimated as the sum of retained
present intervals divided by the measured duration. Small disagreements in
consecutive HUD frame counters are reported instead of silently deduplicated;
missing frames are not imputed. The complete logs remain on the test machine,
and their SHA-256 hashes are included in the records. The incomplete attempt
stopped at the user's request before this series is excluded.

To reproduce, use the external fir fixture documented in [the fir notes](fir-tree-fixture.md),
set the two HUD environment variables above, and run the app with
`--benchmark-flight --focused-view --statistics --warmup 8 --duration 70`.
Add `--single-billboard` for the rectangle. Run serially in ABBA order and keep
the window visible; the executable prints measurement markers and a
`BENCHMARK_JSON` object. [Apple's Metal HUD documentation](https://developer.apple.com/documentation/xcode/monitoring-your-metal-apps-graphics-performance)
describes its logged frame intervals and GPU time.

## Moving camera: 100k and 200k scaling (30 November 2026)

The same fir fixture and 70-second flight were tested at 100,000 and 200,000
configured trees. For each count, four serial runs used ABBA order (strips,
single, single, strips), after eight seconds warmup, with scene and camera
reset to the same seed and route phase. The extent stayed 420×420 units, so
200k means twice the 100k density; this is an intentionally crowded stress
case. RealityKit statistics and the Metal HUD were enabled in the visible
1100×590-point window (scale 2), on the Apple M4 Pro, macOS 27.0, Debug.
Thermal-state raw value was 0 at both ends of each run.

| Count | Geometry | HUD FPS, two runs | Mean GPU time, ms | HUD coverage |
| ---: | --- | --- | --- | --- |
| 100k | single | 100.35 / 100.43 | 10.24 / 10.30 | 96.96% / 96.86% |
| 100k | eight strips | 105.00 / 104.63 | 9.74 / 9.34 | 97.85% / 97.55% |
| 200k | single | 69.21 / 69.20 | 17.15 / 17.09 | 97.84% / 97.80% |
| 200k | eight strips | 72.64 / 72.84 | 15.84 / 15.90 | 97.52% / 97.47% |

The user observed a billboard slowdown in flight. In these runs the observation
is repeatable: strips show approximately 4–5 more presented frames per second
on average. For the 100k route's first 10 seconds, single-card scene-update
cadence was 93.5 / 93.9 per second versus 106.9 / 104.5 for strips; these are
not displayed FPS. At 200k, the 50–60 second interval was the slowest in both
single runs (59.7 / 59.8 scene updates/s versus 63.8 / 63.6 for strips).
These phase-bin measurements locate slower intervals; they do not establish why
those intervals are slower.

HUD GPU time is whole-frame command-buffer time, not a per-pass overdraw or
fragment invocation counter. The timings support an advantage for strips on
this particular Mac, route and dense fir fixture; they do not independently
prove the cause or predict iPhone performance. Coverage uses the same
conservative edge-batch exclusion described above; small HUD frame-counter
inconsistencies are retained as warnings in the [records](flight-scaling-results.json).
The full unaltered logs remain external on TB5, with SHA-256 hashes in the
records. Route-specific 10-second bins are also included.

Separate static snapshots at 15 s and 55 s used the same 200k single-card
scene, seed and route. At 55 s foliage visually covers almost the entire
viewport, while at 15 s more ground and individual trunks remain visible.
This observation is consistent with a larger amount of overlapping foliage
at the slower part of the route; a GPU counter or frame capture is still
needed to attribute the cost specifically to overdraw. Snapshot hashes are
recorded alongside the benchmarks; the image files remain on TB5.
