import simd

/// Every quality knob, grouped per feature. Plain values, `Equatable`: the
/// renderer calls `resize` on every pass when settings change, so passes can
/// reallocate. Every pass must write neutral output when its feature is off.
public struct RenderSettings: Equatable, Sendable {
    public enum Quality: String, CaseIterable, Sendable {
        case low, medium, high, ultra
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
    }

    public struct GI: Equatable, Sendable {
        public var enabled = true
        /// One ray per pixel at half resolution (the article's setting).
        public var halfResolution = true
        public var raysPerPixel = 1
        /// World-space irradiance cache (camera-centred SH clipmap) for further bounces.
        public var irradianceCache = true
        public var denoise = true
    }

    public struct Reflections: Equatable, Sendable {
        public var enabled = true
        public var screenSpace = true
        public var rayTraced = true
        public var halfResolution = false
        /// Above this roughness, reflections fall back to the GI / probe term.
        public var maxRoughness: Float = 0.6
        public var denoise = true
    }

    public struct Volumetrics: Equatable, Sendable {
        public var enabled = true
        public var froxelGrid = SIMD3<Int>(160, 88, 64)
        /// Range of the froxel grid (m).
        public var froxelRange: Float = 160
        /// Half-resolution raymarch beyond the froxel range.
        public var farRaymarch = true
    }

    public struct Clouds: Equatable, Sendable {
        public var enabled = true
        public var quarterResolution = true
    }

    public struct Post: Equatable, Sendable {
        public enum ToneMapper: String, CaseIterable, Sendable {
            /// AgX-style sigmoid with a filmic shoulder.
            case agx
            /// Plain clamp (for debugging exposure).
            case clamp
        }
        public var autoExposure = false
        /// Speed of auto-exposure adaptation (stops per second).
        public var adaptationSpeed: Float = 1.5
        public var depthOfField = true
        public var bloom = true
        public var bloomStrength: Float = 0.04
        public var lens = true
        public var toneMapper: ToneMapper = .agx
        public var vignette: Float = 0.2
        public var grain: Float = 0.015
        public var dither = true
        /// Write rgba16Float extended-range output instead of tone-mapped SDR. Not implemented yet.
        public var edr = false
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
        /// Length of the Halton(2,3) jitter sequence.
        public var jitterSequenceLength = 8
        public var sharpness: Float = 0.2

        /// Whether the projection is jittered this configuration.
        public var jitterEnabled: Bool { mode != .native }
        /// Render scale actually used (native forces 1).
        public var effectiveRenderScale: Float { mode == .native ? 1 : simd_clamp(renderScale, 0.25, 1) }
    }

    /// DistantLightsPass: millions of far city lights drawn as energy-conserving points.
    public struct DistantLights: Equatable, Sendable {
        public var enabled = true
        /// Width at half maximum of the smallest footprint a light is drawn with, in render pixels.
        /// Lights smaller than this are spread over this footprint with their total energy kept, which stops shimmer.
        public var minFootprintPixels: Float = 1.5
        /// Lights closer than `nearFadeStart` metres are not drawn (real geometry and area lights show them);
        /// they fade in up to `nearFadeEnd`.
        public var nearFadeStart: Float = 120
        public var nearFadeEnd: Float = 250
        /// Lights farther than this (m) are culled.
        public var maxDistance: Float = 80_000
        /// Beyond `thinningStartDistance` (m), a tile keeps at most `maxLightsPerPixel` lights per pixel of its
        /// screen area; the lights it keeps are made brighter so the total energy stays the same.
        public var thinningStartDistance: Float = 1500
        public var maxLightsPerPixel: Float = 2
        /// Scintillation: relative intensity swing, growing from 0 at `twinkleStartDistance` to `twinkle` at
        /// `twinkleFullDistance` (m). Slow (about 0.5 to 3 Hz) so the temporal resolve keeps it.
        public var twinkle: Float = 0.3
        public var twinkleStartDistance: Float = 1500
        public var twinkleFullDistance: Float = 20_000
        /// Fraction of lights that flicker like failing lamps (chosen by their flicker seed).
        public var flickerFraction: Float = 0.003
        /// Part of the light scattered by haze that is drawn as a soft glow around each light (0 = off).
        public var haloStrength: Float = 0.6
        /// VolumetricFogPass runs after this pass and fogs opaque pixels at their own depth. When true, a light in
        /// front of a surface is drawn with its extinction divided by the surface's, so that after the fog pass the
        /// light ends up with exactly its own extinction. Set false when nothing fogs the opaque scene later.
        public var fogAppliedLater = true
        /// Also splat the lights into a small panorama around the camera, used by water and glass for reflections
        /// that leave the screen (`distantLightsPanorama`).
        public var panorama = true
    }

    /// WaterPass.
    public struct Water: Equatable, Sendable {
        public var enabled = true
        /// Screen-space reflection steps (0 = off).
        public var reflectionSteps = 48
        /// Trace a ray into the scene when screen-space reflection misses.
        public var rayTracedReflections = true
        public var caustics = true
        /// Width (m of water depth) over which the surface fades in at the shoreline.
        public var shorelineSoftness: Float = 0.06
    }

    /// TransparentPass.
    public struct Transparents: Equatable, Sendable {
        public var enabled = true
        public var reflectionSteps = 40
        public var rayTracedReflections = true
        /// Draw the faint second reflection from the back surface of thick glass.
        public var secondSurfaceReflection = true
        /// Glass thickness assumed for the second reflection and its absorption (m).
        public var glassThickness: Float = 0.012
    }

    /// SkinPass.
    public struct Skin: Equatable, Sendable {
        public var enabled = true
        /// Samples per direction of the separable blur.
        public var samples = 11
        /// Scatter width (m) used for skin pixels whose material sets none.
        public var defaultScatterWidth: Float = 0.012
    }

    public struct Debug: Equatable, Sendable {
        /// One command buffer per pass so each pass has a GPU time. Costs a
        /// little CPU; the frame total is measured either way.
        public var perPassTiming = true
    }

    public var quality: Quality = .high
    public var shadows = Shadows()
    public var gi = GI()
    public var reflections = Reflections()
    public var volumetrics = Volumetrics()
    public var clouds = Clouds()
    public var post = Post()
    public var upscaling = Upscaling()
    public var distantLights = DistantLights()
    public var water = Water()
    public var transparents = Transparents()
    public var skin = Skin()
    public var debug = Debug()

    public init() {}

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
            s.reflections.rayTraced = false
            s.reflections.halfResolution = true
            s.volumetrics.froxelGrid = SIMD3(80, 44, 32)
            s.volumetrics.farRaymarch = false
            s.clouds.enabled = false
            s.post.depthOfField = false
            s.post.lens = false
            s.upscaling.renderScale = 0.5
            s.distantLights.maxLightsPerPixel = 1
            s.distantLights.panorama = false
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
            s.upscaling.renderScale = 0.59
        case .high:
            break
        case .ultra:
            s.shadows.localUpdatesPerFrame = 16
            s.gi.halfResolution = false
            s.reflections.maxRoughness = 0.8
            s.upscaling.renderScale = 0.77
            s.distantLights.maxLightsPerPixel = 4
        }
        return s
    }

    public static var low: RenderSettings { preset(.low) }
    public static var medium: RenderSettings { preset(.medium) }
    public static var high: RenderSettings { preset(.high) }
    public static var ultra: RenderSettings { preset(.ultra) }
}
