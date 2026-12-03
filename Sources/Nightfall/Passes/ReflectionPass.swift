import Metal

/// Stage 4 of the article: hybrid SSR + ray-traced reflections.
///
/// STUB — writes zero radiance with zero confidence (LightingComposite then
/// falls back to the GI term).
///
/// Target: GGX-importance-sampled rays, SSR against Hi-Z first, then the BVH
/// (RayTracing.h), sky (Sky.h) or captured cube as fallback, own temporal +
/// spatial denoiser, planar mirrors for NFGBufferFlagPlanarMirror pixels.
/// Honour `settings.reflections`.
///
/// Inputs:  depth, gbufferNormal, gbufferMaterial, linearDepthPyramid, velocity,
///          sceneColorHistory, scene BVH, skyViewLUT.
/// Outputs: reflections (rgb = incoming specular radiance, a = confidence).
public final class ReflectionPass: RenderPass {
    public let name = "Reflection"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "Reflection.metal", function: "reflection_stub")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let target = frame.texture(.reflections)
        try kernel.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(target, index: 0)
        }
    }
}
