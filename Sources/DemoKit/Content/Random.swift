import Foundation
import simd

/// Deterministic random numbers for content generation. One seed → the same
/// world every run. Derive independent streams with `fork(_:)` so that adding
/// code in one generator never shifts the numbers another one sees.
struct ContentRNG: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 ^ 0xD1B5_4A32_D192_ED03 }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// An independent stream for a named sub-generator.
    func fork(_ label: String) -> ContentRNG {
        var h: UInt64 = 0xCBF2_9CE4_8422_2325
        for b in label.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01B3 }
        return ContentRNG(seed: state ^ h)
    }

    /// An independent stream for an integer key (e.g. a tile index), cheap.
    func fork(_ key: Int) -> ContentRNG {
        ContentRNG(seed: state ^ (UInt64(bitPattern: Int64(key)) &* 0xA24B_AED4_963E_E407))
    }

    /// Uniform in [0, 1).
    mutating func unit() -> Float { Float(next() >> 40) * (1.0 / 16_777_216.0) }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(max(1, n))) }
    mutating func chance(_ p: Float) -> Bool { unit() < p }
    /// Roughly normal (sum of three uniforms), mean 0, sd ≈ 1.
    mutating func gauss() -> Float { (unit() + unit() + unit() - 1.5) * 2 }
    mutating func pick<T>(_ a: [T]) -> T { a[int(a.count)] }
}

/// Stateless integer hashes → [0, 1). For per-cell decisions that must not
/// depend on generation order (parallel generation).
enum Hash {
    @inline(__always)
    static func mix(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    @inline(__always)
    static func unit(_ a: Int, _ b: Int = 0, _ c: Int = 0, seed: UInt64 = 0) -> Float {
        let h = mix(UInt64(bitPattern: Int64(a)) &* 0x8CB9_2BA7_2F3D_8DD7
                    ^ mix(UInt64(bitPattern: Int64(b)) &* 0xC2B2_AE3D_27D4_EB4F
                          ^ mix(UInt64(bitPattern: Int64(c)) ^ seed)))
        return Float(h >> 40) * (1.0 / 16_777_216.0)
    }
}
