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
        let mips = try (0..<pyramid.mipmapLevelCount).map { try r.mipView(pyramid, level: $0) }
        let enc = try frame.makeComputeEncoder()
        frame.bindCommon(enc)
        enc.setTexture(r.texture(.depth), index: 0)
        let mip0 = mips[0]
        enc.setTexture(mip0, index: 1)
        // Only the valid region (this frame's render size); each level halves it, rounding down.
        let valid = r.validSize(.linearDepthPyramid)
        linearize.encode(enc, width: valid.x, height: valid.y)
        for level in 1..<pyramid.mipmapLevelCount {
            enc.memoryBarrier(scope: .textures)
            let src = mips[level - 1]
            let dst = mips[level]
            let srcValid = SIMD2(max(1, valid.x >> (level - 1)), max(1, valid.y >> (level - 1)))
            let dstValid = SIMD2(max(1, valid.x >> level), max(1, valid.y >> level))
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setValue(SIMD4<UInt32>(UInt32(srcValid.x), UInt32(srcValid.y), UInt32(dstValid.x), UInt32(dstValid.y)), index: NFBufferIndex.pass)
            downsample.encode(enc, width: dstValid.x, height: dstValid.y)
        }
        enc.endEncoding()
    }
}
