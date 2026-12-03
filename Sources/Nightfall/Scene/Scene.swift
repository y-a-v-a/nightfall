import Foundation
import simd

/// The CPU-side scene. Content code fills it once; the renderer uploads it to a
/// `SceneGPU` the first time it is rendered.
///
/// What may change after upload, without a re-upload:
///   - `instances[i].transform` of instances without `.isStatic`
///   - `instances[i].flags.visible`
///   - `areaLights` (uploaded every frame; keep the count stable for shadow caching)
///   - `environment`
/// Anything else (adding meshes, materials, textures, instances, distant
/// lights or water) bumps `revision`, and the renderer re-uploads everything.
public final class Scene {
    public var meshes: [Mesh] = [] { didSet { revision &+= 1 } }
    public var materials: [Material] = [] { didSet { revision &+= 1 } }
    public var textures: [TextureAsset] = [] { didSet { revision &+= 1 } }
    /// Changing an existing instance's `mesh`, `materials` or `.isStatic`
    /// flag needs `markStructureChanged()`.
    public var instances: [Instance] = [] {
        // Deliberately not using `oldValue`, which would copy the array on every element write.
        didSet { if instances.count != instanceCountAtRevision { instanceCountAtRevision = instances.count; revision &+= 1 } }
    }
    private var instanceCountAtRevision = 0
    public var areaLights: [AreaLight] = []
    public var distantLights: [DistantLight] = [] { didSet { revision &+= 1 } }
    public var waterSurfaces: [WaterSurface] = [] { didSet { revision &+= 1 } }
    public var environment = Environment()

    /// Incremented by every structural change.
    public private(set) var revision: Int = 0

    public init() {}

    @discardableResult
    public func add(_ mesh: Mesh) -> MeshID {
        meshes.append(mesh)
        return MeshID(meshes.count - 1)
    }

    @discardableResult
    public func add(_ material: Material) -> MaterialID {
        materials.append(material)
        return MaterialID(materials.count - 1)
    }

    @discardableResult
    public func add(_ texture: TextureAsset) -> TextureID {
        textures.append(texture)
        return TextureID(textures.count - 1)
    }

    @discardableResult
    public func add(_ instance: Instance) -> InstanceID {
        instances.append(instance)
        return InstanceID(instances.count - 1)
    }

    @discardableResult
    public func addInstance(of mesh: MeshID, transform: simd_float4x4 = matrix_identity_float4x4,
                            materials: [MaterialID]? = nil, flags: InstanceFlags = .default, name: String = "") -> InstanceID {
        add(Instance(mesh: mesh, transform: transform, materials: materials, flags: flags, name: name))
    }

    public func add(_ light: AreaLight) {
        areaLights.append(light)
    }

    public func add(_ water: WaterSurface) {
        waterSurfaces.append(water)
    }

    /// Forces a full re-upload on the next frame.
    public func markStructureChanged() { revision &+= 1 }

    /// World bounds of every instance.
    public var bounds: AABB {
        var b = AABB.empty
        for inst in instances where inst.mesh.index < meshes.count {
            b.extend(meshes[inst.mesh.index].bounds.transformed(by: inst.transform))
        }
        return b
    }

    /// Checks references; throws `NightfallError.invalidScene` naming the first problem.
    public func validate() throws {
        if materials.isEmpty { throw NightfallError.invalidScene("scene has no materials") }
        for (i, mesh) in meshes.enumerated() {
            for s in mesh.submeshes {
                if s.material.index >= materials.count { throw NightfallError.invalidScene("mesh \(i) '\(mesh.name)' uses missing material \(s.material.index)") }
                if s.indexStart + s.indexCount > mesh.indices.count { throw NightfallError.invalidScene("mesh \(i) '\(mesh.name)' submesh out of range") }
            }
            if let bad = mesh.indices.first(where: { Int($0) >= mesh.vertices.count }) {
                throw NightfallError.invalidScene("mesh \(i) '\(mesh.name)' index \(bad) >= vertex count \(mesh.vertices.count)")
            }
        }
        for (i, inst) in instances.enumerated() {
            if inst.mesh.index >= meshes.count { throw NightfallError.invalidScene("instance \(i) uses missing mesh \(inst.mesh.index)") }
            for m in inst.materials ?? [] where m.index >= materials.count {
                throw NightfallError.invalidScene("instance \(i) uses missing material \(m.index)")
            }
        }
        for (i, m) in materials.enumerated() {
            for t in [m.baseColorTexture, m.normalTexture, m.ormTexture, m.emissiveTexture].compactMap({ $0 }) where t.index >= textures.count {
                throw NightfallError.invalidScene("material \(i) '\(m.name)' uses missing texture \(t.index)")
            }
        }
    }
}
