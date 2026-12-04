import simd

public struct InstanceID: Hashable, Sendable {
    public let index: Int
    public init(_ index: Int) { self.index = index }
}

public struct InstanceFlags: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let castsShadow = InstanceFlags(rawValue: 1 << 0)
    /// Part of the ray-tracing scene (hit by GI and reflection rays).
    public static let rayTraced = InstanceFlags(rawValue: 1 << 1)
    /// Transform never changes; skipped by the per-frame upload.
    public static let isStatic = InstanceFlags(rawValue: 1 << 2)
    /// Drawn by the rasteriser.
    public static let visible = InstanceFlags(rawValue: 1 << 3)

    public static let `default`: InstanceFlags = [.castsShadow, .rayTraced, .isStatic, .visible]
    /// A moving object: like `default` without `isStatic`.
    public static let dynamic: InstanceFlags = [.castsShadow, .rayTraced, .visible]
    /// A stand-in that only rays see: in the TLAS, never rasterised (culling needs
    /// `visible`) and never in shadow maps (ShadowPass needs `castsShadow`). Used for
    /// coarse proxies of detailed render geometry.
    public static let rayTracingOnly: InstanceFlags = [.rayTraced, .isStatic]
}

/// A placed mesh. Change `transform` freely each frame on non-static
/// instances; the previous frame's transform (for motion vectors) is tracked
/// by `SceneGPU`, so there is nothing to maintain here.
public struct Instance: Sendable {
    public var mesh: MeshID
    public var transform: simd_float4x4
    /// Per-submesh material overrides (index = submesh). nil or shorter arrays
    /// fall back to the mesh's materials.
    public var materials: [MaterialID]?
    public var flags: InstanceFlags
    public var name: String

    public init(mesh: MeshID, transform: simd_float4x4 = matrix_identity_float4x4, materials: [MaterialID]? = nil,
                flags: InstanceFlags = .default, name: String = "") {
        self.mesh = mesh
        self.transform = transform
        self.materials = materials
        self.flags = flags
        self.name = name
    }
}
