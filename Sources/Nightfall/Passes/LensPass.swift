import Foundation
import Metal

/// Presentation stage: lens effects from real lamps.
///
/// Everything is thresholded on absolute scene luminance (`lensThreshold`,
/// nits), so only lamps trigger it, and is computed at quarter resolution
/// from BloomPass's downsample chain:
/// - anamorphic streak (`anamorphicStreak`, off by default);
/// - ghosts through the image centre with chromatic separation
///   (`ghostIntensity`) and a halo ring (`haloIntensity`).
///
/// Diffraction stars are not made here. A star built from a thresholded,
/// quarter-resolution image flickers as a sub-pixel lamp crosses pixel
/// centres, and is four pixels wide. DistantLightsPass draws each city
/// light's star itself, from the light's exact position and energy
/// (`GlareModel`).
///
/// Inputs:  `bloom.down` levels 1 and 2 (BloomPass runs its downsample even
///          when bloom itself is off).
/// Outputs: lensFlare (output/2, rg11b10Float), added by OutputPass.
public final class LensPass: RenderPass {
    public let name = "Lens"
    public var isEnabled = true

    struct Params {
        var streak: SIMD4<Float>
        var dispersion: SIMD4<Float>
        var ghost: SIMD4<Float>
        var tint: SIMD4<Float>
    }

    static let brightKey: TextureKey = "lens.bright"
    static let tempAKey: TextureKey = "lens.tempA"
    static let tempBKey: TextureKey = "lens.tempB"
    static let starKey: TextureKey = "lens.star"
    static let ghostKey: TextureKey = "lens.ghosts"

    private let prefilter: ComputeKernel
    private let streak: ComputeKernel
    private let clear: ComputeKernel
    private let ghosts: ComputeKernel
    private let composite: ComputeKernel

    public init(context: RenderContext) throws {
        let file = "Lens.metal"
        prefilter = try ComputeKernel(context, file: file, function: "lens_prefilter")
        streak = try ComputeKernel(context, file: file, function: "lens_streak")
        clear = try ComputeKernel(context, file: file, function: "lens_clear")
        ghosts = try ComputeKernel(context, file: file, function: "lens_ghosts")
        composite = try ComputeKernel(context, file: file, function: "lens_composite")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.lensFlare, TextureSpec(.rg11b10Float, .output(0.5)))
        for key in [Self.brightKey, Self.tempAKey, Self.tempBKey, Self.starKey, Self.ghostKey] {
            try resources.register(key, TextureSpec(.rgba16Float, .output(0.25)))
        }
    }

    /// Number of diffraction spikes for an aperture with `blades` straight blades.
    public static func spikeCount(blades: Int) -> Int { GlareModel.spikeCount(blades: blades) }

    public func execute(frame: FrameContext) throws {
        guard frame.settings.post.lens else { try writeNeutral(frame: frame); return }
        let r = frame.resources
        let post = frame.settings.post
        // Small targets have a short bloom chain: use the smallest level there is.
        let down = r.texture(BloomPass.downKey)
        let quarter = try r.mipView(down, level: min(1, down.mipmapLevelCount - 1))
        let eighth = try r.mipView(down, level: min(2, down.mipmapLevelCount - 1))
        let bright = r.texture(Self.brightKey)
        let star = r.texture(Self.starKey)
        let threshold = max(post.lensThreshold, 1)
        let base = Params(streak: .zero, dispersion: SIMD4(0, threshold, threshold * 0.5, 0),
                          ghost: SIMD4(post.ghostIntensity * 0.00012, post.haloIntensity * 0.0003, 0.42,
                                       Float(frame.outputSize.x) / Float(frame.outputSize.y)),
                          tint: SIMD4(1, 1, 1, 0))

        // One encoder for every dispatch (Metal orders the dependent dispatches itself).
        let enc = try frame.makeComputeEncoder("lens")
        frame.bindCommon(enc)
        defer { enc.endEncoding() }
        enc.setTexture(quarter, index: 0)
        enc.setTexture(bright, index: 1)
        enc.setValue(base, index: NFBufferIndex.pass)
        prefilter.encode(enc, width: bright.width, height: bright.height)
        enc.setTexture(star, index: 0)
        clear.encode(enc, width: star.width, height: star.height)

        // Anamorphic streaks: two directions (0 and π), length in quarter texels, weight, tint.
        // (Plain loops: the array of streaks built here before was a heap allocation every frame.)
        if post.anamorphicStreak > 0 {
            let length = 0.5 * Float(bright.width)
            let weight = post.anamorphicStreak * 0.05
            let tint = SIMD3<Float>(0.35, 0.55, 1.0)
            let a = r.texture(Self.tempAKey), b = r.texture(Self.tempBKey)
            for side in 0..<2 {
                let angle = Float(side) * .pi
                // Kawase streak: 4 taps per pass, step ×4 per pass, so each pass exactly covers the gaps of the
                // next (no dashes). n passes reach 4^n − 1 texels.
                let passes = length > 63 ? 4 : 3
                let attenuation = exp(log(0.002) / length)   // 0.2 % left at the tip: steep, mostly near the lamp
                let dir = SIMD2(cos(angle), sin(angle))
                var src = bright
                for pass in 0..<passes {
                    let step = pow(4, Float(pass))
                    let last = pass == passes - 1
                    var p = base
                    p.streak = SIMD4(dir.x * step, dir.y * step, attenuation, weight)
                    p.dispersion.x = last ? 0.012 : 0
                    p.tint = SIMD4(tint, last ? 1 : 0)
                    let dst = pass % 2 == 0 ? a : b
                    enc.setTexture(src, index: 0)
                    enc.setTexture(dst, index: 1)
                    enc.setTexture(star, index: 2)
                    enc.setValue(p, index: NFBufferIndex.pass)
                    streak.encode(enc, width: bright.width, height: bright.height)
                    src = dst
                }
            }
        }

        let ghostTex = r.texture(Self.ghostKey)
        enc.setTexture(eighth, index: 0)
        enc.setTexture(ghostTex, index: 1)
        enc.setValue(base, index: NFBufferIndex.pass)
        ghosts.encode(enc, width: ghostTex.width, height: ghostTex.height)
        let out = r.texture(.lensFlare)
        enc.setTexture(star, index: 0)
        enc.setTexture(ghostTex, index: 1)
        enc.setTexture(out, index: 2)
        composite.encode(enc, width: out.width, height: out.height)
    }

    public func writeNeutral(frame: FrameContext) throws {
        let target = frame.texture(.lensFlare)
        try clear.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(target, index: 0)
        }
    }
}
