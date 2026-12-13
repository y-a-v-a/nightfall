import Foundation
import simd

/// Small numeric helpers for the terrain code. Everything here is pure and
/// thread-safe: heights are evaluated in parallel by the mesh builder.
enum TMath {
    @inline(__always)
    static func smoothstep(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    @inline(__always)
    static func clamp01(_ v: Float) -> Float { min(max(v, 0), 1) }

    @inline(__always)
    static func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

    /// Polynomial smooth minimum: rounds the crease where two surfaces meet over `k`.
    @inline(__always)
    static func smin(_ a: Float, _ b: Float, _ k: Float) -> Float {
        guard k > 1e-9 else { return min(a, b) }
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k * 0.25
    }

    /// Cubic smooth minimum: C2, so no curvature step shows as a ring under grazing light.
    @inline(__always)
    static func smin3(_ a: Float, _ b: Float, _ k: Float) -> Float {
        guard k > 1e-9 else { return min(a, b) }
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * h * k * (1.0 / 6.0)
    }

    /// 32-bit integer hash (lowbias32).
    @inline(__always)
    static func hash(_ x: UInt32) -> UInt32 {
        var h = x
        h ^= h >> 16; h = h &* 0x7FEB_352D
        h ^= h >> 15; h = h &* 0x846C_A68B
        h ^= h >> 16
        return h
    }

    @inline(__always)
    static func hash(_ a: Int32, _ b: Int32, _ c: UInt32) -> UInt32 {
        hash(UInt32(bitPattern: a) &* 0x9E37_79B1 ^ hash(UInt32(bitPattern: b) &* 0x85EB_CA77 ^ hash(c)))
    }

    /// Uniform [0, 1) from a hash state, advancing it.
    @inline(__always)
    static func next(_ state: inout UInt32) -> Float {
        state = hash(state &+ 0x9E37_79B9)
        return Float(state >> 8) * (1.0 / 16_777_216.0)
    }

    /// Smooth 2D value noise in [0, 1] with unit cells.
    @inline(__always)
    static func valueNoise(_ p: SIMD2<Float>, seed: UInt32) -> Float {
        let i = SIMD2<Float>(floor(p.x), floor(p.y))
        let f = p - i
        let ix = Int32(truncatingIfNeeded: Int(i.x)), iz = Int32(truncatingIfNeeded: Int(i.y))
        @inline(__always) func h(_ a: Int32, _ b: Int32) -> Float { Float(hash(a, b, seed) >> 8) * (1.0 / 16_777_216.0) }
        let u = f * f * (3 - 2 * f)
        let a = h(ix, iz), b = h(ix &+ 1, iz), c = h(ix, iz &+ 1), d = h(ix &+ 1, iz &+ 1)
        return lerp(lerp(a, b, u.x), lerp(c, d, u.x), u.y)
    }

    /// Clods: one jittered round lump of random size and height per unit cell, crowded so they
    /// touch, with a crease where two meet (the larger wins). 0 in the gaps … 1 on a full lump.
    @inline(__always)
    static func clods(_ p: SIMD2<Float>, seed: UInt32) -> Float {
        let ix = Int32(truncatingIfNeeded: Int(floor(p.x))), iz = Int32(truncatingIfNeeded: Int(floor(p.y)))
        var best: Float = 0
        for dz: Int32 in -1...1 {
            for dx: Int32 in -1...1 {
                let cx = ix &+ dx, cz = iz &+ dz
                var s = hash(cx, cz, seed)
                let c = SIMD2(Float(cx) + next(&s), Float(cz) + next(&s))
                let r = 0.45 + 0.45 * next(&s)
                let d2 = simd_length_squared(p - c) / (r * r)
                guard d2 < 1 else { continue }
                let k = 1 - d2
                best = max(best, (0.3 + 0.7 * next(&s)) * k * k)
            }
        }
        return best
    }

    /// Periodic 1D value noise in [0, 1] over `period` cells (smooth, wraps exactly).
    @inline(__always)
    static func periodicNoise(_ t: Float, period: Int, seed: UInt32) -> Float {
        let f = t - floor(t)
        let x = f * Float(period)
        let i = Int(x) % period
        let j = (i + 1) % period
        let a = Float(hash(UInt32(i) ^ seed &* 0x2C1B_3C6D) >> 8) * (1.0 / 16_777_216.0)
        let b = Float(hash(UInt32(j) ^ seed &* 0x2C1B_3C6D) >> 8) * (1.0 / 16_777_216.0)
        let u = x - floor(x)
        let s = u * u * (3 - 2 * u)
        return a + (b - a) * s
    }

    /// Distance from p to segment ab and the parameter along it.
    @inline(__always)
    static func segmentDistance(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> (Float, Float) {
        let ab = b - a
        let t = min(max(simd_dot(p - a, ab) / max(simd_length_squared(ab), 1e-12), 0), 1)
        return (simd_distance(p, a + ab * t), t)
    }

    /// Distance from p to a polyline.
    static func polylineDistance(_ p: SIMD2<Float>, _ pts: [SIMD2<Float>]) -> Float {
        var d = Float.greatestFiniteMagnitude
        for i in 0..<(pts.count - 1) { d = min(d, segmentDistance(p, pts[i], pts[i + 1]).0) }
        return d
    }
}
