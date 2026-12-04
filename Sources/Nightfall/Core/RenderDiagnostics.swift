import Foundation

/// Developer switches for measuring and debugging the renderer. Set them on
/// `Renderer.diagnostics`. Every default leaves the picture exactly as
/// `RenderSettings` describes it.
///
/// The library never reads environment variables. A development tool that
/// wants the `NIGHTFALL_*` variables calls `RenderDiagnostics.fromEnvironment()`
/// and hands the result to the renderer (the StahlHouse demo does this). Each
/// field names its variable.
public struct RenderDiagnostics: Equatable, Sendable {
    /// What the GI pass writes instead of its denoised result.
    public enum GIDebug: String, Equatable, Sendable {
        case none
        /// The raw traced samples, no denoiser.
        case raw
        /// After the temporal filter, before the à-trous filter.
        case temporal
        /// The irradiance cache seen from each pixel.
        case cache
    }

    /// What the reflection pass writes instead of its denoised result.
    public enum ReflectionDebug: String, Equatable, Sendable {
        case none
        /// The raw traced samples, no denoiser.
        case raw
        /// After the temporal filter, before the spatial filter.
        case temporal
    }

    /// Direct lighting mode, for comparing LTC against a Monte Carlo
    /// reference. `NIGHTFALL_LIGHTING=unshadowed|reference[:samples]`.
    public var lighting: DeferredLightingPass.Mode = .normal
    /// Direct-lighting terms to evaluate (bits `NF_TERM_*` in
    /// DeferredLighting.metal); a cleared bit turns that term off.
    /// `NIGHTFALL_LIGHTING_TERMS=<mask>` (decimal or 0x hex).
    public var lightingTerms: UInt32 = 0xFFFF_FFFF

    /// Instances whose name starts with one of these prefixes are left out
    /// of ray tracing (to measure what a content change would save).
    /// `NIGHTFALL_RT_EXCLUDE=prefix,prefix`.
    public var rayTracingExcludedPrefixes: [String] = []
    /// After each scene upload, log the triangles of every ray-traced
    /// instance, largest first. `NIGHTFALL_RT_STATS=1`.
    public var logRayTracingStats = false

    /// Replace the real-time GI with a progressive path-traced reference.
    /// `NIGHTFALL_GI_REFERENCE=1`.
    public var giReference = false
    /// Bounces of the GI reference, 1…8. `NIGHTFALL_GI_REFERENCE_BOUNCES`.
    public var giReferenceBounces = 8
    /// Trace GI rays against the screen before the BVH (off by default: its
    /// hits came out darker). `NIGHTFALL_GI_SCREEN=1`.
    public var giScreenTrace = false
    /// Use the irradiance cache as the GI base and the rays as detail.
    /// `NIGHTFALL_GI_PRIOR=0` turns it off.
    public var giCachePrior = true
    /// `NIGHTFALL_GI_DEBUG=raw|temporal|cache`.
    public var giDebug: GIDebug = .none
    /// Overrides `settings.gi.traceFraction`. `NIGHTFALL_GI_FRACTION=16|4|2|1`.
    public var giTraceFraction: RenderSettings.GITraceFraction?
    /// Log the mean GI of a few screen regions every `giStatsInterval`
    /// frames. `NIGHTFALL_GI_STATS=1`, `NIGHTFALL_GI_STATS_EVERY=<frames>`.
    public var logGIStats = false
    public var giStatsInterval = 32

    /// `NIGHTFALL_REFL_DEBUG=raw|temporal`.
    public var reflectionDebug: ReflectionDebug = .none
    /// Trace reflections at half resolution whatever the settings say.
    /// `NIGHTFALL_REFL_HALF=1`.
    public var reflectionHalfResolution = false
    /// Overrides the reflection trace block size: 1, 2 or 4 pixels.
    /// `NIGHTFALL_REFL_SCALE`.
    public var reflectionScale: Int?

    /// Forward (water and glass) reflections: render pixels per traced
    /// sample along each axis, 4 or 2. `NIGHTFALL_FWR_SCALE`.
    public var forwardReflectionBlock = 4
    /// Forward reflection flag bits to clear: 1 screen trace, 2 BVH,
    /// 4 history. `NIGHTFALL_FWR_OFF`.
    public var forwardReflectionDisabledFlags: UInt32 = 0

    /// Log what the shadow pass drew (maps, draws, triangles) on the first
    /// frames and every 30th. `NIGHTFALL_SHADOW_STATS`.
    public var logShadowStats = false

    /// Time every encoder (each compute dispatch, draw pass and blit) with GPU
    /// timestamps; read `Renderer.encoderTimings`. `NIGHTFALL_ENCODER_TIMING=1`.
    public var encoderTiming = false

    /// What the unused part of every render-size texture is filled with.
    public enum UnusedRegionFill: String, Equatable, Sendable {
        /// Very bright magenta (60000 in float formats, 1 in unorm ones,
        /// the nearest depth): a leak is easy to see.
        case loud
        /// The opposite extreme: zero (and the farthest depth). A test renders
        /// with both fills and checks the pictures are the same.
        case alternate
    }

    /// Render-size textures are allocated at the largest scale and only their
    /// top-left `renderSize` part is used (docs/ARCHITECTURE.md). When set,
    /// every frame starts by filling the rest of each of them, so a pass that
    /// reads outside the valid region shows up. `NIGHTFALL_FILL_UNUSED=loud|alternate`.
    public var unusedRegionFill: UnusedRegionFill?

    /// Read shaders from this folder instead of the bundle, for editing them
    /// without rebuilding. Only `RenderContext(shaderDirectory:)` uses it:
    /// pass it there. `NIGHTFALL_SHADER_DIR`.
    public var shaderDirectory: URL?

    public init() {}

    /// Reads the `NIGHTFALL_*` variables named on each field. Missing or
    /// unreadable values keep the default. For development tools only; the
    /// library itself never calls this.
    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> RenderDiagnostics {
        var d = RenderDiagnostics()
        let env = environment
        if let value = env["NIGHTFALL_LIGHTING"]?.lowercased() {
            if value == "unshadowed" {
                d.lighting = .unshadowed
            } else if value.hasPrefix("reference") {
                let parts = value.split(separator: ":")
                let samples = parts.count > 1 ? Int(parts[1]) ?? 256 : 256
                d.lighting = .reference(samples: max(1, samples))
            }
        }
        if let s = env["NIGHTFALL_LIGHTING_TERMS"] {
            d.lightingTerms = (s.hasPrefix("0x") ? UInt32(s.dropFirst(2), radix: 16) : UInt32(s)) ?? d.lightingTerms
        }
        d.rayTracingExcludedPrefixes = (env["NIGHTFALL_RT_EXCLUDE"] ?? "").split(separator: ",").map(String.init)
        d.logRayTracingStats = env["NIGHTFALL_RT_STATS"] == "1"
        d.giReference = env["NIGHTFALL_GI_REFERENCE"].map { $0 != "0" } ?? false
        d.giReferenceBounces = env["NIGHTFALL_GI_REFERENCE_BOUNCES"].flatMap(Int.init) ?? d.giReferenceBounces
        d.giScreenTrace = env["NIGHTFALL_GI_SCREEN"] == "1"
        d.giCachePrior = env["NIGHTFALL_GI_PRIOR"] != "0"
        d.giDebug = env["NIGHTFALL_GI_DEBUG"].flatMap(GIDebug.init(rawValue:)) ?? .none
        d.giTraceFraction = env["NIGHTFALL_GI_FRACTION"].flatMap(Int.init).flatMap(RenderSettings.GITraceFraction.init(rawValue:))
        d.logGIStats = env["NIGHTFALL_GI_STATS"] == "1"
        d.giStatsInterval = env["NIGHTFALL_GI_STATS_EVERY"].flatMap(Int.init) ?? d.giStatsInterval
        d.reflectionDebug = env["NIGHTFALL_REFL_DEBUG"].flatMap(ReflectionDebug.init(rawValue:)) ?? .none
        d.reflectionHalfResolution = env["NIGHTFALL_REFL_HALF"].map { $0 != "0" } ?? false
        d.reflectionScale = env["NIGHTFALL_REFL_SCALE"].flatMap(Int.init).flatMap { [1, 2, 4].contains($0) ? $0 : nil }
        d.forwardReflectionBlock = Int(env["NIGHTFALL_FWR_SCALE"] ?? "") == 2 ? 2 : 4
        d.forwardReflectionDisabledFlags = UInt32(env["NIGHTFALL_FWR_OFF"] ?? "") ?? 0
        d.logShadowStats = env["NIGHTFALL_SHADOW_STATS"] != nil
        d.encoderTiming = env["NIGHTFALL_ENCODER_TIMING"] == "1"
        d.unusedRegionFill = env["NIGHTFALL_FILL_UNUSED"].flatMap(UnusedRegionFill.init(rawValue:))
        if let dir = env["NIGHTFALL_SHADER_DIR"], !dir.isEmpty {
            d.shaderDirectory = URL(fileURLWithPath: dir, isDirectory: true)
        }
        return d
    }
}
