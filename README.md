# Nightfall

Nightfall is a reusable macOS Metal renderer written in Swift. Its pass list
follows the stages of Ben Houston's "GTA 6 graphics rendering: what we know so
far": deferred opaque pass, clustered area lights, shadow maps, ray-traced
diffuse GI, hybrid reflections, volumetric fog, water and a temporal resolve.
`StahlHouse` is the demo app that uses it.

`docs/ARCHITECTURE.md` is the contract between modules. Read it before you
change a shared file.

## Status

Every pass in the contract is implemented and wired into one frame (see the
pass order in `docs/ARCHITECTURE.md`). `--scene stahl` is the real content:
the Stahl House, its hillside and Los Angeles at night. The other scenes
(`lighting`, `rt`, `atmosphere`, `post`, `forward`, `demo`) are small test
scenes for single pass groups.

## Requirements

- macOS 15 or later, an Apple-silicon Mac (ray tracing is used for the debug
  views and later for GI and reflections)
- Xcode 26 / Swift 6 toolchain. There is no Xcode project; everything builds
  with SwiftPM.
- No third-party dependencies, no downloaded assets.

## Build and test

```sh
swift build -c release
swift test -c release
```

Shaders are not compiled by SwiftPM. They ship as text in
`Sources/Nightfall/Shaders/` and are compiled when the app starts. A typo in a
shader shows up at run time (or in `swift test`), with the original file and
line in the error message.

To edit shaders without rebuilding, point the renderer at the source folder:

```sh
NIGHTFALL_SHADER_DIR=$PWD/Sources/Nightfall/Shaders .build/release/StahlHouse
```

## Run

Window mode:

```sh
.build/release/StahlHouse
```

| Key | Action |
|---|---|
| W A S D | move |
| Q / E | down / up |
| Shift | move faster |
| drag with the mouse | look around |
| V / Shift+V | next / previous debug view |
| P | save a PNG screenshot in the current folder |
| T | print GPU time per pass |
| 1 – 4 | quality preset low / medium / high / ultra |
| R | reset the camera |
| Esc | quit |

The window title shows the debug view, frame rate and GPU frame time.

Headless mode renders off-screen and writes an 8-bit sRGB PNG:

```sh
.build/release/StahlHouse --headless --out shot.png --width 2560 --height 1440 --frames 64 [--view name] [--camera name]
```

Extra flags:

- `--preset low|medium|high|ultra`: quality preset (default `high`)
- `--timings`: print the GPU time of every pass
- `--motion dx,dy,dz[,yawDegrees]`: move the camera this much every frame (to
  check motion vectors)
- `--list`: print the debug view and camera names

- `--scene name`: `stahl` (default) or a test scene: `lighting`, `rt`,
  `atmosphere`, `post`, `forward`, `demo`
- `--set name=value`: switch a pass group off or tune it (see
  `Sources/StahlHouse/PostOptions.swift`)

Cameras in the `stahl` scene: `shulman` (default), `terrace`, `pool`,
`interior`, `skyline`, `grid`, `aerial`, `house`, `overview`.

## Debug views

Pass these to `--view`, or cycle through them with `V` in the window.

| View | Shows |
|---|---|
| `final` | the finished image |
| `albedo` | G-buffer base colour |
| `normal` | world normals (x, y, z mapped to r, g, b) |
| `roughness`, `metallic` | G-buffer material channels |
| `depth` | linear depth, log scale (white is near) |
| `velocity` | motion vectors: grey means still, red/green is motion along x/y |
| `emissive` | emitted light |
| `direct` | direct lighting (diffuse + specular) |
| `gi` | indirect diffuse light |
| `reflections` | reflection radiance |
| `shadows` | moon shadow mask (white = lit) |
| `clusters` | number of lights per cluster, as a heat map |
| `fog` | left half: light scattered by the fog (in-scattering); right half: how much light gets through (transmittance, white = clear) |
| `rt-albedo`, `rt-normal` | the scene ray-traced through the acceleration structure; should match `albedo` and `normal` |
| `scenecolor` | HDR scene colour before the temporal resolve |

## Layout

```
Package.swift
Sources/Nightfall/         the renderer library
  Core/                    context, shader library, frame resources, math, camera, timing, pass helpers
  Scene/                   meshes, materials, lights, environment, water, SceneGPU
  Passes/                  one Swift file per render pass
  Shaders/                 .metal and .h files, compiled at run time
  Renderer.swift           pass order, per-frame uniforms, render(scene:camera:to:)
Sources/StahlHouse/        demo: window, headless capture, scene content
Tests/NightfallTests/      math, layout, culling, mesh, shader and render tests
docs/ARCHITECTURE.md       the contract
```
