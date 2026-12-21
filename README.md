# Nightfall

**[y-a-v-a.github.io/nightfall](https://y-a-v-a.github.io/nightfall/)** shows what it renders, in pictures.

Nightfall is a reusable macOS Metal renderer written in Swift. Its pass list
follows the stages of Ben Houston's
["GTA 6 graphics rendering: what we know so far"](https://ben3d.ca/blog/gta-6-graphics-rendering-what-we-know-so-far):
deferred opaque pass, clustered area lights, shadow maps, ray-traced
diffuse GI, hybrid reflections, volumetric fog, water and a temporal resolve.
Three demo apps use it: `StahlHouse` (the Stahl House above Los Angeles at
night), `Tranquility` (the Apollo 11 landing site as a visitor would find
it today) and `Guggenheim` (the museum's rotunda at night, lit by coloured
fluorescent tubes). All are built on `DemoKit`, the shared shell (window,
headless stills, benchmark, video).

`docs/ARCHITECTURE.md` is the contract between modules. Read it before you
change a shared file.

![Shulman's viewpoint: the fireplace, the living room and Los Angeles at night](docs/gallery/shulman.png)

| | |
|---|---|
| ![The living room from beside the fireplace](docs/gallery/interior.png) | ![Downtown on the hazy night, under a cloud deck lit by the city](docs/gallery/skyline-hazy.png) |
| ![The terrace and pool at dusk](docs/gallery/dusk-terrace.png) | ![The same view as the top picture, rendered by the real-time high preset at render scale 0.44](docs/gallery/realtime-high-shulman.png) |

Top: the `film` preset from the `shulman` camera. Then the living room, Downtown
on the hazy night, and the terrace at dusk. Bottom right is the top view again,
as the real-time `high` preset draws it in the window. All the pictures, and
the commands that made them, are in [`docs/gallery/`](docs/gallery/README.md).

## Tranquility Base

![Tranquility Base: the descent stage of Eagle in the morning sun, a visitor in the foreground](docs/gallery/tranquility/hero.png)

| | |
|---|---|
| ![The foot of the ladder and the plaque](docs/gallery/tranquility/lander.ladder.png) | ![A bootprint in the regolith](docs/gallery/tranquility/ground.bootprint.png) |
| ![The Earth over the descent stage](docs/gallery/tranquility/earthrise.png) | ![The site at night, under earthlight and work lights](docs/gallery/tranquility/night-hero.png) |

`Tranquility` is the second app. We have landed again and stand among what
Apollo 11 left behind: the descent stage of Eagle, the flag blown over by the
ascent engine, the TV camera at the end of its cable, the seismometer and the
laser reflector, the equipment thrown out of the hatch, and the crew's
bootprints. It is built from `docs/reference/apollo-11-tranquility-base.md`,
which collects the published positions, dimensions and photographs. Where the
record gives no number, the reference says so and gives the estimate used.

```sh
.build/release/Tranquility                       # window, the same keys as below
.build/release/Tranquility --headless --camera lander.ladder --out ladder.png
TRANQ_TIME=night .build/release/Tranquility      # earthlight, stars and our work lights
```

- `TRANQ_TIME=day|night`: the morning of the moonwalk (the sun 14° up in the
  east, the Earth 59° up in the west), or the lunar night
- `TRANQ_SUN=degrees`: another sun elevation for the day
- `--list` prints the cameras; `--flythrough` and `--video` walk once round the site.
  Add `--set autoExposure=1` for the walk: the ground is about two stops
  brighter looking down-sun than up-sun, and a meter follows that

The pictures are in [`docs/gallery/tranquility/`](docs/gallery/tranquility/README.md).
The `high` preset runs in real time here too: 21 to 27 ms per frame
standing still in a 2560×1440 window on an M2, at a render scale of 0.42 to
0.67 (five cameras; `--bench`, `docs/PERFORMANCE.md`).

## Guggenheim

![The rotunda from the entrance: a column of pink tubes to the dome, coloured bays up the ramp](docs/gallery/guggenheim/rotunda.png)

| | |
|---|---|
| ![Across the void: one colour to a bay](docs/gallery/guggenheim/across.png) | ![Walking up the third turn of the ramp](docs/gallery/guggenheim/ramp.png) |
| ![From the top of the ramp down to the floor](docs/gallery/guggenheim/top.png) | ![Seven white tubes on the wall of the ground floor](docs/gallery/guggenheim/monument.png) |

`Guggenheim` is the third app: the rotunda of Frank Lloyd Wright's museum in
New York after closing time, with an exhibition in the manner of Dan Flavin
as its only light.

- Four eight-foot fluorescent tubes of one colour stand in each of the 72
  bays of the ramp: pink, yellow, green, blue, moving on one bay with every
  turn.
- A column of pink tubes runs from the floor to the dome.
- Three works stand on the ground floor: seven white tubes after the
  "monument" for V. Tatlin, a yellow diagonal after "the diagonal of May 25,
  1963", and a green barrier of square frames.

Every work is one or two tube lights with cached shadow maps, 81 lights in
all, plus the tubes you see. The colours mix on the white walls through the
ray-traced bounce light. The building is a simplified model, not a survey:
six turns of ramp, an outer wall that leans outwards, web walls every 30°,
the bulge in front of the lift core, a glass dome on twelve ribs. The hang is
made up; it does not reconstruct a particular exhibition.

```sh
.build/release/Guggenheim                        # window: walk in and up the ramp
.build/release/Guggenheim --headless --camera across --out across.png
.build/release/Guggenheim --flythrough           # in at the door, up the ramp, down through the void
```

`--list` prints the cameras. The pictures are in
[`docs/gallery/guggenheim/`](docs/gallery/guggenheim/README.md).

## Status

Every pass in the contract is implemented and wired into one frame (see the
pass order in `docs/ARCHITECTURE.md`). `--scene stahl` is the real content:
the Stahl House, its hillside and Los Angeles at night. `--scene stahl-dusk`
is the same place with the sun low in the west. The other scenes
(`lighting`, `rt`, `atmosphere`, `post`, `forward`, `demo`) are small test
scenes for single pass groups.

Two environment variables change the night in the `stahl` scenes:

- `STAHL_NIGHT=clear|hazy`: a clear night with a moon, or a hazy one with no
  moon and a low cloud deck lit from below by the city
- `STAHL_ERA=led|sodium|1960`: how the city is lit (white LED street lights,
  orange sodium lamps, or the city as it was in 1960)

Real time means the `high` preset in a 2560×1440 window on an M2. Dynamic
resolution keeps each frame under 28 ms by drawing fewer pixels and scaling
up. On the cameras around the house it draws between 0.42 and 0.54 of the
width and height (`docs/PERFORMANCE.md`).

## Requirements

- macOS 15 or later, an Apple-silicon Mac (the bounced light, the reflections
  and two debug views use Metal ray tracing; it runs without ray-tracing
  hardware, as on the M2)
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
`render(scene:camera:to:)` instead (see `Sources/DemoKit/WindowApp.swift`).

## Run

Window mode:

```sh
.build/release/StahlHouse
```

The demos start on foot: the camera stands at eye height, follows the
ground, falls under the scene's gravity (the Moon's in Tranquility) and stops
at walls, glass, rocks, parapets and the edge of the pool. In the Guggenheim
the ramp winds over itself, and you stay on the turn you are on. G switches to the free fly
camera and back.

| Key | Action |
|---|---|
| W A S D | move |
| Shift | run (fly camera: move faster) |
| Space | jump |
| G | on foot / fly camera |
| Q / E | down / up (fly camera) |
| drag with the mouse | look around |
| Tab | hold the pointer for mouse look (Tab or Esc lets go) |
| V / Shift+V | next / previous debug view |
| P | save a PNG screenshot in the current folder |
| T | print GPU timings |
| Shift+T | per-pass timing on / off |
| F | flythrough on / off |
| 1 – 4 | quality preset low / medium / high / ultra |
| R | reset the camera |
| Esc | quit (first lets go of a held pointer) |

The window title shows the debug view, frame rate, GPU and CPU time per
frame, and the render scale (dynamic resolution changes it to keep the GPU
under 28 ms per frame). Window flags:

- `--flythrough`: fly the scene's looping path (in the `stahl` scenes: the
  terrace, across the pool, the glass corner, the living room, out over the
  city) and print frame timing every 2 seconds; `--log-timing` prints the
  timing without the path. `--flythrough`, `--fly-at` and `--video` fail on a
  scene that has no path (the test scenes)
- `--quit-after seconds`: quit by itself, printing a summary
- `--fly`: start with the fly camera at the named camera, not on foot.
  `--camera name` starts on foot only if that camera is where a person could
  stand
- `--stand x,z[,yawDegrees[,pitchDegrees]]` (window and `--headless`): stand
  at this point of the plan (world X and Z in metres), eye at standing height.
  Yaw 0 looks north, 90 west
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
  check motion vectors); `--dolly metres[,yawDegrees]` moves it along its own
  view direction instead, `--pan pixels` turns it by this many output pixels a frame
- `--ev EV100`, `--focus metres`, `--aperture f-number`: override the camera
- `--stability N`: measure flicker over the last N frames and write flicker
  maps and numbers to `--stability-out dir`; `--crop name=x,y,w,h` adds a
  named region to the numbers. `Scripts/stability.sh` runs every camera,
  standing still and panning (see docs/PERFORMANCE.md)
- `--list`: print the debug view and camera names
- `--fly-at seconds`: follow the flythrough path, ending at this time
- `--video fly.mov` (or `.mp4`): render the flythrough path off-screen and
  encode it as HEVC, one loop (42 s) at 1920x1080 and 60 frames per second
  unless `--seconds`, `--fps`, `--width`, `--height` say otherwise. Every
  frame is rendered at a fixed time step, so the film is smooth however
  long a frame takes. The film preset takes about 0.4 s per frame on an M2;
  `--preset high` is about ten times faster
- `--bench`: time the cameras off-screen; `Scripts/benchmark.sh` runs the
  whole set and writes tables to `bench/` (see docs/PERFORMANCE.md)

- `--scene name`: `stahl` (default), `stahl-dusk` (the same scene with the
  sun low in the west, same cameras) or a test scene: `lighting`, `rt`,
  `atmosphere`, `post`, `forward`, `demo`
- `--set name=value`: switch a pass group off or tune it (see
  `Sources/DemoKit/PostOptions.swift`). Examples: `--set bloom=0`,
  `--set renderScale=0.44 --set dynres=0` (a fixed render scale),
  `--set freeze=1` (stop the fire, aircraft and twinkling, so any flicker
  left comes from the renderer), `--set fogHalfRate=0` (light every fog cell
  every frame)

Cameras in the `stahl` scenes: `shulman` (default), `terrace`, `pool`,
`interior`, `skyline`, `grid`, `aerial`, `house`, `overview`, and three
views for checking the model: `hills`, `cantilever`, `plan`.

`Scripts/render-gallery.sh` renders all the pictures in `docs/gallery/`.

`.build/release/Tranquility` takes the same flags. Its one scene,
`tranquility`, is a placeholder: a grey plain, a box and a low sun, with the
cameras `hero` and `overview`.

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
Sources/DemoKit/           shared shell of the demo apps (window, headless, benchmark, video,
                           stability, --set options, SceneProvider) and content helpers
Sources/StahlHouse/        demo app: the Stahl House and Los Angeles, test scenes
Sources/Tranquility/       demo app: the Apollo 11 landing site (placeholder)
Sources/Guggenheim/        demo app: the Guggenheim rotunda and its fluorescent lights
Tests/NightfallTests/      math, layout, culling, mesh, shader and render tests
Tests/DemoKitTests/        flythrough path, flicker measurement
Tests/StahlHouseTests/     terrain, house, city and whole-scene tests
Tests/TranquilityTests/    the placeholder scene validates and renders
Tests/GuggenheimTests/     ramp geometry, the hang, the walk up the ramp
docs/ARCHITECTURE.md       the contract
```
