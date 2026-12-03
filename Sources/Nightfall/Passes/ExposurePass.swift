import Metal

/// Presentation stage: exposure.
///
/// STUB — writes the camera's manual exposure (1 / (1.2 · 2^EV100)).
///
/// Target: luminance histogram of `resolved`, average with outlier rejection,
/// smooth adaptation (`settings.post.autoExposure`, `adaptationSpeed`) around
/// the camera EV100.
///
/// Inputs:  resolved, camera EV100 (`frame.uniforms.ev100`).
/// Outputs: `exposure` buffer (NFExposure), read by OutputPass.
public final class ExposurePass: RenderPass {
    public let name = "Exposure"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "Exposure.metal", function: "exposure_manual")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        try kernel.dispatch(frame, width: 1) { enc in
            enc.setBuffer(frame.buffer(.exposure), offset: 0, index: NFBufferIndex.pass)
        }
    }
}
