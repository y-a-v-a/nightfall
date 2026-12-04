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
        /// World-space irradiance cache (camera-centred SH clipmap) for further bounces.
        public var irradianceCache = true
        public var denoise = true
    }

    public struct Reflections: Equatable, Sendable {
        public var enabled = true
        public var screenSpace = true
        public var rayTraced = true
        /// Trace a quarter of the pixels (2x2 blocks, rotating), then upsample.
        public var halfResolution = true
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
        // Added by the atmosphere group.
        /// Weight of last frame's froxels in the temporal blend, 0…0.98.
        public var temporalBlend: Float = 0.9
        /// Steps of the far raymarch per half-resolution pixel.
        public var farSteps = 24
        /// Until ShadowPass fills the shadow maps, trace rays (when the scene
        /// has an acceleration structure) for the visibility of lights that ask
        /// for shadows, so light shafts are visible. Off once real shadows exist.
        public var rayTracedShadowFallback = true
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
            s.gi.traceFraction = .sixteenth
            s.reflections.rayTraced = false
            s.reflections.halfResolution = true
            s.volumetrics.froxelGrid = SIMD3(80, 44, 32)
            s.volumetrics.farRaymarch = false
            s.volumetrics.farSteps = 16
            s.clouds.enabled = false
            s.post.depthOfField = false
            s.post.lens = false
            s.upscaling.renderScale = 0.5
        case .medium:
            s.shadows.cascadeCount = 3
            s.shadows.cascadeResolution = 1536
            s.shadows.localUpdatesPerFrame = 4
            s.reflections.halfResolution = true
            s.volumetrics.froxelGrid = SIMD3(120, 66, 48)
            s.volumetrics.farSteps = 20
            s.clouds.maxSteps = 48
            s.upscaling.renderScale = 0.59
        case .high:
            break
        case .ultra:
            s.shadows.localUpdatesPerFrame = 16
            s.gi.traceFraction = .half
            s.reflections.halfResolution = false
            s.reflections.maxRoughness = 0.8
            s.upscaling.renderScale = 0.77
        }
        return s
    }

    public static var low: RenderSettings { preset(.low) }
    public static var medium: RenderSettings { preset(.medium) }
    public static var high: RenderSettings { preset(.high) }
    public static var ultra: RenderSettings { preset(.ultra) }
}
