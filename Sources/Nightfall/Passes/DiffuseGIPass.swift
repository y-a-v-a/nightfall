import Foundation
import Metal
import simd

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
/// Debugging (`Renderer.diagnostics`):
///   - `giReference`: brute-force path tracer accumulated over frames
///     instead of the real-time path (keep the camera still).
///   - `giDebug` (`raw`, `temporal`, `cache`): show the raw rays (upsampled), the
///     temporal result without spatial filtering, or the cache at primary surfaces.
///
/// Inputs:  depth, gbufferNormal, gbufferMaterial, gbufferEmissive, linearDepthPyramid,
///          velocity, sceneColorHistory, scene BVH, skyViewLUT.
/// Outputs: giDiffuse (rgb = indirect irradiance / π, a = AO), and the irradiance
///          cache buffers `rt.cacheProbes` / `rt.cacheParams` for ReflectionPass.
public final class DiffuseGIPass: RenderPass {
    public let name = "DiffuseGI"
    public var isEnabled = true

    private let neutral: ComputeKernel
    private let trace: ComputeKernel
    private let temporal: ComputeKernel
    private let atrous: ComputeKernel
    private let upsample: ComputeKernel
    private let debugCache: ComputeKernel
    private let reference: ComputeKernel?
    private let cache: IrradianceCache
    private let blueNoise: MTLTexture
    private var referenceSamples: UInt32 = 0
    /// Made the first time `RenderDiagnostics.logGIStats` is on.
    private var statsKernel: ComputeKernel?
    private var statsBuffers: [MTLBuffer] = []
    /// Render pixels per trace pixel along x and y (from settings.gi.traceFraction).
    private var block = SIMD2<Int>(2, 2)
    /// The trace grid the histories were written with (see `resize`).
    private var historyBlock: SIMD2<Int>?
    /// The history pairs. Registered with `explicitWrites`: a pair becomes
    /// valid history only in a frame that wrote it (`markHistoryWritten`), so
    /// the paths that skip the denoiser (denoise off, the raw / cache /
    /// reference debug modes) cannot leave an old frame marked valid.
    static let historyKeys: [TextureKey] = ["gi.guide", "gi.accum", "gi.fast", "gi.moments"]

    /// Fixed tuning (metres, nits, frames).
    /// GI ray length (m). Beyond it the cache (seen from the ray's end) or the sky.
    static let maxDistance: Float = 12
    static let aoRadius: Float = 0.5
    static let emissiveClamp: Float = 2000
    static let maxRadiance: Float = 4000
    static let screenIterations: Float = 40
    static let maxHistory: Float = 32
    static let fastHistory: Float = 4
    /// History cap while the lights are changing (see IrradianceCache.lightsChanging).
    static let changeHistory: Float = 6
    static let atrousSigmaL: Float = 4
    static let atrousIterations = 4

    public init(context: RenderContext) throws {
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
        block = Self.block(for: gi, override: resources.diagnostics.giTraceFraction)
        // Square blocks get exactly sized textures; 2x1 uses full-size ones and the left half.
        let size = block.x == block.y ? TextureSize.render(1 / Float(block.x)) : TextureSize.render(1)
        try resources.register("gi.raw", TextureSpec(.rgba16Float, size))
        try resources.register("gi.temporal", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("gi.guide", history: "gi.guidePrev", TextureSpec(.rgba16Float, size), explicitWrites: true)
        try resources.registerHistory("gi.accum", history: "gi.accumPrev", TextureSpec(.rgba16Float, size), explicitWrites: true)
        try resources.registerHistory("gi.fast", history: "gi.fastPrev", TextureSpec(.rgba16Float, size), explicitWrites: true)
        try resources.registerHistory("gi.moments", history: "gi.momentsPrev", TextureSpec(.rgba32Float, size), explicitWrites: true)
        // A different trace grid in the same textures (2x1 and 1x1 blocks both
        // use render-size ones): last frame's texels sit at other pixels.
        if let old = historyBlock, old != block {
            for key in Self.historyKeys { resources.invalidateHistory(key) }
        }
        historyBlock = block
        try resources.registerPingPong("gi.filter", TextureSpec(.rgba16Float, size))
        try resources.registerPingPong("gi.variance", TextureSpec(.r16Float, size))
        if resources.diagnostics.giReference {
            try resources.register("gi.reference", TextureSpec(.rgba32Float))
        }
        try IrradianceCache.register(resources)
        referenceSamples = 0
    }

    public func execute(frame: FrameContext) throws {
        let settings = frame.settings.gi
        guard settings.enabled else { try writeNeutral(frame: frame); return }
        let r = frame.resources
        let diagnostics = frame.diagnostics
        let debugMode = diagnostics.giDebug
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
        params.maxRadiance = Self.fireflyClamp(frame, base: Self.maxRadiance)
        let prevOffset = RTPixelPattern.offset(frame: frame.frameIndex - 1, block: block)
        // A light changed in the last few frames: keep the history short, so the
        // new bounce light shows within about ten frames.
        let historyCap = cache.lightsChanging ? Self.changeHistory : Float(max(settings.maxHistory, 4))
        params.tuning = SIMD4(Self.screenIterations, historyCap, Self.fastHistory, Self.atrousSigmaL)
        params.tuning2 = SIMD4(Float(prevOffset.x), Float(prevOffset.y), 1, Float(max(1, settings.raysPerPixel)))
        var flags: RTPassFlags = []
        // No screen trace for GI: on the test room its hits came out up to 40 %
        // darker than BVH hits (last frame's image carries the GI's own error and
        // TAA clipping back in), and on the Stahl House it saved no time.
        // RenderDiagnostics.giScreenTrace turns it back on for comparison.
        if diagnostics.giScreenTrace && r.isHistoryValid(.sceneColorHistory) && !frame.historyInvalid { flags.insert(.screenTrace) }
        if hasRT { flags.insert(.rayTrace) }
        if cacheValid { flags.insert(.cache) }
        // Cache as base, rays as detail (see DiffuseGI.metal). RenderDiagnostics.giCachePrior turns it off.
        if cacheValid && hasRT && diagnostics.giCachePrior { flags.insert(.prior) }
        let sky = r.textureIfPresent(.skyViewLUT)
        if sky != nil { flags.insert(.skyLUT) }
        if r.isHistoryValid("gi.accum") && !frame.historyInvalid { flags.insert(.history) }
        if settings.denoise { flags.insert(.denoise) }
        if frame.scene.hasGlass { flags.insert(.glass) }
        let lighting = r.bufferIfPresent(.lightingResources)
        if lighting != nil { flags.insert(.shadowMaps) }
        let fogVolume = r.textureIfPresent(.fogVolume)
        if fogVolume != nil { flags.insert(.fog) }
        params.flags = flags.rawValue
        let probes = r.buffer(.rtCacheProbes)
        let cacheParams = r.buffer(.rtCacheParams)
        let cacheVisibility = r.buffer(.rtCacheVisibility)

        if diagnostics.giReference, let reference, hasRT {
            try runReference(frame: frame, kernel: reference, params: params, sky: sky)
            try recordStats(frame: frame)
            return
        }
        referenceSamples = 0
        if debugMode == .cache {
            let target = r.texture(.giDiffuse)
            try debugCache.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "debugCache") { enc in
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
            if let fogVolume { enc.setTexture(fogVolume, index: 11) }
            enc.setValue(params, index: NFBufferIndex.pass)
            enc.setBuffer(probes, offset: 0, index: NFBufferIndex.pass + 1)
            enc.setBuffer(cacheParams, offset: 0, index: NFBufferIndex.pass + 2)
            enc.setBuffer(cacheVisibility, offset: 0, index: NFBufferIndex.pass + 3)
            enc.setBuffer(lighting ?? cacheParams, offset: 0, index: NFBufferIndex.pass + 4)
        }
        r.markHistoryWritten("gi.guide")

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
            r.markHistoryWritten("gi.fast")
            r.markHistoryWritten("gi.moments")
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
                try copy(frame: frame, from: temporalOut, to: r.texture("gi.accum"))   // whole texture: cheap enough for a debug view
            }
            r.markHistoryWritten("gi.accum")
        }

        let target = r.texture(.giDiffuse)
        let input = result
        try upsample.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "upsample") { enc in
            enc.setTextures([input, guide, r.texture(.depth), r.texture(.gbufferNormal), target], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
            enc.setBuffer(probes, offset: 0, index: NFBufferIndex.pass + 1)
            enc.setBuffer(cacheParams, offset: 0, index: NFBufferIndex.pass + 2)
            enc.setBuffer(cacheVisibility, offset: 0, index: NFBufferIndex.pass + 3)
        }
        try recordStats(frame: frame)
    }

    /// - Parameter override: `RenderDiagnostics.giTraceFraction` (for measuring).
    static func block(for gi: RenderSettings.GI, override: RenderSettings.GITraceFraction? = nil) -> SIMD2<Int> {
        let fraction = override ?? (gi.halfResolution ? gi.traceFraction : .full)
        switch fraction {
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

    /// `RenderDiagnostics.logGIStats`: every `giStatsInterval` frames, logs the
    /// per-region means of giDiffuse measured one interval earlier (two
    /// buffers, so the CPU never reads one the GPU is writing).
    private func recordStats(frame: FrameContext) throws {
        let n = max(frame.diagnostics.giStatsInterval, 4)   // >= frames in flight
        guard frame.diagnostics.logGIStats, let log = frame.context.log, frame.frameIndex % n == n - 1 else { return }
        if statsKernel == nil {
            statsKernel = try ComputeKernel(frame.context, file: "DiffuseGI.metal", function: "gi_stats")
            statsBuffers = try (0..<2).map { try frame.context.makeBuffer(length: 6 * 4 * 4, label: "gi.stats\($0)") }
        }
        guard let statsKernel else { return }
        let slot = (frame.frameIndex / n) % 2
        let ready = statsBuffers[1 - slot]
        if frame.frameIndex >= 2 * n - 1 {
            let v = ready.contents().bindMemory(to: Float.self, capacity: 24)
            let names = ["whole", "floor", "redwall", "ceiling", "backwall", "leftwall"]
            var line = "GI stats (frame \(frame.frameIndex - n)):"
            for i in 0..<6 {
                let n = max(v[i * 4 + 3], 1)
                line += String(format: " %@=(%.4f,%.4f,%.4f)", names[i], v[i * 4] / n, v[i * 4 + 1] / n, v[i * 4 + 2] / n)
            }
            log(line)
        }
        let buffer = statsBuffers[slot]
        memset(buffer.contents(), 0, buffer.length)
        let target = frame.resources.texture(.giDiffuse)
        try statsKernel.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "stats") { enc in
            enc.setTexture(target, index: 0)
            enc.setBuffer(buffer, offset: 0, index: NFBufferIndex.pass)
        }
    }

    public func writeNeutral(frame: FrameContext) throws {
        IrradianceCache.writeDisabled(frame.resources)
        for key in Self.historyKeys { frame.resources.discardHistory(key) }
        let target = frame.texture(.giDiffuse)
        try neutral.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y) { enc in
            enc.setTexture(target, index: 0)
        }
    }

    private func runReference(frame: FrameContext, kernel: ComputeKernel, params: RTPassParams, sky: MTLTexture?) throws {
        let r = frame.resources
        if frame.historyInvalid { referenceSamples = 0 }
        var p = params
        p.sampleCount = referenceSamples
        // Stop paths after n hits (RenderDiagnostics.giReferenceBounces, default 8).
        let bounces = frame.diagnostics.giReferenceBounces
        p.tuning.x = Float(min(max(bounces, 1), 8))
        let target = r.texture(.giDiffuse)
        try kernel.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "reference") { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferNormal), sky ?? blueNoise, r.texture("gi.reference"), target], startingAt: 0)
            enc.setValue(p, index: NFBufferIndex.pass)
        }
        referenceSamples += 1
    }

    /// Traces rays through the scene with the shader trace helpers, for tests:
    /// per ray (origin, unit direction, tMax), x = `nf_trace_closest` distance
    /// (-1 on a miss), y = `nf_trace_occluded` (1 = blocked), z = `rt_trace_opaque`
    /// distance (-1 on a miss), w = `rt_occluded` (1 = blocked).
    public static func traceForTesting(context: RenderContext, scene: Scene,
                                       rays: [(origin: SIMD3<Float>, direction: SIMD3<Float>, tMax: Float)]) throws -> [SIMD4<Float>] {
        guard !rays.isEmpty else { return [] }
        let gpu = try SceneGPU(context: context, scene: scene)
        let kernel = try ComputeKernel(context, file: "DiffuseGI.metal", function: "rt_test_trace")
        let origins = try context.makeBuffer(array: rays.map { SIMD4($0.origin, $0.tMax) }, label: "TraceTest.origins")
        let directions = try context.makeBuffer(array: rays.map { SIMD4(simd_normalize($0.direction), 0) }, label: "TraceTest.directions")
        let results = try context.makeBuffer(length: rays.count * 16, label: "TraceTest.results")
        let cb = try context.makeCommandBuffer(label: "TraceTest")
        try gpu.update(scene: scene, slot: 0, time: 0, commandBuffer: cb)
        guard let enc = cb.makeComputeCommandEncoder() else { throw NightfallError.resourceCreationFailed("TraceTest encoder") }
        enc.setBuffer(origins, offset: 0, index: 0)
        enc.setBuffer(directions, offset: 0, index: 2)
        enc.setBuffer(results, offset: 0, index: 3)
        var count = UInt32(rays.count)
        enc.setBytes(&count, length: 4, index: 4)
        enc.setBuffer(gpu.resourcesSlice.buffer, offset: gpu.resourcesSlice.offset, index: Int(NFBufferIndex.scene))
        gpu.useAccelerationStructure(enc)
        kernel.encode(enc, width: rays.count)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw NightfallError.unsupported("trace test failed: \(error)") }
        let values = results.contents().bindMemory(to: SIMD4<Float>.self, capacity: rays.count)
        return (0..<rays.count).map { values[$0] }
    }

    private func copy(frame: FrameContext, from: MTLTexture, to: MTLTexture) throws {
        let blit = try frame.makeBlitEncoder("copy")
        blit.copy(from: from, to: to)
        blit.endEncoding()
    }
}
