import Foundation
import simd

/// Smooth 2D noise for terrain, textures and scatter densities. Gradient
/// (Perlin-style) noise on an integer lattice with a quintic fade, seeded by
/// integer hashing so it is deterministic and thread-safe.
package enum Noise {
    @inline(__always)
    private static func gradient(_ ix: Int32, _ iy: Int32, _ seed: UInt32) -> SIMD2<Float> {
        var h = UInt32(bitPattern: ix) &* 0x27D4_EB2D ^ UInt32(bitPattern: iy) &* 0x1656_67B1 ^ seed &* 0x9E37_79B9
        h ^= h >> 15; h = h &* 0x2C1B_3C6D; h ^= h >> 12; h = h &* 0x297A_2D39; h ^= h >> 15
        let a = Float(h & 0xFFFF) * (2 * .pi / 65536)
        return SIMD2(cos(a), sin(a))
    }

    @inline(__always)
    private static func fade(_ t: Float) -> Float { t * t * t * (t * (t * 6 - 15) + 10) }

    /// Gradient noise in about [-0.7, 0.7], zero at lattice points.
    package static func perlin(_ x: Float, _ y: Float, seed: UInt32 = 0) -> Float {
        let fx = floor(x), fy = floor(y)
        let ix = Int32(truncatingIfNeeded: Int(fx)), iy = Int32(truncatingIfNeeded: Int(fy))
        let dx = x - fx, dy = y - fy
        let g00 = gradient(ix, iy, seed), g10 = gradient(ix &+ 1, iy, seed)
        let g01 = gradient(ix, iy &+ 1, seed), g11 = gradient(ix &+ 1, iy &+ 1, seed)
        let n00 = g00.x * dx + g00.y * dy
        let n10 = g10.x * (dx - 1) + g10.y * dy
        let n01 = g01.x * dx + g01.y * (dy - 1)
        let n11 = g11.x * (dx - 1) + g11.y * (dy - 1)
        let u = fade(dx), v = fade(dy)
        return (n00 + (n10 - n00) * u) + ((n01 + (n11 - n01) * u) - (n00 + (n10 - n00) * u)) * v
    }

    /// Fractal sum, roughly in [-1, 1].
    package static func fbm(_ x: Float, _ y: Float, octaves: Int = 5, lacunarity: Float = 2.0, gain: Float = 0.5, seed: UInt32 = 0) -> Float {
        var sum: Float = 0, amp: Float = 1, freq: Float = 1, norm: Float = 0
        for o in 0..<octaves {
            sum += amp * perlin(x * freq, y * freq, seed: seed &+ UInt32(o) &* 131)
            norm += amp
            amp *= gain
            freq *= lacunarity
        }
        return sum / norm * 1.4
    }

    /// Ridged multifractal in [0, 1]: sharp crests, smooth valleys (mountain ridges).
    package static func ridged(_ x: Float, _ y: Float, octaves: Int = 5, seed: UInt32 = 0) -> Float {
        var sum: Float = 0, amp: Float = 0.5, freq: Float = 1, norm: Float = 0
        var weight: Float = 1
        for o in 0..<octaves {
            var n = 1 - abs(perlin(x * freq, y * freq, seed: seed &+ UInt32(o) &* 977) * 1.4)
            n *= n
            n *= weight
            weight = simd_clamp(n * 1.6, 0, 1)
            sum += n * amp
            norm += amp
            amp *= 0.5
            freq *= 2.03
        }
        return sum / norm
    }

    /// Cheap value noise in [0, 1] on a periodic lattice (for tileable textures).
    package static func tileable(_ x: Float, _ y: Float, period: Int, seed: UInt32 = 0) -> Float {
        let fx = floor(x), fy = floor(y)
        let ix = Int(fx), iy = Int(fy)
        func v(_ a: Int, _ b: Int) -> Float {
            let p = max(1, period)
            let aa = ((a % p) + p) % p, bb = ((b % p) + p) % p
            return Hash.unit(aa, bb, Int(seed))
        }
        let dx = fade(x - fx), dy = fade(y - fy)
        let a = v(ix, iy), b = v(ix + 1, iy), c = v(ix, iy + 1), d = v(ix + 1, iy + 1)
        return (a + (b - a) * dx) + ((c + (d - c) * dx) - (a + (b - a) * dx)) * dy
    }

    /// Tileable fractal value noise in [0, 1].
    package static func tileableFBM(_ x: Float, _ y: Float, period: Int, octaves: Int = 4, seed: UInt32 = 0) -> Float {
        var sum: Float = 0, amp: Float = 1, norm: Float = 0
        var f: Float = 1, p = period
        for o in 0..<octaves {
            sum += amp * tileable(x * f, y * f, period: p, seed: seed &+ UInt32(o) &* 7919)
            norm += amp
            amp *= 0.5
            f *= 2
            p *= 2
        }
        return sum / norm
    }
}
