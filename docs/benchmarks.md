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
