import Metal
import simd

/// Stage 5 of the article: froxel fog plus a far raymarch (RDR2's system).
///
/// Near the camera, a camera-aligned froxel grid (`settings.volumetrics.froxelGrid`,
/// default 160×88×64, exponential slices to `froxelRange` = 160 m, layout in
/// Fog.h). Each froxel evaluates, at a jittered position, the height fog,
/// marine layer and 3D noise density, and the light scattered from the moon
/// (cascade shadow visibility), from every volumetric local light in its
/// cluster (shadow-map visibility, through the adapter in FogLights.h, which
/// reads DeferredLightingPass's `lightingResources` argument buffer), from
/// the city below (the emission pyramid also used by the sky glow) and from
/// the sky. It is blended with last frame's grid, reprojected, then integrated
/// front to back into `fogVolume`.
///
/// Beyond the grid, a half-resolution raymarch to the surface (or
/// `Environment.fog.maxDistance` for sky) accumulates the fog, the marine
/// layer and, for geometry, the air (aerial perspective), with local lights at
/// distance coming from the city emission map. It is temporally filtered with
/// a neighbourhood clamp and upsampled depth-aware in the composite.
///
/// The composite applies, per pixel: the clouds (upsampled depth-aware from
/// CloudPass's quarter-resolution `cloudLayer`), then near fog and far fog,
/// to every pixel, sky included.
///
/// Inputs:  depth, environment, cloudLayer(Depth), skyViewLUT, cityLightPyramid,
///          lightingResources (cluster lists, shadow maps).
/// Outputs: fogVolume, fogFarScatter, fogFarTransmittance, sceneColor (fogged),
///          debug (view `fog`: left half in-scattering, right half transmittance).
public final class VolumetricFogPass: RenderPass {
    public let name = "VolumetricFog"
    public var isEnabled = true

    private let ambientKernel: ComputeKernel
    private let injectKernel: ComputeKernel
    private let integrateKernel: ComputeKernel
    private let farMarchKernel: ComputeKernel
    private let farTemporalKernel: ComputeKernel
    private let compositeKernel: ComputeKernel
    private let clearKernel: ComputeKernel
    private let noise: AtmosphereNoise

    // Bound when `lightingResources` is not registered (a custom pass list
    // without DeferredLightingPass); the inject kernel then skips local lights
    // and moon shadows.
    private let dummyBuffer: MTLBuffer
    private let ambientBuffer: MTLBuffer

    private var farNeutral = false
    /// fogVolume holds (0,0,0,1) (cleared by writeNeutral, nothing integrated since).
    private var volumeNeutral = false

    private static let inject: TextureKey = "fog.inject"
    private static let injectHistory: TextureKey = "fog.injectHistory"
    private static let farRawScatter: TextureKey = "fog.farRawScatter"
    private static let farRawTransmittance: TextureKey = "fog.farRawTransmittance"
    private static let farScatterHistory: TextureKey = "fog.farScatterHistory"
    private static let farTransmittanceHistory: TextureKey = "fog.farTransmittanceHistory"

    /// Mirrors FogPassParams in VolumetricFog.metal.
    struct PassParams {
        var grid: SIMD4<UInt32>
        var jitter: SIMD4<Float>
        var sizes: SIMD4<Float>
        var far: SIMD4<Float>
    }

    struct Flags: OptionSet {
        let rawValue: UInt32
        static let historyValid = Flags(rawValue: 1 << 0)
        static let rayTracedShadows = Flags(rawValue: 1 << 1)
        static let farEnabled = Flags(rawValue: 1 << 2)
        static let farHistoryValid = Flags(rawValue: 1 << 3)
        static let debug = Flags(rawValue: 1 << 4)
        static let clouds = Flags(rawValue: 1 << 5)
        static let lighting = Flags(rawValue: 1 << 6)
        static let halfRate = Flags(rawValue: 1 << 7)
    }

    public init(context: RenderContext) throws {
        let file = "VolumetricFog.metal"
        ambientKernel = try ComputeKernel(context, file: file, function: "fog_ambient")
        injectKernel = try ComputeKernel(context, file: file, function: "fog_inject")
        integrateKernel = try ComputeKernel(context, file: file, function: "fog_integrate")
        farMarchKernel = try ComputeKernel(context, file: file, function: "fog_far_march")
        farTemporalKernel = try ComputeKernel(context, file: file, function: "fog_far_temporal")
        compositeKernel = try ComputeKernel(context, file: file, function: "fog_composite")
        clearKernel = try ComputeKernel(context, file: file, function: "fog_volume_clear")
        noise = try AtmosphereNoise.shared(context)

        dummyBuffer = try context.makeBuffer(length: 256, label: "fog.dummyLighting")
        ambientBuffer = try context.makeBuffer(length: 48, label: "fog.ambient", options: .storageModePrivate)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let g = resources.settings.volumetrics.froxelGrid
        let grid = TextureSpec(.rgba16Float, .fixed(width: g.x, height: g.y), kind: .texture3D(depth: g.z), clear: .color(0, 0, 0, 1))
        try resources.register(.fogVolume, grid)
        try resources.registerHistory(Self.inject, history: Self.injectHistory,
                                      TextureSpec(.rgba16Float, .fixed(width: g.x, height: g.y), kind: .texture3D(depth: g.z)))
        let half = TextureSize.render(0.5)
        try resources.register(Self.farRawScatter, TextureSpec(.rgba16Float, half))
        try resources.register(Self.farRawTransmittance, TextureSpec(.rgba16Float, half, clear: .one))
        try resources.registerHistory(.fogFarScatter, history: Self.farScatterHistory, TextureSpec(.rgba16Float, half))
        try resources.registerHistory(.fogFarTransmittance, history: Self.farTransmittanceHistory, TextureSpec(.rgba16Float, half, clear: .one))
        farNeutral = false
        volumeNeutral = false
    }

    private func passParams(_ frame: FrameContext, flags: Flags) -> PassParams {
        let g = frame.settings.volumetrics.froxelGrid
        let v = frame.settings.volumetrics
        let half = frame.validSize(.fogFarScatter)   // valid region of the half-size textures
        let n = frame.frameIndex
        let r2 = SIMD2<Float>(0.7548776662 * Float(n % 4096), 0.5698402910 * Float(n % 4096))
        let jitter = SIMD4<Float>(r2.x - r2.x.rounded(.down), r2.y - r2.y.rounded(.down),
                                  (Float(n % 4096) * 0.618034).truncatingRemainder(dividingBy: 1),
                                  simd_clamp(v.temporalBlend, 0, 0.98))
        return PassParams(grid: SIMD4(UInt32(g.x), UInt32(g.y), UInt32(g.z), flags.rawValue),
                          jitter: jitter,
                          sizes: SIMD4(Float(half.x), Float(half.y), Float(frame.renderSize.x), Float(frame.renderSize.y)),
                          far: SIMD4(Float(max(4, v.farSteps)), 0.85, v.froxelRange,
                                     Float(CloudPass.traceScale(frame.settings))))
    }

    /// The lighting argument buffer DeferredLightingPass fills every frame
    /// (cluster lists and shadow maps, LightingResources.h).
    private func bindLightResources(_ enc: MTLComputeCommandEncoder, _ frame: FrameContext) {
        enc.setBuffer(ambientBuffer, offset: 0, index: NFBufferIndex.pass + 2)
        enc.setBuffer(frame.resources.bufferIfPresent(.lightingResources) ?? dummyBuffer, offset: 0, index: NFBufferIndex.pass + 3)
    }

    public func execute(frame: FrameContext) throws {
        // Nothing in the air (an airless world, or fog and air both switched off): no froxels,
        // no far march, and the composite runs only if there are clouds to blend.
        guard frame.settings.volumetrics.enabled, !frame.sceneModel.environment.hasNoParticipatingMedium else {
            try writeNeutral(frame: frame)
            return
        }
        let atmo = AtmosphereModel.params(frame: frame)
        let v = frame.settings.volumetrics
        var flags: Flags = []
        if !frame.historyInvalid && frame.resources.isHistoryValid(Self.inject) { flags.insert(.historyValid) }
        if v.rayTracedShadowFallback { flags.insert(.rayTracedShadows) }
        if v.halfRateLighting { flags.insert(.halfRate) }
        if frame.resources.bufferIfPresent(.lightingResources) != nil { flags.insert(.lighting) }
        if v.farRaymarch { flags.insert(.farEnabled) }
        if !frame.historyInvalid && frame.resources.isHistoryValid(.fogFarScatter) { flags.insert(.farHistoryValid) }
        if frame.debugView == .fog { flags.insert(.debug) }
        let params = passParams(frame, flags: flags)
        let g = v.froxelGrid

        try ambientKernel.dispatch(frame, width: 1, label: "ambient") { enc in
            enc.setTextures([frame.texture(.skyViewLUT), frame.texture(.cityLightPyramid)], startingAt: 0)
            enc.setAtmosphere(atmo)
            enc.setBuffer(ambientBuffer, offset: 0, index: NFBufferIndex.pass + 1)
        }
        try injectKernel.dispatch(frame, width: g.x, height: g.y, depth: g.z, label: "inject") { enc in
            enc.setTextures([frame.texture(Self.inject), frame.texture(Self.injectHistory), noise.base,
                             frame.texture(.cityLightPyramid)], startingAt: 0)
            bindLightResources(enc, frame)
            enc.setAtmosphere(atmo)
            enc.setValue(params, index: NFBufferIndex.pass + 1)
        }
        volumeNeutral = false
        try integrateKernel.dispatch(frame, width: g.x, height: g.y, label: "integrate") { enc in
            enc.setTextures([frame.texture(Self.inject), frame.texture(.fogVolume)], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass + 1)
        }

        if v.farRaymarch {
            farNeutral = false
            let raw = frame.texture(Self.farRawScatter)
            try farMarchKernel.dispatch(frame, width: Int(params.sizes.x), height: Int(params.sizes.y), label: "farMarch") { enc in
                enc.setTextures([frame.texture(.depth), frame.texture(.cityLightPyramid), raw,
                                 frame.texture(Self.farRawTransmittance)], startingAt: 0)
                enc.setAtmosphere(atmo)
                enc.setValue(params, index: NFBufferIndex.pass + 1)
                enc.setBuffer(ambientBuffer, offset: 0, index: NFBufferIndex.pass + 2)
            }
            try farTemporalKernel.dispatch(frame, width: Int(params.sizes.x), height: Int(params.sizes.y), label: "farTemporal") { enc in
                enc.setTextures([raw, frame.texture(Self.farRawTransmittance),
                                 frame.texture(Self.farScatterHistory), frame.texture(Self.farTransmittanceHistory),
                                 frame.texture(.fogFarScatter), frame.texture(.fogFarTransmittance)], startingAt: 0)
                enc.setValue(params, index: NFBufferIndex.pass + 1)
            }
        } else {
            try clearFar(frame)
        }
        try composite(frame, params: params)
    }

    private func composite(_ frame: FrameContext, params: PassParams) throws {
        var params = params
        let clouds = frame.resources.textureIfPresent(.cloudLayer)
        let cloudDepth = frame.resources.textureIfPresent(.cloudLayerDepth)
        if clouds != nil && cloudDepth != nil && CloudPass.isActive(frame) { params.grid.w |= Flags.clouds.rawValue }
        let color = frame.texture(.sceneColor)
        try compositeKernel.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "composite") { enc in
            enc.setTextures([frame.texture(.depth), frame.texture(.fogVolume), frame.texture(.fogFarScatter),
                             frame.texture(.fogFarTransmittance),
                             clouds ?? color,
                             color, frame.texture(.debug), cloudDepth ?? color], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass + 1)
        }
    }

    /// Far fog = none (scatter 0, transmittance 1), written once.
    private func clearFar(_ frame: FrameContext) throws {
        guard !farNeutral else { return }
        for (key, value) in [(TextureKey.fogFarScatter, 0.0), (.fogFarTransmittance, 1.0),
                             (Self.farScatterHistory, 0.0), (Self.farTransmittanceHistory, 1.0)] {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = frame.texture(key)
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].storeAction = .store
            rp.colorAttachments[0].clearColor = MTLClearColor(red: value, green: value, blue: value, alpha: value)
            try frame.makeRenderEncoder(rp, "clearFar").endEncoding()
        }
        farNeutral = true
    }

    /// No fog: fogVolume = (0,0,0,1), far fog neutral. The composite still
    /// runs so clouds in front of opaque surfaces are applied.
    public func writeNeutral(frame: FrameContext) throws {
        for key in [Self.inject, .fogFarScatter, .fogFarTransmittance] { frame.resources.discardHistory(key) }
        // The froxel volume (1.8 M cells by default) is cleared once, then left alone while the fog stays off.
        if !volumeNeutral {
            let volume = frame.texture(.fogVolume)
            try clearKernel.dispatch(frame, width: volume.width, height: volume.height, depth: volume.depth, label: "clear") { enc in
                enc.setTexture(volume, index: 0)
            }
            volumeNeutral = true
        }
        try clearFar(frame)
        var flags: Flags = []
        if frame.debugView == .fog { flags.insert(.debug) }
        // With neutral fog and no cloud layer to blend the composite would copy every pixel
        // onto itself: skip it (a full-screen pass saved in vacuum).
        guard CloudPass.isActive(frame) || frame.debugView == .fog else { return }
        try composite(frame, params: passParams(frame, flags: flags))
    }
}
