import Foundation
import simd

/// The camera's glare as a physical point-spread function (PSF), shared by
/// BloomPass (the wide, round part) and DistantLightsPass (diffraction stars).
///
/// A point of light does not land in one pixel. Part of it spreads out:
///
/// - **Diffraction at the aperture.** The edge of the aperture bends a
///   fraction of the light outwards. For any aperture shape, the share that
///   lands farther than angle θ from the point is about
///   λ·P / (2π²·A·θ) (P perimeter, A area of the opening). For a round
///   opening of diameter D that is 2λ / (π²·D·θ): it falls as 1/θ, so the
///   PSF itself falls as 1/θ³. In output pixels, with s = λ·N / pitch, the
///   share beyond r pixels is 2s / (π²·r). It grows with the f-number N and
///   with the wavelength λ, so red spreads further than blue.
///   With straight aperture blades most of that light gathers into thin
///   spikes at right angles to the blade edges, and each spike falls as 1/r²
///   along its length: the diffraction star. `apertureRoundness` is the
///   share of the edge that is curved; that part stays round.
/// - **Scatter in the lens** (veiling glare): a few percent of the light,
///   in a wide skirt falling about as θ^-2…θ^-3 (`bloomStrength`, `bloomTail`).
/// - **Halation**: light that passes through the film, reflects off its back
///   and comes back as a soft glow of fixed size on the film (a fraction of
///   a millimetre). It is mostly red, because the red-sensitive layer is the
///   deepest one (`halation`, `halationRadius`).
///
/// Every part takes its light from the image instead of adding new light,
/// so the total light in the picture stays the same.
public enum GlareModel {
    /// Effective wavelengths (mm) of the red, green and blue channels.
    public static let wavelengths = SIMD3<Float>(610e-6, 550e-6, 465e-6)
    /// Colour of the halation glow (weights per channel, red strongest).
    public static let halationTint = SIMD3<Float>(1.0, 0.42, 0.16)
    /// Spikes start this far (output pixels) from the centre of the light;
    /// closer in, the light's own core holds that energy.
    public static let spikeInnerRadius: Float = 1.5
    /// Largest share of the light the glare may take from any one channel.
    static let maxStrength: Float = 0.35

    /// What the glare depends on: the lens and the pixel grid.
    public struct Optics: Equatable, Sendable {
        /// Angle covered by one output pixel (radians).
        public var pixelAngle: Float
        /// Focal length (mm).
        public var focalLength: Float
        /// Aperture f-number.
        public var fNumber: Float
        public var blades: Int
        /// Share of the blade edges that is curved (0 = straight polygon, 1 = circle).
        public var roundness: Float
        /// Rotation of the aperture polygon (degrees).
        public var rotationDegrees: Float

        public init(pixelAngle: Float, focalLength: Float, fNumber: Float, blades: Int, roundness: Float,
                    rotationDegrees: Float) {
            self.pixelAngle = pixelAngle
            self.focalLength = focalLength
            self.fNumber = fNumber
            self.blades = blades
            self.roundness = roundness
            self.rotationDegrees = rotationDegrees
        }

        /// Size of one output pixel on the sensor (mm).
        public var pixelPitch: Float { max(focalLength * pixelAngle, 1e-6) }
        /// Share of the aperture edge that is straight (makes spikes).
        public var straightFraction: Float { blades < 3 ? 0 : 1 - simd_clamp(roundness, 0, 1) }
    }

    /// Number of diffraction spikes for an aperture with `blades` straight blades:
    /// n for even n, 2n for odd n (opposite edges of an odd polygon are not parallel).
    public static func spikeCount(blades: Int) -> Int {
        blades < 3 ? 0 : (blades % 2 == 0 ? blades : blades * 2)
    }

    /// The diffraction scale s = λ·N / pitch, in output pixels, per channel.
    public static func diffractionScale(_ o: Optics) -> SIMD3<Float> {
        wavelengths * max(o.fNumber, 0.5) / o.pixelPitch
    }

    /// Share of a point's light that diffraction sends farther than `radius` output pixels, per channel.
    public static func diffractedBeyond(radius: Float, _ o: Optics) -> SIMD3<Float> {
        simd_min(2 * diffractionScale(o) / (Float.pi * Float.pi * max(radius, 1e-3)), SIMD3(repeating: 1))
    }

    /// Spike strength k per channel: one spike carries k / r² of the light per pixel of its length
    /// at r pixels from the centre, so all spikes together carry the straight edge's share of
    /// `diffractedBeyond`. Multiplied by `intensity` (1 = physical).
    public static func spikeCoefficient(_ o: Optics, intensity: Float) -> SIMD3<Float> {
        let n = spikeCount(blades: o.blades)
        guard n > 0, intensity > 0 else { return .zero }
        return intensity * o.straightFraction * 2 * diffractionScale(o) / (Float.pi * Float.pi * Float(n))
    }

    /// Largest share of a light's energy its spikes may take from its core
    /// (per channel). Past it, the spikes are drawn fainter, not the core darker.
    public static let maxSpikeShare: Float = 0.5

    /// The profile of a drawn spike along its length, per unit of k: about 1/r², faded in around
    /// `spikeInnerRadius` and out over the last 40 % of `length`. Scaled so that a spike of
    /// unlimited length carries exactly k / spikeInnerRadius, what a hard 1/r² from
    /// `spikeInnerRadius` outwards would. Same function as `dl_spike_radial` (DistantLights.metal).
    public static func spikeProfile(_ r: Float, length: Float) -> Float {
        func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let t = simd_clamp((x - a) / (b - a), 0, 1)
            return t * t * (3 - 2 * t)
        }
        let inner = smoothstep(0.6 * spikeInnerRadius, 1.4 * spikeInnerRadius, r)
        let outer = 1 - smoothstep(0.6, 1, r / max(length, 1e-3))
        return spikeProfileScale * inner * outer / max(r * r, 0.5 * spikeInnerRadius * spikeInnerRadius)
    }

    /// Normalisation of `spikeProfile` (the unscaled profile integrates to 0.68941 at infinite length).
    public static let spikeProfileScale: Float = 0.9670167

    /// Integral of `spikeProfile` over one spike of `length` pixels: the energy one spike carries,
    /// per unit of k. Midpoint rule in log r with `steps` steps (the shader uses 32, within 0.1 %).
    public static func spikeProfileIntegral(length: Float, steps: Int = 32) -> Float {
        let a = log(0.6 * spikeInnerRadius), b = log(max(length, 0.6 * spikeInnerRadius))
        guard b > a else { return 0 }
        let h = (b - a) / Float(steps)
        var sum: Float = 0
        for i in 0..<steps {
            let r = exp(a + (Float(i) + 0.5) * h)
            sum += spikeProfile(r, length: length) * r * h
        }
        return sum
    }

    /// Share of the light all spikes of `length` pixels carry, as drawn (`spikeProfile`).
    public static func spikeEnergy(coefficient k: SIMD3<Float>, spikes: Int, length: Float) -> SIMD3<Float> {
        guard length > 0.6 * spikeInnerRadius else { return .zero }
        return k * Float(spikes) * spikeProfileIntegral(length: length, steps: 256)
    }

    /// What one light's star does, as DistantLights.metal (`dl_finish`) computes it: the spikes'
    /// share of the light, after the cap, and the factor applied to the spike amplitude.
    /// The core keeps 1 - share, so core + spikes always hold the light's energy.
    public static func starBudget(coefficient k: SIMD3<Float>, spikes: Int, length: Float) -> (share: SIMD3<Float>, amplitudeScale: Float) {
        let share = k * Float(spikes) * spikeProfileIntegral(length: length)
        let most = share.max()
        let scale: Float = most > maxSpikeShare ? maxSpikeShare / most : 1
        return (share * scale, scale)
    }

    /// Radius (output pixels) of bloom level `level`: the levels are 2, 4, 8, … output pixels per texel.
    public static func bloomLevelRadius(_ level: Int) -> Float { pow(2, Float(level + 1)) }

    /// Weights of the bloom levels, per channel, for the whole round part of the glare:
    /// lens scatter (`strength`, falling like r^-`tail`), diffraction from the curved part of
    /// the aperture (r^-3, from the f-number), and halation (a glow of `halationRadius` mm).
    /// Their sum per channel is the share of light the glare takes from the image.
    /// `optics` gives the pixel pitch (needed for halation) and the aperture; `diffraction`
    /// false leaves out only the aperture's diffraction (`Post.diffractionGlare`), not the
    /// film's halation.
    public static func bloomWeights(levels: Int, strength: Float, tail: Float, halation: Float, halationRadius: Float,
                                    optics o: Optics?, diffraction includeDiffraction: Bool = true) -> [SIMD3<Float>] {
        guard levels > 0 else { return [] }
        var w = [SIMD3<Float>](repeating: .zero, count: levels)
        // Lens scatter.
        let scatter = powerLawWeights(levels: levels, tail: tail)
        for i in 0..<levels { w[i] += SIMD3(repeating: max(strength, 0) * scatter[i]) }
        if let o {
            if includeDiffraction {
                // Diffraction from the curved part of the edge (all of it for a round aperture), beyond
                // the smallest level's radius. The straight part is drawn as spikes.
                let round = 1 - o.straightFraction
                let diffraction = round * diffractedBeyond(radius: bloomLevelRadius(0), o)
                let cubic = powerLawWeights(levels: levels, tail: 3)
                for i in 0..<levels { w[i] += diffraction * cubic[i] }
            }
            // Halation: a Gaussian in log-radius around the glow's size in pixels.
            if halation > 0, halationRadius > 0 {
                let target = log2(max(halationRadius / o.pixelPitch, 1))
                var g = (0..<levels).map { i -> Float in
                    let d = (log2(bloomLevelRadius(i)) - target) / 0.7
                    return exp(-0.5 * d * d)
                }
                let sum = max(g.reduce(0, +), 1e-6)
                g = g.map { $0 / sum }
                for i in 0..<levels { w[i] += halation * halationTint * g[i] }
            }
        }
        // Never let the glare take more than `maxStrength` of a channel.
        let total = w.reduce(SIMD3<Float>.zero, +)
        let scale = simd_min(SIMD3(repeating: 1), SIMD3(repeating: maxStrength) / simd_max(total, SIMD3(repeating: 1e-6)))
        return w.map { $0 * scale }
    }

    /// Normalised per-level weights for a kernel falling like r^-tail.
    public static func powerLawWeights(levels: Int, tail: Float) -> [Float] {
        let w = (0..<levels).map { pow(pow(2, Float($0)), 2 - tail) }
        let sum = w.reduce(0, +)
        return w.map { $0 / sum }
    }

    /// The optics of this frame: the camera's lens and aperture, at output resolution.
    static func optics(frame: FrameContext) -> Optics {
        let post = frame.settings.post
        let pixelAngle = 2 * frame.uniforms.tanHalfFovY / max(Float(frame.outputSize.y), 1)
        return Optics(pixelAngle: pixelAngle, focalLength: frame.camera.focalLength, fNumber: frame.camera.aperture,
                      blades: post.apertureBlades, roundness: post.apertureRoundness,
                      rotationDegrees: post.apertureRotation)
    }
}
