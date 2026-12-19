import simd

// Swift mirrors of Shaders/ShaderTypes.h. Field order, types and padding must
// match the C header exactly; NightfallTests/ShaderTypesLayoutTests asserts the
// sizes. SIMD3<Float> is 16 bytes, like simd_float3.

public enum NFBufferIndex {
    public static let frame = 0
    public static let scene = 1
    public static let pass = 2
}

public enum NFConstants {
    public static let framesInFlight = 3
    public static let invalidIndex: UInt32 = 0xFFFF_FFFF
    public static let clusterX = 16
    public static let clusterY = 9
    public static let clusterZ = 24
    public static let clusterCount = clusterX * clusterY * clusterZ
    public static let maxLightsPerCluster = 128
    public static let clusterNear: Float = 0.1
    public static let clusterFar: Float = 2000
    public static let maxShadowCascades = 4
    public static let skyLinearDepth: Float = 1.0e8
    /// TLAS instance masks (`NF_RT_MASK_*` in ShaderTypes.h).
    public static let rtMaskOpaque: UInt32 = 0x01
    public static let rtMaskGlass: UInt32 = 0x02
    public static let rtMaskWater: UInt32 = 0x04
    /// Instances with alpha-tested submeshes (and no other bit).
    public static let rtMaskCutout: UInt32 = 0x08
    public static let rtMaskAll: UInt32 = 0xFF
    /// Instances that are ray traced but cast no shadow carry their kind bits
    /// shifted up by this much (`NF_RT_MASK_NO_SHADOW_SHIFT`): shadow and
    /// visibility rays leave them out, every other ray still hits them.
    public static let rtMaskNoShadowShift: UInt32 = 4
}

public struct NFFrameFlags: OptionSet {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let historyInvalid = NFFrameFlags(rawValue: 1 << 0)
    public static let rayTracing = NFFrameFlags(rawValue: 1 << 1)
    public static let renderSizeChanged = NFFrameFlags(rawValue: 1 << 2)
}

public struct NFFrameUniforms {
    public var view = matrix_identity_float4x4
    public var proj = matrix_identity_float4x4
    public var viewProj = matrix_identity_float4x4
    public var invView = matrix_identity_float4x4
    public var invProj = matrix_identity_float4x4
    public var invViewProj = matrix_identity_float4x4
    public var viewProjNoJitter = matrix_identity_float4x4
    public var invViewProjNoJitter = matrix_identity_float4x4
    public var prevView = matrix_identity_float4x4
    public var prevViewProj = matrix_identity_float4x4
    public var prevViewProjNoJitter = matrix_identity_float4x4
    public var cameraPosition = SIMD4<Float>(repeating: 0)
    public var prevCameraPosition = SIMD4<Float>(repeating: 0)
    public var jitter = SIMD2<Float>(repeating: 0)
    public var prevJitter = SIMD2<Float>(repeating: 0)
    public var jitterPixels = SIMD2<Float>(repeating: 0)
    public var renderSize = SIMD2<Float>(repeating: 1)
    public var invRenderSize = SIMD2<Float>(repeating: 1)
    public var outputSize = SIMD2<Float>(repeating: 1)
    public var invOutputSize = SIMD2<Float>(repeating: 1)
    public var renderCapacity = SIMD2<Float>(repeating: 1)
    public var time: Float = 0
    public var deltaTime: Float = 0
    public var exposure: Float = 1
    public var ev100: Float = 0
    public var nearPlane: Float = 0.1
    public var tanHalfFovY: Float = 1
    public var aspect: Float = 1
    public var renderScale: Float = 1
    public var frameIndex: UInt32 = 0
    public var debugView: UInt32 = 0
    public var flags: UInt32 = 0
    public var _pad1: UInt32 = 0
    public var invRenderCapacity = SIMD2<Float>(repeating: 1)
    public var prevRenderSize = SIMD2<Float>(repeating: 1)
    public var farExposure = SIMD4<Float>(0, 40, 400, 0)
    public init() {}
}

public struct NFVertex {
    public var position: SIMD3<Float>
    public var normal: SIMD3<Float>
    public var tangent: SIMD4<Float>
    public var uv0: SIMD2<Float>
    public var color: UInt32
    public var _pad: UInt32 = 0

    public init(position: SIMD3<Float>, normal: SIMD3<Float>, tangent: SIMD4<Float> = SIMD4(1, 0, 0, 1),
                uv0: SIMD2<Float> = .zero, color: UInt32 = 0xFFFF_FFFF) {
        self.position = position
        self.normal = normal
        self.tangent = tangent
        self.uv0 = uv0
        self.color = color
    }
}

public struct NFSubmesh {
    public var indexOffset: UInt32 = 0
    public var indexCount: UInt32 = 0
    public var vertexOffset: UInt32 = 0
    public var materialIndex: UInt32 = 0
    public init() {}
}

public struct NFInstance {
    public var modelMatrix = matrix_identity_float4x4
    public var prevModelMatrix = matrix_identity_float4x4
    public var normalMatrix = matrix_identity_float4x4
    public var boundsMin = SIMD4<Float>(repeating: 0)
    public var boundsMax = SIMD4<Float>(repeating: 0)
    public var firstSubmesh: UInt32 = 0
    public var submeshCount: UInt32 = 0
    public var materialOffset: UInt32 = 0
    public var flags: UInt32 = 0
    public init() {}
}

public struct NFMaterial {
    public var baseColor = SIMD4<Float>(1, 1, 1, 1)
    public var emissive = SIMD4<Float>(repeating: 0)
    public var transmission = SIMD4<Float>(repeating: 0)
    public var windowParams = SIMD4<Float>(repeating: 0)
    public var windowEmission = SIMD4<Float>(repeating: 0)
    public var roughness: Float = 0.5
    public var metallic: Float = 0
    public var normalScale: Float = 1
    public var occlusionStrength: Float = 1
    public var alphaCutoff: Float = 0.5
    public var ior: Float = 1.5
    public var _pad0: Float = 0
    public var _pad1: Float = 0
    public var baseColorTexture: Int32 = -1
    public var normalTexture: Int32 = -1
    public var ormTexture: Int32 = -1
    public var emissiveTexture: Int32 = -1
    public var shadingModel: UInt32 = 0
    public var alphaMode: UInt32 = 0
    public var flags: UInt32 = 0
    public var _pad2: UInt32 = 0
    public init() {}
}

public struct NFAreaLight {
    public var position = SIMD4<Float>(repeating: 0)
    public var right = SIMD4<Float>(repeating: 0)
    public var up = SIMD4<Float>(repeating: 0)
    public var forward = SIMD4<Float>(repeating: 0)
    public var luminance = SIMD4<Float>(repeating: 0)
    public var shape: UInt32 = 0
    public var textureIndex: Int32 = -1
    public var shadowIndex: Int32 = -1
    public var flags: UInt32 = 0
    public init() {}
}

public struct NFDistantLight {
    public var positionSize = SIMD4<Float>(repeating: 0)
    public var colorSeed = SIMD4<Float>(repeating: 0)
    public init() {}
}

public struct NFDistantLightTile {
    public var boundsMin = SIMD4<Float>(repeating: 0)
    public var boundsMax = SIMD4<Float>(repeating: 0)
    public var firstLight: UInt32 = 0
    public var lightCount: UInt32 = 0
    public var _pad0: UInt32 = 0
    public var _pad1: UInt32 = 0
    public init() {}
}

public struct NFWaterSurface {
    public var transform = matrix_identity_float4x4
    public var extent = SIMD4<Float>(repeating: 0)
    public var waves = SIMD4<Float>(repeating: 0)
    public var waveDirection = SIMD4<Float>(repeating: 0)
    public var absorption = SIMD4<Float>(repeating: 0)
    public var scattering = SIMD4<Float>(repeating: 0)
    public init() {}
}

public struct NFSceneUniforms {
    public var moonDirection = SIMD4<Float>(0, 1, 0, 0)
    public var moonColor = SIMD4<Float>(1, 1, 1, 1)
    public var sunDirection = SIMD4<Float>(0, -1, 0, 0)
    public var skyGlow = SIMD4<Float>(repeating: 0)
    public var ambient = SIMD4<Float>(repeating: 0)
    public var fogParams = SIMD4<Float>(repeating: 0)
    public var fogAlbedo = SIMD4<Float>(repeating: 0)
    public var atmosphere = SIMD4<Float>(repeating: 0)
    public var clouds = SIMD4<Float>(repeating: 0)
    public var wind = SIMD4<Float>(repeating: 0)
    public var stars = SIMD4<Float>(repeating: 0)
    public var cityEmissionBounds = SIMD4<Float>(repeating: 0)
    public var directionalLight = SIMD4<Float>(0, 1, 0, 0)
    public var directionalColor = SIMD4<Float>(1, 1, 1, 0)
    public var cityEmissionScale: Float = 0
    public var cityEmissionTexture: Int32 = -1
    public var moonAngularRadius: Float = 0
    public var time: Float = 0
    public var areaLightCount: UInt32 = 0
    public var distantLightCount: UInt32 = 0
    public var distantLightTileCount: UInt32 = 0
    public var instanceCount: UInt32 = 0
    public var materialCount: UInt32 = 0
    public var waterSurfaceCount: UInt32 = 0
    public var textureCount: UInt32 = 0
    public var flags: UInt32 = 0
    public var planetDirection = SIMD4<Float>(0, 1, 0, 0)
    public var planetRadiance = SIMD4<Float>(repeating: 0)
    public var sceneExtent = SIMD4<Float>(repeating: 0)
    public init() {}
}

public struct NFDrawData {
    public var instanceIndex: UInt32 = 0
    public var submeshIndex: UInt32 = 0
    public var materialIndex: UInt32 = 0
    public var flags: UInt32 = 0
    public init(instanceIndex: UInt32 = 0, submeshIndex: UInt32 = 0, materialIndex: UInt32 = 0, flags: UInt32 = 0) {
        self.instanceIndex = instanceIndex
        self.submeshIndex = submeshIndex
        self.materialIndex = materialIndex
        self.flags = flags
    }
}

public struct NFShadowData {
    public var cascadeViewProj: (simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4) =
        (matrix_identity_float4x4, matrix_identity_float4x4, matrix_identity_float4x4, matrix_identity_float4x4)
    public var cascadeSplits = SIMD4<Float>(repeating: 0)
    public var cascadeTexelWorldSize = SIMD4<Float>(repeating: 0)
    public var params = SIMD4<Float>(repeating: 0)
    public var cascadeCount: UInt32 = 0
    public var localShadowCount: UInt32 = 0
    public var rayHitBias: Float = 0
    /// NFShadowFlags (ShaderTypes.h).
    public var flags: UInt32 = 0
    public init() {}
    public static let flagNarrowFilterWithoutBlockers: UInt32 = 1 << 0
    public static let flagFittedHeight: UInt32 = 1 << 1
}

public struct NFLocalShadow {
    public var viewProj = matrix_identity_float4x4
    public var atlasRect = SIMD4<Float>(repeating: 0)
    public var params = SIMD4<Float>(repeating: 0)
    public init() {}
}

public struct NFExposure {
    public var exposure: Float = 1
    public var ev100: Float = 0
    public var averageLuminance: Float = 0
    public var _pad: Float = 0
    public init() {}
}

public struct NFClusterEntry {
    public var offset: UInt32 = 0
    public var count: UInt32 = 0
    public init() {}
}

/// CPU view of the scene argument buffer. Each field is a GPU address
/// (`MTLBuffer.gpuAddress + offset`) except `accelerationStructure`, which is
/// an `MTLResourceID`.
public struct NFSceneResources {
    public var uniforms: UInt64 = 0
    public var vertices: UInt64 = 0
    public var indices: UInt64 = 0
    public var submeshes: UInt64 = 0
    public var instances: UInt64 = 0
    public var instanceMaterials: UInt64 = 0
    public var materials: UInt64 = 0
    public var areaLights: UInt64 = 0
    public var distantLights: UInt64 = 0
    public var distantLightTiles: UInt64 = 0
    public var waterSurfaces: UInt64 = 0
    public var textures: UInt64 = 0
    public var accelerationStructure: UInt64 = 0
    public var _pad: UInt64 = 0
    public init() {}
}
