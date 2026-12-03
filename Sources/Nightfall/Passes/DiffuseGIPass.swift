import Metal

/// Stage 3 of the article: per-pixel ray-traced diffuse GI.
///
/// STUB — writes the scene's constant ambient term (`Environment.ambient`)
/// with AO = 1.
///
/// Target: one ray per pixel at half resolution; screen trace against Hi-Z
/// first, continue into the BVH (RayTracing.h) on a miss; simplified hit
/// lighting; further bounces from a world-space irradiance cache
/// (camera-centred clipmap of SH probes); temporal + à-trous denoise;
/// depth/normal-aware upsample. Honour `settings.gi`.
///
/// Inputs:  depth, gbufferNormal, gbufferAlbedo, linearDepthPyramid, velocity,
///          sceneColorHistory, directDiffuse, scene BVH, skyViewLUT.
/// Outputs: giDiffuse (rgb = indirect irradiance / π, a = AO).
public final class DiffuseGIPass: RenderPass {
    public let name = "DiffuseGI"
    public var isEnabled = true

    private let kernel: ComputeKernel

    public init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "DiffuseGI.metal", function: "diffuse_gi_stub")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let target = frame.texture(.giDiffuse)
        try kernel.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(target, index: 0)
        }
    }
}
