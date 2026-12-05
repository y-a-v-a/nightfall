import Metal
import simd

extension BufferKey {
    /// RTCacheProbe × RTConstants.probesPerCascade × cascades. Written by DiffuseGIPass
    /// (IrradianceCache), read by GI and reflection rays. See IrradianceCache.h.
    static let rtCacheProbes: BufferKey = "rt.cacheProbes"
    /// RTCacheParams, one copy per frame in flight. `info.x` is 0 while the cache is empty or off.
    static let rtCacheParams: BufferKey = "rt.cacheParams"
    /// half2 (mean distance, mean squared distance) × 8×8 octahedral texels per probe.
    static let rtCacheVisibility: BufferKey = "rt.cacheVisibility"
    /// Staging for one update dispatch (IrradianceCache.metal): RTCacheProbe,
    /// distance-map texels and target probe index per updated probe.
    static let rtCacheStagedProbes: BufferKey = "rt.cacheStagedProbes"
    static let rtCacheStagedVisibility: BufferKey = "rt.cacheStagedVisibility"
    static let rtCacheStagedTarget: BufferKey = "rt.cacheStagedTarget"
}

extension SceneGPU {
    /// Whether any material is glass (alpha blended): rays must then look through it.
    var hasGlass: Bool { materials.contains { $0.alphaMode == 2 } }
}

/// World-space irradiance cache: a camera-centred clipmap of L1 SH probes
/// (3 cascades of 32³, spacing 0.5 / 1.5 / 4.5 m) with an 8×8 octahedral
/// distance map per probe against leaks, updated by tracing 32 rays per probe
/// for a rotating subset of probes each frame. Owned and updated by
/// DiffuseGIPass; ReflectionPass reads it through the frame resources.
final class IrradianceCache {
    /// Probe spacing of cascade 0 (m); each further cascade is 3× coarser.
    static let baseSpacing: Float = 0.5
    /// Each probe of cascade c is updated every `periods[c]` frames.
    static let periods: [UInt32] = [64, 128, 256]
    /// Frames after a reset in which every probe is updated. Each pass adds one
    /// more light bounce (probe rays read the cache), so a few full passes give
    /// near-converged multi-bounce light right away.
    static let coldStartFrames = 6
    /// Blend weight of the old value during the cold start (mostly replace).
    static let coldStartHysteresis: Float = 0.3
    static let hysteresis: Float = 0.98
    /// When a light changes (switched, dimmed, moved, recoloured, or the moon),
    /// the cache runs this many frames with short periods and little hysteresis,
    /// so the change's multi-bounce light arrives within about ten frames.
    static let boostFrames = 10
    static let boostPeriods: [UInt32] = [4, 8, 16]
    static let boostHysteresis: Float = 0.4

    /// Most probe updates in one update dispatch (the size of the staging
    /// buffers). A frame with more (the cold start updates every probe) is
    /// split into several update + commit pairs.
    static let maxProbesPerDispatch = 16384

    private let updateKernel: ComputeKernel?
    private let commitKernel: ComputeKernel?
    private var framesUpdated = 0
    private var lightSignature: [Float] = []
    /// Signature when the last change was detected (`settings.gi.ignoreLightFlicker`).
    private var referenceSignature: [Float] = []
    private var boostLeft = 0
    /// Counts detected lighting changes (mod 256, `RT_CACHE_EPOCH_MASK`):
    /// far-from-surfaces probes idle only once updated in the current epoch.
    private(set) var lightEpoch: UInt32 = 0
    /// True for `boostFrames` frames after a light changed (the GI temporal
    /// filter shortens its history over the same frames).
    var lightsChanging: Bool { boostLeft > 0 }
    private var sceneUpload: UInt64 = 0
    private weak var probeBuffer: MTLBuffer?

    init(context: RenderContext) throws {
        let rt = context.capabilities.supportsRayTracing
        var update = rt ? try ComputeKernel(context, file: "IrradianceCache.metal", function: "rt_cache_update") : nil
        if let pipeline = update?.pipeline, !Self.fitsSIMDGroups(pipeline) {
            // The cache would read other probes' rays: run without it (GI
            // falls back to the ambient for further bounces) rather than wrong.
            context.log?("Irradiance cache off: rt_cache_update needs SIMD groups of \(RTConstants.cacheRays) threads "
                         + "(threadExecutionWidth \(pipeline.threadExecutionWidth), "
                         + "maxTotalThreadsPerThreadgroup \(pipeline.maxTotalThreadsPerThreadgroup))")
            update = nil
        }
        updateKernel = update
        commitKernel = update != nil ? try ComputeKernel(context, file: "IrradianceCache.metal", function: "rt_cache_commit") : nil
    }

    /// rt_cache_update gives each probe one SIMD group: thread tid works on
    /// probe tid / RT_CACHE_RAYS and the group reduces its rays with simd_sum.
    /// That holds only when a SIMD group is exactly RT_CACHE_RAYS threads and
    /// the 1D threadgroup (`MTLComputeCommandEncoder.dispatch`: up to 64
    /// threads) is a whole number of them.
    static func fitsSIMDGroups(_ pipeline: MTLComputePipelineState) -> Bool {
        let threadgroup = min(64, pipeline.maxTotalThreadsPerThreadgroup)
        return pipeline.threadExecutionWidth == RTConstants.cacheRays && threadgroup % RTConstants.cacheRays == 0
    }

    static func register(_ resources: FrameResources) throws {
        let length = MemoryLayout<RTCacheProbe>.stride * RTConstants.probesPerCascade * RTConstants.cacheCascades
        try resources.register(.rtCacheProbes, BufferSpec(length: length, storage: .shared))
        try resources.register(.rtCacheParams, BufferSpec(length: MemoryLayout<RTCacheParams>.stride, perFrame: true))
        let visibility = 4 * RTConstants.cacheVisibilityTexels * RTConstants.probesPerCascade * RTConstants.cacheCascades
        try resources.register(.rtCacheVisibility, BufferSpec(length: visibility, storage: .shared))
        let n = maxProbesPerDispatch
        try resources.register(.rtCacheStagedProbes, BufferSpec(length: MemoryLayout<RTCacheProbe>.stride * n, storage: .private))
        try resources.register(.rtCacheStagedVisibility, BufferSpec(length: 4 * RTConstants.cacheVisibilityTexels * n, storage: .private))
        try resources.register(.rtCacheStagedTarget, BufferSpec(length: 4 * n, storage: .private))
    }

    static func spacing(cascade: Int) -> Float { baseSpacing * pow(3, Float(cascade)) }

    /// Writes this frame's parameters (with `info.x = 0`), for when the cache is off.
    static func writeDisabled(_ resources: FrameResources) {
        guard let buffer = resources.bufferIfPresent(.rtCacheParams) else { return }
        var p = RTCacheParams()
        p.spacing = SIMD4(spacing(cascade: 0), spacing(cascade: 1), spacing(cascade: 2), 0)
        buffer.contents().storeBytes(of: p, as: RTCacheParams.self)
    }

    /// Scrolls the clipmap to the camera and updates this frame's probes.
    /// Returns true when the cache holds data that rays may read.
    func update(frame: FrameContext, enabled: Bool) throws -> Bool {
        let r = frame.resources
        guard enabled, let kernel = updateKernel, let commit = commitKernel, frame.scene.hasRayTracing,
              let probes = r.bufferIfPresent(.rtCacheProbes), let paramsBuffer = r.bufferIfPresent(.rtCacheParams),
              let visibility = r.bufferIfPresent(.rtCacheVisibility),
              let stagedProbes = r.bufferIfPresent(.rtCacheStagedProbes),
              let stagedVisibility = r.bufferIfPresent(.rtCacheStagedVisibility),
              let stagedTarget = r.bufferIfPresent(.rtCacheStagedTarget) else {
            framesUpdated = 0
            Self.writeDisabled(r)
            return false
        }
        // A new scene upload or a reallocated buffer: start from empty probes.
        if frame.scene.uploadID != sceneUpload || probes !== probeBuffer {
            let blit = try frame.makeBlitEncoder("clearCache")
            blit.fill(buffer: probes, range: 0..<probes.length, value: 0)
            blit.endEncoding()
            sceneUpload = frame.scene.uploadID
            probeBuffer = probes
            framesUpdated = 0
        }

        // Centre each cascade a quarter of its extent ahead of the camera (horizontally):
        // most rays land in front of it.
        let cam = SIMD3<Float>(frame.uniforms.cameraPosition.x, frame.uniforms.cameraPosition.y, frame.uniforms.cameraPosition.z)
        let fwd4 = frame.uniforms.invView * SIMD4<Float>(0, 0, -1, 0)
        var ahead = SIMD3<Float>(fwd4.x, 0, fwd4.z)
        ahead = simd_length(ahead) > 1e-3 ? simd_normalize(ahead) : .zero
        var p = RTCacheParams()
        var bases: [SIMD4<Int32>] = []
        for c in 0..<RTConstants.cacheCascades {
            let s = Self.spacing(cascade: c)
            let centre = cam + ahead * (s * Float(RTConstants.cacheResolution) * 0.25)
            let g = centre / s
            let half = Int32(RTConstants.cacheResolution / 2)
            bases.append(SIMD4(Int32(g.x.rounded(.down)) - half, Int32(g.y.rounded(.down)) - half, Int32(g.z.rounded(.down)) - half, 0))
        }
        p.base0 = bases[0]; p.base1 = bases[1]; p.base2 = bases[2]
        p.spacing = SIMD4(Self.spacing(cascade: 0), Self.spacing(cascade: 1), Self.spacing(cascade: 2), 0)
        let hasSky = r.textureIfPresent(.skyViewLUT) != nil
        // Lookups skip empty probes, so the cache can be marked usable from the first update.
        let lighting = r.bufferIfPresent(.lightingResources)
        p.info = SIMD4(1, UInt32(truncatingIfNeeded: frame.frameIndex), 0,
                       (hasSky ? 1 : 0) | (frame.scene.hasGlass ? 2 : 0) | (lighting != nil ? 4 : 0))
        let coldStart = framesUpdated < Self.coldStartFrames
        let signature = Self.lightSignature(frame.sceneModel)
        if frame.settings.gi.ignoreLightFlicker {
            // Compare with the lights as they were at the last detected change,
            // with a wide tolerance on brightness: a fire that flickers by
            // +-20 % around a steady mean is not a lighting change, and treating
            // it as one kept the cache in its expensive fast-update mode (and the
            // GI history at 6 frames) on every frame.
            if coldStart || referenceSignature.isEmpty {
                referenceSignature = signature
            } else if Self.differs(signature, referenceSignature, relative: Self.flickerTolerance) {
                boostLeft = Self.boostFrames
                lightEpoch = (lightEpoch + 1) & 0xFF
                referenceSignature = signature
            }
        } else if !coldStart && Self.differs(signature, lightSignature) {
            boostLeft = Self.boostFrames
            lightEpoch = (lightEpoch + 1) & 0xFF
        }
        lightSignature = signature
        let boost = !coldStart && boostLeft > 0
        if boostLeft > 0 { boostLeft -= 1 }
        let blend = coldStart ? Self.coldStartHysteresis : (boost ? Self.boostHysteresis : Self.hysteresis)
        p.tuning = SIMD4(blend, 0.25, 0.1, 400)

        // Cold start: update every probe; afterwards a rotating subset.
        var u = RTCacheUpdate()
        var first: UInt32 = 0
        for c in 0..<RTConstants.cacheCascades {
            let period = coldStart ? 1 : (boost ? Self.boostPeriods[c] : Self.periods[c])
            let count = UInt32(RTConstants.probesPerCascade) / period
            u.period[c] = period
            u.phase[c] = UInt32(frame.frameIndex % Int(period))
            u.count[c] = count
            u.firstGroup[c] = first
            first += count
        }
        // Far probes never idle while the light settles (IrradianceCache.metal).
        u.count.w = lightEpoch | (coldStart || boost ? Self.noIdleFlag : 0)
        p.info.z = first
        paramsBuffer.contents().storeBytes(of: p, as: RTCacheParams.self)

        let sky = r.textureIfPresent(.skyViewLUT) ?? r.texture(.debug)
        // Update (reads the cache, writes staging), then commit (staging into the
        // cache), in chunks of at most maxProbesPerDispatch probes. Separate
        // encoders: Metal orders them, so each update sees the previous commit.
        var offset: UInt32 = 0
        while offset < first {
            let groups = min(first - offset, UInt32(Self.maxProbesPerDispatch))
            try kernel.dispatch(frame, width: Int(groups) * RTConstants.cacheRays, label: "updateCache") { enc in
                enc.setBuffer(probes, offset: 0, index: NFBufferIndex.pass)
                enc.setBuffer(paramsBuffer, offset: 0, index: NFBufferIndex.pass + 1)
                enc.setValue(u, index: NFBufferIndex.pass + 2)
                enc.setBuffer(visibility, offset: 0, index: NFBufferIndex.pass + 3)
                enc.setBuffer(lighting ?? paramsBuffer, offset: 0, index: NFBufferIndex.pass + 4)
                enc.setBuffer(stagedProbes, offset: 0, index: NFBufferIndex.pass + 5)
                enc.setBuffer(stagedVisibility, offset: 0, index: NFBufferIndex.pass + 6)
                enc.setBuffer(stagedTarget, offset: 0, index: NFBufferIndex.pass + 7)
                enc.setValue(offset, index: NFBufferIndex.pass + 8)
                enc.setTexture(sky, index: 0)
            }
            try commit.dispatch(frame, width: Int(groups) * RTConstants.cacheVisibilityTexels, label: "commitCache") { enc in
                enc.setBuffer(probes, offset: 0, index: NFBufferIndex.pass)
                enc.setBuffer(visibility, offset: 0, index: NFBufferIndex.pass + 3)
                enc.setBuffer(stagedProbes, offset: 0, index: NFBufferIndex.pass + 5)
                enc.setBuffer(stagedVisibility, offset: 0, index: NFBufferIndex.pass + 6)
                enc.setBuffer(stagedTarget, offset: 0, index: NFBufferIndex.pass + 7)
                enc.setValue(groups, index: NFBufferIndex.pass + 8)
            }
            offset += groups
        }
        framesUpdated += 1
        return true
    }

    /// A few numbers per light that change when its light output changes.
    static func lightSignature(_ scene: Scene) -> [Float] {
        var v: [Float] = []
        v.reserveCapacity(scene.areaLights.count * 6 + 8)
        for l in scene.areaLights {
            let c = l.color * l.luminance
            v += [c.x, c.y, c.z, l.transform.columns.3.x, l.transform.columns.3.y, l.transform.columns.3.z]
        }
        let m = scene.environment.moon
        v += [m.illuminance, m.direction.x, m.direction.y, m.direction.z]
        let sun = scene.environment.sunDirection
        v += [scene.environment.sunIlluminance, sun.x, sun.y, sun.z]
        v += [scene.environment.ambient.x, scene.environment.ambient.y, scene.environment.ambient.z]
        return v
    }

    /// True when the light count changed or any value moved by more than 2 %
    /// (or by more than 1 cm for small values such as positions near 0).
    static func differs(_ a: [Float], _ b: [Float], relative: Float = 0.02) -> Bool {
        guard a.count == b.count else { return !b.isEmpty }
        for (x, y) in zip(a, b) where abs(x - y) > max(relative * max(abs(x), abs(y)), 0.01) { return true }
        return false
    }

    /// `RT_CACHE_NO_IDLE` in `RTCacheUpdate.count.w`.
    static let noIdleFlag: UInt32 = 0x100

    /// Relative change of a light value that counts as a lighting change when
    /// `settings.gi.ignoreLightFlicker` is on (positions still move by 1 cm).
    static let flickerTolerance: Float = 0.35
}
