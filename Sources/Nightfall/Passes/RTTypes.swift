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
    public var scale: UInt32 = 1
    public var flags: UInt32 = 0
    public var pixelOffset = SIMD2<UInt32>()
    public var frame: UInt32 = 0
    public var sampleCount: UInt32 = 0
    public var maxDistance: Float = 100
    public var aoRadius: Float = 1
    public var emissiveClamp: Float = 2000
    public var maxRadiance: Float = 10000
    public var tuning = SIMD4<Float>()
    public var tuning2 = SIMD4<Float>()
    public init() {}
}

/// Which render pixel of each `scale`×`scale` block a half-resolution trace
/// uses on a given frame (cycles through the block over 4 frames).
enum RTPixelPattern {
    static func offset(frame: Int, scale: Int) -> SIMD2<UInt32> {
        guard scale > 1 else { return .zero }
        let pattern: [SIMD2<UInt32>] = [SIMD2(0, 0), SIMD2(1, 1), SIMD2(1, 0), SIMD2(0, 1)]
        return pattern[((frame % 4) + 4) % 4]
    }
}
