import simd

/// A light with a physical emitting surface, evaluated per pixel by
/// DeferredLightingPass. Emission is the luminance of the surface in nits.
///
/// Local frame: the emitter lies in its local XY plane and emits towards its
/// local -Z (like a camera looks down -Z). Spot lights point down -Z.
public struct AreaLight: Sendable {
    public enum Shape: Equatable, Sendable {
        /// Rectangle `width` (local X) × `height` (local Y).
        case rect(width: Float, height: Float)
        case disk(radius: Float)
        /// Capsule along local X.
        case tube(length: Float, radius: Float)
        case sphere(radius: Float)
        /// Disk emitter of `radius` restricted to a cone (angles in radians, full cone half-angles).
        case spot(radius: Float, innerAngle: Float, outerAngle: Float)
    }

    public enum ShadowMode: UInt32, Sendable {
        case none = 0
        /// Rendered once into the atlas and reused (static fixtures).
        case cached = 1
        /// Re-rendered when the budget allows.
        case dynamic = 2
    }

    public var shape: Shape
    public var transform: simd_float4x4
    /// Normalised linear colour.
    public var color: SIMD3<Float>
    /// Surface luminance (nits).
    public var luminance: Float
    /// Optional emission texture (multiplies colour across the surface).
    public var texture: TextureID?
    /// Distance (m) beyond which the light is ignored.
    public var range: Float
    public var shadowMode: ShadowMode
    /// Contributes to volumetric fog.
    public var volumetric: Bool
    /// Rect and disk lights emit from both faces.
    public var twoSided: Bool

    public init(shape: Shape, transform: simd_float4x4, color: SIMD3<Float> = SIMD3(1, 1, 1), luminance: Float,
                texture: TextureID? = nil, range: Float = 30, shadowMode: ShadowMode = .none,
                volumetric: Bool = true, twoSided: Bool = false) {
        self.shape = shape
        self.transform = transform
        self.color = color
        self.luminance = luminance
        self.texture = texture
        self.range = range
        self.shadowMode = shadowMode
        self.volumetric = volumetric
        self.twoSided = twoSided
    }

    /// A transform that places a light at `position` emitting along
    /// `direction` (its local -Z), with local +Y as close to `up` as possible.
    /// Works for straight-down lights too.
    public static func transform(at position: SIMD3<Float>, facing direction: SIMD3<Float>,
                                 up: SIMD3<Float> = SIMD3(0, 1, 0)) -> simd_float4x4 {
        let z = -simd_normalize(direction)                 // local +Z points away from the emission
        var x = simd_cross(up, z)
        if simd_length_squared(x) < 1e-10 { x = simd_cross(SIMD3(0, 0, 1), z) }   // facing straight up or down
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        return simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(position, 1)))
    }

    /// Emitting area (m²) of one face.
    public var area: Float {
        switch shape {
        case .rect(let w, let h): return w * h
        case .disk(let r), .spot(let r, _, _): return .pi * r * r
        case .tube(let l, let r): return 2 * .pi * r * l + 4 * .pi * r * r
        case .sphere(let r): return 4 * .pi * r * r
        }
    }

    /// Luminous intensity (cd) straight along the emission direction, for
    /// back-of-envelope checks: luminance × projected area.
    public var peakIntensity: Float {
        switch shape {
        case .rect, .disk, .spot: return luminance * area
        case .tube(let l, let r): return luminance * (2 * r * l + .pi * r * r)
        case .sphere(let r): return luminance * .pi * r * r
        }
    }

    var gpu: NFAreaLight {
        var g = NFAreaLight()
        let m = transform
        let x = simd_normalize(m.columns.0.xyz)
        let y = simd_normalize(m.columns.1.xyz)
        let z = simd_normalize(m.columns.2.xyz)
        let sx = simd_length(m.columns.0.xyz)
        let sy = simd_length(m.columns.1.xyz)
        g.position = SIMD4(m.translation, range)
        g.forward = SIMD4(-z, -1)
        g.luminance = SIMD4(color * luminance, -1)
        switch shape {
        case .rect(let w, let h):
            g.shape = 0
            g.right = SIMD4(x, 0.5 * w * sx); g.up = SIMD4(y, 0.5 * h * sy)
        case .disk(let r):
            g.shape = 1
            g.right = SIMD4(x, r * sx); g.up = SIMD4(y, 0)
        case .tube(let l, let r):
            g.shape = 2
            g.right = SIMD4(x, 0.5 * l * sx); g.up = SIMD4(y, r)
        case .sphere(let r):
            g.shape = 3
            g.right = SIMD4(x, r * sx); g.up = SIMD4(y, 0)
        case .spot(let r, let inner, let outer):
            g.shape = 4
            g.right = SIMD4(x, r * sx); g.up = SIMD4(y, 0)
            g.forward.w = cos(outer)
            g.luminance.w = cos(min(inner, outer))
        }
        g.textureIndex = Int32(texture?.index ?? -1)
        g.shadowIndex = -1
        var flags: UInt32 = 0
        if volumetric { flags |= 1 << 0 }
        if twoSided { flags |= 1 << 1 }
        if shadowMode == .cached { flags |= 1 << 2 }
        if shadowMode == .dynamic { flags |= 1 << 3 }
        g.flags = flags
        return g
    }
}

/// A far-away point light seen as a sprite (city lights, street lamps on the
/// basin floor). Millions are expected; `SceneGPU` stores them in tiles.
public struct DistantLight: Sendable {
    public var position: SIMD3<Float>
    /// Normalised linear colour.
    public var color: SIMD3<Float>
    /// Luminous intensity (cd).
    public var intensity: Float
    /// Size class, expressed as the emitter radius in metres (lamp ≈ 0.3, window ≈ 1).
    public var size: Float
    /// Random seed in [0, 1) for flicker and twinkle.
    public var flickerSeed: Float

    public init(position: SIMD3<Float>, color: SIMD3<Float>, intensity: Float, size: Float = 0.3, flickerSeed: Float = 0) {
        self.position = position
        self.color = color
        self.intensity = intensity
        self.size = size
        self.flickerSeed = flickerSeed
    }

    var gpu: NFDistantLight {
        var g = NFDistantLight()
        g.positionSize = SIMD4(position, size)
        g.colorSeed = SIMD4(color * intensity, flickerSeed)
        return g
    }
}
