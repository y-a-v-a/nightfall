import Metal

/// Hi-Z for screen-space traces (GI, reflections, water).
///
/// Inputs:  depth.
/// Outputs: linearDepthPyramid — mip 0 is linear view depth (−z_view, metres;
///          sky = NF_SKY_LINEAR_DEPTH), each further mip is the minimum of the
///          texels it covers (odd sizes handled conservatively).
public final class DepthPyramidPass: RenderPass {
    public let name = "DepthPyramid"
    public var isEnabled = true

    private let linearize: ComputeKernel
    private let downsample: ComputeKernel

    public init(context: RenderContext) throws {
        linearize = try ComputeKernel(context, file: "DepthPyramid.metal", function: "depth_pyramid_linearize")
        downsample = try ComputeKernel(context, file: "DepthPyramid.metal", function: "depth_pyramid_downsample")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        let pyramid = r.texture(.linearDepthPyramid)
        let enc = try frame.makeComputeEncoder()
        frame.bindCommon(enc)
        enc.setTexture(r.texture(.depth), index: 0)
        let mip0 = try r.mipView(pyramid, level: 0)
        enc.setTexture(mip0, index: 1)
        linearize.encode(enc, width: mip0.width, height: mip0.height)
        for level in 1..<pyramid.mipmapLevelCount {
            enc.memoryBarrier(scope: .textures)
            let src = try r.mipView(pyramid, level: level - 1)
            let dst = try r.mipView(pyramid, level: level)
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            downsample.encode(enc, width: dst.width, height: dst.height)
        }
        enc.endEncoding()
    }
}
