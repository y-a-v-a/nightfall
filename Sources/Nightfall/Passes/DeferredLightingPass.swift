import Metal

/// Stage 2 of the article: direct lighting of the G-buffer.
///
/// PLACEHOLDER — replace. Currently: the moon as one directional light, every
/// area light as a point light at its centre (AreaLights.h), simple GGX +
/// Lambert, no shadows (shadowMask = 1), no clusters (loops over all lights).
///
/// Target: textured area lights via linearly transformed cosines (rect, disk,
/// tube, sphere), clustered light lists (`lightClusterGrid` /
/// `lightClusterIndices`, Clusters.h), PCSS visibility from Shadows.h written
/// into shadowMask and multiplied in separately, tinted shadows through
/// coloured glass.
///
/// Inputs:  depth, gbufferAlbedo, gbufferNormal, gbufferMaterial, scene area
///          lights, environment (moon), shadowCascades/shadowAtlas/shadowData.
/// Outputs: directDiffuse (diffuse radiance, albedo applied), directSpecular,
///          shadowMask (r = moon visibility).
public final class DeferredLightingPass: RenderPass {
    public let name = "DeferredLighting"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "DeferredLighting.metal", function: "deferred_lighting_placeholder")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        let size = r.renderSize
        try kernel.dispatch(frame, width: size.x, height: size.y) { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferAlbedo), r.texture(.gbufferNormal), r.texture(.gbufferMaterial),
                             r.texture(.directDiffuse), r.texture(.directSpecular), r.texture(.shadowMask)], startingAt: 0)
        }
    }
}
