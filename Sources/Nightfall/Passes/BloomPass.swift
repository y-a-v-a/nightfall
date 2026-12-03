import Metal

/// Presentation stage: bloom.
///
/// STUB — writes zero into bloomPyramid mip 0.
///
/// Target: energy-preserving 13-tap downsample chain from postColor into the
/// bloomPyramid mips, tent-filter upsample back to mip 0. Honour
/// `settings.post.bloom` / `bloomStrength` (OutputPass applies the strength).
///
/// Inputs:  postColor.
/// Outputs: bloomPyramid (mip 0 read by OutputPass).
public final class BloomPass: RenderPass {
    public let name = "Bloom"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_clear_stub")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let mip0 = frame.resources.mipView(.bloomPyramid, level: 0)
        try kernel.dispatch(frame, width: mip0.width, height: mip0.height) { enc in
            enc.setTexture(mip0, index: 0)
        }
    }
}
