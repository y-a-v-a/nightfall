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
  `Sources/DemoKit/PostOptions.swift`). Turning one thing off and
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

Dynamic resolution after rendering into part of textures allocated once and
the new controller (`bench/final2/`, 60 warm-up + 120 frames; still /
moving, final scale). The worst single frame was 53.3 ms before (the frame
after a scale change) and is 28.9 ms now:

| Camera | Before: ms / scale | Now: ms / scale | Worst frame before → now |
|---|---|---|---|
| shulman | 27.3 / 26.9, 0.42 / 0.40 | 27.6 / 26.4, 0.42 / 0.40 | 53.3 → 28.9 |
| pool | 27.1 / 27.2, 0.42 / 0.40 | 26.0 / 26.4, 0.40 / 0.40 | 51.7 → 28.5 |
| interior | 26.1 / 24.4, 0.40 / 0.40 | 26.5 / 25.9, 0.40 / 0.44 | → 28.0 |
| terrace | 24.8 / 26.7, 0.47 / 0.52 | 26.0 / 25.8, 0.49 / 0.49 | → 27.3 |
| house | 26.3 / 27.1, 0.52 / 0.52 | 25.4 / 26.1, 0.49 / 0.49 | → 27.2 |
| aerial, grid, skyline | 21–27, 0.67 | 21–27, 0.67 | → 27.9 |

The scales the heavy views settle at are about the same as before (0.40–0.49):
they are limited by the fixed part of the frame (see "Where the fixed time
goes"), which this round did not reduce. In longer runs the new controller
climbs higher on views that get cheaper as the camera moves.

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

### The fixed part of the frame (latest round)

Two changes cut the part of the frame that does not shrink with the render
scale. Their savings are the same at every scale (see "What each change
bought"):

- The froxel fog lights half of its cells each frame (0.9 ms).
- The city lights no longer need a full-size pass to add them onto the
  picture (0.9 ms).

Cost model, from whole-frame times at three scales (shulman, interior and
pool, still and moving, dynamic resolution off):

| | 0.30 | 0.40 | 0.67 | Fit: fixed + per pixel |
|---|---|---|---|---|
| Before | 21.0 | 26.4 | 47.0 | about 14.3 ms + 74 ms × scale² |
| After | 19.1 | 24.1 | 44.7 | 12.5 ms + 72.6 ms × scale² |

Times are in ms. "Before" at 0.30 and 0.67 was measured with the fog change
already in (20.1 and 46.1 ms), so its 0.9 ms is added back.

Render scale chosen by dynamic resolution (target 28 ms), standing still.
`Scripts/benchmark.sh` with 60 warm-up frames, then 120 frames (short) or
600 frames (long). Raw tables: `bench/C_before_short`, `bench/C_after_short`,
`bench/C_before_long`, `bench/C_after_long` (not in git):

| Camera | Short: before → after | Long: before → after |
|---|---|---|
| shulman | 0.40 → 0.42 | 0.40 → 0.44 |
| pool | 0.40 → 0.42 | 0.40 → 0.42 |
| interior | 0.40 → 0.42 | 0.40 → 0.42 |
| terrace | 0.52 → 0.54 | 0.52 → 0.54 |
| house | 0.52 → 0.54 | 0.52 → 0.54 |
| aerial, grid, skyline | 0.64–0.67 → 0.67 | 0.67 → 0.67 |

The heavy views go up one or two steps of the ladder (5–20 % more
pixels). Frame times stay under the target: average 25.4 → 25.1 ms (short)
and 24.9 → 24.4 ms (long), worst camera mean 26.8–27.5 ms. The moving
cases end wherever their path ends, so their scales say less; they are in
the raw tables. The gain is real but not large: most of the frame still
grows with the pixel count (GI, reflections, lighting).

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
| Render into part of textures allocated once (dynamic resolution) | the 20–60 ms frame after each scale change is gone (worst benchmark frame 53 → 29 ms) | identical in `film` (78–84 dB against the old build, within run-to-run noise) |
| Controller: fixed-plus-pixels cost model, 95 % aim, step 0.025 | moving views that get cheaper climb higher (400-frame warm-up: shulman 0.47 → 0.52, terrace 0.57 → 0.67) | higher scale where there is room |
| Fog lights half of its froxels each frame (`volumetrics.halfRateLighting`, real-time tiers) | 0.9 ms at any scale (26.37 → 25.47 ms at 0.4) | same picture: PSNR 72–75 dB, at most 1 level; flicker unchanged |
| City lights drawn onto a copy that the temporal resolve writes, no composite pass | 0.9 ms at any scale (25.45 → 24.5 ms at 0.4) | film: PSNR 72–75 dB against the old build, at most 2 levels, only along the horizon (two runs of the old build: 76 dB) |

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

**Half-rate fog.** The fog's froxel grid (160×88×64 cells) was lit in
full every frame: moon shadows, nearby lamps and the noise of the fog's
density, about 2 ms at any render scale. Now each frame lights only half of
the cells, in alternating slabs of four depth slices. The other half keeps
last frame's value, moved to where the camera now looks. Cells that are lit
blend in the new value twice as strongly, so the fog still follows a change
in the light at the same speed. A cell that just came into view has no old
value and is lit at once. A finer checkerboard (every other cell) saved
nothing: the GPU runs threads in groups of 32, and half the threads in
every group still did the work. Slabs of four slices match the groups.

**The city lights' composite.** The lights were drawn into a separate
full-size image, and a full-size pass then added that image (and the haze
glow) onto the picture. Skipping that pass saved 1.0 ms. A replacement pass
that read nothing but the pixel already in the GPU's tile memory still cost
0.75 ms: at 2560×1440, any pass that touches every pixel costs about that
much here. So now no pass is spent on it:

- the temporal resolve writes its result twice, once for its own history
  and once as a copy for the lights, in the same pass;
- the lights are drawn straight onto the copy, and each point adds itself
  to the pixel under it (read from tile memory) and keeps the sum below
  the 16-bit float limit;
- the soft haze glow around the lights (quarter size) is added by the final
  output pass, which reads every pixel anyway.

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
| Cutting the glass motion-vector pass or the exposure meter (per-encoder timings showed 2.2 ms and 0.6 ms) | no change in whole-frame time: the GPU already runs them alongside other work. Per-encoder times overlap; only whole-frame A/B counts |
| Controller aiming at 90 % of the target instead of 95 % | settled lower than the old controller on still views (terrace 0.47 against 0.52): 95 % kept |
| MetalFX temporal upscaling instead of TAA at 0.5 | 0.4 ms slower and further from the 0.67 reference (shulman 32.2 vs 36.1 dB still, terrace 28.2 vs 32.2 dB): TAA stays the default |
| MetalFX temporal upscaling, for stability at 0.4 | 4–9× more flicker with a still camera on floors, ceilings and water (it does not smooth the GI and reflection noise); less on city lights while panning (shulman 0.78 vs 1.27 levels). TAA stays the default |
| Blending far procedural windows into their flat average | stopped the blinking, but turned distant buildings into pale glowing slabs. Replaced by averaging four samples per pixel |
| Denser glass and water reflections (2×2 blocks) in `high` | +0.6 ms; crisper ladder reflection at dusk, no measurable flicker gain |
| Fixed rotation of the glossy-reflection spatial filter | small gain (fire 0.41 → 0.39 levels while panning); not kept, the film tier relies on the per-frame rotation |
| TAA: work out the 3×3 colour statistics once per render pixel (a small pass at render size) instead of once per output pixel | TAA encoder 3.06 → 2.81 ms, but the whole frame did not change (25.7 vs 25.7 ms): reverted |
| TAA: plain bilinear history instead of Catmull-Rom | only 0.2 ms, and a softer picture: not tried further |
| Fog: light every other froxel (checkerboard) or every other slice | no saving (see "Half-rate fog"); slabs of four slices kept |
| Drop the copy of last frame's depth for TAA (0.4 ms in per-encoder timing) | under 0.1 ms in the whole frame: not pursued |
| City lights: fewer lights per pixel (`dlDensity=0.5`), 1-pixel sprites, a trivial pixel shader, no per-light depth test | none of them saved anything measurable. Even skipping every sprite's vertex work saved only 0.4 ms. So merging far lights into the emission map, culling, binning or overdraw work cannot pay much either; they were not built |
| City lights: halo downsample with 4 bilinear reads instead of 16, or without its blur | no measurable saving |
| City lights: a last full-screen pass to add the haze glow | 0.75 ms; the output pass adds it instead |
| Irradiance cache: update probes less often | not tried: its periods are already 64–256 frames, and probes that scroll into view would fill more slowly in the fly-through |
| Bloom and lens at lower resolution | they already run at half and quarter size and cost 0.3 and 0.1 ms |

## Temporal stability

`Scripts/stability.sh <out-dir>` renders each camera headless with `high`
at render scale 0.4, once standing still and once panning slowly (2 output
pixels per frame). It writes flicker maps (`flicker.png`) and one table.
The number is the average flicker in 8-bit levels of brightness: how much a
pixel jumps up and down from frame to frame (second difference in time). A
smooth change, like a slow pan, scores almost nothing. Fire, twinkle, grain
and dither are switched off (`--set freeze=1 --set grain=0 --set dither=0`)
so only the renderer's own flicker is left. While panning, the earlier
frames are rotated onto the current one before comparing. That resampling
leaves a floor of about 1 level on dense fields of tiny lights, so read
moving numbers as before/after, not as absolute values.

Before and after the stability work (flicker, levels):

| Camera, crop | Still before | Still after | Panning before | Panning after |
|---|---|---|---|---|
| shulman, whole frame | 0.264 | 0.039 | 0.588 | 0.376 |
| shulman, city through the glass | 1.181 | 0.120 | 3.071 | 1.274 |
| shulman, window frames on the left | 1.324 | 0.090 | 1.984 | 1.368 |
| interior, city | 0.835 | 0.099 | 1.622 | 0.956 |
| interior, globe lamps | 0.370 | 0.061 | 0.760 | 0.418 |
| interior, fire and hearth | 0.024 | 0.022 | 0.411 | 0.347 |
| terrace, city | 1.245 | 0.120 | 2.237 | 1.079 |

What caused it, and what fixed it:

- City lights flickered with a still camera. Their depth test and haze read
  the jittered depth buffer, so each light's brightness followed the jitter.
  Now a tent-filtered depth test with a short per-light history, and haze
  from the closed-form fog per tile.
- Window frames against the city flickered. The double exposure (extra stops
  for the far field) was applied after TAA and read the jittered depth at
  the wrong place. It is now applied to each render pixel before TAA.
- Far buildings blinked while the camera moved. Their windows are drawn by a
  shader and were sampled once per pixel; now four samples per pixel.
- The fire's reflection on the hearth boiled while the camera moved. The
  glossy-reflection filter restarted its history after big corrections; it
  now does that only on near-mirrors.

Cost: about 0.1–0.2 ms in total (window averaging 0.05–0.1 ms in the
G-buffer). Still open: while moving forward, the city lights' total light
jitters by about 0.2 % per frame, which is near window frames passing in
front; the panning numbers are still several times the still ones.

## Dynamic resolution

`RenderSettings.dynamicResolution`: `enabled`, `targetFrameMilliseconds`
(28), `minScale`, `maxScale`, `step` (0.025). On in `low`, `medium`, `high`
and `ultra`, off in `film`. The renderer feeds each finished frame's GPU
time to `DynamicResolutionController`, tagged with the scale the
controller chose for that frame:

- The scale moves on a fixed ladder (0.67, 0.645, 0.62, …).
- Down fast: when the last 8 frames average over the target, it jumps to the
  largest step its cost model says fits in 95 % of the target.
- Up slowly: after 45 frames at one scale, one step, if the next step is
  predicted to fit in 95 % of the target. The 95–100 % gap stops it from
  going back and forth.
- Cost model: a fixed part plus a part that grows with the pixel count.
  On the heavy views about 12.5 ms of a frame does not shrink with the
  scale (fit from 0.30, 0.40 and 0.67; see "The fixed part of the frame"). The two parts are fitted from the times at the
  current step and the last other step; if those disagree (the view got
  heavier in between), it falls back to "time grows with pixel count",
  which is the cautious choice.
- Frames rendered at another scale (still in flight after a change) are
  ignored.

What a scale change does to the frame: nothing is reallocated. Render-size
textures are allocated once, for the largest scale, and each frame renders
into their top-left part (docs/ARCHITECTURE.md, "Render-size textures").
Every history survives a change, render-size and output-size alike; passes
reproject from last frame's part of the texture.

This removed the hitch: the frame after a change used to take 20–60 ms
longer (new textures allocated and cleared, the GPU waited for, every pass
resized). Now the worst frame in the benchmark is 29 ms where it was 53 ms,
and in the window the scale climbs from 0.40 to 0.64 without one late frame.

Tests: `DynamicResolutionRenderTests` checks that no texture is recreated
and no history is dropped across a step, and that the controller reacts
when rounding to whole pixels changes the measured scale. The leak tests
(`testUnusedRegionDoesNotLeak`, `SubRectangleTests`) fill the unused part
of every render-size texture with huge values or with zeros
(`NIGHTFALL_FILL_UNUSED=loud|alternate`) while the scale steps up and down,
and require the same picture. On stahl pool, shulman and interior and the
forward test scene the two differ by at most 2/255.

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
| 1600×900 window, 46 s, after the stability work | 35 (steady) | 8 of 1557, at start-up | 16–21 ms | 2.4–3.4 ms | 0.57–0.67 |
| 2560×1440 drawable, 75 s, render into part of textures | 35 (steady) | 22 of 2550 (0.9 %): 14 at start-up, 7 at one moment when the CPU time per frame jumped to 10 ms (probably the path wrapping around); none at scale changes | 18–28 ms | 1.8–3.0 ms | 0.40–0.64 |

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
frame that does not shrink with the render scale (about 12.5 ms on the M2),
so dynamic resolution would stay at or near its top scale.

## Where the fixed time goes

How to read the table: each feature was switched off with `--set`, and the
whole frame was timed at two render scales, 0.30 and 0.40. A saving that is
the same at both scales does not depend on the render scale: it is fixed.
Shulman, interior and pool, still and moving, dynamic resolution off,
after the half-rate fog change and before the city-light change:

| Off | Saves at 0.30 (ms) | Saves at 0.40 (ms) | Fixed part (ms) |
|---|---|---|---|
| `distantLights` (city lights) | 2.45 | 2.48 | about 2.4 (now 1.5) |
| `fog` | 1.32 | 1.45 | about 1.2 |
| `glass` | 1.15 | 1.68 | about 0.5 |
| `water` | 0.82 | 1.23 | about 0.3 (pool only) |
| `bloom` | 0.30 | 0.27 | about 0.3 |
| `reflections` | 1.17 | 2.02 | about 0.1 |
| `gi` | 2.9 | 4.3 | about 1.1 (the irradiance cache) |

- The city lights' fixed cost, taken apart, before the latest change:
  - the full-size composite pass: 1.0 ms (now gone);
  - the haze glow around the lights: 0.6 ms;
  - the mirrored lights in glass: 0.4 ms;
  - all the sprites' vertex work: 0.4 ms;
  - storing their full-size image: 0.15 ms.
- `shadows=0` makes the frame slower (other passes then trace rays for
  shadows instead of reading shadow maps), so it is not in the table.

Per-encoder timings (`NIGHTFALL_ENCODER_TIMING=1`) are a poor guide to what
a pass costs the frame: encoders overlap, so a pass can show 2 ms and save
nothing when removed. Use them to find candidates, then A/B the whole frame.
One rule did show up clearly: at 2560×1440 on the M2, a pass that touches
every output pixel costs about 0.7–1 ms, however little it does per pixel.

## Next steps

- The largest fixed costs left are the fog (about 1.2 ms), the city lights
  (about 1.5 ms: haze glow, mirrored lights, sprites) and the irradiance
  cache (about 1 ms). None has a cut found yet that keeps the picture.
- Output-size passes still cost their full price at every scale: the
  temporal resolve (about 3 ms) and the output pass. Merging more work into
  them, as the city lights now do, is the pattern that pays.
- The DeferredLighting kernel is the largest single kernel on interior
  views (6 ms at 0.5).
- Fixed since: the blocky steps in the pool seen from above. WaterPass read
  the opaque depth from `linearDepthPyramid` mip 0 while writing the water's
  depth into that same texture, which is a race on a tile-based GPU. It now
  reads a copy (about 0.05 ms).
- Water caustics now come from a ripple texture filled once per frame (40
  waves), not 8 waves per pixel. At high, scale 0.5, the Water pass costs
  about 0.14 ms more. The ripple texture itself is too cheap to measure.

## Tranquility Base

The second app (`Tranquility`, 16.0 M triangles, one sun, no fog, no water) on
the same M2, `high` preset, 2560×1440, dynamic resolution on
(`.build/release/Tranquility --bench --warmup 60 --frames 120 --bench-motion both`):

| Camera | Still, ms | Moving, ms | Render scale (still / moving) |
|---|---|---|---|
| `hero` | 18.9 | 22.0 | 0.49 / 0.42 |
| `lander.ladder` | 26.7 | 23.2 | 0.59 / 0.44 |
| `easep` | 24.2 | 24.3 | 0.67 / 0.57 |
| `ground.bootprint` | 20.1 | 8.9 | 0.67 / 0.67 |
| `overview` | 25.6 | 24.5 | 0.67 / 0.47 |

The average is 21.8 ms. The worst single frames while moving are 35 to 44 ms,
before dynamic resolution has settled. Almost all of the time is the
ray-traced bounce light: at full resolution `DiffuseGI` takes about 120 ms of
a 132 ms frame on `hero`, and drawing the ground takes 3 ms.

Flicker (`BIN=.build/release/Tranquility CAMERAS="hero lander.hero easep
ground.bootprint overview" Scripts/stability.sh <dir>`, 8-bit levels, whole frame):

| Camera | Still | Panning |
|---|---|---|
| `hero` | 0.026 | 0.184 |
| `lander.hero` | 0.023 | 0.175 |
| `easep` | 0.016 | 0.125 |
| `ground.bootprint` | 0.035 | 0.215 |
| `overview` | 0.017 | 0.108 |

For comparison, `shulman` in the Stahl scene is 0.039 still and 0.376 panning.

`--video walk.mov --preset high --fps 30 --set autoExposure=1` renders the
77 s walk round the site (2310 frames at 1920×1080) in 52 s. That is the real-time preset: it upscales from 0.4 to
0.67 of the frame, and fine parts of the lander smear while the camera moves.
Without `--preset high` the film is rendered with the film preset at full
resolution, in 522 s (0.23 s a frame).

The engine changes made for the Moon (airless sky, the planet, regolith with
its opposition peaks, `Shadows.rayHitBias`, the exposure-relative firefly
clamp) leave the Stahl scenes as they were. The whole Stahl gallery, rendered
again with `Scripts/render-gallery.sh`, differs from the pictures in
`docs/gallery/` by 0.06 to 1.1 levels on average (mean absolute difference
per channel); on the film stills at most 0.03 % of the pixels are more than
16 levels off.
