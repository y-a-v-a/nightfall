import Metal

/// Combines the lighting terms of opaque pixels into sceneColor:
/// direct + GI·albedo + reflections·BRDF + emissive. Sky pixels keep what
/// SkyPass and CloudPass wrote.
///
/// Inputs:  depth, gbufferAlbedo/Normal/Material/Emissive, directDiffuse,
///          directSpecular, giDiffuse, reflections.
/// Outputs: sceneColor (opaque pixels).
public final class LightingCompositePass: RenderPass {
    public let name = "LightingComposite"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "LightingComposite.metal", function: "lighting_composite")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        let size = r.renderSize
        try kernel.dispatch(frame, width: size.x, height: size.y) { enc in
            enc.setTextures([r.texture(.depth), r.texture(.gbufferAlbedo), r.texture(.gbufferNormal), r.texture(.gbufferMaterial),
                             r.texture(.gbufferEmissive), r.texture(.directDiffuse), r.texture(.directSpecular),
                             r.texture(.giDiffuse), r.texture(.reflections), r.texture(.sceneColor)], startingAt: 0)
        }
    }
}
