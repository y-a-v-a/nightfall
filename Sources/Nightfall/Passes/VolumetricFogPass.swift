import Metal

/// Stage 5 of the article: froxel fog plus a far raymarch.
///
/// STUB — writes "no fog" (in-scatter 0, transmittance 1) into fogVolume and
/// leaves sceneColor alone.
///
/// Target: froxel grid (`settings.volumetrics.froxelGrid`, default 160×88×64
/// to 160 m; layout in Fog.h), moon + clustered local lights with shadow-map
/// visibility, temporal reprojection, front-to-back integration; then a
/// half-resolution far raymarch that keeps local-light scattering by sampling
/// the top-down city emission map. Applied to opaque pixels here.
///
/// Inputs:  depth, environment fog, lightClusterGrid/Indices, shadow maps.
/// Outputs: fogVolume, sceneColor (fogged). Debug view `fog` into `debug`.
public final class VolumetricFogPass: RenderPass {
    public let name = "VolumetricFog"
    public var isEnabled = true

    private let clear: ComputeKernel
    private let debug: ComputeKernel

    public init(context: RenderContext) throws {
        clear = try ComputeKernel(context, file: "VolumetricFog.metal", function: "fog_volume_stub")
        debug = try ComputeKernel(context, file: "VolumetricFog.metal", function: "fog_debug")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let g = resources.settings.volumetrics.froxelGrid
        try resources.register(.fogVolume, TextureSpec(.rgba16Float, .fixed(width: g.x, height: g.y), kind: .texture3D(depth: g.z),
                                                       clear: .color(0, 0, 0, 1)))
    }

    public func execute(frame: FrameContext) throws {
        try writeNeutral(frame: frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let volume = frame.texture(.fogVolume)
        try clear.dispatch(frame, width: volume.width, height: volume.height, depth: volume.depth) { enc in
            enc.setTexture(volume, index: 0)
        }
        if frame.debugView == .fog {
            let target = frame.texture(.debug)
            try debug.dispatch(frame, width: target.width, height: target.height, label: "debug") { enc in
                enc.setTextures([frame.texture(.depth), volume, target], startingAt: 0)
            }
        }
    }
}
