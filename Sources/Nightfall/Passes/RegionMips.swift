import Metal

/// Builds the mip chain of a render-size colour texture over its valid region
/// only (docs/ARCHITECTURE.md, "Render-size textures"): level k covers
/// `max(1, valid >> k)` texels, each the 2×2 box average of the level above.
/// `MTLBlitCommandEncoder.generateMipmaps` would average the unused part of
/// the texture into the valid edge, and costs the whole allocated size.
final class RegionMips {
    private let kernel: ComputeKernel

    init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "DepthPyramid.metal", function: "region_downsample_color")
    }

    func encode(frame: FrameContext, texture: MTLTexture, valid: SIMD2<Int>, label: String = "mips") throws {
        guard texture.mipmapLevelCount > 1 else { return }
        let mips = try (0..<texture.mipmapLevelCount).map { try frame.resources.mipView(texture, level: $0) }
        let enc = try frame.makeComputeEncoder(label)
        for level in 1..<texture.mipmapLevelCount {
            let src = mips[level - 1]
            let dst = mips[level]
            let s = SIMD2(max(1, valid.x >> (level - 1)), max(1, valid.y >> (level - 1)))
            let d = SIMD2(max(1, valid.x >> level), max(1, valid.y >> level))
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setValue(SIMD4<UInt32>(UInt32(s.x), UInt32(s.y), UInt32(d.x), UInt32(d.y)), index: NFBufferIndex.pass)
            kernel.encode(enc, width: d.x, height: d.y)
            if level + 1 < texture.mipmapLevelCount { enc.memoryBarrier(scope: .textures) }
        }
        enc.endEncoding()
    }
}
