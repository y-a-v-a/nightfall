import Metal

/// Stage 5 of the article: volumetric clouds.
///
/// STUB — draws nothing (no clouds is the neutral result).
///
/// Target: procedural volumetric clouds at quarter resolution
/// (`settings.clouds`), temporally reprojected, lit by the moon and by the city
/// from below (`Environment.cityEmissionMap`), composited over sky pixels.
///
/// Inputs:  environment (clouds, wind, moon), depth, skyViewLUT, skyTransmittanceLUT.
/// Outputs: sceneColor at sky pixels (blended).
public final class CloudPass: RenderPass {
    public let name = "Cloud"
    public var isEnabled = true

    public init(context: RenderContext) throws {
        _ = try context.shaders.computePipeline(file: "Cloud.metal", function: "cloud_reserved")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {}
}
