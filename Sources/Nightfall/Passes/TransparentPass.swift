import Metal

/// Stage 7 of the article: forward-shaded transparents (glass).
///
/// STUB — draws nothing, so glass is invisible.
///
/// Target: `frame.visibility.transparent` (back to front) with clustered area
/// lights (Clusters.h, AreaLights.h), reflection probe and reuse of
/// ray-traced reflections, tinted transmission; each layer fogged at its own
/// depth (Fog.h).
///
/// Inputs:  transparent draws, sceneColor, depth, light clusters, shadow maps,
///          fogVolume, skyViewLUT.
/// Outputs: sceneColor (blended).
public final class TransparentPass: RenderPass {
    public let name = "Transparent"
    public var isEnabled = true

    public init(context: RenderContext) throws {
        _ = try context.shaders.computePipeline(file: "Transparent.metal", function: "transparent_reserved")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {}
}
