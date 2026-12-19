import simd

/// Every quality knob, grouped per feature. Plain values, `Equatable`: the
/// renderer calls `resize` on every pass when settings change, so passes can
/// reallocate. Every pass must write neutral output when its feature is off.
public struct RenderSettings: Equatable, Sendable {
    public enum Quality: String, CaseIterable, Sendable {
        case low, medium, high, ultra
        /// Stills (headless renders): not time-bound. GI on every pixel with
        /// more rays, full-resolution reflections, long accumulation.
        case film
    }

    public struct Shadows: Equatable, Sendable {
        public var enabled = true
        public var cascadeCount = 4
        public var cascadeResolution = 2048
        /// Distance covered by the cascades (m).
        public var maxDistance: Float = 250
        public var localAtlasResolution = 4096
        /// Dynamic local-light shadow maps re-rendered per frame (static fixtures are cached).
        public var localUpdatesPerFrame = 8
        public var pcss = true
        /// Screen-space contact shadows for the last few centimetres the
        /// shadow maps cannot hold (the most important shadowed light per pixel).
        public var contactShadows = true
        /// Length of the contact-shadow ray (m).
        public var contactShadowLength: Float = 0.25
        /// Contact shadows for the directional light (sun or moon) too, over the same length.
        /// Worth it under a low sun on open ground, where the cascades' bias lifts the start of
        /// every long shadow off its caster by a few texels. Off by default (the night scenes
        /// were tuned without it).
        public var directionalContactShadows = false
        /// Ray hits (bounce light, reflections) read the sun's shadow from the cascades this far
        /// (m) towards the light. Scenes whose ray-tracing ground is a coarse stand-in lying a few
        /// centimetres under the drawn ground need it under a low sun: the stand-in is then in the
        /// drawn ground's shadow, and every ray that reaches it returns black. Set it to the
        /// stand-in's largest drop divided by the sine of the lowest sun elevation. 0 = off.
        public var rayHitBias: Float = 0
        /// How the cascade splits are spread between the near plane and `maxDistance`: 0 =
        /// uniform, 1 = logarithmic ("practical split scheme"). Large ranges (a horizon
        /// kilometres away with centimetre detail at the feet) want values close to 1 so the
        /// first cascade stays small.
        public var splitLambda: Float = 0.9
        /// Directional light, PCSS: a receiver whose blocker search finds no blocker is still
        /// filtered with the narrowest kernel (one texel) instead of being taken as fully lit. The
        /// search compares its taps with a bias that grows with the receiver's slope to the light
        /// across the search disc; under a low sun on open ground that is tens of centimetres along
        /// the light, so a caster lying that close above the ground (a shoe on the soil) is never
        /// found, and its shadow comes out lit, speckled where the normal map tilts the slope. Costs
        /// four comparison taps on every sunlit pixel. Off by default.
        public var narrowFilterWithoutBlockers = false
        /// Directional light: fit each cascade's height in light space to the casters inside its
        /// slice (their heights above the scene's floor) instead of the slice's bounding sphere.
        /// Under a low sun over flat ground the sphere is mostly empty in that direction, and a
        /// shadow-map texel lies on the ground 1 / sin(elevation) times longer than it is wide; a
        /// tighter fit gives finer texels along the light, where shadow edges stair-step. The
        /// filters scale their taps to stay round in world space. Off by default (square maps).
        public var fitCascadeHeight = false
        /// Work out shadow visibility at half resolution and upsample it
        /// with a depth-aware filter (cheaper; edges a little softer). On in
        /// every real-time preset (saves 3-4 ms on an M2 at 1440p output; the
        /// difference is confined to a pixel along shadow edges), off for `film`.
        public var halfResolutionVisibility = true
    }

    /// Fraction of render pixels that trace a GI ray each frame. The chosen
    /// pixel rotates inside each block, so every pixel is traced over a cycle.
    public enum GITraceFraction: Int, Equatable, Sendable {
        case sixteenth = 16   // 4x4 blocks
        case quarter = 4      // 2x2 blocks (the article's "a quarter of the pixel count")
        case half = 2         // 2x1 blocks
        case full = 1
    }

    public struct GI: Equatable, Sendable {
        public var enabled = true
        /// One ray per pixel at half resolution (the article's setting).
        /// Legacy switch: false forces `traceFraction = .full`.
        public var halfResolution = true
        /// Share of pixels that trace a ray each frame (see GITraceFraction).
        public var traceFraction: GITraceFraction = .quarter
        public var raysPerPixel = 1
        /// Longest temporal history of the GI filter (frames). Film uses more.
        public var maxHistory = 32
        /// World-space irradiance cache (camera-centred SH clipmap) for further bounces.
        public var irradianceCache = true
        public var denoise = true
        /// Light changes under 35 % (a flickering fire) do not count as a
        /// lighting change. A change puts the irradiance cache into fast
        /// update (about 16x the probe rays) and caps the GI history at 6
        /// frames for 10 frames. Off: any 2 % change frame to frame counts,
        /// which with a flickering light is nearly every frame (the `film`
        /// look was rendered that way and keeps it).
        public var ignoreLightFlicker = true
        /// Rays (GI, reflections, cache probes) that leave the traced range above the highest
        /// point of the scene and going up see the sky, not the irradiance cache. The cache's L1
        /// probes cannot hold a dark sky over a lit ground: their radiance rings into the sky
        /// directions, which lights open ground from above. Under a black sky (an airless world)
        /// that is most of the bounce light on open ground; under Earth's sky it makes open
        /// ground 20-40 % darker by day and lighter at night than it should be. Off by default
        /// so scenes tuned with the cache keep their look.
        public var exactSkyAboveScene = false
    }

    public struct Reflections: Equatable, Sendable {
        public var enabled = true
        public var screenSpace = true
        public var rayTraced = true
        /// Trace a quarter of the pixels (2x2 blocks, rotating), then upsample.
        public var halfResolution = true
        /// Trace one pixel in 16 (4x4 blocks). Wins over `halfResolution`.
        /// Used by the real-time tier on GPUs without hardware ray tracing.
        public var quarterResolution = false
        /// Above this roughness, reflections fall back to the GI / probe term.
        public var maxRoughness: Float = 0.6
        /// How far a mirror-like reflection ray looks for geometry (m, at most
        /// 400). A miss shows the sky. Rough lobes look less far (down to 20 m).
        /// Raise it when the scene has ray-traced geometry further away that
        /// mirrors should show.
        public var mirrorRayLength: Float = 80
        public var denoise = true
    }

    public struct Volumetrics: Equatable, Sendable {
        public var enabled = true
        public var froxelGrid = SIMD3<Int>(160, 88, 64)
        /// Range of the froxel grid (m).
        public var froxelRange: Float = 160
        /// Half-resolution raymarch beyond the froxel range.
        public var farRaymarch = true
        // Added by the atmosphere group.
        /// Weight of last frame's froxels in the temporal blend, 0…0.98.
        public var temporalBlend: Float = 0.9
        /// Steps of the far raymarch per half-resolution pixel.
        public var farSteps = 24
        /// For lights that ask for shadows but have no shadow map (no
        /// `shadowIndex`, e.g. ShadowPass off or the atlas full), trace one
        /// occlusion ray per froxel and light instead. Costs tens of
        /// milliseconds on a lit interior; ShadowPass maps are used otherwise.
        public var rayTracedShadowFallback = false
        /// Light only half of the froxels each frame, in alternating slabs of
        /// four depth slices; the other half carries its reprojected history.
        /// The froxels that are lit blend in the new value twice as strongly
        /// (`temporalBlend` squared), so the fog follows changing light as
        /// fast as before. Saves about 0.7 ms on the stahl views at no
        /// measurable change in the picture or its flicker. Off in `film`.
        public var halfRateLighting = true
    }

    public struct Clouds: Equatable, Sendable {
        public var enabled = true
        public var quarterResolution = true
        // Added by the atmosphere group.
        /// Most raymarch steps per cloud pixel.
        public var maxSteps = 64
        /// Steps of the light march towards the moon from each sample.
        public var lightSteps = 5
        /// Weight of last frame's clouds in the temporal blend, 0…0.98.
        public var temporalBlend: Float = 0.9
    }

    public struct Post: Equatable, Sendable {
        public enum ToneMapper: String, CaseIterable, Sendable {
            /// AgX-style sigmoid with a filmic shoulder.
            case agx
            /// Plain clamp (for debugging exposure).
            case clamp
            /// ACES-like filmic fit (RRT + ODT approximation), hue-corrected like `agx`.
            case aces
        }
        /// Built-in 3D colour-grade LUTs (OutputPass builds them in code).
        public enum ColorGrade: String, CaseIterable, Sendable {
            /// Identity LUT (the stage still runs; useful to check LUT precision).
            case neutral
            /// Cool shadows, warm highlights, gentle toe, slightly muted shadow saturation.
            case nightFilm
        }
        /// Histogram auto exposure. Off: exposure comes from the physical camera
        /// (aperture, shutter, ISO), which keeps headless stills reproducible.
        public var autoExposure = false
        /// Auto-exposure adaptation rate (1/s, exponential) when the scene gets darker (image brightens).
        public var adaptationSpeed: Float = 1.5
        /// Auto-exposure adaptation rate (1/s, exponential) when the scene gets brighter (image darkens).
        public var adaptationSpeedUp: Float = 3.0
        /// Extra exposure compensation in stops (positive = brighter), applied in manual and auto modes.
        public var exposureCompensation: Float = 0
        /// Auto-exposure EV100 limits (night scenes sit around EV100 -1…3).
        public var minEV100: Float = -4
        public var maxEV100: Float = 6
        /// Metering: fraction of the (centre-weighted) luminance histogram ignored at the dark and bright ends.
        public var meteringLowPercentile: Float = 0.45
        public var meteringHighPercentile: Float = 0.97
        /// 0 = average metering, 1 = strongly centre-weighted.
        public var meteringCentreWeight: Float = 0.5

        /// Depth of field from the physical camera (focal length, aperture, focus
        /// distance). Off by default (deep-focus shots); off costs nothing.
        public var depthOfField = false
        /// Aperture blades (0 or < 3 = circular). Also sets the number of diffraction spikes.
        public var apertureBlades = 6
        /// Rotation of the aperture polygon and the diffraction star (degrees).
        public var apertureRotation: Float = 15
        /// Blend from a straight-edged polygon (0) to a circle (1).
        public var apertureRoundness: Float = 0.25
        /// Cat's-eye (optical vignetting) of bokeh towards the frame edge, 0…1.
        public var bokehCatsEye: Float = 0.35
        /// Largest bokeh radius as a fraction of the output height.
        public var maxBokehRadius: Float = 0.025

        /// The camera's glare (see `GlareModel`): lens scatter, diffraction from the aperture and film
        /// halation, all taken from the image so the total light stays the same.
        public var bloom = true
        /// Share of the light the lens scatters into a wide, faint skirt (veiling glare).
        public var bloomStrength: Float = 0.03
        /// Skirt exponent: it falls like r^-tail. 2 = long tail, 3 = short.
        public var bloomTail: Float = 2.6
        /// Add the aperture's diffraction to the glare. It follows the f-number: strong at f/32,
        /// almost nothing wide open. Its straight-edged part becomes the diffraction stars.
        public var diffractionGlare = true
        /// Share of the light that film halation turns into a soft red-orange glow (0 = off).
        public var halation: Float = 0.012
        /// Size of the halation glow on the film (mm). The pixel size follows the lens and the sensor.
        public var halationRadius: Float = 0.12
        /// Optional soft-knee threshold in exposed luminance (0 = none, physically correct).
        public var bloomThreshold: Float = 0
        /// Lens-dirt intensity (needs a texture registered under `bloom.dirtMask`).
        public var bloomDirt: Float = 0
        /// Karis average on the first downsample (0 = off, 1 = full). Kills fireflies but also takes energy
        /// out of sub-pixel lamps; TAA already makes them stable, so it is off by default.
        public var bloomFireflyReduction: Float = 0

        public var lens = true
        /// Scene luminance (nits) above which ghosts and the halo ring start: only real lamps trigger them.
        public var lensThreshold: Float = 10000
        /// Diffraction stars on the city lights (DistantLightsPass), from the aperture: the count follows
        /// `apertureBlades`, the strength the f-number, the straight part of the blades
        /// (`apertureRoundness`) and the wavelength (red reaches furthest). 1 = physical, 0 = off.
        /// Needs `lens`.
        public var starIntensity: Float = 1
        /// Longest spike, as a fraction of the output width.
        public var starLength: Float = 0.03
        /// Spikes shorter than this (output pixels, where they fade below visibility) are not drawn;
        /// stars fade in between this length and 1.5 times it. Larger is cheaper.
        public var starMinimumLength: Float = 4
        /// Ghosts along the line through the image centre, and the halo ring.
        public var ghostIntensity: Float = 1
        public var haloIntensity: Float = 1
        /// Horizontal anamorphic streak strength (0 = off).
        public var anamorphicStreak: Float = 0
        /// Lateral chromatic aberration at the frame corner, in output pixels (0 = off).
        public var chromaticAberration: Float = 0
        /// Barrel (+) / pincushion (−) distortion (0 = off).
        public var distortion: Float = 0

        public var toneMapper: ToneMapper = .agx
        /// Display-transform contrast (slope at middle grey, relative to the default).
        public var toneContrast: Float = 1
        /// Shoulder softness: higher values roll highlights off more gently.
        public var toneShoulder: Float = 1
        /// How much of the scene hue is restored after the per-channel curve (0…1).
        public var hueRestore: Float = 0.8
        /// AgX inset strength: 1 = full AgX (saturated lights reach white early), 0 = none.
        public var toneInset: Float = 0.25
        /// White balance: colour temperature (K) rendered as neutral, and green–magenta tint.
        public var whiteBalance: Float = 6500
        public var whiteBalanceTint: Float = 0
        /// Double exposure, the way Julius Shulman shot Case Study House #22: the
        /// far field (city, haze, sky) gets this many extra stops over the near
        /// field (the lit room). 0 = one ordinary exposure. The blend runs with
        /// view depth from `farExposureStart` to `farExposureEnd` (metres), so
        /// it is smooth in depth and follows silhouettes exactly.
        public var farExposureOffset: Float = 0
        public var farExposureStart: Float = 40
        public var farExposureEnd: Float = 400
        public var colorGrade: ColorGrade = .nightFilm
        /// Blend of the grade LUT over the ungraded image.
        public var gradeIntensity: Float = 1
        public var vignette: Float = 0.2
        /// Film grain strength at ISO 800; scales with sqrt(ISO / 800).
        public var grain: Float = 0.015
        public var dither = true
        /// Write rgba16Float extended-range linear output (EDR) when the target is rgba16Float.
        public var edr = false
        /// EDR headroom: the largest output value (1.0 = SDR white).
        public var edrHeadroom: Float = 4
    }

    public struct Upscaling: Equatable, Sendable {
        public enum Mode: String, CaseIterable, Sendable {
            /// Render at output resolution, no jitter, plain copy.
            case native
            /// In-house TAA with variance clipping (TemporalResolvePass).
            case taa
            /// MetalFX temporal upscaler when available, else TAA.
            case metalFX
        }
        public var mode: Mode = .taa
        /// Internal render size relative to output size (contract default 0.67).
        public var renderScale: Float = 0.67
        /// Length of the Halton(2,3) jitter sequence at render scale 1.
        public var jitterSequenceLength = 8
        /// Output sharpening after the temporal resolve (0 = off, 1 = strong).
        public var sharpness: Float = 0.2
        /// TAA: smallest weight of the current frame (larger = less ghosting, more shimmer).
        public var taaMinBlend: Float = 0.04
        /// TAA: how far the clip box widens for still pixels and isolated bright points (0 = plain variance clip).
        public var taaAntiFlicker: Float = 1

        /// Whether the projection is jittered this configuration.
        public var jitterEnabled: Bool { mode != .native }
        /// Render scale actually used (native forces 1).
        public var effectiveRenderScale: Float { mode == .native ? 1 : simd_clamp(renderScale, 0.25, 1) }
    }

    /// DistantLightsPass: millions of far city lights drawn as energy-conserving points.
    public struct DistantLights: Equatable, Sendable {
        public var enabled = true
        /// Width at half maximum of the smallest footprint a light is drawn with, in pixels. The lights are drawn
        /// at output resolution after the temporal resolve (round 2), so these are output pixels; the footprint is
        /// integrated over each pixel's square, so the light keeps its exact energy at any width.
        public var minFootprintPixels: Float = 1.05
        /// Largest sprite drawn for one light, in output pixels (the Gaussian's ±3 sigma square), with its energy
        /// kept. Close lights seen through a long lens would otherwise become wide soft balls that read as bokeh;
        /// at these distances real geometry shows the fixture and the sprite only needs to be its bright core.
        public var maxPointSizePixels: Float = 12
        /// Lights closer than `nearFadeStart` metres are not drawn (real geometry and area lights show them);
        /// they fade in up to `nearFadeEnd`.
        public var nearFadeStart: Float = 120
        public var nearFadeEnd: Float = 250
        /// Lights farther than this (m) are culled.
        public var maxDistance: Float = 80_000
        /// Beyond `thinningStartDistance` (m), a tile keeps at most `maxLightsPerPixel` lights per (output) pixel
        /// of its screen area; the lights it keeps are made brighter so the total energy stays the same.
        /// 1 per output pixel is the old 2 per render pixel at the default 0.67 render scale.
        public var thinningStartDistance: Float = 1500
        public var maxLightsPerPixel: Float = 1
        /// Scintillation: relative intensity swing, growing from 0 at `twinkleStartDistance` to `twinkle` at
        /// `twinkleFullDistance` (m). Slow (about 0.5 to 3 Hz) so the temporal resolve keeps it.
        public var twinkle: Float = 0.3
        public var twinkleStartDistance: Float = 1500
        public var twinkleFullDistance: Float = 20_000
        /// Fraction of lights that flicker like failing lamps (chosen by their flicker seed).
        public var flickerFraction: Float = 0.003
        /// Fraction of the light the fog removes from each beam that is drawn back as a soft glow around the light
        /// (0 = off). The fog pass already adds the city light scattered by haze (from the emission map), so this
        /// is an artistic extra on top of a physically complete picture, not part of its energy budget.
        public var haloStrength: Float = 0
        /// Multiplier on the physical haze aureole around each light: the light its own beam scatters forward
        /// into a small cone around it (fog albedo × the fog phase function's share of that cone). The fog
        /// owns the light scattered at larger angles, so 1 keeps the energy consistent; 0 turns it off.
        /// (Added by the atmosphere group, round 2.)
        public var aureole: Float = 1
        /// Also splat the lights into a small panorama around the camera, used by water and glass for reflections
        /// that leave the screen (`distantLightsPanorama`).
        public var panorama = true
        /// Draw the lights a second time, mirrored, in flat glass (`Scene.planarMirrors`): exact sharp points
        /// instead of the panorama on panes that lie in one of the chosen planes.
        public var mirrors = true
        /// Most mirror planes used per frame (the ones covering most of the screen), at most
        /// `PlanarMirrors.maxPlanes`. Glass in other planes keeps the panorama.
        public var maxMirrorPlanes = 4
        /// Density of the mirrored lights relative to `maxLightsPerPixel`. A reflection is 5–10 % as bright
        /// as the view, so fewer, brighter lights (the same total light) look the same and cost less.
        public var mirrorDensity: Float = 0.25
    }

    /// WaterPass.
    public struct Water: Equatable, Sendable {
        public var enabled = true
        /// Screen-space steps for the reflection ForwardReflectionsPass traces
        /// (0 = no screen tracing). The pass uses the larger of this and
        /// `Transparents.reflectionSteps`.
        public var reflectionSteps = 48
        /// Trace a BVH ray when the screen-space reflection misses.
        public var rayTracedReflections = true
        public var caustics = true
        /// Width (m of water depth) over which the surface fades in at the shoreline.
        public var shorelineSoftness: Float = 0.06
    }

    /// TransparentPass.
    public struct Transparents: Equatable, Sendable {
        public var enabled = true
        /// See `Water.reflectionSteps`.
        public var reflectionSteps = 40
        /// See `Water.rayTracedReflections`.
        public var rayTracedReflections = true
        /// Unused since glass reflections moved to ForwardReflectionsPass (the pane
        /// is a thin slab; its back surface is in the slab's total reflectance).
        @available(*, deprecated, message: "Unused; has no effect.")
        public var secondSurfaceReflection = true
        /// Unused; see `secondSurfaceReflection`.
        @available(*, deprecated, message: "Unused; has no effect.")
        public var glassThickness: Float {
            get { unusedGlassThickness }
            set { unusedGlassThickness = newValue }
        }
        fileprivate var unusedGlassThickness: Float = 0.012
    }

    /// SkinPass.
    public struct Skin: Equatable, Sendable {
        public var enabled = true
        /// Samples per direction of the separable blur.
        public var samples = 11
        /// Scatter width (m) used for skin pixels whose material sets none.
        public var defaultScatterWidth: Float = 0.012
    }

    /// Dynamic resolution: the renderer lowers the render scale when the GPU
    /// frame time goes over `targetFrameMilliseconds` and raises it again
    /// when there is room, within `minScale ... maxScale` (fractions of the
    /// output size; `upscaling.renderScale` is not used while this is on).
    /// The scale moves in steps of `step`. A step reallocates nothing (the
    /// render-size textures are allocated for `maxScale` and each frame uses
    /// part of them), and the controller waits before going up (hysteresis)
    /// so it does not oscillate. Off for `film`, and with
    /// `upscaling.mode == .native`. See `DynamicResolutionController`.
    public struct DynamicResolution: Equatable, Sendable {
        public var enabled = false
        /// GPU frame time to stay under (ms). 28 ms leaves headroom under the
        /// 33.3 ms of 30 frames per second (a frame that misses a 60 Hz vsync
        /// pair waits for a third one).
        public var targetFrameMilliseconds: Float = 28
        public var minScale: Float = 0.5
        public var maxScale: Float = 0.67
        /// Size of one scale step. Small steps cost nothing and let the
        /// scale settle closer to the target.
        public var step: Float = 0.025
        public init() {}
    }

    public struct Debug: Equatable, Sendable {
        /// One command buffer per pass so each pass has a GPU time (read
        /// `Renderer.timings.passes`). A diagnostic: it costs CPU time and
        /// lets passes overlap less, so it is off by default and the frame
        /// is one command buffer. The frame total is measured either way.
        public var perPassTiming = false
    }

    public var quality: Quality = .high
    public var shadows = Shadows()
    public var gi = GI()
    public var reflections = Reflections()
    public var volumetrics = Volumetrics()
    public var clouds = Clouds()
    public var post = Post()
    public var upscaling = Upscaling()
    public var dynamicResolution = DynamicResolution()
    public var distantLights = DistantLights()
    public var water = Water()
    public var transparents = Transparents()
    public var skin = Skin()
    public var debug = Debug()

    public init() {}

    /// Returns validated settings without changing the caller's values.
    /// Every non-finite Float is replaced by that field's default before clamping.
    public func sanitized() -> RenderSettings {
        var s = self
        let defaults = RenderSettings()
        let floatFields: [WritableKeyPath<RenderSettings, Float>] = [
            \.shadows.maxDistance,
            \.shadows.contactShadowLength,
            \.shadows.splitLambda,
            \.shadows.rayHitBias,
            \.reflections.maxRoughness,
            \.reflections.mirrorRayLength,
            \.volumetrics.froxelRange,
            \.volumetrics.temporalBlend,
            \.clouds.temporalBlend,
            \.post.adaptationSpeed,
            \.post.adaptationSpeedUp,
            \.post.exposureCompensation,
            \.post.minEV100,
            \.post.maxEV100,
            \.post.meteringLowPercentile,
            \.post.meteringHighPercentile,
            \.post.meteringCentreWeight,
            \.post.apertureRotation,
            \.post.apertureRoundness,
            \.post.bokehCatsEye,
            \.post.maxBokehRadius,
            \.post.bloomStrength,
            \.post.bloomTail,
            \.post.halation,
            \.post.halationRadius,
            \.post.bloomThreshold,
            \.post.bloomDirt,
            \.post.bloomFireflyReduction,
            \.post.lensThreshold,
            \.post.starIntensity,
            \.post.starLength,
            \.post.starMinimumLength,
            \.post.ghostIntensity,
            \.post.haloIntensity,
            \.post.anamorphicStreak,
            \.post.chromaticAberration,
            \.post.distortion,
            \.post.toneContrast,
            \.post.toneShoulder,
            \.post.hueRestore,
            \.post.toneInset,
            \.post.whiteBalance,
            \.post.whiteBalanceTint,
            \.post.farExposureOffset,
            \.post.farExposureStart,
            \.post.farExposureEnd,
            \.post.gradeIntensity,
            \.post.vignette,
            \.post.grain,
            \.post.edrHeadroom,
            \.upscaling.renderScale,
            \.upscaling.sharpness,
            \.upscaling.taaMinBlend,
            \.upscaling.taaAntiFlicker,
            \.dynamicResolution.targetFrameMilliseconds,
            \.dynamicResolution.minScale,
            \.dynamicResolution.maxScale,
            \.dynamicResolution.step,
            \.distantLights.minFootprintPixels,
            \.distantLights.maxPointSizePixels,
            \.distantLights.nearFadeStart,
            \.distantLights.nearFadeEnd,
            \.distantLights.maxDistance,
            \.distantLights.thinningStartDistance,
            \.distantLights.maxLightsPerPixel,
            \.distantLights.twinkle,
            \.distantLights.twinkleStartDistance,
            \.distantLights.twinkleFullDistance,
            \.distantLights.flickerFraction,
            \.distantLights.haloStrength,
            \.distantLights.aureole,
            \.distantLights.mirrorDensity,
            \.water.shorelineSoftness,
            \.transparents.unusedGlassThickness,
            \.skin.defaultScatterWidth,
        ]
        for field in floatFields where !s[keyPath: field].isFinite {
            s[keyPath: field] = defaults[keyPath: field]
        }
        func clamp<T: Comparable>(_ value: T, _ low: T, _ high: T) -> T {
            min(high, max(low, value))
        }

        // Local atlas: nearest power of two in 512...8192 (ties round up).
        let atlas = clamp(s.shadows.localAtlasResolution, 512, 8192)
        let powers = [512, 1024, 2048, 4096, 8192]
        s.shadows.localAtlasResolution = powers.min {
            let a = abs($0 - atlas), b = abs($1 - atlas)
            return a == b ? $0 > $1 : a < b
        }!
        // Froxel dimensions: (8, 8, 8)...(512, 512, 256), componentwise.
        s.volumetrics.froxelGrid = SIMD3(clamp(s.volumetrics.froxelGrid.x, 8, 512),
                                       clamp(s.volumetrics.froxelGrid.y, 8, 512),
                                       clamp(s.volumetrics.froxelGrid.z, 8, 256))
        // Cascade count: 1...4.
        s.shadows.cascadeCount = clamp(s.shadows.cascadeCount, 1, 4)
        // Cascade resolution: 256...8192.
        s.shadows.cascadeResolution = clamp(s.shadows.cascadeResolution, 256, 8192)
        // Local updates per frame: at least 1.
        s.shadows.localUpdatesPerFrame = max(1, s.shadows.localUpdatesPerFrame)
        // Shadow distance: strictly positive (at least the smallest positive Float).
        s.shadows.maxDistance = max(Float.leastNonzeroMagnitude, s.shadows.maxDistance)
        // Contact shadow length: at least 0.
        s.shadows.contactShadowLength = max(0, s.shadows.contactShadowLength)
        s.shadows.splitLambda = clamp(s.shadows.splitLambda, 0, 1)
        // GI rays per pixel: 1...16.
        s.gi.raysPerPixel = clamp(s.gi.raysPerPixel, 1, 16)
        // GI history: 1...1024 frames.
        s.gi.maxHistory = clamp(s.gi.maxHistory, 1, 1024)
        // Reflection roughness: 0...1.
        s.reflections.maxRoughness = clamp(s.reflections.maxRoughness, 0, 1)
        // Mirror ray length: 1...400 metres.
        s.reflections.mirrorRayLength = clamp(s.reflections.mirrorRayLength, 1, 400)
        // Froxel range: at least 1 metre.
        s.volumetrics.froxelRange = max(1, s.volumetrics.froxelRange)
        // Froxel temporal blend: 0...0.98.
        s.volumetrics.temporalBlend = clamp(s.volumetrics.temporalBlend, 0, 0.98)
        // Far raymarch steps: 1...256.
        s.volumetrics.farSteps = clamp(s.volumetrics.farSteps, 1, 256)
        // Cloud march steps: 12...512.
        s.clouds.maxSteps = clamp(s.clouds.maxSteps, 12, 512)
        // Cloud light steps: 1...32.
        s.clouds.lightSteps = clamp(s.clouds.lightSteps, 1, 32)
        // Cloud temporal blend: 0...0.98.
        s.clouds.temporalBlend = clamp(s.clouds.temporalBlend, 0, 0.98)
        // Render scale: 0.25...1.
        s.upscaling.renderScale = clamp(s.upscaling.renderScale, 0.25, 1)
        // Base jitter sequence: 1...1024 frames.
        s.upscaling.jitterSequenceLength = clamp(s.upscaling.jitterSequenceLength, 1, 1024)
        // Sharpness: 0...1.
        s.upscaling.sharpness = clamp(s.upscaling.sharpness, 0, 1)
        // Minimum TAA blend: 0.01...1.
        s.upscaling.taaMinBlend = clamp(s.upscaling.taaMinBlend, 0.01, 1)
        // Skin samples: 3...63, rounded up to an odd count.
        s.skin.samples = clamp(s.skin.samples, 3, 63) | 1
        // Dynamic minimum scale: 0.25...1.
        s.dynamicResolution.minScale = clamp(s.dynamicResolution.minScale, 0.25, 1)
        // Dynamic maximum scale: minimum scale...1 (raises a reversed maximum).
        s.dynamicResolution.maxScale = clamp(s.dynamicResolution.maxScale, s.dynamicResolution.minScale, 1)
        // Dynamic scale step: 0.005...0.5.
        s.dynamicResolution.step = clamp(s.dynamicResolution.step, 0.005, 0.5)
        // Target frame time: at least 1 ms.
        s.dynamicResolution.targetFrameMilliseconds = max(1, s.dynamicResolution.targetFrameMilliseconds)
        // EDR headroom: at least 1.
        s.post.edrHeadroom = max(1, s.post.edrHeadroom)
        // Maximum EV100: at least minimum EV100.
        s.post.maxEV100 = max(s.post.minEV100, s.post.maxEV100)
        // Metering low percentile: 0...the Float immediately below 1.
        s.post.meteringLowPercentile = clamp(s.post.meteringLowPercentile, 0, Float(1).nextDown)
        // Metering high percentile: strictly above low, at most 1.
        s.post.meteringHighPercentile = clamp(s.post.meteringHighPercentile, s.post.meteringLowPercentile.nextUp, 1)
        // Aperture blades: at least 0.
        s.post.apertureBlades = max(0, s.post.apertureBlades)
        // Maximum bokeh radius: 0...0.25.
        s.post.maxBokehRadius = clamp(s.post.maxBokehRadius, 0, 0.25)
        // Mirror plane count: at least 0.
        s.distantLights.maxMirrorPlanes = max(0, s.distantLights.maxMirrorPlanes)
        // Minimum light footprint: at least 0.5 pixels.
        s.distantLights.minFootprintPixels = max(0.5, s.distantLights.minFootprintPixels)
        // Maximum light point size: at least 1 pixel.
        s.distantLights.maxPointSizePixels = max(1, s.distantLights.maxPointSizePixels)
        // Lights per pixel: strictly positive (at least the smallest positive Float).
        s.distantLights.maxLightsPerPixel = max(Float.leastNonzeroMagnitude, s.distantLights.maxLightsPerPixel)
        return s
    }

    /// The settings to use on this device. Presets assume hardware ray tracing
    /// (the article's settings: GI on 1/4 of the pixels, half-resolution
    /// reflections). On GPUs that trace rays in software (before Apple9: M1, M2,
    /// A16 and older) the real-time presets trace 1/16 of the pixels for GI and
    /// reflections at quarter resolution; the denoiser uses the irradiance cache
    /// as the smooth base, so the sparse rays only add contact detail. `film` is
    /// the same everywhere: it is for stills and is not time-bound.
    public static func recommended(for capabilities: Capabilities, quality: Quality) -> RenderSettings {
        var s = preset(quality)
        guard !capabilities.hasHardwareRayTracing else { return s }
        switch quality {
        case .medium, .high:
            s.gi.traceFraction = .sixteenth
            s.reflections.quarterResolution = true
        case .ultra:
            s.gi.traceFraction = .quarter
            s.reflections.halfResolution = true
        case .low, .film:
            break
        }
        // Software ray tracing (measured on M2 at 2560x1440 output): the
        // heaviest views cost about 32 ms at render scale 0.5 and 25 ms at
        // 0.4, so dynamic resolution may go down to 0.4 to stay under 28 ms.
        // With dynamic resolution off, `high` renders at 0.5.
        switch quality {
        case .medium:
            s.dynamicResolution.minScale = 0.4
        case .high:
            s.upscaling.renderScale = 0.5
            s.dynamicResolution.minScale = 0.4
        case .ultra:
            s.dynamicResolution.minScale = 0.45
        case .low, .film:
            break
        }
        return s
    }

    public static func preset(_ quality: Quality) -> RenderSettings {
        var s = RenderSettings()
        s.quality = quality
        switch quality {
        case .low:
            s.shadows.cascadeCount = 2
            s.shadows.cascadeResolution = 1024
            s.shadows.localAtlasResolution = 2048
            s.shadows.localUpdatesPerFrame = 2
            s.shadows.pcss = false
            s.gi.irradianceCache = false
            s.gi.traceFraction = .sixteenth
            s.reflections.rayTraced = false
            s.reflections.halfResolution = true
            // The far raymarch stays on (about 1 ms): it is the haze over the basin and the
            // extinction the city lights are dimmed with, so turning it off would leave the
            // lights unfogged under a hazy sky.
            s.volumetrics.froxelGrid = SIMD3(80, 44, 32)
            s.volumetrics.farSteps = 12
            s.clouds.maxSteps = 32
            s.clouds.lightSteps = 3
            s.post.depthOfField = false
            s.post.lens = false
            s.upscaling.renderScale = 0.5
            s.distantLights.maxLightsPerPixel = 1
            s.distantLights.panorama = false
            s.distantLights.mirrors = false
            s.water.reflectionSteps = 24
            s.water.rayTracedReflections = false
            s.transparents.reflectionSteps = 20
            s.transparents.rayTracedReflections = false
            s.skin.samples = 7
        case .medium:
            s.shadows.cascadeCount = 3
            s.shadows.cascadeResolution = 1536
            s.shadows.localUpdatesPerFrame = 4
            s.reflections.halfResolution = true
            s.volumetrics.froxelGrid = SIMD3(120, 66, 48)
            s.volumetrics.farSteps = 20
            s.clouds.maxSteps = 48
            s.clouds.lightSteps = 4
            s.upscaling.renderScale = 0.59
            s.water.reflectionSteps = 32
            s.transparents.reflectionSteps = 32
            s.skin.samples = 9
        case .high:
            break
        case .ultra, .film:
            s.shadows.localUpdatesPerFrame = 16
            s.gi.traceFraction = .half
            s.reflections.halfResolution = false
            s.reflections.maxRoughness = 0.8
            s.upscaling.renderScale = 0.77
            s.volumetrics.farSteps = 32
            s.clouds.maxSteps = 96
            s.clouds.lightSteps = 6
            s.distantLights.maxLightsPerPixel = 4
            s.post.starMinimumLength = 2.5
            s.water.reflectionSteps = 64
            s.transparents.reflectionSteps = 56
            s.skin.samples = 15
        }
        if quality == .film {
            // Stills: every pixel traces two GI rays, long histories, full resolution.
            s.gi.traceFraction = .full
            s.gi.raysPerPixel = 2
            s.gi.maxHistory = 128
            s.gi.ignoreLightFlicker = false
            s.shadows.halfResolutionVisibility = false
            s.upscaling.renderScale = 1
            s.distantLights.mirrorDensity = 1
            s.volumetrics.halfRateLighting = false
        }
        // Real-time tiers: dynamic resolution between the preset's scale (the
        // most it renders) and a floor; film renders every frame at one scale.
        if quality != .film {
            s.dynamicResolution.enabled = true
            s.dynamicResolution.maxScale = s.upscaling.renderScale
            switch quality {
            case .low: s.dynamicResolution.minScale = 0.4
            case .medium: s.dynamicResolution.minScale = 0.45
            case .high: s.dynamicResolution.minScale = 0.5
            case .ultra, .film: s.dynamicResolution.minScale = 0.55
            }
        }
        return s
    }

    public static var low: RenderSettings { preset(.low) }
    public static var medium: RenderSettings { preset(.medium) }
    public static var high: RenderSettings { preset(.high) }
    public static var ultra: RenderSettings { preset(.ultra) }
}
