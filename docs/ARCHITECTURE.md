# Nightfall — architecture contract

Nightfall is a reusable macOS Metal renderer in Swift. Its pipeline follows the
stage breakdown in Ben Houston's "GTA 6 graphics rendering: what we know so far"
(https://ben3d.ca/blog/gta-6-graphics-rendering-what-we-know-so-far): a deferred
opaque pass, clustered textured area lights, shadow maps with PCSS, per-pixel
ray-traced diffuse GI, hybrid SSR + ray-traced reflections, froxel fog plus a
far raymarch, water, and a cinematic presentation chain ending in a temporal
resolve. The demo, `StahlHouse`, renders Los Angeles at night from Case Study
House #22.

This file is the contract between modules. If code and this file disagree,
fix one of them in the same change.

## Package layout

```
Package.swift                 swift-tools 6.0, macOS 15+, Swift language mode 5
Sources/Nightfall/            the library (no demo content, no AppKit windows)
  Core/                       device context, shader library, resource pool, math, camera
  Scene/                      meshes, materials, instances, lights, environment
  Passes/                     one file (or folder) per render pass
  Shaders/                    .metal + .h sources, shipped as resources
  Renderer.swift              pass list, per-frame uniforms, render(scene:camera:to:)
Sources/DemoKit/              shared shell of the demo apps + content helpers (package access only)
Sources/StahlHouse/           demo executable: the Stahl House content, test scenes
Sources/Tranquility/          demo executable: Tranquility Base, the Apollo 11 landing site
Sources/Guggenheim/           demo executable: the Guggenheim rotunda, lit by fluorescent tubes
Tests/NightfallTests/         math, packing, culling, cluster assignment, shader compile
Tests/DemoKitTests/           shell: flythrough path, flicker measurement
Tests/StahlHouseTests/        terrain, house, city, whole-scene and smoke renders
Tests/TranquilityTests/       ground, descent stage, surface items, visitors, Earth, whole-scene renders
Tests/GuggenheimTests/        ramp geometry, the hang, the walk map
```

Build with `swift build -c release`. SwiftPM does not compile `.metal`, so
shaders ship as text resources and `ShaderLibrary` compiles them at start-up
with `MTLDevice.makeLibrary(source:)` after resolving `#include "…"` itself.
Every shader file must compile; a test compiles all of them.

How the shader library works:

- Each `.metal` file is compiled on its own (one Metal library per file).
- `#include "x"` is looked up next to the including file, then in `Shaders/`.
  A header with an include guard (`#ifndef X` / `#define X` as its first two
  directives) or `#pragma once` is inlined at most once per file. Include
  cycles are an error.
- `#line` directives are inserted, so compiler errors name the original file
  and line.
- Fast math is on; the language version is the newest available (Metal 4.0 on
  macOS 26, 3.2 on macOS 15).
- Libraries and pipeline states are cached. `RenderContext(shaderDirectory:)`
  reads shaders from a source folder instead of the bundle, for editing
  without rebuilding (the demo sets it from `NIGHTFALL_SHADER_DIR`).
- The library never reads environment variables and never prints.
  Developer switches are `Renderer.diagnostics` (`RenderDiagnostics`, all
  off by default); log lines go to `RenderContext.log`. A development tool
  opts in to the `NIGHTFALL_*` variables with
  `RenderDiagnostics.fromEnvironment()`, as the demo does.

## Conventions (non-negotiable)

- Right-handed world, +Y up, metres. Camera looks down -Z in view space.
- Reverse-Z, infinite far plane, `depth32Float`, depth compare `greater`, clear 0.
- Matrices are `simd_float4x4`, column vectors, `clip = P * V * M * p`.
- Lighting is HDR linear Rec.709 in `rgba16Float`. Units are photometric:
  luminance cd/m², illuminance lux, area-light emission in cd/m² (nits).
  Exposure is expressed in EV100. The night scene sits around EV100 -1…3.
- Jitter is applied in the projection (Halton 2,3). Motion vectors are
  un-jittered, in UV units, `current - previous`.
- Swift and Metal share struct layouts through `Shaders/ShaderTypes.h`
  (plain C, fixed-size simd types, explicit padding). Swift mirrors them in
  `Core/ShaderTypes.swift` with `MemoryLayout` asserts in the tests. The tests
  also ask the Metal compiler for `sizeof`/`offsetof` and compare.
- No force-unwrap on Metal object creation outside start-up; start-up errors
  throw `NightfallError`.
- Every pass owns a debug label, pushes a debug group, and reports GPU time.
  The renderer does the debug group and the timing for you.
- Lights emit along their local -Z axis. Use
  `AreaLight.transform(at:facing:)` to aim one.

## Frame structure

`Renderer.render(scene:camera:to:)` runs an ordered list of `RenderPass`
objects. `to:` is either a `CAMetalDrawable` (presented) or an off-screen
`MTLTexture`. A pass declares nothing up front; it reads and writes named
textures in `FrameResources` and receives a `FrameContext`.

```swift
public protocol RenderPass: AnyObject {
    var name: String { get }
    var isEnabled: Bool { get set }
    func resize(context: RenderContext, resources: FrameResources) throws
    func execute(frame: FrameContext) throws
    /// Called instead of `execute` when `isEnabled` is false. Default: nothing.
    func writeNeutral(frame: FrameContext) throws
}
```

Every pass has an `init(context: RenderContext) throws`, where it builds its
pipelines. The renderer creates all passes in `Renderer.makeDefaultPasses`.
`resize` runs before the first frame and again whenever the render size, the
output size or `RenderSettings` change. Register textures and buffers there.

`FrameContext` carries: command buffer, `FrameResources`, `FrameUniforms`
(view/proj/inverse/previous matrices, jitter, camera position, time, frame
index, render size, output size, exposure; CPU copy in `uniforms`, GPU copy in
`uniformsSlice`), the `SceneGPU` (uploaded geometry, materials, instance
buffer, light buffers, acceleration structure), the CPU `Scene`, the camera,
the settings, the debug view, `visibility` (this frame's culled draw lists),
`historyInvalid`, and a per-frame bump allocator for small uniform blocks.

Internal render resolution and output resolution are separate (the presets
render at 0.5–0.77× the output size; the temporal resolve upscales).

Dynamic resolution (`settings.dynamicResolution`, on in the real-time
presets, off for `film`) picks the render scale each frame from measured GPU
frame times: `DynamicResolutionController` (Core/DynamicResolution.swift)
steps down quickly when frames go over the target and back up slowly when
there is room, on a fixed ladder of scales. A change of scale recreates
nothing: render-size textures are allocated once, at the top of the ladder,
and each frame renders into their top-left part (next section). Every
history, render-size and output-size, survives the change.

### Render-size textures (rules for pass authors)

With dynamic resolution on, a texture registered at `.render(s)` is
allocated at `renderCapacity × s` (rounded up), where `renderCapacity` is the
render size at the largest scale of the ladder. Only its top-left corner
holds this frame's picture: the **valid region**, `ceil(renderSize × s)`
texels. The rest holds stale data from earlier, larger frames. With dynamic
resolution off (the `film` tier, `--set dynres=0`), capacity and render size
are the same and the valid region is the whole texture.

The sizes are in `NFFrameUniforms` and on the CPU side:

| What | Shader | Swift |
|---|---|---|
| this frame's render size | `frame.renderSize` | `frame.renderSize`, `resources.renderSize` |
| last frame's render size | `frame.prevRenderSize` | `resources.previousRenderSize` |
| allocated size | `frame.renderCapacity`, `frame.invRenderCapacity` | `resources.renderCapacity` |
| valid region of a `.render(s)` texture | `nf_render_valid(s, frame)` | `frame.validSize(key)`, `resources.validSize(of:)` |
| same, last frame (for histories) | `nf_prev_render_valid(s, frame)` | `resources.previousValidSize(of:)` |

The rules:

1. **Dispatch over the valid region**, not the texture size:
   `kernel.dispatch(frame, width: frame.renderSize.x, …)` or
   `frame.validSize(key)`. Never `texture.width`. In the shader, guard with
   the valid size (`frame.renderSize`, or a size passed in), not
   `get_width()`.
2. **Render passes need nothing**: `frame.makeRenderEncoder` sets the
   render-target size, viewport and scissor to the valid region of the
   first attachment. Fragment `position.xy` is then in valid-region pixels,
   and `position.xy * frame.invRenderSize` is the screen uv as before.
3. **Never read outside the valid region.** Screen uv (0…1 over the image)
   is not texture uv any more. Convert it:
   - `nf_render_uv(uv, frame)` for a full render-size texture,
   - `nf_region_uv(uv, nf_render_valid(s, frame), texture)` for `.render(s)`,
   - `nf_clamp_texel(p, valid)` for `read()` with a neighbourhood.

   These clamp to the centre of the edge texels, so a bilinear tap never
   blends in a stale texel. A `gather` must use a 2×2 footprint that stays
   inside (clamp the centre to `[1, valid − 1]`), as must any other filter
   with a wider footprint.
4. **Histories hold last frame's region.** Read the previous half of a
   history pair with `nf_prev_render_uv` / `nf_prev_render_valid` (or
   `rt_prev_trace_size` in Denoise.h). After a history reset,
   `prevRenderSize` equals `renderSize`.
5. **Mip chains** of render-size textures are valid at level k over
   `max(1, valid0 >> k)` texels (`nf_mip_valid`). Build them with
   `RegionMips` (or a pass of your own over the valid region), never with
   `generateMipmaps`, which averages stale texels into the edge. Sample a
   level with `nf_region_uv_lod`.
6. **Copies** copy the valid region only (a blit with `sourceSize` set to
   the valid size), not the whole texture.
7. **Output-size textures are not affected** (TAA output, bloom, lens,
   distant lights). A pass that reads a render-size texture from an
   output-size pass converts uv with rule 3.

A frame never reallocates for a scale change, and the GPU is not waited
for. A pass's `resize` runs only when the output size, the capacity or the
settings change.

To check a pass, set `RenderDiagnostics.unusedRegionFill`
(`NIGHTFALL_FILL_UNUSED=loud` or `alternate`): every frame, the unused part
of every render-size texture is filled with huge values (depth at the near
plane) or with zeros (depth at the far plane). A pass that reads outside the
valid region then shows bright smears along the right or bottom edge.
`DynamicResolutionRenderTests.testUnusedRegionDoesNotLeak` and
`SubRectangleTests` render with both fills through a series of scale steps
and require the same picture.

By default a frame is one command buffer and `renderer.timings` has only the
frame's GPU time. With `settings.debug.perPassTiming` on, each pass gets its
own command buffer, so `frame.commandBuffer` changes between passes; never
keep it. Read the GPU times from `renderer.timings` (`.table` prints them).
Per-pass command buffers cost CPU time and stop passes from overlapping, so
their total is higher than the real frame time. For a finer split without
that, set `RenderDiagnostics.encoderTiming` (`NIGHTFALL_ENCODER_TIMING=1`):
every encoder gets GPU timestamps, read from `renderer.encoderTimings`.
See docs/PERFORMANCE.md.

### Writing a pass

Helpers so a pass does not repeat boilerplate:

- `ComputeKernel(context, file:, function:)` then
  `kernel.dispatch(frame, width:, height:) { encoder in … }`. It makes an
  encoder, binds the frame uniforms and scene, and dispatches exactly
  width × height threads.
- `FullscreenPass(context, file:, fragment:)` then
  `pass.draw(frame, to: [textures]) { encoder in … }`. The `.metal` file must
  `#include "Fullscreen.h"`, which provides the vertex function.
- `frame.makeComputeEncoder()`, `makeRenderEncoder(_:)`, `makeBlitEncoder()`
  label encoders with the pass name. `frame.bindCommon(encoder)` binds slots 0
  and 1 (below).
- `context.shaders.computePipeline(file:function:)` and
  `renderPipeline(RenderPipelineDescription)` build cached pipeline states.

Binding slots, the same in every shader:

| Slot | Contents |
|---|---|
| `buffer(0)` | `constant NFFrameUniforms&` |
| `buffer(1)` | `constant NFSceneResources&`: argument buffer holding pointers to every scene buffer, the texture table and the acceleration structure |
| `buffer(2)` and up | the pass's own data |

Scene resources live in a residency set attached to the command queue, so
passes never call `useResource` for them. `bindCommon` marks the acceleration
structure as read so the encoder waits for this frame's TLAS refit.

### Named frame textures

Registered by the renderer before any pass runs:

| Key | Format | Size | Contents |
|---|---|---|---|
| `depth` | depth32Float | render | reverse-Z scene depth |
| `gbufferAlbedo` | rgba8Unorm_srgb | render | base colour rgb, a = shading model id / 255 |
| `gbufferNormal` | rg16Snorm | render | octahedral world normal |
| `gbufferMaterial` | rgba8Unorm | render | roughness, metallic, ambient occlusion, flags / 255 (`NFGBufferFlags`) |
| `gbufferEmissive` | rg11b10Float | render | emitted luminance, pre-exposed by nothing |
| `velocity` | rg16Float | render | motion vectors, sky pixels included |
| `linearDepthPyramid` | r32Float, mips | render | linear view depth (−z_view, metres), min pyramid (Hi-Z); sky = `NF_SKY_LINEAR_DEPTH` |
| `directDiffuse`, `directSpecular` | rg11b10Float | render | outgoing radiance from direct light (diffuse has albedo applied); split so skin/GI can treat them apart |
| `shadowMask` | rgba8Unorm | render | r = directional visibility, rest reserved |
| `giDiffuse` | rgba16Float | render | denoised indirect irradiance / π, a = AO |
| `reflections` | rgba16Float | render | denoised specular radiance, a = confidence |
| `sceneColor` | rgba16Float | render | lit opaque + sky + transparents + fog |
| `sceneColorHistory` | rgba16Float | output | temporal resolve history (previous frame's `resolved`) |
| `resolved` | rgba16Float | output | after temporal resolve |
| `postColor` | rgba16Float | output | post chain colour: depth of field output, read by bloom, lens and output. When depth of field is off, TemporalResolvePass binds it to `resolved` with `setExternal` (no copy); DepthOfFieldPass clears that binding and writes the real texture |
| `bloomPyramid` | rg11b10Float, 6 mips | output/2 | |
| `debug` | rgba16Float | render | written by the pass that owns the active pass-written debug view |
| `final` | bgra8Unorm_srgb or rgba16Float (EDR) | output | presented (the drawable or off-screen target) |

`resolved` and `sceneColorHistory` are a history pair: the renderer swaps them
after every frame.

Shared textures and buffers outside this table are registered by the pass
that produces them, in its `resize`, with a neutral starting value. Their keys
are declared in `Core/ResourceKeys.swift`, so consumers can find them even
when the producer is switched off:

| Key | Kind | Producer | Contents |
|---|---|---|---|
| `shadowCascades` | depth32Float 2D array | ShadowPass | directional light (sun or moon) cascades, reverse-Z ortho |
| `shadowAtlas` | depth32Float | ShadowPass | local-light shadow atlas |
| `shadowData` | buffer, per frame | ShadowPass | `NFShadowData` |
| `localShadows` | buffer, per frame | ShadowPass | `NFLocalShadow[]`, indexed by `NFAreaLight.shadowIndex` |
| `lightClusterGrid` | buffer | LightClusterPass | `NFClusterEntry` per cluster |
| `lightClusterIndices` | buffer | LightClusterPass | light indices |
| `skyTransmittanceLUT`, `skyMultiScatteringLUT`, `skyViewLUT` | rgba16Float | SkyPass | atmosphere LUTs (sky-view layout in `Sky.h`) |
| `fogVolume` | rgba16Float 3D | VolumetricFogPass | in-scatter rgb, transmittance a (layout in `Fog.h`) |
| `lensFlare` | rg11b10Float, output/2 | LensPass | added by OutputPass |
| `exposure` | buffer | ExposurePass (registered by the renderer) | `NFExposure`, read by OutputPass |
| `mirrorMask` | rg16Float, render, history pair | ForwardReflectionsPass | flat glass that acts as a mirror for the city lights: r = reflectance × share of the reflection that escapes to the sky, g = the plane's slot in this frame's list of chosen planes, 1–4 (0 = no mirror; slots, not scene ids, because a half float holds only small integers exactly; the history is remapped when the list changes). Un-jittered and temporally steadied. Cleared to 0. Read by DistantLightsPass (layout in `PlanarMirrors.h`) |

A pass's private textures use keys prefixed with the pass name
(`"gi.halfResNormal"`). `FrameResources` supports history pairs
(`registerHistory`, swapped by the renderer), ping-pong pairs
(`registerPingPong`, swapped by the pass) and per-frame buffer copies
(`BufferSpec(perFrame: true)`) for data the CPU writes every frame.

Shading model ids: 0 default lit, 1 skin, 2 glass (forward), 3 water, 4 foliage,
5 unlit emissive, 6 regolith (see "Airless worlds"). Skin is identified by this
id; there is no stencil buffer (`depth` has no stencil).

### Pass order (maps to the article's stages)

1. `SceneUpdatePass` — culling, LOD choice, instance upload, TLAS refit. (Stage 1)
2. `ShadowPass` — moon/sun cascades (4 × 2048), cached local-light atlas
   (4096², static fixtures cached, N updates per frame). (Stage 2)
3. `GBufferPass` — opaque geometry, parallax occlusion optional. (Stage 1)
4. `DepthPyramidPass` — Hi-Z for screen traces.
   - `DebugRayTracePass` — debug only: ray-traces primary visibility into
     `debug` when a ray-traced debug view is active. Does nothing otherwise.
5. `LightClusterPass` — 16×9×24 view clusters, compute-built light lists. (Stage 2)
6. `DeferredLightingPass` — textured area lights via linearly transformed
   cosines (rect, disk, tube, sphere), PCSS visibility multiplied in
   separately, tinted shadows through coloured glass. Writes `shadowMask`,
   because ShadowPass runs before the G-buffer exists. Also fills the
   `lightingResources` argument buffer (LightingResources.h: cluster lists,
   shadow maps, LTC tables) that the fog, water and glass shade with, so
   every pass lights with the same lists and shadows. (Stage 2)
7. `SkyPass` — physically based atmosphere LUTs (transmittance,
   multi-scattering, sky-view), moon disc, star field, urban sky-glow term.
   Draws the sky into the sky pixels (depth 0) of `sceneColor`. Runs before
   GI and reflections because their misses sample this frame's sky-view LUT.
   (Stage 5)
8. `CloudPass` — procedural volumetric clouds, quarter-res, temporally
   reprojected, lit by moon and by the city from below. Writes `cloudLayer`;
   the fog composite blends it in at its own depth. (Stage 5)
9. `DistantLightsPanoramaPass` — the first half of `DistantLightsPass`: tile
   culling and the `distantLightsPanorama` (city lights around the camera,
   with their full extinction), so reflections of this frame can read it.
10. `DiffuseGIPass` — one ray per pixel at half resolution: screen trace
    against Hi-Z first, continue into the BVH on a miss, simplified hit
    lighting, further bounces from a world-space irradiance cache
    (camera-centred clipmap of SH probes), temporal + à-trous denoise,
    depth/normal-aware upsample. (Stage 3)
11. `ReflectionPass` — GGX-importance-sampled rays, SSR first then BVH, sky /
    captured cube fallback, own temporal + spatial denoiser. Planar mirror
    support for flagged surfaces. (Stage 4)
12. `LightingCompositePass` — direct + GI·albedo·occlusion + reflections·BRDF
    + emissive, written only to opaque pixels (depth > 0).
13. `SkinPass` — separable screen-space SSS on skin pixels (shading model 1),
    with the same diffuse formula as the composite. (Stage 6)
14. `VolumetricFogPass` — 160×88×64 froxel grid to 160 m, moon + clustered
    local lights with shadow-map visibility, then half-res far raymarch that
    keeps local-light scattering by sampling a top-down emission map of the
    city. In the real-time tiers only half of the froxels are lit each
    frame (alternating slabs of four depth slices); the others keep their
    reprojected history (`Volumetrics.halfRateLighting`, off in `film`).
    Applied to opaque here. The fog headers (Fog.h, Atmosphere.h) are
    the one definition of extinction: every other pass that dims light by
    the air uses them. (Stage 5)
15. `DistantLightsPass` — LOD light sprites: millions of city lights as
    energy-conserving HDR points with twinkle, drawn over the fogged scene and
    dimmed once by the haze between the camera and the light (the fog's own
    medium in closed form, per tile; not the fog textures, which are
    jittered and dithered every frame). The depth test is made steady: a
    4×4-texel tent, a light is hidden by what stands well in front of it or
    when it is behind all of the surface around it, and each light's
    visibility is averaged over frames in a per-light history buffer,
    clamped to what the jitter alone could change. The haze's glow around the city comes from the fog (emission map),
    not from the sprites. Not in the article; needed for a city at night and
    modelled on GTA V's distant light LODs. Lights bright enough get a
    diffraction star (spikes from the aperture blades, length from the
    f-number and exposure), drawn in a second draw at output resolution.
    Flat glass mirrors the city: for each mirror plane in
    `Visibility.planarMirrors` the culling pass also keeps the tiles whose
    mirror image lands on that pane's part of the screen, and the same lights
    are drawn a second time at their mirrored positions, weighted by
    `mirrorMask`. The haze along the reflected path (eye → pane → light) is
    the transmittance seen from the mirrored camera.
    Where the sprites go: the temporal resolve (pass 19) writes its result
    twice, into `resolved` (the history) and into `distantLights.lit`. The
    sprites are drawn straight onto `lit`, and `resolved` points at `lit`
    for the rest of the frame, so the history never holds the lights. The
    point and star shaders add to the pixel themselves (they read it from
    tile memory and keep the sum under the 16-bit float limit). The blurred
    haze aureole around the lights is added by OutputPass. A separate
    full-size pass to combine the layers cost about 1 ms.
16. `ForwardReflectionsPass` — reflections for water and glass, once per
    frame: a raster pre-pass finds the front-most water or glass surface at
    each pixel, then one hybrid ray (screen, then BVH) per 2×2 block where the
    reflection would be visible after exposure, then temporal accumulation.
    Water and glass read it for their front-most surface only. It first fills
    the water's ripple texture for the frame (40 small waves summed into a
    tileable 256×256 texture with mips, `WaterRipples`), which its pre-pass and
    pass 17 both read. Afterwards it writes `mirrorMask` for the mirror
    planes of the frame. (Stage 7)
17. `WaterPass` — pool/ocean surface: wave normals, Fresnel, refraction of the
    lit scene with absorption on the way down and back up, caustics, the
    reflection from pass 16. Caustics focus two lights: the moon, refracted on
    the way in, and each pool lamp, reflected back down by the underside of
    the surface. Each light's size blurs its own pattern. Planes are a
    displaced grid, meshes (a pool outline) are drawn as is. Rebuilds `linearDepthPyramid` after writing
    depth, so TAA, depth of field and glass see the water surface. (Stage 7)
18. `TransparentPass` — forward glass as thin slabs, back to front: every
    pane gets tint, Fresnel and fog at its own depth; the front-most pane also
    gets the reflection from pass 16 and lamp highlights. On a mirror pane
    the city lights are left out of that reflection: pass 15 draws them as
    sharp mirrored points instead. Smooth panes behind it reflect only the
    sky. (Stage 7)
19. `TemporalResolvePass` — in-house TAA with variance clipping, or MetalFX
    temporal upscaling when available (the PSSR role). (Presentation)
    It first applies the double exposure's far-field gain to `sceneColor`.
    When the city lights run, it also writes its result into
    `distantLights.lit` (alpha 0) for pass 15 to draw onto.
20. `ExposurePass` — histogram auto exposure with adaptation. Writes `exposure`.
21. `DepthOfFieldPass` — physically parameterised CoC, gather bokeh.
    `resolved` → `postColor`. Off by default; when off it does nothing and
    `postColor` is simply `resolved`. Output sharpening (RCAS) is done in
    OutputPass, so the TAA history stays unsharpened.
22. `BloomPass` — 13-tap downsample / tent upsample chain. Its level weights
    come from `GlareModel`: lens scatter, round-aperture diffraction and film
    halation, per colour channel. OutputPass keeps 1 minus their sum of the
    image, so the glare moves light around and never adds any.
23. `LensPass` — anamorphic streaks, ghosts, veiling glare from bright lights.
    (Diffraction stars are drawn per light by `DistantLightsPass`.)
24. `OutputPass` — film-style tone mapping (AgX-like with a filmic shoulder),
    colour grade LUT, vignette, grain, dithering, optional EDR output. It
    also adds the city lights' blurred aureole (pass 15), after the glare.

Hair (strand rendering) is the one article stage not in v1; the pass list
leaves room for it after 13.

### Shared shader headers

Each header has one owner. Others include it but ask the owner for changes.

| Header | Owner | Contents |
|---|---|---|
| `ShaderTypes.h` | foundation | every struct shared with Swift, constants, enums |
| `Common.h` | foundation | samplers, colour, octahedral normals, depth/position reconstruction, hashes |
| `Fullscreen.h` | foundation | `nf_fullscreen_vertex` |
| `GBuffer.h` | foundation | `nf_load_gbuffer` |
| `BRDF.h` | foundation | GGX, Smith, Schlick, Lambert, environment BRDF; used by every pass that shades |
| `SceneAccess.h` | foundation | texture table, material evaluation, vertex fetch and interpolation |
| `RayTracing.h` | foundation | `nf_trace_closest`, `nf_trace_occluded` (optional instance mask, `NF_RT_MASK_*` in ShaderTypes.h), `nf_shade_hit` |
| `LightingResources.h` | DeferredLightingPass | `NFLightingResources`, the argument buffer in `lightingResources` |
| `AreaLights.h` | DeferredLightingPass | LTC area lights: `nf_ltc_surface`, `nf_eval_area_light_ltc`, `nf_area_light_illuminance` |
| `Shadows.h` | ShadowPass | `nf_moon_visibility(_fast)`, `nf_area_light_visibility(_fast)` (RGB, tinted by coloured glass) |
| `Clusters.h` | LightClusterPass | cluster slicing and lookup |
| `Sky.h` | SkyPass | sky-view LUT mapping, `nf_sample_sky` |
| `Fog.h` | VolumetricFogPass | froxel mapping, `nf_sample_fog`, `nf_sample_fog_far`, `nf_apply_fog`, `nf_fog_transmittance` |
| `Atmosphere.h` | SkyPass / VolumetricFogPass | shared `AtmosphereParams`, closed-form `atmo_view_transmittance` |
| `ForwardShading.h` | WaterPass / TransparentPass | clustered LTC lights and shadows for forward surfaces, front-surface reflection lookup |
| `PlanarMirrors.h` | ForwardReflectionsPass | `NFMirrorPlanes`, `nf_mirror_plane_id`, layout of `mirrorMask` |

## Scene model (CPU side)

- `Mesh`: vertex buffer (position, normal, tangent, uv0, colour), index
  buffer, submeshes, bounds, optional LOD chain. Front faces are
  counter-clockwise. `MeshBuilder` makes boxes, planes, cylinders, spheres and
  extruded profiles; uvs are in metres.
- `Material`: base colour, metallic, roughness, emissive (nits), normal /
  ORM / emissive textures, shading model, alpha mode, transmission tint,
  optional procedural-window parameters for buildings. The G-buffer
  averages the window pattern over each pixel (four samples) once a window
  cell is no bigger than a few pixels, so far buildings do not blink as
  the jitter moves the sample. Ray hits take one sample.
- `Instance`: mesh, material overrides, transform, flags (casts shadow, in
  ray-tracing scene, static, visible). `InstanceFlags.rayTracingOnly` is a
  stand-in only rays see (not rasterised, no shadow maps), for coarse proxies
  of detailed render geometry. The previous transform is tracked by
  `SceneGPU`, not stored on the instance.
- `AreaLight`: shape (rect / disk / tube / sphere / spot cone), transform,
  luminance, colour, optional emission texture, range, shadow mode
  (none / cached / dynamic), volumetric flag.
- `DistantLight`: position, colour·intensity (candela), size class (emitter
  radius in metres), flicker seed. Stored in tiles for culling; millions are
  expected.
- `Environment`: atmosphere, moon direction/phase/illuminance, star field,
  cloud layer, fog density and height falloff, city emission map, wind,
  ambient term (fallback for GI misses, glass and in-water scattering),
  optional planet in the sky (see "Airless worlds").
- `WaterSurface`: plane or mesh, wave spectrum parameters, absorption, scattering.
- `PlanarMirror`: a plane, its bounds and its glass area. `Scene.planarMirrors`
  lists them; when it is nil (the default) they are found automatically from
  smooth flat glass (`PlanarMirrors.find`), once per revision. Each frame
  `SceneUpdatePass` picks the ones that cover the most screen (up to
  `distantLights.maxMirrorPlanes`, 4) into `Visibility.planarMirrors`.
- `Camera`: position, orientation, focal length, sensor size, aperture,
  focus distance, shutter, ISO / EV compensation.

`Scene.revision` goes up on every structural change (adding meshes,
materials, textures, instances, distant lights or water), and the renderer
then uploads the whole scene again. Moving non-static instances, changing area
lights and changing the environment are cheap per-frame updates.

`SceneGPU` owns the uploaded form: one shared vertex/index buffer pair so the
ray-tracing hit shader can fetch attributes by instance + primitive id, a
material buffer, an instance buffer, a texture table (bindless, in the scene
argument buffer), and the instance acceleration structure (one compacted
BLAS per mesh, built once; the TLAS is refit every frame while dynamic
instances exist). TLAS instance i is scene instance i, and BLAS geometry g is
submesh g. `RayTracing.h` turns a hit into a shaded surface.

## Airless worlds, the planet and regolith

**Vacuum.** `Environment.airless(planetRadius:)` turns off everything that
scatters or glows: Rayleigh, Mie and ozone scales 0, no fog or marine layer, no
clouds, sky glow, city light, ambient fallback or star twinkle, and no moon
light. With no air (`Atmosphere.isVacuum`):

- The sky above the horizon is exactly 0 apart from the sun disc, stars, a
  visible moon and the planet; below it, the sky-view LUT's ground (lit
  ground of albedo `Atmosphere.groundAlbedo`), sampled at least 2.5 texels
  below the horizon row so its B-spline does not smear it upwards.
- The horizon is the geometric horizon of a sphere of `planetRadius` seen from
  the camera's altitude h: cos = −sqrt(h (2R + h)) / (R + h), computed in
  double on the CPU (`AtmosphereParams.horizon`). The sun's light fades over
  its own disc across it; the disc, moon and stars are cut pixel by pixel.
- The sun reaches the ground undimmed and unreddened (transmittance exactly 1,
  `AtmosphereModel.sunThroughAir`).
- `VolumetricFogPass` is skipped when nothing fills the air
  (`Environment.hasNoParticipatingMedium`), and its neutral composite is
  skipped when there are no clouds to blend.

**Sun disc.** Drawn at its real luminance: illuminance / (pi r^2) with limb
darkening 1 − 0.6 (1 − mu) (mean 0.8), r = 0.00465 rad, about 1.9e9 nits in
space. Every lighting buffer is clamped below the fp16 limit with the colour
kept (`nf_clamp_radiance`, 60 000 nits), which also stops a mirror's or gold
foil's sun glint (the disc-widened GGX in `nf_eval_moon`) from turning into
inf. The light the clamp takes off the disc is put back by OutputPass in fp32
as the same glare the bloom levels make: level i as a Gaussian of sigma 0.75 ·
2^(i+1) output pixels with the level's RGB weight, times the share of the disc
that is visible (64 points against the depth buffer, the screen edge and the
horizon, each weighted by the cloud layer's transmittance there;
`output_sun_visibility`). Ray misses never add the sun: its glint on
every surface comes from the direct light. Ray-traced GI and reflections clamp
each ray at max(4000 nits, 2 / exposure), so daylight bounces are not cut,
and then at 60 000 nits per channel, so the value fits the 16-bit targets.

**Planet.** `Environment.planet` (`Planet`: direction, angular radius, optional
equirectangular albedo `TextureID` with pole axis and rotation, fallback
colour, albedo scale, optional limb glow) is drawn by SkyPass as a sphere lit
by the sun with Lambert's law, opaque on its night side (it hides the stars).
Ray misses see a disc of its mean radiance E A / pi · (2/3) · Phi(alpha), with
Phi(alpha) = (sin alpha + (pi − alpha) cos alpha) / pi the phase law of a
Lambert sphere (Russell 1916) at phase angle alpha. `Environment.planetLight`
gives the illuminance it sends to the ground (Earth full from the Moon, 10-15
lux) and `usePlanetAsNightLight()` makes it the night's directional light
through the moon slot with `Moon.discVisible = false`; ray misses then leave
the disc out so its light is not counted twice.

**Regolith (shading model 6).** `BRDF.h nf_regolith_factor`:

    f_r = baseColor / pi · s(mu0, mu, g) / A(mu0)
    s   = P(g) · [2 L(g) / (mu0 + mu) + 1 − L(g)] · (1 + B(g)) · (1 + C(g))
    L(g) = clamp(1 − 0.019 g + 2.42e-4 g^2 − 1.46e-6 g^3, 0, 1)    (g in degrees)
    P(g) = (1 − xi^2) / (1 + xi^2 − 2 xi cos g)^1.5,  xi = 0.25
    B(g) = B0 / (1 + tan(g/2) / h),  B0 = 1,  h = 0.06
    C(g) = C0 / (1 + tan(g/2) / hc), C0 = 0.35, hc = 0.012
    A(m) = 1.018 (2.2707 + 1.22899 m − 0.408521 m^2 − 1.596575 m ln(1 + 1/m))

mu0 = N·L, mu = N·V, g the phase angle (cos g = L·V). L(g) is McEwen's
lunar-Lambert weight (McEwen 1996, Clementine; L = 1 is Lommel-Seeliger, the
flat full moon). P is a Henyey-Greenstein backscattering lobe in phase angle
(Hapke's single-particle phase function; lunar b = 0.2-0.3, Hapke 2012). B is
Hapke's shadow-hiding opposition surge (Hapke 1986); lunar fits give
h = 0.05-0.07 and B0 near 1 (Helfenstein & Veverka 1987, Hapke 2012). C is
the coherent-backscatter peak, about 1.4° wide at half height: the bright
halo round the shadow of your own head (heiligenschein) in the down-sun
Apollo photographs. A(mu0)
is a fit (within 0.6 %) of the shape's directional albedo (1/pi) ∫ s mu dω,
raised 1.8 % so it is never below it with C included: the directional-hemispherical
reflectance is baseColor (−2 %, +0.2 %) at every incidence, so baseColor ≤ 1
conserves energy and baseColor means the same albedo as for a Lambert surface.
The hemispherical-directional reflectance (uniform light) is baseColor ± 4 %,
so the bounce light is applied as Lambert's (GI times baseColor). No specular
lobe; metallic is forced to 0 and roughness to 1, so the reflection passes
leave it alone. Used by the deferred directional light, area lights (towards
the light's centre; the Monte Carlo reference per sample) and the ray-traced
hit lighting (the direct sample); SkinPass and the forward passes (glass,
water) do not see it.

**Irradiance cache under a black sky.** The cache's L1 probes cannot hold a
black sky over a lit ground: their radiance rings into the sky directions.
With `gi.exactSkyAboveScene`, rays that leave the traced range above the
highest point of the scene and going up take the sky instead of the cache
(`NFSceneUniforms.sceneExtent`, `rt_beyond_scene_top`). Off by default (it
makes open ground under Earth's sky 20-40 % brighter by day and darker at
night than the scenes were tuned with); on for airless scenes.

**Shadows for a low sun on open ground.** `shadows.maxDistance` up to the
horizon (2.5 km), `shadows.splitLambda` close to 1 (0.97) so the first
cascade stays a few metres deep, and `shadows.directionalContactShadows` to
close the gap the cascades' bias leaves at the foot of every caster.

## Settings

`RenderSettings` is a plain struct with nested groups (shadows, gi,
reflections, volumetrics, clouds, post, upscaling, debug) and quality presets
`low / medium / high / ultra`, mirroring the tier idea in the article.
Every pass must behave when its feature is disabled (write neutral output).

## Demo executables

The demo apps share `DemoKit`, a library target whose API is `package`
(visible to the targets of this package, never outside it). It holds the
shell: command-line parsing (`Options.swift`), the window with its walking
and fly cameras (`WindowApp.swift`, `Walk.swift`), headless stills, `--bench`, `--video`, `--stability`,
`--set` options, the flythrough path, and the `NIGHTFALL_*` developer
switches. It also holds the generic content helpers: `ContentRNG` and `Hash`
(deterministic random numbers), `Noise`, `Shapes` and `Soft` (mesh
geometry), `TextureGen`, `MeshBatch` (merging geometry per material),
`Photometry`, `contentLog` / `timed`, `ContentRuntime` and
`contentAnimationFrozen` (`--set freeze=1`).

An app's `main.swift` is its scene registry and one call:

```swift
DemoApp(name: "StahlHouse", scenes: sceneRegistry, defaultScene: "stahl").run()
```

The name prefixes error messages and content log lines. `--scene name`
picks a scene from the registry (or `NIGHTFALL_SCENE`).

`StahlHouse` builds its content procedurally (no downloaded assets):
the house (steel frame, glass walls, cantilevered deck, pool, interior
lights and furniture), the hillside, and Los Angeles below (street grid with
the long boulevards, downtown and Century City skylines, freeway light
streams, the basin fading into haze).

Content comes from a type that conforms to `SceneProvider`
(`Sources/DemoKit/SceneProvider.swift`): it builds the `Scene`, names the
cameras, gives each camera's look, and animates the scene each frame. It may
also supply `flythroughStops`, the viewpoints of the looping path that
`--flythrough`, `--fly-at` and `--video` follow (default none: those flags
then fail), `benchmarkCameras` (default all cameras), and `makeWalkWorld`,
the map for walking in the scene (default none: fly camera only).

A `WalkWorld` (`Sources/DemoKit/Walk.swift`) is a plan of the scene, kept
apart from the render geometry: a function from a plan point to the height
of the ground there (nil where nobody can stand), a list of obstacles
(circles and turned boxes in plan, each with a bottom and a top), and the
body's numbers (eye height, radius, speeds, gravity). `Walker` advances one
person in it each frame: short sub-steps, pushed out of obstacles, stopped
at edges and at ledges above step height, falling where the ground drops.
The window uses it when the camera is on foot; `--stand` uses it to place a
headless camera at eye height. Where floors lie above one another (the
Guggenheim's ramp), the world also sets `storeys`: the highest surface under
a plan point that is not above a given height. The walker asks it with the
height of their feet plus a step, so they stay on their own floor; `ground`
is then the lowest floor. `StahlScene` is
the real content (`--scene stahl`); `DemoScene.swift` and the other test
scenes exercise single pass groups.

`Tranquility` is the second app: Tranquility Base as a visitor would find it
today, built from `docs/reference/apollo-11-tranquility-base.md` (also
procedural, no downloaded assets). `TranquilityScene` calls five generators,
each in its own folder under `Sources/Tranquility/Content/`:

| Generator | Folder | What it builds |
|---|---|---|
| `TerrainBuilder` | `Terrain/` | the height model `LunarTerrain` (mapped and seeded craters, the slope, curvature to the horizon), a quadtree mesh from 3 mm cells at the famous bootprint to a 26 km root, bootprints and tracks as geometry, rocks, the regolith material |
| `LanderBuilder` | `Lander/` | the descent stage of Eagle: foil and black blankets, legs fitted to the ground under each pad, ladder, plaque, MESA |
| `SurfaceItems` | `Items/` | the fallen flag, the TV camera and its cable, the EASEP (seismometer, retroreflector), what the crew threw out, foil scraps |
| `VisitorsBuilder` | `Visitors/` | a companion in a modern suit, the photographer's shadow, work lights for the night |
| `SkyBuilder` | `Sky/` | the airless environment, the sun, the Earth (`EarthTexture`) at its place and phase, stars |

The frame is in `Site.swift`: X east, Z south, Y up, the origin under the
descent stage. Everything that touches the ground asks `LunarTerrain.shared`
for its height. The scene turns on the airless-world settings in
`SceneProvider.configure(settings:)` (see "Airless worlds"). `TRANQ_TIME=night`
replaces the sun with earthlight and switches the work lights on; the cameras
are then re-exposed for it (`TranquilityCameras.all(for:)`).

`Guggenheim` is the third app: the museum's rotunda at night
(`Sources/Guggenheim/Content/`). `Rotunda` holds the measurements and the
frame (origin at the middle of the floor, angles counter-clockwise from +X
seen from above, the ramp climbing with the angle). `RotundaBuilder` sweeps
the ramp, parapet and outer wall round it (`Sweep.strip`) and adds the web
walls, the lift core, the ground floor and the dome. `Exhibition` says what
hangs where and `FlavinBuilder` makes it: fixtures (pan, lamp holders, an
emissive T12 tube) for the eye and tube lights for the light, one or two per
work, each with a cached cube shadow map. Fixtures and tubes cast no
shadows, because each light sits inside its own tubes. The scene has no sun,
moon, sky light or haze (`Environment.airless`): the tubes and their bounces
are all the light there is. 81 tube lights need 486 shadow faces, so
`ShadowPass.maxLocalShadows` is 1024.

It runs two ways:

- `StahlHouse` — an AppKit window with an `MTKView`, on foot or fly camera, a key to
  cycle debug views, `P` to save a screenshot.
- `StahlHouse --headless --out shot.png --width 2560 --height 1440 --frames 64 [--view name] [--camera name]`
  — renders off-screen, letting temporal accumulation converge, and writes a
  PNG. This is how every change is checked: look at the picture.

Debug views (`--view`): albedo, normal, roughness, depth, velocity, direct,
gi, reflections, shadows, clusters (heat map), fog, final, and also metallic,
emissive, rt-albedo, rt-normal (ray-traced, to check against albedo and
normal) and scenecolor. Clusters, fog and the ray-traced views are drawn into
`debug` by the pass that owns them.

## Changes from the first version of this contract

- `RenderPass` gained `writeNeutral(frame:)` (with a default that does
  nothing), so a switched-off pass can still leave valid outputs. Passes are
  built with `init(context:)`.
- Added `DebugRayTracePass` after `DepthPyramidPass`. It only runs for the
  ray-traced debug views.
- Added the `postColor` and `debug` textures, and the producer-registered
  shared resources listed above. The original table had no place for shadow
  maps, sky LUTs, fog, cluster lists, exposure or post-chain intermediates.
- `linearDepthPyramid` stores linear view depth (−z_view), not Euclidean
  distance from the camera. "View-space distance" was ambiguous; −z_view is
  what clusters, fog slices and Hi-Z tracing want.
- `shadowMask` is written by `DeferredLightingPass`, not `ShadowPass`, because
  the G-buffer does not exist yet when `ShadowPass` runs.
- Skin uses the shading model id rather than a stencil, since `depth` is
  `depth32Float` without stencil.
- The meaning of some channels is now pinned down: `giDiffuse` is irradiance
  divided by π, `directDiffuse` has albedo applied, and `gbufferMaterial.a`
  holds flags.
- `Instance` has no previous-transform field; `SceneGPU` remembers last
  frame's transform.
- `DistantLight`'s size class is a radius in metres.
- `DistantLightsPass` runs after `TemporalResolvePass`, at output resolution
  with the un-jittered projection, and dims lights with the fog's own
  transmittance. It writes `resolved + lights` into its own texture and points
  `resolved` (and `postColor`) at it for the rest of the frame, so the TAA
  history never holds the lights. Its cull and panorama run early as
  `DistantLightsPanoramaPass`, which also undoes that override before the next
  temporal resolve. The panorama is rebuilt only after the camera moves, over
  16 frames. `SkyPass` and `CloudPass` run before GI and
  reflections.
- Because the light sprites are drawn after the glass, `DistantLightsPass`
  reads the front glass from `ForwardReflectionsPass` (`fw.front`,
  `fw.frontDepth`) and dims a light behind a pane by `1 - Rtotal`.
- The front-surface reflection trace (`fw.reflAccum`) stores hits and sky
  only. Glass and water add the city-light panorama per pixel, in their own
  mirror direction (`fw_front_miss_fraction`). On long lenses glass rebuilds
  each panorama light as a sharp point (`fw_distant_light_mirror`).
- `Post.farExposureOffset/Start/End` adds stops by linear depth (Shulman's
  double exposure). The gain is `nf_far_exposure_gain` (Common.h), set in
  `NFFrameUniforms.farExposure`. `TemporalResolvePass` applies it to each
  render pixel of `sceneColor` before it resolves, so a pixel always gets the
  gain of its own depth. Applied after the resolve, it read the jittered
  depth at the wrong place every frame, and window frames against the city
  flickered. The city lights, drawn after the resolve, apply it themselves.
  Screen traces that read last frame's image divide it out. Per-camera
  exposure tweaks like this come from `SceneProvider.look(forCamera:)`.
- One directional light lights surfaces and casts the cascaded shadows:
  `Environment.directionalLight(cameraPosition:)`, the sun while it is
  brighter at the ground than the moon, otherwise the moon (where the two are
  close, the light fades out and back in from the new direction). It is in
  `NFSceneUniforms.directionalLight` / `directionalColor`; deferred, forward,
  ray-traced hits and the fog's shadowed term use it. `sunIlluminance` is
  given at the top of the atmosphere; the air dims and reddens it. With no
  sun the light is exactly the moon, as before. Shader helpers that say
  "moon" (`nf_eval_moon`, `nf_moon_visibility`) mean this light.
- Flat glass reflects the city as sharp mirrored points instead of the
  panorama: `ForwardReflectionsPass` writes `mirrorMask`, and
  `DistantLightsPass` draws each light a second time across each mirror plane.
  Water and curved or rough glass keep the panorama. Reflections of
  reflections (light bouncing between two panes) are left out.
- TLAS instance masks: `NF_RT_MASK_OPAQUE` (0x01), `NF_RT_MASK_GLASS` (0x02),
  `NF_RT_MASK_WATER` (0x04), `NF_RT_MASK_CUTOUT` (0x08). The trace helpers
  default to `NF_RT_MASK_ALL`. An instance with an alpha-tested submesh gets
  only `NF_RT_MASK_CUTOUT`, and its alpha-tested submeshes are non-opaque in
  the BLAS. The helpers trace everything else with the usual opaque query,
  then, only when `NFSceneUniforms.flags` has `NF_SCENE_FLAG_CUTOUTS`, run a
  second query over the cutout instances that keeps a hit only where the
  base-colour alpha passes the cutoff. A mask with `NF_RT_MASK_OPAQUE` also
  sees cutouts.
- `InstanceFlags.rayTracingOnly` (additive): the Stahl hillside is traced as a
  36 k-triangle ground proxy while its 2.8 M-triangle render meshes are
  raster-only.
