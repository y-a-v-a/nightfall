import Metal

/// City lights at a distance. Not in the article; modelled on GTA V's distant
/// light LODs and needed for a city at night.
///
/// STUB — draws nothing.
///
/// Target: millions of lights (`SceneGPU.distantLightBuffer`, culled per tile
/// with `distantLightTiles`) as energy-conserving HDR point sprites with
/// atmospheric extinction and twinkle, depth-tested against `depth`.
///
/// Inputs:  scene distantLights + distantLightTiles, depth, environment.
/// Outputs: sceneColor (additive).
public final class DistantLightsPass: RenderPass {
    public let name = "DistantLights"
    public var isEnabled = true

    public init(context: RenderContext) throws {
        _ = try context.shaders.computePipeline(file: "DistantLights.metal", function: "distant_lights_reserved")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {}
}
