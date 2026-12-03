import Metal

/// Stage 6 of the article: subsurface scattering for skin.
///
/// STUB — does nothing (no scattering is the neutral result).
///
/// Target: separable screen-space SSS (Jimenez) on pixels whose shading model
/// is `.skin` (gbufferAlbedo.a), blurring diffuse lighting only.
///
/// Inputs:  sceneColor, directDiffuse, giDiffuse, gbufferAlbedo, depth.
/// Outputs: sceneColor (skin pixels).
public final class SkinPass: RenderPass {
    public let name = "Skin"
    public var isEnabled = true

    public init(context: RenderContext) throws {
        _ = try context.shaders.computePipeline(file: "Skin.metal", function: "skin_reserved")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {}
}
