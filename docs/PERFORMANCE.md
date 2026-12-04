# Performance

Frame time of the `stahl` scene on an Apple M2 (10-core GPU, no hardware ray
tracing: the BVH is traversed in software), at a 2560×1440 output. The goal
of the real-time tiers is 30 frames per second in the window, with headroom:
a GPU frame time under 33.3 ms on every camera, and under 28 ms most of the
time.

## How to measure

```sh
Scripts/benchmark.sh <label> [extra StahlHouse flags]
```

This renders the eight cameras (shulman, pool, interior, terrace, house,
aerial, grid, skyline) off-screen at 2560×1440 with the `high` preset, once
standing still and once moving (a slow dolly and turn). Each case gets 60
warm-up frames and 120 measured frames. It runs twice:

1. **Whole frame**: one command buffer per frame, as the window renders. This
   is the honest frame time.
2. **Per pass**: one command buffer per pass, so each pass gets a GPU time.
   Passes cannot overlap and each command buffer has a fixed cost, so the
   total is higher than the real frame time. Use it to see where time goes.

Results go to `bench/<label>/` (text, TSV, and the last frame of each case
as a PNG). Environment variables: `PRESET`, `WIDTH`, `HEIGHT`, `WARMUP`,
`FRAMES`, `CAMERAS`, `PERPASS`.

Other tools:

- `NIGHTFALL_ENCODER_TIMING=1` with `--bench`: GPU time of every encoder
  (each compute dispatch, each render pass split into vertex and fragment
  stages), measured with timestamp counters inside the single command
  buffer. The vertex-stage numbers overlap other work on a tile-based GPU,
  so trust them less; for render passes, turning the pass off with `--set`
  and measuring the whole frame is more reliable.
- `NIGHTFALL_BENCH_TRACE=1` with `--bench`: every frame's GPU time and render
  scale, to watch dynamic resolution.
- `--set name=0` switches a feature off (list in
  `Sources/StahlHouse/PostOptions.swift`). Turning one thing off and
  measuring the whole frame is how most of the costs below were found.
- In the window: `--flythrough` (a looping path through the scene) prints
  timing every 2 s; `--drawable 2560x1440` renders and presents at that size
  whatever the window size; `MTL_HUD_ENABLED=1` shows Apple's Metal overlay;
  `Shift+T` turns per-pass timing on.

## Results

Whole-frame GPU time per frame (mean, ms), 2560×1440 output, `high` preset,
M2. "Still" is the camera standing still, "moving" is a slow dolly and turn.
Raw tables: `bench/baseline/`, `bench/final/`, `bench/final-0.67/`,
`bench/final-0.5/` (not in git; run `Scripts/benchmark.sh` to make them).

| Camera | Before, 0.67 still / moving | After, 0.67 | After, 0.5 | After, defaults (dynamic) | Scale chosen |
|---|---|---|---|---|---|
| shulman | 74.9 / 74.5 | 45.2 / 46.0 | 31.5 / 32.1 | **26.9 / 25.9** | 0.42 / 0.40 |
| pool | 71.0 / 72.3 | 46.5 / 47.5 | 32.2 / 32.7 | **25.6 / 26.5** | 0.40 / 0.40 |
| interior | 67.5 / 64.9 | 46.6 / 42.3 | 32.1 / 29.6 | **25.6 / 23.9** | 0.40 / 0.42 |
| terrace | 55.5 / 54.0 | 35.7 / 35.2 | 25.8 / 25.5 | **24.6 / 26.9** | 0.47 / 0.47 |
| house | 48.5 / 49.7 | 33.8 / 34.7 | 24.8 / 25.5 | **25.9 / 27.3** | 0.52 / 0.52 |
| aerial | 34.6 / 34.5 | 25.0 / 25.0 | 19.2 / 19.3 | **24.8 / 25.4** | 0.67 / 0.67 |
| grid | 31.2 / 32.4 | 20.9 / 20.6 | 16.5 / 16.1 | **21.0 / 20.7** | 0.67 / 0.67 |
| skyline | 42.1 / 43.3 | 27.6 / 27.2 | 20.4 / 20.2 | **25.3 / 26.8** | 0.62 / 0.62 |
| worst | 74.9 | 47.5 | 32.7 | **27.3** | |

- At the same render scale (0.67) the frame is 30–40 % cheaper than before,
  with the same picture (see below).
- At 0.5 every camera is under 33.3 ms, but the heaviest three have almost
  no headroom (31.5–32.7 ms).
- With the defaults (dynamic resolution, target 28 ms) every camera stays
  under 28 ms: the heavy views settle at 0.40–0.47, the city views at
  0.62–0.67. Frame p95 is under 28.5 ms everywhere. The only spikes (85 ms
  on terrace moving, 64 ms on skyline moving) are the single frame after a
  scale change.
- CPU time to encode a frame is about 2–2.7 ms (it was 2.5–2.7 ms).

Per pass, shulman and pool still, before and after at the same scale 0.67
(per-pass timing, so totals are higher than the real frame):

| Pass | shulman before | shulman after | pool before | pool after |
|---|---|---|---|---|
| DeferredLighting | 16.3 | 10.4 | 13.4 | 8.3 |
| DiffuseGI | 18.2 | 8.9 | 18.5 | 8.8 |
| Reflection | 7.9 | 6.1 | 4.8 | 3.8 |
| GBuffer | 4.3 | 2.5 | 4.2 | 2.6 |
| VolumetricFog | 3.9 | 2.7 | 3.6 | 2.7 |
| TemporalResolve | 4.5 | 3.5 | 4.2 | 3.1 |
| ForwardReflections | 1.5 | 1.3 | 4.4 | 2.9 |
| Water | 1.1 | 1.1 | 6.6 | 6.0 |
| Transparent | 2.8 | 2.5 | 2.7 | 1.6 |
| DistantLights + Bloom + Lens + Output | 7.1 | 5.2 | 6.2 | 4.7 |
| total | 70.2 | 45.5 | 70.3 | 45.7 |

The "before" per-pass numbers were noisy (p95 12 ms over the mean), because
the irradiance cache was stuck in its fast-update mode (see below). The full
tables for all cameras are in `bench/baseline/passes.txt` and
`bench/final-0.67/passes.txt`.

## Visible trade-offs

- **Lower render scale.** The real-time tiers now render at 0.40–0.67 of the
  output instead of a fixed 0.67. At 0.5 the TAA rebuilds most detail: against
  the 0.67 picture, shulman differs by 36 dB PSNR standing still and 32 dB
  moving, terrace 32 dB and 29 dB. Fine detail is softer and thin lines
  shimmer a little more when moving. At 0.40 this is stronger.
- **Half-resolution shadow visibility.** Only shadow edges change (PSNR
  47–49 dB on five cameras).
- **The irradiance cache ignores the fire's flicker.** When a light changes
  by less than 35 %, the cache no longer rushes to update. On these views the
  picture is the same.
- The `film` tier is unchanged: against the old binary, shulman 71.9 dB,
  interior 74.6 dB, terrace 54.9 dB, which is within the difference between
  two runs of the same binary (51–53 dB on terrace).

## What each change bought

Measured at 2560×1440, `high`, render scale 0.67 unless noted; times are
whole-frame GPU means. Every change was checked by picture: before and after
renders, and a difference image (in the session's scratchpad `perf/`
folder), standing still and moving.

| Change | Saving | Picture |
|---|---|---|
| Irradiance cache ignores the fire's flicker (`gi.ignoreLightFlicker`) | 8–10 ms on views of the house | identical |
| Ocean plane drawn flat (no vertex waves on planes whose grid cells are wider than half a wave) | 10–12 ms on pool and terrace in whole-frame A/B (the per-pass table spreads it over several passes) | identical |
| Half-resolution shadow visibility in the real-time tiers | about 4.6 ms on shulman | small differences on shadow edges only (PSNR 47–49 dB) |
| One command buffer per frame (per-pass timing now opt-in) | GPU passes overlap; about 0.5 ms CPU | identical |
| G-buffer: meshes over 32 k triangles drawn as 4 k-triangle chunks, culled and sorted near to far | 1.5–2 ms (the hillside is one 2.5 M-triangle mesh) | identical (PSNR 59–79 dB) |
| Software ray tracing, `high`: render scale 0.5 when dynamic resolution is off | about 14 ms on the heaviest views vs 0.67 | softer; TAA rebuilds most detail (see Visible trade-offs) |
| Dynamic resolution (real-time tiers) | keeps every camera under 28 ms | render scale drops to 0.40–0.47 on the heaviest views |

**The fire flicker.** The fireplace light changes by ±20 % every frame. The
irradiance cache took each change as a "lights changed" event and stayed in
its fast-update mode for good: probes refreshed every 4–16 frames instead of
every 64–256, and the GI history was capped at 6 frames. That was most of
the "extra 10 ms" in DiffuseGI. Now a light only counts as changed when it
moves more than 35 % away from the value at the last real change. The
`film` tier keeps the old exact test.

**The ocean.** The ocean is a 150 km water plane drawn as a 128×128 grid, so
each cell is 1.2 km wide. The vertex shader moved those vertices by 40 m
waves sampled 1.2 km apart, which crumpled the plane into overlapping thin
slivers. A tile-based GPU pays a lot for that: about 10 ms in the water pass
and the forward-reflection pre-pass. Such planes are now drawn flat; the
waves stay in the pixel shader's normals, so the picture is the same.

**Mirrored city lights in flat glass.** `DistantLightsPass` draws the city a
second time across each mirror plane (up to 4), and `ForwardReflectionsPass`
writes the mirror mask they are weighted by. Whole-frame A/B in one binary
(`--set dlMirrors=0` against `1`, `high`, 2560×1440, dynamic resolution off,
5 alternating runs of 150 frames, medians): shulman 31.28 → 31.70 ms (+0.42),
pool 32.25 → 32.40 ms (+0.15), interior 32.57 → 32.94 ms (+0.37). Three things
got it there from a first version that cost about 2 ms on interior:

- The mirrored lights are listed one per entry, not in the view's chunks of
  32 per tile. A far tile keeps only 1–3 lights and is seen in up to four
  mirrors, so the chunks ran 1.26 M vertices for 134 k lights on interior.
- The real-time tiers draw mirrored lights at a quarter of the view's density
  (`distantLights.mirrorDensity`, 0.25; `film` uses 1). The thinning keeps the
  energy, and a reflection is only 5–10 % as bright as the view.
- The mask's resolve stops at once where none of its four samples is a
  mirror, reads its 4×4 neighbourhood with gathers, and the raw mask no longer
  samples the fog (the haze comes from the mirrored path).

## Things tried and not kept

| Idea | Result |
|---|---|
| Coarser ocean grid (8×8) instead of a flat 128×128 | changed the pool's refraction on the terrace view (PSNR 33 dB): rejected |
| Read shadow visibility before the area-light integral and skip lights in shadow | 0.7 ms slower: threads in a SIMD group diverge |
| TAA loading its 3×3 neighbourhoods through threadgroup memory | 2.7 → 3.8 ms: slower |
| Shorter GI rays (6 m instead of 12 m) | saves about 0.6 ms but changes the indirect light: not kept |
| Smaller froxel grid (120×66×48) | about 0.8 ms; small visible change near the pool lamp; kept only as `--set fogGrid=` |
| MetalFX temporal upscaling instead of TAA at 0.5 | 0.4 ms slower and further from the 0.67 reference (shulman 32.2 vs 36.1 dB still, terrace 28.2 vs 32.2 dB): TAA stays the default |

## Dynamic resolution

`RenderSettings.dynamicResolution`: `enabled`, `targetFrameMilliseconds`
(28), `minScale`, `maxScale`, `step` (0.05). On in `low`, `medium`, `high`
and `ultra`, off in `film`. The renderer feeds each finished frame's GPU
time to `DynamicResolutionController`:

- The scale moves on a fixed ladder (0.67, 0.62, 0.57, …), so render-size
  textures are only rebuilt when it moves to another step.
- Down fast: when the last 8 frames average over the target, it jumps to the
  step its cost model (time grows with pixel count) says fits in 90 % of the
  target.
- Up slowly: after 45 frames at one scale, if the frames average under 75 %
  of the target and the next step is predicted to stay under 85 %.
- Frames rendered at another scale (still in flight after a change) are
  ignored.

What a scale change does to the frame: render-size textures are recreated,
so their histories (GI, reflections, fog, depth pyramid) start again, as
after a window resize. The output-size TAA history is kept, and so are the
world-space caches (irradiance cache, shadow atlas). Jitter, motion vectors,
froxel mapping and the half- and quarter-size passes all take their size
from the frame, so they follow the new scale with no special code. The
render test `DynamicResolutionRenderTests` changes the scale every few
frames and checks texture sizes, the kept TAA history and finite output.

Known cost: the frame right after a change takes 20–60 ms longer (new
textures are allocated and cleared). In the window this shows as one late
frame per change, about every 10 s in the flythrough.

## Tiers

All on the M2 at 2560×1440 output, dynamic resolution off, standing still.

| Tier | Render scale | shulman | aerial | Dynamic range |
|---|---|---|---|---|
| `low` | 0.50 | 25.5 | 17.4 | 0.40–0.50 |
| `medium` | 0.59 | 37.3 | 21.6 | 0.40–0.59 |
| `high` | 0.50 | 31.3 | 19.3 | 0.40–0.67 |
| `ultra` | 0.77 | 104.7 | 38.8 | 0.45–0.77 |
| `film` | 1.00 | not time-bound | | off |

`ultra` is not a 30 fps tier on an M2: it traces GI on 1/4 of the pixels in
software. Even at its lowest scale, 0.45, shulman takes 45.9 ms.
`medium` costs more than `high` here only because its fixed scale is higher
(0.59 against 0.5); with dynamic resolution both settle under the target.

- `low`: no irradiance cache, no ray-traced reflections, 2 shadow cascades,
  small froxel grid, no depth of field or lens effects.
- `medium`: 3 cascades, half-resolution reflections.
- `high`: the default. Without hardware ray tracing: GI traced on 1/16 of the
  pixels (the irradiance cache is the smooth base), quarter-resolution
  reflections.
- `ultra`: GI on 1/4 of the pixels (1/2 with hardware ray tracing),
  half-resolution reflections, 16 shadow updates per frame.
- `film`: every pixel traces two GI rays, 128-frame GI history, full
  resolution, full-resolution shadow visibility, exact light-change test,
  no dynamic resolution. It is for stills and is not time-bound.

## The window

Measured with `--flythrough --drawable 2560x1440` on the M2, display at
2560×1440 and 70 Hz, `high` preset, with the Metal HUD on:

| Run | Frames per second | Frames slower than 30 fps | GPU per frame | CPU per frame | Render scale |
|---|---|---|---|---|---|
| 1600×900 window, 50 s | 35 (steady) | 7 of 1684, all at start-up | 15–23 ms | 2.2–2.9 ms | 0.67 |
| 2560×1440 drawable, 75 s | 35 (steady) | 21 of 2546 (0.8 %): start-up and scale changes | 19–28 ms | 2.2–3.4 ms | 0.40–0.52 |

Screen captures with the Metal HUD (35 fps, GPU 26.6 ms, frame interval
28.6 ms at 2560×1440) were checked by eye: the picture is intact along the
whole path.

The window runs at 35 frames per second because the display refreshes at
70 Hz and a frame takes a little over one refresh (14.3 ms), so each frame
waits for the second one. At 60 Hz the same frames would show at 30 fps.
CPU time per frame is 2–3 ms (about 2.3 ms of it encoding); it is not the
limit.

## With hardware ray tracing

On GPUs with hardware ray tracing (M3 and later) the presets trace more:
GI on 1/4 of the pixels in `high` instead of 1/16, half-resolution
reflections instead of quarter. On the M2 the GI trace runs at about
20 million rays per second, and most of that time is walking the BVH, not
shading hits. Hardware traversal should make GI, reflections and the
water and glass rays several times cheaper. That lowers the part of the
frame that does not shrink with the render scale (about 18 ms at scale 0.25
on the M2), so dynamic resolution would stay at or near its top scale.

## Next steps

- Keep textures for the largest scale and render into a smaller viewport, so
  a scale change costs nothing (no new textures, no lost histories).
- The output-size passes (TAA, distant lights, lens, bloom, output) cost
  about 9 ms at 2560×1440 whatever the render scale. Running lens and bloom
  at half size and merging the output passes would help most at low scales.
- The DeferredLighting kernel is the largest single kernel on interior
  views (6 ms at 0.5).
- Fixed since: the blocky steps in the pool seen from above. WaterPass read
  the opaque depth from `linearDepthPyramid` mip 0 while writing the water's
  depth into that same texture, which is a race on a tile-based GPU. It now
  reads a copy (about 0.05 ms).
- Water caustics now come from a ripple texture filled once per frame (40
  waves), not 8 waves per pixel. At high, scale 0.5, the Water pass costs
  about 0.14 ms more. The ripple texture itself is too cheap to measure.
