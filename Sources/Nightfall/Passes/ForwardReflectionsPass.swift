import Foundation
import Metal

/// Reflections for water and glass, traced once per frame at half resolution.
///
/// Runs right before WaterPass. Before it existed, every water and glass fragment
/// traced its own reflection ray, on every layer. On GPUs that walk the BVH in
/// software (M1/M2) that cost 10–30 ms per frame. Now:
///
/// 1. **Front-surface pre-pass.** Copies the opaque depth, then draws the water
///    surfaces and the transparent items with depth write on. Only the front-most
///    water or glass surface at each pixel survives. It writes `fw.front` (normal,
///    roughness, reflectance) and `fw.frontDepth`.
/// 2. **Trace** (`fwr_trace`): the centre pixel of each 4×4 block (2×2 with
///    `RenderDiagnostics.forwardReflectionBlock` = 2), one ray in the mirror direction. The traced pixel
///    does not move from frame to frame, so a still view settles quickly. It traces only where the reflection would be visible after
///    exposure (reflectance × exposure × a cheap radiance guess ≥ `threshold`).
///    Elsewhere it uses sky + distant-city panorama. Rays use the hybrid tracer
///    (HybridTrace.h): screen first, then the BVH, opaque geometry only. Light
///    bulbs are left out of hits: Water.metal and Transparent.metal add each lamp's
///    highlight analytically, so each lamp is counted once.
/// 3. **Temporal** (`fwr_temporal`): a 3×3 blend on the same surface, then a
///    running average over up to 8 frames,
///    reprojected with the motion of the reflected image and clamped to the
///    current neighbourhood.
///
/// Water and glass shaders read the result for the front-most surface only
/// (`fw_is_front`, `fw_front_reflection` in ForwardShading.h). Surfaces behind it
/// get the cheap reflection.
///
/// Inputs:  water surfaces, transparent draws, depth, linearDepthPyramid,
///          gbufferNormal, gbufferEmissive, velocity, sceneColorHistory, sceneColor,
///          skyViewLUT, distantLightsPanorama, fogVolume, scene BVH, irradiance
///          cache, lightingResources, exposure.
/// Outputs: fw.front, fw.frontDepth, fw.reflGuide, fw.reflAccum.
public final class ForwardReflectionsPass: RenderPass {
    public let name = "ForwardReflections"
    public var isEnabled = true

    static let frontKey: TextureKey = "fw.front"
    static let frontDepthKey: TextureKey = "fw.frontDepth"
    static let rawKey: TextureKey = "fw.reflRaw"
    static let guideKey: TextureKey = "fw.reflGuide"
    static let accumKey: TextureKey = "fw.reflAccum"
    static let accumPrevKey: TextureKey = "fw.reflAccumPrev"
    static let countKey: TextureKey = "fw.reflCount"
    static let countPrevKey: TextureKey = "fw.reflCountPrev"
    /// This frame's mirror mask at the jittered pixels (rg16Float: value, plane id). TransparentPass reads it.
    static let mirrorRawKey: TextureKey = "fw.mirrorRaw"
    static let mirrorHistoryKey: TextureKey = "fw.mirrorMaskPrev"

    /// Trace only where the reflection adds at least this much to the exposed
    /// image (1 = display white): about 1/300 of white, under one 8-bit step.
    static let threshold: Float = 0.003
    static let maxDistance: Float = 300
    static let emissiveClamp: Float = 2000
    /// Smallest weight of a new sample: a running average over up to 8 frames.
    static let historyWeight: Float = 1.0 / 8

    private let waterGrid: MTLRenderPipelineState
    private let waterMesh: MTLRenderPipelineState
    private let glass: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let trace: ComputeKernel
    private let temporal: ComputeKernel
    private let mirrorRaw: ComputeKernel
    private let mirrorResolve: ComputeKernel
    /// The water's ripple texture. Filled here, first thing each frame, because the
    /// pre-pass below already needs the water's normals; WaterPass reads it later.
    private let ripples: WaterRipples
    /// Pixels per traced sample along each axis: 4 (one ray per 4×4 block), or 2 in the film
    /// tier or with `RenderDiagnostics.forwardReflectionBlock`. A ray costs a lot where the GPU walks
    /// the BVH in software, and water and glass reflections are smooth enough for 4.
    private var block = 4
    /// Scene ids of last frame's mirror planes, by slot (for remapping the mask history).
    private var previousMirrorIDs: [UInt32] = []

    public init(context: RenderContext) throws {
        let formats: [MTLPixelFormat] = [.rgba16Float]
        waterGrid = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_vertex", fragment: "water_front_fragment",
            colorFormats: formats, depthFormat: .depth32Float, label: "ForwardReflections.waterGrid"))
        waterMesh = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_mesh_vertex", fragment: "water_front_fragment",
            colorFormats: formats, depthFormat: .depth32Float, label: "ForwardReflections.waterMesh"))
        glass = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Transparent.metal", vertex: "transparent_vertex", fragment: "transparent_front_fragment",
            colorFormats: formats, depthFormat: .depth32Float, label: "ForwardReflections.glass"))
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .greater          // reverse-Z: keep the nearest surface
        d.isDepthWriteEnabled = true
        d.label = "ForwardReflections depth"
        guard let state = context.device.makeDepthStencilState(descriptor: d) else {
            throw NightfallError.resourceCreationFailed("forward reflections depth state")
        }
        depthState = state
        trace = try ComputeKernel(context, file: "ForwardReflections.metal", function: "fwr_trace")
        temporal = try ComputeKernel(context, file: "ForwardReflections.metal", function: "fwr_temporal")
        mirrorRaw = try ComputeKernel(context, file: "MirrorMask.metal", function: "fwr_mirror_raw")
        mirrorResolve = try ComputeKernel(context, file: "MirrorMask.metal", function: "fwr_mirror_resolve")
        ripples = try WaterRipples(context: context)
    }

    /// Whether this pass has work this frame (if it is enabled). Consumers must not use this to decide
    /// whether to read its outputs: use `ranThisFrame` / `wroteMirrorMask`, which the pass publishes itself
    /// (it may be disabled, or missing from the pass list).
    static func isActive(_ frame: FrameContext) -> Bool {
        let water = frame.settings.water.enabled && frame.scene.waterSurfaceCount > 0
        let glass = frame.settings.transparents.enabled && !frame.visibility.transparent.isEmpty
        return water || glass
    }

    /// Per-frame flags, published as external entries in the frame resources (never registered): set to
    /// `fw.front` by `execute` when it wrote this frame's outputs, cleared by `writeNeutral` and when idle.
    /// Read only after this pass ran in the frame (WaterPass, TransparentPass, DistantLightsPass.execute).
    static let ranMarker: TextureKey = "fw.ranThisFrame"
    static let mirrorMarker: TextureKey = "fw.mirrorMaskThisFrame"

    /// Whether `fw.front`, `fw.frontDepth`, `fw.reflAccum` and `fw.reflGuide` hold this frame's surfaces.
    static func ranThisFrame(_ frame: FrameContext) -> Bool {
        frame.resources.textureIfPresent(ranMarker) != nil
    }

    /// Whether `mirrorMask` and `fw.mirrorRaw` hold this frame's mask.
    static func wroteMirrorMask(_ frame: FrameContext) -> Bool {
        frame.resources.textureIfPresent(mirrorMarker) != nil
    }

    private static func publish(_ frame: FrameContext, ran: Bool, mirrors: Bool) {
        let r = frame.resources
        r.setExternal(ranMarker, ran ? r.textureIfPresent(frontKey) : nil)
        r.setExternal(mirrorMarker, mirrors ? r.textureIfPresent(.mirrorMask) : nil)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        // The film tier is the quality reference: one ray per 2×2 block keeps near reflections
        // (the room in the glass) sharp. Real-time tiers trace one per 4×4.
        let film = resources.settings.quality == .film
        block = resources.diagnostics.forwardReflectionBlock == 2 || film ? 2 : 4
        try resources.register(Self.frontKey, TextureSpec(.rgba16Float))
        try resources.register(Self.frontDepthKey, TextureSpec(.depth32Float, usage: [.shaderRead], clear: .depth(0)))
        let reduced = TextureSize.render(1 / Float(block))
        try resources.register(Self.rawKey, TextureSpec(.rgba16Float, reduced))
        try resources.register(Self.guideKey, TextureSpec(.rg32Float, reduced))   // linear depth, roughness
        try resources.registerHistory(Self.accumKey, history: Self.accumPrevKey, TextureSpec(.rgba16Float, reduced))
        try resources.registerHistory(Self.countKey, history: Self.countPrevKey, TextureSpec(.r16Float, reduced))
        try resources.register(Self.mirrorRawKey, TextureSpec(.rg16Float))
        try resources.registerHistory(.mirrorMask, history: Self.mirrorHistoryKey, TextureSpec(.rg16Float))
        try WaterRipples.register(resources)
    }

    public func execute(frame: FrameContext) throws {
        guard Self.isActive(frame) else { try writeNeutral(frame: frame); return }
        // Unpublished until everything is written (a throw leaves the outputs marked stale).
        Self.publish(frame, ran: false, mirrors: false)
        if Self.hasWater(frame) { try ripples.update(frame: frame) }
        try drawFront(frame: frame)
        try traceAndAccumulate(frame: frame)
        try writeMirrorMask(frame: frame)
        Self.publish(frame, ran: true, mirrors: Self.hasMirrorMask(frame))
    }

    /// Idle or disabled: the outputs hold an older frame's surfaces, and the pass says so
    /// (`ranThisFrame` and `wroteMirrorMask` are false), so water, glass and the city lights do not
    /// read them; its histories are dropped. The water still needs its ripples.
    public func writeNeutral(frame: FrameContext) throws {
        Self.publish(frame, ran: false, mirrors: false)
        frame.resources.discardHistory(Self.accumKey)
        frame.resources.discardHistory(Self.countKey)
        frame.resources.discardHistory(.mirrorMask)
        if Self.hasWater(frame) { try ripples.update(frame: frame) }
    }

    /// Whether this frame's `mirrorMask` and `fw.mirrorRaw` will be written when the pass runs. A
    /// prediction for work scheduled before the pass (the city lights' mirror cull); readers of the
    /// mask itself use `wroteMirrorMask`.
    static func hasMirrorMask(_ frame: FrameContext) -> Bool {
        isActive(frame) && !frame.visibility.planarMirrors.isEmpty
    }

    /// The chosen mirror planes in their GPU layout (`NFMirrorPlanes`, PlanarMirrors.h).
    static func mirrorPlanes(_ frame: FrameContext) -> PlanarMirrorsGPU {
        var g = PlanarMirrorsGPU()
        let chosen = frame.visibility.planarMirrors.prefix(PlanarMirrors.maxPlanes)
        g.count = SIMD4(UInt32(chosen.count), 0, 0, 0)
        withUnsafeMutableBytes(of: &g.planes) { raw in
            let planes = raw.bindMemory(to: PlanarMirrorGPU.self)
            // The mask stores the slot (1...4), not the scene-wide id: a half float
            // holds small integers exactly, not ids above 2048.
            for (i, s) in chosen.enumerated() {
                planes[i] = PlanarMirrorGPU(plane: s.plane, boundsMin: SIMD4(s.bounds.min, Float(i + 1)),
                                            boundsMax: SIMD4(s.bounds.max, 0))
            }
        }
        return g
    }

    /// The mirror mask (PlanarMirrors.h): this frame's raw mask at the jittered pixels, then the
    /// un-jittered, temporally resolved `mirrorMask` that DistantLightsPass draws the mirrored lights with.
    private func writeMirrorMask(frame: FrameContext) throws {
        let r = frame.resources
        guard Self.hasMirrorMask(frame) else {
            r.discardHistory(.mirrorMask)
            return
        }
        let raw = r.texture(Self.mirrorRawKey)
        let mask = r.texture(.mirrorMask)
        var p = MirrorMaskParams()
        p.maxRoughness = PlanarMirrors.maxRoughness + 0.005
        p.historyWeight = Self.historyWeight
        p.historyValid = r.isHistoryValid(.mirrorMask) && !frame.historyInvalid ? 1 : 0
        let ids = frame.visibility.planarMirrors.prefix(PlanarMirrors.maxPlanes).map(\.id)
        p.previousSlot = Self.slotRemap(previous: previousMirrorIDs, current: ids)
        previousMirrorIDs = ids
        let params = p
        let planes = Self.mirrorPlanes(frame)
        let size = frame.renderSize
        try mirrorRaw.dispatch(frame, width: size.x, height: size.y, label: "mirrorRaw") { enc in
            enc.setTextures([r.texture(Self.frontKey), r.texture(Self.frontDepthKey), r.texture(Self.accumKey),
                             r.texture(Self.guideKey), raw], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
            enc.setValue(planes, index: NFBufferIndex.pass + 1)
        }
        try mirrorResolve.dispatch(frame, width: size.x, height: size.y, label: "mirrorResolve") { enc in
            enc.setTextures([raw, r.texture(Self.frontDepthKey), r.texture(Self.mirrorHistoryKey), mask], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
        }
    }

    /// For each of last frame's slots (1...4), the slot the same plane has this
    /// frame, or 0 when it was not chosen again.
    static func slotRemap(previous: [UInt32], current: [UInt32]) -> SIMD4<UInt32> {
        var out = SIMD4<UInt32>(repeating: 0)
        for (i, id) in previous.prefix(4).enumerated() {
            if let j = current.firstIndex(of: id) { out[i] = UInt32(j + 1) }
        }
        return out
    }

    static func hasWater(_ frame: FrameContext) -> Bool {
        frame.settings.water.enabled && frame.scene.waterSurfaceCount > 0
    }

    /// Step 1: the front-most water or glass surface at each pixel.
    private func drawFront(frame: FrameContext) throws {
        let r = frame.resources
        let frontDepth = r.texture(Self.frontDepthKey)
        let blit = try frame.makeBlitEncoder("copy depth")
        let valid = frame.renderSize
        blit.copy(from: r.texture(.depth), sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: valid.x, height: valid.y, depth: 1),
                  to: frontDepth, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = r.texture(Self.frontKey)
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.colorAttachments[0].storeAction = .store
        rp.depthAttachment.texture = frontDepth
        rp.depthAttachment.loadAction = .load
        rp.depthAttachment.storeAction = .store
        let enc = try frame.makeRenderEncoder(rp, "front")
        enc.setDepthStencilState(depthState)
        frame.bindCommon(enc)
        if frame.settings.water.enabled && frame.scene.waterSurfaceCount > 0 {
            let p = WaterPass.params(frame: frame, reflections: true)
            enc.setVertexValue(p, index: NFBufferIndex.pass)
            enc.setFragmentValue(p, index: NFBufferIndex.pass)
            enc.setCullMode(.none)
            enc.setFragmentTextures([r.texture(WaterRipples.aKey), r.texture(WaterRipples.bKey)], range: 0..<2)
            WaterPass.drawSurfaces(frame: frame, encoder: enc, grid: waterGrid, mesh: waterMesh)
        }
        let items = frame.visibility.transparent
        if frame.settings.transparents.enabled && !items.isEmpty {
            enc.setRenderPipelineState(glass)
            TransparentPass.drawItems(items, encoder: enc, scene: frame.scene)
        }
        enc.endEncoding()
    }

    /// Steps 2 and 3: trace at reduced resolution, then accumulate.
    private func traceAndAccumulate(frame: FrameContext) throws {
        let r = frame.resources
        let raw = r.texture(Self.rawKey)
        let guide = r.texture(Self.guideKey)
        let accum = r.texture(Self.accumKey)

        var p = FWRParams()
        // The centre pixel of each block, every frame: a still view then traces the same
        // rays each frame and settles quickly (a rotating pixel kept the reflection moving).
        p.offset = SIMD2(repeating: UInt32(block / 2))
        p.block = UInt32(block)
        p.frame = UInt32(truncatingIfNeeded: frame.frameIndex)
        p.threshold = Self.threshold
        p.maxDistance = Self.maxDistance
        p.emissiveClamp = Self.emissiveClamp
        p.historyWeight = Self.historyWeight
        let water = frame.settings.water, glassSettings = frame.settings.transparents
        let wantsRT = water.rayTracedReflections || glassSettings.rayTracedReflections
        p.screenSteps = UInt32(max(water.reflectionSteps, glassSettings.reflectionSteps, 0))
        var flags: UInt32 = 0
        if p.screenSteps > 0 && r.isHistoryValid(.sceneColorHistory) && !frame.historyInvalid { flags |= 1 }
        if wantsRT && frame.scene.hasRayTracing && frame.context.capabilities.supportsRayTracing { flags |= 2 }
        if r.isHistoryValid(Self.accumKey) && !frame.historyInvalid { flags |= 4 }
        if frame.settings.gi.enabled && frame.settings.gi.irradianceCache { flags |= 8 }
        let sky = r.textureIfPresent(.skyViewLUT)
        if sky != nil { flags |= 16 }
        let lighting = r.bufferIfPresent(.lightingResources)
        if lighting != nil { flags |= 32 }
        let fogVolume = r.textureIfPresent(.fogVolume)
        if fogVolume != nil { flags |= 64 }
        p.flags = flags & ~frame.diagnostics.forwardReflectionDisabledFlags
        let params = p

        let panorama = r.texture(.distantLightsPanorama)
        let reduced = r.validSize(Self.rawKey)
        try trace.dispatch(frame, width: reduced.x, height: reduced.y, label: "trace") { enc in
            enc.setTextures([r.texture(Self.frontKey), r.texture(Self.frontDepthKey), r.texture(.linearDepthPyramid),
                             r.texture(.gbufferNormal), r.texture(.gbufferEmissive), r.texture(.velocity),
                             r.texture(.sceneColorHistory)], startingAt: 0)
            if let fogVolume { enc.setTexture(fogVolume, index: 7) }
            enc.setTextures([sky ?? panorama, panorama, r.texture(.sceneColor), raw, guide], startingAt: 8)
            enc.setValue(params, index: NFBufferIndex.pass)
            enc.setBuffer(r.buffer(.rtCacheProbes), offset: 0, index: NFBufferIndex.pass + 1)
            enc.setBuffer(r.buffer(.rtCacheParams), offset: 0, index: NFBufferIndex.pass + 2)
            enc.setBuffer(r.buffer(.rtCacheVisibility), offset: 0, index: NFBufferIndex.pass + 3)
            enc.setBuffer(lighting ?? r.buffer(.rtCacheParams), offset: 0, index: NFBufferIndex.pass + 4)
            enc.setBuffer(frame.buffer(.exposure), offset: 0, index: NFBufferIndex.pass + 5)
        }
        try temporal.dispatch(frame, width: reduced.x, height: reduced.y, label: "temporal") { enc in
            enc.setTextures([raw, guide, r.texture(Self.accumPrevKey), accum, r.texture(Self.frontDepthKey),
                             r.texture(Self.countPrevKey), r.texture(Self.countKey)], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
        }
    }
}

/// Parameters of ForwardReflections.metal (`FWRParams`).
struct FWRParams {
    var offset = SIMD2<UInt32>()
    var flags: UInt32 = 0
    var frame: UInt32 = 0
    var threshold: Float = 0
    var maxDistance: Float = 0
    var emissiveClamp: Float = 0
    var historyWeight: Float = 0
    var screenSteps: UInt32 = 0
    var block: UInt32 = 2
}

/// Parameters of MirrorMask.metal (`MirrorMaskParams`).
struct MirrorMaskParams {
    var maxRoughness: Float = 0
    var historyWeight: Float = 0
    var historyValid: UInt32 = 0
    var pad: UInt32 = 0
    var previousSlot = SIMD4<UInt32>(repeating: 0)
}

/// `NFMirrorPlane` in PlanarMirrors.h (48 bytes).
struct PlanarMirrorGPU {
    var plane = SIMD4<Float>()
    var boundsMin = SIMD4<Float>()
    var boundsMax = SIMD4<Float>()
}

/// `NFMirrorPlanes` in PlanarMirrors.h (16 + 4 × 48 = 208 bytes).
struct PlanarMirrorsGPU {
    var count = SIMD4<UInt32>()
    var planes = (PlanarMirrorGPU(), PlanarMirrorGPU(), PlanarMirrorGPU(), PlanarMirrorGPU())
}
