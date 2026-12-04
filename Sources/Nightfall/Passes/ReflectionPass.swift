import Foundation
import Metal

/// Stage 4 of the article: glossy reflections from GGX importance-sampled rays.
///
/// 1. `refl_trace`: one ray per trace pixel, budgeted by roughness (mirror
///    direction below 0.05, one GGX VNDF ray up to 0.35, half the pixels up to
///    `maxRoughness`, none above: the irradiance cache's radiance in the
///    dominant direction instead). Each ray: screen trace against Hi-Z first,
///    BVH where the screen has no answer, sky on a miss (HybridTrace.h).
/// 2. `refl_temporal`: accumulation with virtual-hit-point reprojection and a
///    neighbourhood clamp.
/// 3. `refl_spatial`: roughness-aware filter sized by the specular lobe.
/// 4. `refl_upsample` to render size.
///
/// Uses the irradiance cache that DiffuseGIPass updates earlier in the frame.
/// Without ray tracing: screen trace, then the cache; nowhere to look gives
/// confidence 0 (the composite falls back to GI). Planar mirrors
/// (NFGBufferFlagPlanarMirror) get no special path: the BVH ray already gives a
/// sharp mirror image.
///
/// Debugging: `NIGHTFALL_REFL_DEBUG=raw|temporal` shows the raw rays or the
/// temporal result without the spatial filter. `NIGHTFALL_REFL_HALF=1` forces
/// half resolution (same as `settings.reflections.halfResolution`).
///
/// Inputs:  depth, gbufferNormal, gbufferMaterial, gbufferEmissive, linearDepthPyramid,
///          velocity, sceneColorHistory, scene BVH, skyViewLUT, rt.cache* buffers.
/// Outputs: reflections (rgb = incoming specular radiance, a = confidence).
public final class ReflectionPass: RenderPass {
    public let name = "Reflection"
    public var isEnabled = true

    enum DebugMode: String { case none, raw, temporal }

    private let neutral: ComputeKernel
    private let trace: ComputeKernel
    private let temporal: ComputeKernel
    private let spatial: ComputeKernel
    private let upsample: ComputeKernel
    private let debugRaw: ComputeKernel
    private let blueNoise: MTLTexture
    private let debugMode: DebugMode
    private let forceHalf: Bool
    private var scale = 1

    /// Fixed tuning (metres, nits, frames, trace pixels).
    static let maxDistance: Float = 400
    static let emissiveClamp: Float = 2000
    static let maxRadiance: Float = 4000
    static let screenIterations: Float = 64
    static let maxHistoryRough: Float = 24
    static let maxHistoryMirror: Float = 6
    static let spatialRadius: Float = 10

    public init(context: RenderContext) throws {
        let env = ProcessInfo.processInfo.environment
        debugMode = DebugMode(rawValue: env["NIGHTFALL_REFL_DEBUG"] ?? "none") ?? .none
        forceHalf = env["NIGHTFALL_REFL_HALF"].map { $0 != "0" } ?? false
        let file = "Reflection.metal"
        neutral = try ComputeKernel(context, file: file, function: "refl_neutral")
        trace = try ComputeKernel(context, file: file, function: "refl_trace")
        temporal = try ComputeKernel(context, file: file, function: "refl_temporal")
        spatial = try ComputeKernel(context, file: file, function: "refl_spatial")
        upsample = try ComputeKernel(context, file: file, function: "refl_upsample")
        debugRaw = try ComputeKernel(context, file: file, function: "refl_debug_raw")
        blueNoise = try BlueNoise.shared(context: context)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let refl = resources.settings.reflections
        scale = refl.quarterResolution ? 4 : (refl.halfResolution || forceHalf ? 2 : 1)
        // NIGHTFALL_REFL_SCALE=1|2|4 overrides the block size (for measuring).
        if let v = ProcessInfo.processInfo.environment["NIGHTFALL_REFL_SCALE"].flatMap(Int.init), [1, 2, 4].contains(v) { scale = v }
        let size = TextureSize.render(1 / Float(scale))
        try resources.register("refl.raw", TextureSpec(.rgba16Float, size))
        try resources.register("refl.filtered", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("refl.guide", history: "refl.guidePrev", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("refl.accum", history: "refl.accumPrev", TextureSpec(.rgba16Float, size))
        try resources.registerHistory("refl.meta", history: "refl.metaPrev", TextureSpec(.rg16Float, size))
        // DiffuseGIPass normally registers these; registering again is harmless
        // and keeps this pass usable on its own.
        try IrradianceCache.register(resources)
    }

    public func execute(frame: FrameContext) throws {
        let settings = frame.settings.reflections
        guard settings.enabled else { try writeNeutral(frame: frame); return }
        let r = frame.resources
        let hasRT = settings.rayTraced && frame.scene.hasRayTracing && frame.context.capabilities.supportsRayTracing

        var params = RTPassParams()
        let raw = r.texture("refl.raw")
        let block = SIMD2(scale, scale)
        params.traceSize = DiffuseGIPass.traceSize(frame: frame, block: block, texture: raw)
        params.scale = SIMD2(UInt32(scale), UInt32(scale))
        params.pixelOffset = RTPixelPattern.offset(frame: frame.frameIndex, block: block)
        params.frame = UInt32(truncatingIfNeeded: frame.frameIndex)
        params.maxDistance = Self.maxDistance
        params.emissiveClamp = Self.emissiveClamp
        params.maxRadiance = Self.maxRadiance
        let prevOffset = RTPixelPattern.offset(frame: frame.frameIndex - 1, scale: scale)
        params.tuning = SIMD4(Self.screenIterations, max(settings.maxRoughness, 0.01), Self.maxHistoryRough, Self.spatialRadius)
        params.tuning2 = SIMD4(Float(prevOffset.x), Float(prevOffset.y), Self.maxHistoryMirror, 0)
        var flags: RTPassFlags = []
        if settings.screenSpace && r.isHistoryValid(.sceneColorHistory) && !frame.historyInvalid { flags.insert(.screenTrace) }
        if hasRT { flags.insert(.rayTrace) }
        let gi = frame.settings.gi
        if gi.enabled && gi.irradianceCache { flags.insert(.cache) }
        let sky = r.textureIfPresent(.skyViewLUT)
        if sky != nil { flags.insert(.skyLUT) }
        let denoise = settings.denoise && debugMode != .raw
        if denoise && r.isHistoryValid("refl.accum") && !frame.historyInvalid { flags.insert(.history) }
        if denoise { flags.insert(.denoise) }
        if frame.scene.hasGlass { flags.insert(.glass) }
        let lighting = r.bufferIfPresent(.lightingResources)
        if lighting != nil { flags.insert(.shadowMaps) }
        let fogVolume = r.textureIfPresent(.fogVolume)
        if fogVolume != nil { flags.insert(.fog) }
        let panorama = r.textureIfPresent(.distantLightsPanorama)
        if panorama != nil { flags.insert(.panorama) }
        params.flags = flags.rawValue

        let w = Int(params.traceSize.x), h = Int(params.traceSize.y)
        let guide = r.texture("refl.guide")
        try trace.dispatch(frame, width: w, height: h, label: "trace") { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferNormal), r.texture(.gbufferMaterial),
                             r.texture(.linearDepthPyramid), r.texture(.velocity), r.texture(.sceneColorHistory),
                             r.texture(.gbufferEmissive), sky ?? blueNoise, blueNoise, raw, guide,
                             r.texture(.giDiffuse)], startingAt: 0)
            if let fogVolume { enc.setTexture(fogVolume, index: 12) }
            if let panorama { enc.setTexture(panorama, index: 13) }
            enc.setValue(params, index: NFBufferIndex.pass)
            enc.setBuffer(r.buffer(.rtCacheProbes), offset: 0, index: NFBufferIndex.pass + 1)
            enc.setBuffer(r.buffer(.rtCacheParams), offset: 0, index: NFBufferIndex.pass + 2)
            enc.setBuffer(r.buffer(.rtCacheVisibility), offset: 0, index: NFBufferIndex.pass + 3)
            enc.setBuffer(lighting ?? r.buffer(.rtCacheParams), offset: 0, index: NFBufferIndex.pass + 4)
        }

        let target = r.texture(.reflections)
        if !denoise {
            try debugRaw.dispatch(frame, width: target.width, height: target.height, label: "debugRaw") { enc in
                enc.setTextures([raw, target], startingAt: 0)
                enc.setValue(params, index: NFBufferIndex.pass)
            }
            return
        }

        let accum = r.texture("refl.accum")
        try temporal.dispatch(frame, width: w, height: h, label: "temporal") { enc in
            enc.setTextures([raw, guide, r.texture("refl.guidePrev"), r.texture("refl.accumPrev"),
                             r.texture("refl.metaPrev"), r.texture(.velocity), accum, r.texture("refl.meta")], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
        }
        var result = accum
        if debugMode != .temporal {
            let filtered = r.texture("refl.filtered")
            try spatial.dispatch(frame, width: w, height: h, label: "spatial") { enc in
                enc.setTextures([accum, r.texture("refl.meta"), guide, filtered], startingAt: 0)
                enc.setValue(params, index: NFBufferIndex.pass)
            }
            result = filtered
        }
        let input = result
        try upsample.dispatch(frame, width: target.width, height: target.height, label: "upsample") { enc in
            enc.setTextures([input, guide, r.texture(.depth), r.texture(.gbufferNormal), r.texture(.gbufferMaterial), target],
                            startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
        }
    }

    public func writeNeutral(frame: FrameContext) throws {
        for key: TextureKey in ["refl.guide", "refl.accum", "refl.meta"] { frame.resources.discardHistory(key) }
        let target = frame.texture(.reflections)
        try neutral.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(target, index: 0)
        }
    }
}
