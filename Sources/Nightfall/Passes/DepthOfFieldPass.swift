import Metal

/// Presentation stage: depth of field.
///
/// STUB — copies resolved into postColor.
///
/// Target: physically parameterised circle of confusion from the camera
/// (`Camera.circleOfConfusion`, focal length, aperture, focus distance, sensor
/// size), gather-based bokeh, near/far separation. Honour `settings.post.depthOfField`.
///
/// Inputs:  resolved, linearDepthPyramid (render size), camera.
/// Outputs: postColor.
public final class DepthOfFieldPass: RenderPass {
    public let name = "DepthOfField"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "DepthOfField.metal", function: "depth_of_field_passthrough")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let target = frame.texture(.postColor)
        try kernel.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(frame.texture(.resolved), index: 0)
            enc.setTexture(target, index: 1)
        }
    }
}
