import Metal
import simd

/// Stage 5 of the article: volumetric clouds.
///
/// Procedural clouds from GPU-generated Perlin-Worley and Worley noise
/// (`AtmosphereNoise`), raymarched at quarter resolution
/// (render/4 per axis, jittered and temporally accumulated) on a curved planet. Lit by the moon (and sun) from
/// above with a light march, a dual-lobe phase function, multiple-scattering
/// octaves and a powder term; by the city from below through the same
/// emission pyramid that drives the sky glow and the haze; and by the sky.
/// Temporally reprojected with the cloud's own distance and clamped to the
/// current neighbourhood, then upsampled depth-aware to render size.
///
/// Coverage, altitude, thickness, density, type and feature size come from
/// `Environment.clouds`; wind from `Environment.wind`. With zero coverage (or
/// `settings.clouds.enabled` off) the pass costs nothing after one clear.
///
/// Inputs:  environment, depth, skyViewLUT, cityLightPyramid.
/// Outputs: cloudLayer, cloudLayerDepth (trace resolution). VolumetricFogPass
///          upsamples them depth-aware and composites the clouds under the fog.
public final class CloudPass: RenderPass {
    public let name = "Cloud"
    public var isEnabled = true

    private let traceKernel: ComputeKernel
    private let temporalKernel: ComputeKernel
    private let noise: AtmosphereNoise
    /// cloudLayer holds (0,0,0,1) and nothing needs to be written.
    private var neutralWritten = false

    private static let trace: TextureKey = "cloud.trace"
    private static let historyPrev: TextureKey = "cloud.layerHistory"

    struct TraceParams {
        var sizes: SIMD4<Float>
        var maxSteps: UInt32
        var lightSteps: UInt32
        var temporalBlend: Float
        var traceScale: UInt32
    }

    public init(context: RenderContext) throws {
        traceKernel = try ComputeKernel(context, file: "Cloud.metal", function: "cloud_trace")
        temporalKernel = try ComputeKernel(context, file: "Cloud.metal", function: "cloud_temporal")
        noise = try AtmosphereNoise.shared(context)
    }

    /// Render pixels per trace pixel along each axis: a quarter of the
    /// resolution (1/16 of the pixels) by default, half otherwise.
    static func traceScale(_ settings: RenderSettings) -> Int { settings.clouds.quarterResolution ? 4 : 2 }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let scale = 1 / Float(Self.traceScale(resources.settings))
        try resources.register(Self.trace, TextureSpec(.rgba16Float, .render(scale), clear: .color(0, 0, 0, 1)))
        try resources.register(.cloudLayerDepth, TextureSpec(.rg32Float, .render(scale)))
        try resources.registerHistory(.cloudLayer, history: Self.historyPrev,
                                      TextureSpec(.rgba16Float, .render(scale), clear: .color(0, 0, 0, 1)))
        neutralWritten = false
    }

    /// Whether clouds are drawn this frame. VolumetricFogPass skips the cloud
    /// composite when they are not.
    static func isActive(_ frame: FrameContext) -> Bool {
        let c = frame.sceneModel.environment.clouds
        return frame.settings.clouds.enabled && c.coverage > 0 && c.density > 0 && c.thickness > 0
    }

    public func execute(frame: FrameContext) throws {
        guard Self.isActive(frame) else {
            try writeNeutral(frame: frame)
            return
        }
        neutralWritten = false
        let params = AtmosphereModel.params(frame: frame)
        let scale = Self.traceScale(frame.settings)
        let trace = frame.texture(Self.trace)
        let s = frame.settings.clouds
        let valid = frame.validSize(Self.trace)
        var tp = TraceParams(sizes: SIMD4(Float(valid.x), Float(valid.y), Float(frame.renderSize.x), Float(frame.renderSize.y)),
                             // Cloud.metal clamps the step count to [12, maxSteps]: maxSteps must not be below 12.
                             maxSteps: UInt32(max(12, s.maxSteps)), lightSteps: UInt32(max(1, s.lightSteps)),
                             temporalBlend: simd_clamp(s.temporalBlend, 0, 0.98), traceScale: UInt32(scale))
        try traceKernel.dispatch(frame, width: valid.x, height: valid.y, label: "trace") { enc in
            enc.setTextures([frame.texture(.depth), noise.base, noise.detail, noise.weather, frame.texture(.skyViewLUT),
                             frame.texture(.cityLightPyramid), trace, frame.texture(.cloudLayerDepth)], startingAt: 0)
            enc.setAtmosphere(params)
            enc.setValue(tp, index: NFBufferIndex.pass + 1)
        }
        let historyValid: UInt32 = frame.historyInvalid || !frame.resources.isHistoryValid(.cloudLayer) ? 0 : 1
        if historyValid == 0 { tp.temporalBlend = 0 }
        let resolved = frame.texture(.cloudLayer)
        try temporalKernel.dispatch(frame, width: valid.x, height: valid.y, label: "temporal") { enc in
            enc.setTextures([trace, frame.texture(.cloudLayerDepth), frame.texture(Self.historyPrev), resolved], startingAt: 0)
            enc.setValue(tp, index: NFBufferIndex.pass + 1)
            enc.setValue(historyValid, index: NFBufferIndex.pass + 2)
        }
    }

    /// No clouds: cloudLayer (both halves of the history pair) = (0,0,0,1),
    /// cloudLayerDepth = 0. Cleared once and then left alone.
    public func writeNeutral(frame: FrameContext) throws {
        frame.resources.discardHistory(.cloudLayer)
        guard !neutralWritten else { return }
        let targets: [(MTLTexture, Double)] = [(frame.texture(.cloudLayer), 1), (frame.texture(Self.historyPrev), 1),
                                               (frame.texture(.cloudLayerDepth), 0)]
        for (texture, alpha) in targets {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = texture
            rp.colorAttachments[0].loadAction = .clear
            rp.colorAttachments[0].storeAction = .store
            rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: alpha)
            try frame.makeRenderEncoder(rp, "clearClouds").endEncoding()
        }
        neutralWritten = true
    }
}
