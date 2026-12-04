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

To edit shaders without rebuilding, point the demo at the source folder:

```sh
NIGHTFALL_SHADER_DIR=$PWD/Sources/Nightfall/Shaders .build/release/StahlHouse
```

The library itself never reads environment variables and never prints. In
your own app, pass the folder to `RenderContext(shaderDirectory:)`. Developer
switches live in `Renderer.diagnostics` (`RenderDiagnostics`), and log lines
go to `RenderContext.log`. A tool can opt in to the demo's `NIGHTFALL_*`
variables with `RenderDiagnostics.fromEnvironment()`.

## Quick start

Render a small scene to a texture and read the pixels back
(`Tests/NightfallTests/QuickStartTests.swift` runs this code):

```swift
import Foundation
import Nightfall
import simd

// 1. A context (Metal device, queue, shaders) and a renderer.
let context = try RenderContext()
let renderer = try Renderer(context: context,
                            settings: .recommended(for: context.capabilities, quality: .high))

// 2. A scene: a floor, a box and a light above them.
let scene = Scene()
let concrete = scene.add(Material(name: "concrete", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.8))
let paint = scene.add(Material(name: "paint", baseColor: SIMD3(0.8, 0.1, 0.1), roughness: 0.4))
scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(10, 10)).mesh(name: "floor", material: concrete)))
scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: paint)),
                  transform: simd_float4x4(translation: SIMD3(0, 0.5, 0)))
scene.add(AreaLight(shape: .rect(width: 1, height: 1),
                    transform: AreaLight.transform(at: SIMD3(0, 3, 0), facing: SIMD3(0, -1, 0)),
                    luminance: 2000, range: 20, shadowMode: .cached))

// 3. A camera and a target texture.
let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)

// 4. Render. Temporal effects (anti-aliasing, GI, reflections) settle over a
//    few frames, as they would in a live view.
for _ in 0..<8 {
    try renderer.render(scene: scene, camera: camera, to: target)
}

// 5. Read the pixels back (this waits for the GPU) or save a PNG.
let image = try ImageExport.read(target, context: context)
try ImageExport.writePNG(image, to: URL(fileURLWithPath: "quickstart.png"))
```

`render` throws a `NightfallError` instead of crashing when something is
wrong: an invalid scene, a texture it cannot create, a failed GPU command.
The renderer stays usable after a failed frame. Any target size works, down
to 1×1. To draw into a window, pass a `CAMetalDrawable` to
`render(scene:camera:to:)` instead (see `Sources/StahlHouse/WindowApp.swift`).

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
| T | print GPU timings |
| Shift+T | per-pass timing on / off |
| F | flythrough on / off |
| 1 – 4 | quality preset low / medium / high / ultra |
| R | reset the camera |
| Esc | quit |

The window title shows the debug view, frame rate, GPU and CPU time per
frame, and the render scale (dynamic resolution changes it to keep the GPU
under 28 ms per frame). Window flags:

- `--flythrough`: fly a looping path (terrace, across the pool, the glass
  corner, the living room, out over the city) and print frame timing every
  2 seconds; `--log-timing` prints the timing without the path
- `--quit-after seconds`: quit by itself, printing a summary
- `--drawable WxH`: render and show at this size whatever the window size,
  for example `--drawable 2560x1440`
- `--preset`, `--camera`, `--set name=value` as below

`MTL_HUD_ENABLED=1 .build/release/StahlHouse` adds Apple's Metal
performance overlay.

Headless mode renders off-screen and writes an 8-bit sRGB PNG:

```sh
.build/release/StahlHouse --headless --out shot.png --width 2560 --height 1440 --frames 64 [--view name] [--camera name]
```

Extra flags:

- `--preset low|medium|high|ultra|film`: quality preset (default `film` headless, `high` in the window). A headless still always renders at one fixed scale (dynamic resolution off unless `--set dynres=1`)
- `--timings`: print GPU timings (add `--set passTiming=1` for a time per pass)
- `--motion dx,dy,dz[,yawDegrees]`: move the camera this much every frame (to
  check motion vectors)
- `--list`: print the debug view and camera names
- `--fly-at seconds`: follow the flythrough path, ending at this time
- `--bench`: time the cameras off-screen; `Scripts/benchmark.sh` runs the
  whole set and writes tables to `bench/` (see docs/PERFORMANCE.md)

- `--scene name`: `stahl` (default), `stahl-dusk` (the same scene with the
  sun low in the west, same cameras) or a test scene: `lighting`, `rt`,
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
