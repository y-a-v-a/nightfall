import simd

// Swift mirrors of Shaders/RTTypes.h (ray tracing group: DiffuseGIPass,
// ReflectionPass, the irradiance cache). Field order and sizes must match the
// header; NightfallTests/RTTypesLayoutTests checks them against Metal.

public enum RTConstants {
    public static let cacheResolution = 32
    public static let cacheCascades = 3
    public static let probesPerCascade = cacheResolution * cacheResolution * cacheResolution
    public static let cacheRays = 32
    public static let cacheVisibilityTexels = 8 * 8
}

/// RTPassParams.flags
public struct RTPassFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let screenTrace = RTPassFlags(rawValue: 1 << 0)
    public static let rayTrace = RTPassFlags(rawValue: 1 << 1)
    public static let cache = RTPassFlags(rawValue: 1 << 2)
    public static let skyLUT = RTPassFlags(rawValue: 1 << 3)
    public static let history = RTPassFlags(rawValue: 1 << 4)
    public static let denoise = RTPassFlags(rawValue: 1 << 5)
    public static let glass = RTPassFlags(rawValue: 1 << 6)
    public static let shadowMaps = RTPassFlags(rawValue: 1 << 7)
    public static let fog = RTPassFlags(rawValue: 1 << 8)
    public static let prior = RTPassFlags(rawValue: 1 << 9)
    public static let panorama = RTPassFlags(rawValue: 1 << 10)
}

public struct RTCacheProbe {
    public var shR = SIMD4<Float>()
    public var shG = SIMD4<Float>()
    public var shB = SIMD4<Float>()
    public var coord = SIMD4<Int32>()
    public init() {}
}

public struct RTCacheParams {
    public var base0 = SIMD4<Int32>()
    public var base1 = SIMD4<Int32>()
    public var base2 = SIMD4<Int32>()
    public var spacing = SIMD4<Float>()
    public var info = SIMD4<UInt32>()
    public var tuning = SIMD4<Float>()
    public init() {}
}

public struct RTCacheUpdate {
    public var period = SIMD4<UInt32>()
    public var phase = SIMD4<UInt32>()
    public var count = SIMD4<UInt32>()
    public var firstGroup = SIMD4<UInt32>()
    public init() {}
}

public struct RTPassParams {
    public var traceSize = SIMD2<UInt32>()
    public var scale = SIMD2<UInt32>(1, 1)
    public var pixelOffset = SIMD2<UInt32>()
    public var flags: UInt32 = 0
    public var frame: UInt32 = 0
    public var sampleCount: UInt32 = 0
    public var maxDistance: Float = 100
    public var aoRadius: Float = 1
    public var emissiveClamp: Float = 2000
    public var maxRadiance: Float = 10000
    var _pad0: UInt32 = 0, _pad1: UInt32 = 0, _pad2: UInt32 = 0
    public var tuning = SIMD4<Float>()
    public var tuning2 = SIMD4<Float>()
    public init() {}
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
