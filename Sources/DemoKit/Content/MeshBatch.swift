import Foundation
import Nightfall
import simd

/// Collects geometry by material and turns it into one mesh with one submesh
/// per material. The rasteriser issues one draw per submesh per instance, so
/// merging static geometry this way keeps draw calls in the tens.
package struct MeshBatch {
    package private(set) var order: [MaterialID] = []
    package private(set) var parts: [MaterialID: MeshGeometry] = [:]

    package init() {}

    package var isEmpty: Bool { parts.values.allSatisfy { $0.indices.isEmpty } }
    package var triangleCount: Int { parts.values.reduce(0) { $0 + $1.indices.count / 3 } }

    /// Appends `geometry` (optionally transformed) under `material`.
    package mutating func add(_ geometry: MeshGeometry, _ material: MaterialID, transform: simd_float4x4 = matrix_identity_float4x4) {
        guard !geometry.indices.isEmpty else { return }
        if parts[material] == nil { order.append(material); parts[material] = MeshGeometry() }
        parts[material]!.append(geometry, transform: transform)
    }

    /// Merges another batch into this one.
    package mutating func add(_ other: MeshBatch, transform: simd_float4x4 = matrix_identity_float4x4) {
        for m in other.order { add(other.parts[m]!, m, transform: transform) }
    }

    /// One mesh, one submesh per material (in first-use order). Nil when empty.
    package func mesh(name: String) -> Mesh? {
        let list = order.compactMap { m -> (MeshGeometry, MaterialID)? in
            guard let g = parts[m], !g.indices.isEmpty else { return nil }
            return (g, m)
        }
        guard !list.isEmpty else { return nil }
        return Mesh(name: name, parts: list)
    }

    /// Adds the batch to `scene` as one mesh and one instance. Returns the instance id, or nil when empty.
    @discardableResult
    package func addInstance(to scene: Scene, name: String, transform: simd_float4x4 = matrix_identity_float4x4,
                     flags: InstanceFlags = .default) -> InstanceID? {
        guard let mesh = mesh(name: name) else { return nil }
        let id = scene.add(mesh)
        return scene.addInstance(of: id, transform: transform, flags: flags, name: name)
    }
}

/// Instance flag sets used by the content.
extension InstanceFlags {
    /// Static, drawn, casts shadows, but not in the ray-tracing scene (far city geometry).
    package static let rasterOnly: InstanceFlags = [.castsShadow, .isStatic, .visible]
    /// Static, drawn, in the ray-tracing scene, no shadow casting (big terrain far from local lights).
    package static let tracedNoShadow: InstanceFlags = [.rayTraced, .isStatic, .visible]
}
