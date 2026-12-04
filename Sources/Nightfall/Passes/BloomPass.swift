import Metal

/// Presentation stage: bloom (lens glare).
///
/// A point-spread function with a tight core and a long tail, built from a mip
/// chain: 13-tap downsample (Jimenez) from postColor through
/// `bloom.down` (rgba16Float, output/2, up to 8 levels), then a 3×3 tent
/// upsample back up. Level i gets weight w_i ∝ (2^i)^(2 − bloomTail), with the
/// weights summing to 1, so the kernel falls off like r^−bloomTail and keeps
/// the energy. OutputPass applies `bloomStrength` as
/// (1 − s)·image + s·bloom. No threshold unless `bloomThreshold` > 0 (soft
/// knee). The Karis average on the first step is available
/// (`bloomFireflyReduction`) but off by default. Lights keep their colour
/// because nothing is desaturated. Lens dirt: register a texture under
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
        var srcTexel: SIMD2<Float>
        var weight: Float
        var upWeight: Float
        var dirt: Float
        var pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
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
        let w = (0..<count).map { pow(pow(2, Float($0)), 2 - tail) }
        let sum = w.reduce(0, +)
        return w.map { $0 / sum }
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
        let weights = Self.levelWeights(count: levels, tail: post.bloomTail)
        let dirt = r.textureIfPresent(Self.dirtMaskKey)
        var lower = try r.mipView(downTex, level: levels - 1)
        var lowerWeight = weights[levels - 1]
        for level in stride(from: levels - 2, through: 0, by: -1) {
            let dst = level == 0 ? try r.mipView(.bloomPyramid, level: 0) : try r.mipView(upTex, level: level)
            let p = UpParams(srcTexel: SIMD2(1 / Float(lower.width), 1 / Float(lower.height)),
                             weight: weights[level], upWeight: lowerWeight,
                             dirt: level == 0 && dirt != nil ? post.bloomDirt : 0)
            enc.setTexture(lower, index: 0)
            enc.setTexture(try r.mipView(downTex, level: level), index: 1)
            enc.setTexture(dst, index: 2)
            enc.setTexture(dirt ?? lower, index: 3)
            enc.setValue(p, index: NFBufferIndex.pass)
            up.encode(enc, width: dst.width, height: dst.height)
            lower = dst
            lowerWeight = 1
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
