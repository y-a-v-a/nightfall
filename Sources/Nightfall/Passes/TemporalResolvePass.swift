import Metal

/// Presentation stage of the article: temporal resolve and upscale (the PSSR role).
///
/// STUB — plain bilinear upscale of sceneColor into resolved. No accumulation,
/// so the projection jitter shows as slight shimmer.
///
/// Target: in-house TAA with variance clipping and velocity reprojection that
/// also upscales render → output size, or MetalFX temporal upscaling when
/// `settings.upscaling.mode == .metalFX` and
/// `context.capabilities.supportsMetalFXTemporal`. Use
/// `frame.uniforms.jitterPixels` and `frame.historyInvalid`.
///
/// Inputs:  sceneColor (render size), velocity, depth, sceneColorHistory (output size).
/// Outputs: resolved (output size). `resolved` and `sceneColorHistory` are a
///          history pair swapped by the renderer after every frame.
public final class TemporalResolvePass: RenderPass {
    public let name = "TemporalResolve"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "TemporalResolve.metal", function: "temporal_resolve_stub")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let target = frame.texture(.resolved)
        try kernel.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(frame.texture(.sceneColor), index: 0)
            enc.setTexture(target, index: 1)
        }
    }
}
