import Metal

/// Stage 5 of the article: physically based night sky.
///
/// STUB — fills skyViewLUT with a sky-glow gradient and draws it, plus a flat
/// moon disc, into sky pixels of sceneColor. The transmittance and
/// multiple-scattering LUTs are registered but left at zero.
///
/// Target: atmosphere LUTs (transmittance, multi-scattering, sky-view;
/// Hillaire 2020), moon disc with phase, star field, urban sky-glow term.
///
/// Inputs:  environment (NFSceneUniforms), depth.
/// Outputs: skyTransmittanceLUT, skyMultiScatteringLUT, skyViewLUT (layout in
///          Sky.h), sceneColor at sky pixels (depth 0).
public final class SkyPass: RenderPass {
    public let name = "Sky"
    public var isEnabled = true

    private let lutKernel: ComputeKernel
    private let backgroundKernel: ComputeKernel

    public init(context: RenderContext) throws {
        lutKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_view_lut_stub")
        backgroundKernel = try ComputeKernel(context, file: "Sky.metal", function: "sky_background_stub")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.skyTransmittanceLUT, TextureSpec(.rgba16Float, .fixed(width: 256, height: 64)))
        try resources.register(.skyMultiScatteringLUT, TextureSpec(.rgba16Float, .fixed(width: 32, height: 32)))
        try resources.register(.skyViewLUT, TextureSpec(.rgba16Float, .fixed(width: 192, height: 108)))
    }

    public func execute(frame: FrameContext) throws {
        let lut = frame.texture(.skyViewLUT)
        try lutKernel.dispatch(frame, width: lut.width, height: lut.height, label: "skyViewLUT") { enc in
            enc.setTexture(lut, index: 0)
        }
        let color = frame.texture(.sceneColor)
        try backgroundKernel.dispatch(frame, width: color.width, height: color.height, label: "background") { enc in
            enc.setTexture(frame.texture(.depth), index: 0)
            enc.setTexture(lut, index: 1)
            enc.setTexture(color, index: 2)
        }
    }

    public func writeNeutral(frame: FrameContext) throws {
        try execute(frame: frame)
    }
}
