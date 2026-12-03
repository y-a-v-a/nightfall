import Metal

/// Stage 7 of the article: water.
///
/// STUB — draws nothing, so water surfaces are invisible.
///
/// Target: pool and ocean surfaces (`SceneGPU.waterBuffer`, NFWaterSurface)
/// with wave normals, Fresnel, refraction of the lit scene with depth-based
/// absorption, SSR + ray-traced reflection, caustics; fogged with Fog.h.
///
/// Inputs:  water surfaces, sceneColor, depth, linearDepthPyramid, scene BVH,
///          skyViewLUT, fogVolume.
/// Outputs: sceneColor (water pixels).
public final class WaterPass: RenderPass {
    public let name = "Water"
    public var isEnabled = true

    public init(context: RenderContext) throws {
        _ = try context.shaders.computePipeline(file: "Water.metal", function: "water_reserved")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {}
}
