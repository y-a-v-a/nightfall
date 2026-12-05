import Metal

/// Presentation stage: the round part of the camera's glare (`GlareModel`).
///
/// A point-spread function with a tight core and a long tail, built from a mip
/// chain: 13-tap downsample (Jimenez) from postColor through
/// `bloom.down` (rgba16Float, output/2, up to 8 levels), then a 3×3 tent
/// upsample back up. Level i (about 2^(i+1) output pixels wide) gets an RGB
/// weight w_i from `GlareModel.bloomWeights`: lens scatter falling like
/// r^−bloomTail (`bloomStrength`), diffraction from the curved part of the
/// aperture falling like r^−3 (from the camera's f-number, `diffractionGlare`)
/// and red-orange film halation of a fixed size on the film (`halation`).
/// bloomPyramid mip 0 holds Σ w_i·level_i, and OutputPass adds it as
/// (1 − Σ w_i)·image + bloom per channel, so the glare moves light around but
/// never adds any. No threshold unless `bloomThreshold` > 0 (soft knee). The
/// Karis average on the first step is available (`bloomFireflyReduction`)
/// but off by default. Lens dirt: register a texture under
/// `BloomPass.dirtMaskKey` and set `bloomDirt`.
///
/// Inputs:  postColor, exposure buffer.
/// Outputs: bloomPyramid mip 0 (read by OutputPass); `bloom.down` levels are
///          reused by LensPass.
public final class BloomPass: RenderPass {
    public let name = "Bloom"
    public var isEnabled = true

    /// Private downsample chain (rgba16Float, output/2, `levels` mips). LensPass reads levels 1–2.
    public static let downKey: TextureKey = "bloom.down"
    static let upKey: TextureKey = "bloom.up"
    /// Optional lens-dirt texture (any size, rgb multiplies the wide glare). Registered by content.
    public static let dirtMaskKey: TextureKey = "bloom.dirtMask"
    static let maxLevels = 8

    struct DownParams {
        var srcTexel: SIMD2<Float>
        var karis: Float
        var threshold: Float
    }

    struct UpParams {
        var weight: SIMD4<Float>        // rgb = w_i, the weight of this level's own image
        var upWeight: SIMD4<Float>      // rgb = scale of the upsampled smaller levels
        var srcTexel: SIMD2<Float>
        var dirt: Float
        var pad: Float = 0
    }

    private let down: ComputeKernel
    private let up: ComputeKernel
    private let clear: ComputeKernel

    public init(context: RenderContext) throws {
        down = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_downsample")
        up = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_upsample")
        clear = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_clear")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(Self.downKey, TextureSpec(.rgba16Float, .output(0.5), mips: .count(Self.maxLevels)))
        try resources.register(Self.upKey, TextureSpec(.rgba16Float, .output(0.5), mips: .count(Self.maxLevels)))
    }

    /// Normalised per-level weights for a kernel falling like r^-tail.
    public static func levelWeights(count: Int, tail: Float) -> [Float] {
        GlareModel.powerLawWeights(levels: count, tail: tail)
    }

    /// RGB weight of each level for this frame; their sum is the share of light the glare takes.
    static func weights(frame: FrameContext, levels: Int) -> [SIMD3<Float>] {
        let post = frame.settings.post
        // The optics are always needed (halation's size is set by the pixel pitch); only the
        // aperture's diffraction follows `diffractionGlare`.
        return GlareModel.bloomWeights(levels: levels, strength: post.bloomStrength, tail: post.bloomTail,
                                       halation: post.halation, halationRadius: post.halationRadius,
                                       optics: GlareModel.optics(frame: frame), diffraction: post.diffractionGlare)
    }

    /// Share of each channel the glare takes from the image (OutputPass keeps 1 minus this).
    static func strength(frame: FrameContext) -> SIMD3<Float> {
        guard frame.settings.post.bloom else { return .zero }
        let levels = frame.resources.texture(downKey).mipmapLevelCount
        return weights(frame: frame, levels: levels).reduce(SIMD3<Float>.zero, +)
    }

    public func execute(frame: FrameContext) throws {
        guard frame.settings.post.bloom else { try writeNeutral(frame: frame); return }
        let enc = try frame.makeComputeEncoder("bloom")
        frame.bindCommon(enc)
        defer { enc.endEncoding() }
        try encodeDownsample(frame: frame, enc)
        try encodeUpsample(frame: frame, enc)
    }

    private func encodeDownsample(frame: FrameContext, _ enc: MTLComputeCommandEncoder) throws {
        let r = frame.resources
        let post = frame.settings.post
        let downTex = r.texture(Self.downKey)
        let levels = downTex.mipmapLevelCount
        let exposure = r.buffer(.exposure)

        // Down: postColor -> level 0 -> … -> level n-1.
        var src = r.texture(.postColor)
        for level in 0..<levels {
            let dst = try r.mipView(downTex, level: level)
            let p = DownParams(srcTexel: SIMD2(1 / Float(src.width), 1 / Float(src.height)),
                               karis: level == 0 ? post.bloomFireflyReduction : 0,
                               threshold: level == 0 ? post.bloomThreshold : 0)
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setBuffer(exposure, offset: 0, index: NFBufferIndex.pass)
            enc.setValue(p, index: NFBufferIndex.pass + 1)
            down.encode(enc, width: dst.width, height: dst.height)
            src = dst
        }
    }

    private func encodeUpsample(frame: FrameContext, _ enc: MTLComputeCommandEncoder) throws {
        let r = frame.resources
        let post = frame.settings.post
        let downTex = r.texture(Self.downKey)
        let upTex = r.texture(Self.upKey)
        let levels = downTex.mipmapLevelCount
        // Up: up_i = w_i · down_i + tent(up_{i+1}); the smallest level enters with its own weight.
        let weights = Self.weights(frame: frame, levels: levels)
        let dirt = r.textureIfPresent(Self.dirtMaskKey)
        var lower = try r.mipView(downTex, level: levels - 1)
        // The smallest level enters with its own weight; after that the chain is already weighted.
        var lowerWeight = weights[levels - 1]
        for level in stride(from: levels - 2, through: 0, by: -1) {
            let dst = level == 0 ? try r.mipView(.bloomPyramid, level: 0) : try r.mipView(upTex, level: level)
            let p = UpParams(weight: SIMD4(weights[level], 0), upWeight: SIMD4(lowerWeight, 0),
                             srcTexel: SIMD2(1 / Float(lower.width), 1 / Float(lower.height)),
                             dirt: level == 0 && dirt != nil ? post.bloomDirt : 0)
            enc.setTexture(lower, index: 0)
            enc.setTexture(try r.mipView(downTex, level: level), index: 1)
            enc.setTexture(dst, index: 2)
            enc.setTexture(dirt ?? lower, index: 3)
            enc.setValue(p, index: NFBufferIndex.pass)
            up.encode(enc, width: dst.width, height: dst.height)
            lower = dst
            lowerWeight = SIMD3(repeating: 1)
        }
    }

    /// Disabled: no glare. The downsample chain still runs when LensPass needs it.
    public func writeNeutral(frame: FrameContext) throws {
        let enc = try frame.makeComputeEncoder("bloom")
        frame.bindCommon(enc)
        defer { enc.endEncoding() }
        if frame.settings.post.lens { try encodeDownsample(frame: frame, enc) }
        let mip0 = try frame.resources.mipView(.bloomPyramid, level: 0)
        enc.setTexture(mip0, index: 0)
        clear.encode(enc, width: mip0.width, height: mip0.height)
    }
}
