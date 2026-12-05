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
/// image − (Σ w_i)·taken + bloom per channel, so the glare moves light around
/// but never adds or loses any. `taken` is the whole image, or with
/// `bloomThreshold` > 0 (soft knee on exposed luminance) only the part over the
/// threshold, applied per pixel on both sides. The Karis average on the first
/// step is available (`bloomFireflyReduction`) but off by default. Lens dirt:
/// register a texture under `BloomPass.dirtMaskKey` and set `bloomDirt` (it
/// adds light where the dirt is).
///
/// What was applied is published under `appliedKey` (glare share per channel
/// and threshold; zero when the pass is disabled, bloom is off or the chain is
/// too short), and OutputPass takes exactly that share from the image.
///
/// Inputs:  postColor, exposure buffer.
/// Outputs: bloomPyramid mip 0 (read by OutputPass), `appliedKey`;
///          `bloom.down` levels are reused by LensPass.
public final class BloomPass: RenderPass {
    public let name = "Bloom"
    public var isEnabled = true

    /// Private downsample chain (rgba16Float, output/2, `levels` mips). LensPass reads levels 1–2.
    public static let downKey: TextureKey = "bloom.down"
    static let upKey: TextureKey = "bloom.up"
    /// Optional lens-dirt texture (any size, rgb multiplies the wide glare). Registered by content.
    public static let dirtMaskKey: TextureKey = "bloom.dirtMask"
    /// What this frame's glare took (CPU only, never read by the GPU): `Applied`, written by this
    /// pass every frame and consumed (reset to zero) by OutputPass, so a frame without BloomPass
    /// takes nothing.
    static let appliedKey: BufferKey = "bloom.applied"
    static let maxLevels = 8

    /// The glare applied this frame.
    struct Applied: Equatable {
        /// Share of each channel the glare took (Σ w_i).
        var strength: SIMD3<Float> = .zero
        /// Soft-knee threshold (exposed luminance) of what it took; 0 = all of the image.
        var threshold: Float = 0
    }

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

    /// Inputs of the level weights, and the weights (rebuilt only when an input changes).
    private struct WeightKey: Equatable {
        var levels: Int
        var strength: Float, tail: Float, halation: Float, halationRadius: Float
        var optics: GlareModel.Optics
        var diffraction: Bool
    }
    private var weightCache: (key: WeightKey, weights: [SIMD3<Float>], total: SIMD3<Float>)?

    public init(context: RenderContext) throws {
        down = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_downsample")
        up = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_upsample")
        clear = try ComputeKernel(context, file: "Bloom.metal", function: "bloom_clear")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(Self.downKey, TextureSpec(.rgba16Float, .output(0.5), mips: .count(Self.maxLevels)))
        try resources.register(Self.upKey, TextureSpec(.rgba16Float, .output(0.5), mips: .count(Self.maxLevels)))
        try resources.register(Self.appliedKey, BufferSpec(length: MemoryLayout<Applied>.stride))
    }

    /// Normalised per-level weights for a kernel falling like r^-tail.
    public static func levelWeights(count: Int, tail: Float) -> [Float] {
        GlareModel.powerLawWeights(levels: count, tail: tail)
    }

    /// RGB weight of each level for this frame, and their sum (the share of light the glare takes).
    private func weights(frame: FrameContext, levels: Int) -> (weights: [SIMD3<Float>], total: SIMD3<Float>) {
        let post = frame.settings.post
        // The optics are always needed (halation's size is set by the pixel pitch); only the
        // aperture's diffraction follows `diffractionGlare`.
        let key = WeightKey(levels: levels, strength: post.bloomStrength, tail: post.bloomTail, halation: post.halation,
                            halationRadius: post.halationRadius, optics: GlareModel.optics(frame: frame),
                            diffraction: post.diffractionGlare)
        if let c = weightCache, c.key == key { return (c.weights, c.total) }
        let w = GlareModel.bloomWeights(levels: levels, strength: key.strength, tail: key.tail, halation: key.halation,
                                        halationRadius: key.halationRadius, optics: key.optics, diffraction: key.diffraction)
        let total = w.reduce(SIMD3<Float>.zero, +)
        weightCache = (key, w, total)
        return (w, total)
    }

    /// Writes what the glare took this frame (OutputPass reads it).
    private static func publish(_ applied: Applied, _ frame: FrameContext) {
        guard let b = frame.resources.bufferIfPresent(appliedKey) else { return }
        b.contents().storeBytes(of: applied, as: Applied.self)
    }

    /// What BloomPass published this frame, reset to nothing afterwards (OutputPass).
    static func consumeApplied(_ frame: FrameContext) -> Applied {
        guard let b = frame.resources.bufferIfPresent(appliedKey) else { return Applied() }
        let applied = b.contents().load(as: Applied.self)
        b.contents().storeBytes(of: Applied(), as: Applied.self)
        return applied
    }

    public func execute(frame: FrameContext) throws {
        // A one-level chain has nothing to spread the light over.
        guard frame.settings.post.bloom, frame.resources.texture(Self.downKey).mipmapLevelCount > 1 else {
            try writeNeutral(frame: frame)
            return
        }
        let enc = try frame.makeComputeEncoder("bloom")
        frame.bindCommon(enc)
        defer { enc.endEncoding() }
        let threshold = max(frame.settings.post.bloomThreshold, 0)
        try encodeDownsample(frame: frame, enc, threshold: threshold)
        let total = try encodeUpsample(frame: frame, enc)
        Self.publish(Applied(strength: total, threshold: threshold), frame)
    }

    private func encodeDownsample(frame: FrameContext, _ enc: MTLComputeCommandEncoder, threshold: Float) throws {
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
                               threshold: level == 0 ? threshold : 0)
            enc.setTexture(src, index: 0)
            enc.setTexture(dst, index: 1)
            enc.setBuffer(exposure, offset: 0, index: NFBufferIndex.pass)
            enc.setValue(p, index: NFBufferIndex.pass + 1)
            down.encode(enc, width: dst.width, height: dst.height)
            src = dst
        }
    }

    /// Returns the share of light the glare took (Σ w_i).
    private func encodeUpsample(frame: FrameContext, _ enc: MTLComputeCommandEncoder) throws -> SIMD3<Float> {
        let r = frame.resources
        let post = frame.settings.post
        let downTex = r.texture(Self.downKey)
        let upTex = r.texture(Self.upKey)
        let levels = downTex.mipmapLevelCount
        // Up: up_i = w_i · down_i + tent(up_{i+1}); the smallest level enters with its own weight.
        let (weights, total) = self.weights(frame: frame, levels: levels)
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
        return total
    }

    /// Disabled: no glare (and none taken from the image). The downsample chain still runs when
    /// LensPass needs it.
    public func writeNeutral(frame: FrameContext) throws {
        Self.publish(Applied(), frame)
        let enc = try frame.makeComputeEncoder("bloom")
        frame.bindCommon(enc)
        defer { enc.endEncoding() }
        if frame.settings.post.lens { try encodeDownsample(frame: frame, enc, threshold: 0) }
        let mip0 = try frame.resources.mipView(.bloomPyramid, level: 0)
        enc.setTexture(mip0, index: 0)
        clear.encode(enc, width: mip0.width, height: mip0.height)
    }
}
