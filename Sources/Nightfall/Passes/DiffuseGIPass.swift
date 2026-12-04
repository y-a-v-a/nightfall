import Foundation
import Metal

/// Stage 3 of the article: per-pixel ray-traced diffuse GI.
///
/// 1. Updates the world-space irradiance cache (IrradianceCache.swift): a rotating
///    subset of probes traces 32 rays each.
/// 2. `gi_trace`: one cosine-weighted ray per trace pixel (half resolution by
///    default), blue noise decorrelated per pixel and frame. Screen trace against
///    the Hi-Z pyramid first, reading last frame's lit colour; the BVH continues
///    where the screen has no answer; hits are lit cheaply (HitLighting.h) with
///    further bounces from the cache.
/// 3. `gi_temporal` + `gi_atrous` (SVGF-style denoiser), `gi_upsample` to render size.
///
/// Without ray tracing it falls back to screen trace + cache, then to the
/// environment ambient. Honours `settings.gi`.
///
/// Debugging (environment variables):
///   - `NIGHTFALL_GI_REFERENCE=1`: brute-force path tracer accumulated over frames
///     instead of the real-time path (keep the camera still).
///   - `NIGHTFALL_GI_DEBUG=raw|temporal|cache`: show the raw rays (upsampled), the
///     temporal result without spatial filtering, or the cache at primary surfaces.
///
/// Inputs:  depth, gbufferNormal, gbufferMaterial, gbufferEmissive, linearDepthPyramid,
///          velocity, sceneColorHistory, scene BVH, skyViewLUT.
/// Outputs: giDiffuse (rgb = indirect irradiance / π, a = AO), and the irradiance
///          cache buffers `rt.cacheProbes` / `rt.cacheParams` for ReflectionPass.
public final class DiffuseGIPass: RenderPass {
    public let name = "DiffuseGI"
    public var isEnabled = true

    enum DebugMode: String { case none, raw, temporal, cache }

    private let neutral: ComputeKernel
    private let trace: ComputeKernel
    private let temporal: ComputeKernel
    private let atrous: ComputeKernel
    private let upsample: ComputeKernel
    private let debugCache: ComputeKernel
    private let reference: ComputeKernel?
    private let cache: IrradianceCache
    private let blueNoise: MTLTexture
    private let referenceMode: Bool
    private let debugMode: DebugMode
    private var referenceSamples: UInt32 = 0
    /// Render pixels per trace pixel along x and y (from settings.gi.traceFraction).
    private var block = SIMD2<Int>(2, 2)

    /// Fixed tuning (metres, nits, frames).
    /// GI ray length (m). Beyond it the cache (seen from the ray's end) or the sky.
    static let maxDistance: Float = 30
    static let aoRadius: Float = 0.5
    static let emissiveClamp: Float = 2000
    static let maxRadiance: Float = 4000
    static let screenIterations: Float = 40
    static let maxHistory: Float = 32
    static let fastHistory: Float = 4
    static let atrousSigmaL: Float = 4
    static let atrousIterations = 4

    public init(context: RenderContext) throws {
        let env = ProcessInfo.processInfo.environment
        referenceMode = env["NIGHTFALL_GI_REFERENCE"].map { $0 != "0" } ?? false
        debugMode = DebugMode(rawValue: env["NIGHTFALL_GI_DEBUG"] ?? "none") ?? .none
        let file = "DiffuseGI.metal"
        neutral = try ComputeKernel(context, file: file, function: "gi_neutral")
        trace = try ComputeKernel(context, file: file, function: "gi_trace")
        temporal = try ComputeKernel(context, file: file, function: "gi_temporal")
        atrous = try ComputeKernel(context, file: file, function: "gi_atrous")
        upsample = try ComputeKernel(context, file: file, function: "gi_upsample")
        debugCache = try ComputeKernel(context, file: file, function: "gi_debug_cache")
        reference = context.capabilities.supportsRayTracing ? try ComputeKernel(context, file: file, function: "gi_reference") : nil
        cache = try IrradianceCache(context: context)
        blueNoise = try BlueNoise.shared(context: context)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let gi = resources.settings.gi
        block = Self.block(for: gi)
        // Square blocks get exactly sized textures; 2x1 uses full-size ones and the left half.
        let size = block.x == block.y ? TextureSize.render(1 / Float(block.x)) : TextureSize.render(1)
        try resources.register("gi.raw", TextureSpec(.rgba16Float, size))
        try resources.register("gi.temporal", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("gi.guide", history: "gi.guidePrev", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("gi.accum", history: "gi.accumPrev", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("gi.fast", history: "gi.fastPrev", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("gi.moments", history: "gi.momentsPrev", TextureSpec(.rgba32Float, size))
        try resources.registerPingPong("gi.filter", TextureSpec(.rgba16Float, size))
        try resources.registerPingPong("gi.variance", TextureSpec(.r16Float, size))
        if referenceMode {
            try resources.register("gi.reference", TextureSpec(.rgba32Float))
        }
        try IrradianceCache.register(resources)
        referenceSamples = 0
    }

    public func execute(frame: FrameContext) throws {
        let settings = frame.settings.gi
        guard settings.enabled else { try writeNeutral(frame: frame); return }
        let r = frame.resources
        let hasRT = frame.scene.hasRayTracing && frame.context.capabilities.supportsRayTracing
        let cacheValid = try cache.update(frame: frame, enabled: settings.irradianceCache)

        var params = RTPassParams()
        let traceTexture = r.texture("gi.raw")
        params.traceSize = Self.traceSize(frame: frame, block: block, texture: traceTexture)
        params.scale = SIMD2(UInt32(block.x), UInt32(block.y))
        params.pixelOffset = RTPixelPattern.offset(frame: frame.frameIndex, block: block)
        params.frame = UInt32(truncatingIfNeeded: frame.frameIndex)
        params.maxDistance = Self.maxDistance
        params.aoRadius = Self.aoRadius
        params.emissiveClamp = Self.emissiveClamp
        params.maxRadiance = Self.maxRadiance
        let prevOffset = RTPixelPattern.offset(frame: frame.frameIndex - 1, block: block)
        params.tuning = SIMD4(Self.screenIterations, Self.maxHistory, Self.fastHistory, Self.atrousSigmaL)
        params.tuning2 = SIMD4(Float(prevOffset.x), Float(prevOffset.y), 1, Float(max(1, settings.raysPerPixel)))
        var flags: RTPassFlags = []
        if r.isHistoryValid(.sceneColorHistory) && !frame.historyInvalid { flags.insert(.screenTrace) }
        if hasRT { flags.insert(.rayTrace) }
        if cacheValid { flags.insert(.cache) }
        let sky = r.textureIfPresent(.skyViewLUT)
        if sky != nil { flags.insert(.skyLUT) }
        if r.isHistoryValid("gi.accum") && !frame.historyInvalid { flags.insert(.history) }
        if settings.denoise { flags.insert(.denoise) }
        if frame.scene.hasGlass { flags.insert(.glass) }
        params.flags = flags.rawValue
        let probes = r.buffer(.rtCacheProbes)
        let cacheParams = r.buffer(.rtCacheParams)
        let cacheVisibility = r.buffer(.rtCacheVisibility)

        if referenceMode, let reference, hasRT {
            try runReference(frame: frame, kernel: reference, params: params, sky: sky)
            return
        }
        referenceSamples = 0
        if debugMode == .cache {
            let target = r.texture(.giDiffuse)
            try debugCache.dispatch(frame, width: target.width, height: target.height, label: "debugCache") { enc in
                enc.setTextures([r.texture(.depth), r.texture(.gbufferNormal), target], startingAt: 0)
                enc.setBuffer(probes, offset: 0, index: NFBufferIndex.pass + 1)
                enc.setBuffer(cacheParams, offset: 0, index: NFBufferIndex.pass + 2)
                enc.setBuffer(cacheVisibility, offset: 0, index: NFBufferIndex.pass + 3)
            }
            return
        }

        let w = Int(params.traceSize.x), h = Int(params.traceSize.y)
        let guide = r.texture("gi.guide")
        try trace.dispatch(frame, width: w, height: h, label: "trace") { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferNormal), r.texture(.gbufferMaterial),
                             r.texture(.linearDepthPyramid), r.texture(.velocity), r.texture(.sceneColorHistory),
                             r.texture(.gbufferEmissive), sky ?? blueNoise, blueNoise, traceTexture, guide], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
            enc.setBuffer(probes, offset: 0, index: NFBufferIndex.pass + 1)
            enc.setBuffer(cacheParams, offset: 0, index: NFBufferIndex.pass + 2)
            enc.setBuffer(cacheVisibility, offset: 0, index: NFBufferIndex.pass + 3)
        }

        var result = traceTexture
        if settings.denoise && debugMode != .raw {
            let temporalOut = r.texture("gi.temporal")
            let variance = r.pair("gi.variance")
            try temporal.dispatch(frame, width: w, height: h, label: "temporal") { enc in
                enc.setTextures([traceTexture, guide, r.texture("gi.guidePrev"), r.texture("gi.accumPrev"),
                                 r.texture("gi.fastPrev"), r.texture("gi.momentsPrev"), r.texture(.velocity),
                                 temporalOut, r.texture("gi.fast"), r.texture("gi.moments"), variance.current], startingAt: 0)
                enc.setValue(params, index: NFBufferIndex.pass)
            }
            variance.swap()
            result = temporalOut
            if debugMode != .temporal {
                let filter = r.pair("gi.filter")
                // 4x4 blocks: each trace pixel already spans 4 render pixels, one pass fewer.
                let iterations = block.x >= 4 ? Self.atrousIterations - 1 : Self.atrousIterations
                for i in 0..<iterations {
                    // The first iteration's output is next frame's history (as in SVGF).
                    let out = i == 0 ? r.texture("gi.accum") : filter.current
                    var p = params
                    p.tuning2.z = Float(1 << i)
                    let input = result
                    try atrous.dispatch(frame, width: w, height: h, label: "atrous\(i)") { enc in
                        enc.setTextures([input, variance.previous, guide, out, variance.current], startingAt: 0)
                        enc.setValue(p, index: NFBufferIndex.pass)
                    }
                    variance.swap()
                    result = out
                    if i > 0 { filter.swap() }
                }
            } else {
                try copy(frame: frame, from: temporalOut, to: r.texture("gi.accum"))
            }
        }

        let target = r.texture(.giDiffuse)
        let input = result
        try upsample.dispatch(frame, width: target.width, height: target.height, label: "upsample") { enc in
            enc.setTextures([input, guide, r.texture(.depth), r.texture(.gbufferNormal), target], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
        }
    }

    static func block(for gi: RenderSettings.GI) -> SIMD2<Int> {
        guard gi.halfResolution else { return SIMD2(1, 1) }
        switch gi.traceFraction {
        case .sixteenth: return SIMD2(4, 4)
        case .quarter: return SIMD2(2, 2)
        case .half: return SIMD2(2, 1)
        case .full: return SIMD2(1, 1)
        }
    }

    /// Trace grid: one trace pixel per block of the render size, within the texture.
    static func traceSize(frame: FrameContext, block: SIMD2<Int>, texture: MTLTexture) -> SIMD2<UInt32> {
        let rs = frame.uniforms.renderSize
        let w = min(texture.width, (Int(rs.x) + block.x - 1) / block.x)
        let h = min(texture.height, (Int(rs.y) + block.y - 1) / block.y)
        return SIMD2(UInt32(max(w, 1)), UInt32(max(h, 1)))
    }

    public func writeNeutral(frame: FrameContext) throws {
        IrradianceCache.writeDisabled(frame.resources)
        let target = frame.texture(.giDiffuse)
        try neutral.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(target, index: 0)
        }
    }

    private func runReference(frame: FrameContext, kernel: ComputeKernel, params: RTPassParams, sky: MTLTexture?) throws {
        let r = frame.resources
        if frame.historyInvalid { referenceSamples = 0 }
        var p = params
        p.sampleCount = referenceSamples
        let target = r.texture(.giDiffuse)
        try kernel.dispatch(frame, width: target.width, height: target.height, label: "reference") { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferNormal), sky ?? blueNoise, r.texture("gi.reference"), target], startingAt: 0)
            enc.setValue(p, index: NFBufferIndex.pass)
        }
        referenceSamples += 1
    }

    private func copy(frame: FrameContext, from: MTLTexture, to: MTLTexture) throws {
        let blit = try frame.makeBlitEncoder("copy")
        blit.copy(from: from, to: to)
        blit.endEncoding()
    }
}
