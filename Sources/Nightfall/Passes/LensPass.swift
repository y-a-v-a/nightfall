import Metal

/// Presentation stage: lens effects.
///
/// STUB — writes zero into lensFlare.
///
/// Target: anamorphic streaks, ghosts and veiling glare from bright lights
/// (thresholded bloomPyramid mips). Honour `settings.post.lens`.
///
/// Inputs:  bloomPyramid, postColor.
/// Outputs: lensFlare (output/2, rg11b10Float, added by OutputPass).
public final class LensPass: RenderPass {
    public let name = "Lens"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "Lens.metal", function: "lens_clear_stub")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.lensFlare, TextureSpec(.rg11b10Float, .output(0.5)))
    }

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let target = frame.texture(.lensFlare)
        try kernel.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(target, index: 0)
        }
    }
}
