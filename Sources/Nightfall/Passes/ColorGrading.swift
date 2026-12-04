import Foundation
import simd

/// CPU-side colour science for OutputPass: the display tone curve, white
/// balance and the built-in 3D grade LUTs. Kept apart from the pass so it can
/// be unit tested.
public enum ColorGrading {
    // MARK: Tone curve

    /// Parameters of the log-domain sigmoid used by the AgX-style transform.
    /// Above the pivot: y = yp + S·h(slope·(x − xp)/S, shoulderPower); below:
    /// y = yp − T·h(slope·(xp − x)/T, toePower), with h(t, p) = t / (1 + t^p)^(1/p).
    /// S and T are solved so the curve reaches exactly 1 at x = 1 and 0 at x = 0.
    public struct ToneCurve: Equatable {
        public var log2Min: Float
        public var log2Max: Float
        public var pivotX: Float
        public var pivotY: Float
        public var slope: Float
        public var toePower: Float
        public var shoulderPower: Float
        public var toeScale: Float
        public var shoulderScale: Float

        /// Evaluates the curve (encoded x in [0, 1] → encoded y in [0, 1]); mirrors `tone_curve` in Output.metal.
        public func evaluate(_ x: Float) -> Float {
            if x >= pivotX { return pivotY + shoulderScale * ColorGrading.hyperbolic(slope * (x - pivotX) / shoulderScale, shoulderPower) }
            return pivotY - toeScale * ColorGrading.hyperbolic(slope * (pivotX - x) / toeScale, toePower)
        }
    }

    static func hyperbolic(_ t: Float, _ p: Float) -> Float {
        t / pow(1 + pow(t, p), 1 / p)
    }

    /// Solves S·h(a/S, p) = target for S (the expression grows with S towards a, so bisection works).
    static func solveScale(span: Float, slope: Float, target: Float, power: Float) -> Float {
        let a = slope * span
        guard a > target * 1.0001 else { return 1e6 }   // too shallow to bend: effectively linear
        var lo: Float = log(1e-5), hi: Float = log(1e6)
        for _ in 0..<80 {
            let mid = 0.5 * (lo + hi)
            let s = exp(mid)
            if s * hyperbolic(a / s, power) < target { lo = mid } else { hi = mid }
        }
        return exp(0.5 * (lo + hi))
    }

    /// The display curve for SDR (`headroom` 1) or EDR (`headroom` > 1, extended top end,
    /// middle grey kept at the same absolute display level).
    public static func toneCurve(contrast: Float, shoulder: Float, headroom: Float = 1) -> ToneCurve {
        let log2Min: Float = -12.47393
        let sdrMax: Float = 4.026069
        let h = max(headroom, 1)
        let log2Max = sdrMax + log2(h)
        let grey: Float = 0.18
        let pivotX = (log2(grey) - log2Min) / (log2Max - log2Min)
        let sdrPivotY: Float = 0.46                       // 0.46^2.2 ≈ 0.18 display-linear
        let pivotY = pow(pow(sdrPivotY, 2.2) / h, 1 / 2.2)
        let sdrSlope: Float = 2.3 * max(contrast, 0.2)
        // Keep the same photographic contrast (d ln Y / d ln L) at the pivot in EDR.
        let slope = sdrSlope * (pivotY / sdrPivotY) * ((log2Max - log2Min) / (sdrMax - log2Min))
        let shoulderPower = 1.55 / max(shoulder, 0.25)
        let toePower: Float = 1.35
        let toeScale = solveScale(span: pivotX, slope: slope, target: pivotY, power: toePower)
        let shoulderScale = solveScale(span: 1 - pivotX, slope: slope, target: 1 - pivotY, power: shoulderPower)
        return ToneCurve(log2Min: log2Min, log2Max: log2Max, pivotX: pivotX, pivotY: pivotY, slope: slope,
                         toePower: toePower, shoulderPower: shoulderPower, toeScale: toeScale, shoulderScale: shoulderScale)
    }

    // MARK: White balance

    /// CIE xy of a Planckian radiator (Kim et al. cubic spline), 1667–25000 K.
    public static func planckianXY(kelvin: Float) -> SIMD2<Float> {
        let t = simd_clamp(kelvin, 1667, 25000)
        let t2 = t * t, t3 = t2 * t
        let x: Float = t <= 4000
            ? -0.2661239e9 / t3 - 0.2343589e6 / t2 + 0.8776956e3 / t + 0.179910
            : -3.0258469e9 / t3 + 2.1070379e6 / t2 + 0.2226347e3 / t + 0.240390
        let x2 = x * x, x3 = x2 * x
        let y: Float
        if t <= 2222 { y = -1.1063814 * x3 - 1.34811020 * x2 + 2.18555832 * x - 0.20219683 }
        else if t <= 4000 { y = -0.9549476 * x3 - 1.37418593 * x2 + 2.09137015 * x - 0.16748867 }
        else { y = 3.0817580 * x3 - 5.87338670 * x2 + 3.75112997 * x - 0.37001483 }
        return SIMD2(x, y)
    }

    static let rgbToXYZ = simd_float3x3(rows: [SIMD3(0.4124564, 0.3575761, 0.1804375),
                                               SIMD3(0.2126729, 0.7151522, 0.0721750),
                                               SIMD3(0.0193339, 0.1191920, 0.9503041)])
    static let xyzToRGB = rgbToXYZ.inverse
    static let cat02 = simd_float3x3(rows: [SIMD3(0.7328, 0.4296, -0.1624),
                                            SIMD3(-0.7036, 1.6975, 0.0061),
                                            SIMD3(0.0030, 0.0136, 0.9834)])

    /// Linear Rec.709 matrix that renders a surface lit by `kelvin` light as neutral
    /// (von Kries adaptation in CAT02 space). 6500 K with no tint is the identity.
    /// `tint` > 0 moves towards magenta (removes a green cast).
    public static func whiteBalanceMatrix(kelvin: Float, tint: Float) -> simd_float3x3 {
        func xyz(_ xy: SIMD2<Float>) -> SIMD3<Float> { SIMD3(xy.x / xy.y, 1, (1 - xy.x - xy.y) / xy.y) }
        var src = planckianXY(kelvin: kelvin)
        src.y += tint * 0.02
        let dst = planckianXY(kelvin: 6500)
        let lmsSrc = cat02 * xyz(src)
        let lmsDst = cat02 * xyz(dst)
        let gain = simd_float3x3(diagonal: lmsDst / lmsSrc)
        let m = rgbToXYZ.inverse * cat02.inverse * gain * cat02 * rgbToXYZ
        return m
    }

    // MARK: Grade LUTs

    /// RGBA LUT data (`size`³ entries, red fastest) in gamma-2.2 display encoding.
    public static func lut(_ grade: RenderSettings.Post.ColorGrade, size: Int = 32) -> [SIMD4<Float>] {
        var data = [SIMD4<Float>](repeating: .zero, count: size * size * size)
        let n = Float(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let c = SIMD3(Float(r) / n, Float(g) / n, Float(b) / n)
                    let out: SIMD3<Float>
                    switch grade {
                    case .neutral: out = c
                    case .nightFilm: out = nightFilm(c)
                    }
                    data[(b * size + g) * size + r] = SIMD4(out, 1)
                }
            }
        }
        return data
    }

    /// The "night film" look, on gamma-2.2 encoded display values: a gentle toe (shadows roll into
    /// black instead of being cut; black itself stays at 0), cool shadows and warm highlights done
    /// with multiplicative gains (so black is never tinted or lifted), a little less saturation in the
    /// deep shadows and a little more in the mid-tones.
    static func nightFilm(_ c: SIMD3<Float>) -> SIMD3<Float> {
        let w709 = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        // Gentle toe: blend towards x²/(x+k)·(1+k), which keeps 0 → 0 and 1 → 1.
        let k: Float = 0.06
        var x = c.map { v in v + 0.35 * (v * v / (v + k) * (1 + k) - v) }
        let l = simd_dot(x, w709)
        let shadows = 1 - smoothstep(0.0, 0.5, l)
        let highlights = smoothstep(0.45, 1.0, l)
        x *= SIMD3<Float>(1, 1, 1) + shadows * SIMD3(-0.05, 0.0, 0.07) + highlights * SIMD3(0.045, 0.008, -0.06)
        // Saturation: −15 % in deep shadows, +6 % in the mid-tones.
        let l2 = simd_dot(x, w709)
        let mid = 1 - abs(l2 - 0.5) * 2
        let sat = 1 - 0.15 * shadows * shadows + 0.06 * max(mid, 0)
        x = SIMD3(repeating: l2) + (x - SIMD3(repeating: l2)) * sat
        return simd_clamp(x, SIMD3(repeating: 0), SIMD3(repeating: 1))
    }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = simd_clamp((x - a) / (b - a), 0, 1)
        return t * t * (3 - 2 * t)
    }
}

private extension SIMD3 where Scalar == Float {
    func map(_ f: (Float) -> Float) -> SIMD3<Float> { SIMD3(f(x), f(y), f(z)) }
}
