import simd

// Swift mirrors of Shaders/RTTypes.h (ray tracing group: DiffuseGIPass,
// ReflectionPass, the irradiance cache). Field order and sizes must match the
// header; NightfallTests/RTTypesLayoutTests checks them against Metal.

internal enum RTConstants {
    static let cacheResolution = 32
    static let cacheCascades = 3
    static let probesPerCascade = cacheResolution * cacheResolution * cacheResolution
    static let cacheRays = 32
    static let cacheVisibilityTexels = 8 * 8
}

/// RTPassParams.flags
internal struct RTPassFlags: OptionSet, Sendable {
    let rawValue: UInt32
    init(rawValue: UInt32) { self.rawValue = rawValue }
    static let screenTrace = RTPassFlags(rawValue: 1 << 0)
    static let rayTrace = RTPassFlags(rawValue: 1 << 1)
    static let cache = RTPassFlags(rawValue: 1 << 2)
    static let skyLUT = RTPassFlags(rawValue: 1 << 3)
    static let history = RTPassFlags(rawValue: 1 << 4)
    static let denoise = RTPassFlags(rawValue: 1 << 5)
    static let glass = RTPassFlags(rawValue: 1 << 6)
    static let shadowMaps = RTPassFlags(rawValue: 1 << 7)
    static let fog = RTPassFlags(rawValue: 1 << 8)
    static let prior = RTPassFlags(rawValue: 1 << 9)
    static let panorama = RTPassFlags(rawValue: 1 << 10)
}

internal struct RTCacheProbe {
    var shR = SIMD4<Float>()
    var shG = SIMD4<Float>()
    var shB = SIMD4<Float>()
    var coord = SIMD4<Int32>()
    init() {}
}

internal struct RTCacheParams {
    var base0 = SIMD4<Int32>()
    var base1 = SIMD4<Int32>()
    var base2 = SIMD4<Int32>()
    var spacing = SIMD4<Float>()
    var info = SIMD4<UInt32>()
    var tuning = SIMD4<Float>()
    init() {}
}

internal struct RTCacheUpdate {
    var period = SIMD4<UInt32>()
    var phase = SIMD4<UInt32>()
    var count = SIMD4<UInt32>()
    var firstGroup = SIMD4<UInt32>()
    init() {}
}

internal struct RTPassParams {
    var traceSize = SIMD2<UInt32>()
    var scale = SIMD2<UInt32>(1, 1)
    var pixelOffset = SIMD2<UInt32>()
    var flags: UInt32 = 0
    var frame: UInt32 = 0
    var sampleCount: UInt32 = 0
    var maxDistance: Float = 100
    var aoRadius: Float = 1
    var emissiveClamp: Float = 2000
    var maxRadiance: Float = 10000
    var _pad0: UInt32 = 0, _pad1: UInt32 = 0, _pad2: UInt32 = 0
    var tuning = SIMD4<Float>()
    var tuning2 = SIMD4<Float>()
    init() {}
}

extension RenderPass {
    /// The firefly clamp of a ray-traced pass (largest luminance one ray may return): `base`
    /// (the pass's night-time value, 4000 nits), or twice the luminance the camera's exposure
    /// maps to 1, whichever is higher. At night (EV100 around 0) that is `base`; in daylight
    /// (EV100 14–15, a sunlit white wall at 40 000 nits) a fixed 4000 would darken every bright
    /// bounce and reflection, so the clamp follows the exposure.
    static func fireflyClamp(_ frame: FrameContext, base: Float = 4000) -> Float {
        max(base, 2 / max(frame.uniforms.exposure, 1e-12))
    }
}

/// Which render pixel of each block a reduced-resolution trace uses on a given
/// frame. The order visits every pixel of the block once per cycle and keeps
/// consecutive picks far apart (2x2: diagonal first; 4x4: Bayer order).
enum RTPixelPattern {
    static let pattern2x2: [SIMD2<UInt32>] = [SIMD2(0, 0), SIMD2(1, 1), SIMD2(1, 0), SIMD2(0, 1)]
    static let pattern4x4: [SIMD2<UInt32>] = {
        let bayer: [[Int]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
        var out = [SIMD2<UInt32>](repeating: .zero, count: 16)
        for y in 0..<4 { for x in 0..<4 { out[bayer[y][x]] = SIMD2(UInt32(x), UInt32(y)) } }
        return out
    }()

    static func offset(frame: Int, block: SIMD2<Int>) -> SIMD2<UInt32> {
        func pick(_ p: [SIMD2<UInt32>]) -> SIMD2<UInt32> { p[((frame % p.count) + p.count) % p.count] }
        switch (block.x, block.y) {
        case (1, 1): return .zero
        case (2, 1): return pick([SIMD2(0, 0), SIMD2(1, 0)])
        case (2, 2): return pick(pattern2x2)
        case (4, 4): return pick(pattern4x4)
        default: return SIMD2(UInt32(((frame % block.x) + block.x) % block.x), 0)
        }
    }

    /// Kept for callers that use square blocks.
    static func offset(frame: Int, scale: Int) -> SIMD2<UInt32> { offset(frame: frame, block: SIMD2(scale, scale)) }
}
