import Foundation
import simd

/// The CPU-side scene. Content code fills it once; the renderer uploads it to a
/// `SceneGPU` the first time it is rendered.
///
/// What may change after upload, without a re-upload:
///   - `instances[i].transform` of instances without `.isStatic`
///   - `instances[i].flags.visible` (whether it is drawn; shadow maps follow
///     `.castsShadow` alone, so a hidden caster still casts. Removing
///     `.castsShadow` works at once; adding it needs `markStructureChanged()`)
///   - `areaLights` (uploaded every frame): change, append, insert or remove
///     lights freely. Shadow maps are cached per light and follow a light
///     to its new index when an insertion or removal shifts it (matched by
///     transform and shape); a light that moves or changes shape is redrawn.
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
    /// Flat, smooth glass that DistantLightsPass may draw the city lights mirrored in (sharp reflections).
    /// nil (the default): found automatically from the static glass instances (`PlanarMirrors.find`), once
    /// per revision. Set a list to choose the planes yourself, or [] to turn mirrored lights off for this
    /// scene. Changing it needs no re-upload.
    public var planarMirrors: [PlanarMirror]?
    private var automaticMirrors: (revision: Int, mirrors: [PlanarMirror])?

    /// `planarMirrors`, or the automatic list when it is nil.
    public var resolvedPlanarMirrors: [PlanarMirror] {
        if let planarMirrors { return planarMirrors }
        if let cached = automaticMirrors, cached.revision == revision { return cached.mirrors }
        let found = PlanarMirrors.find(in: self)
        automaticMirrors = (revision, found)
        return found
    }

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

    /// Checks references and ranges (both ends: ids and offsets can be
    /// negative), including every LOD mesh; throws
    /// `NightfallError.invalidScene` naming the first problem.
    public func validate() throws {
        if materials.isEmpty { throw NightfallError.invalidScene("scene has no materials") }
        func check(_ mesh: Mesh, _ what: String) throws {
            for (k, s) in mesh.submeshes.enumerated() {
                if !materials.indices.contains(s.material.index) {
                    throw NightfallError.invalidScene("\(what) submesh \(k) uses missing material \(s.material.index)")
                }
                if s.indexStart < 0 || s.indexCount < 0 || s.indexStart > mesh.indices.count - s.indexCount {
                    throw NightfallError.invalidScene("\(what) submesh \(k) range \(s.indexStart) + \(s.indexCount) is outside its \(mesh.indices.count) indices")
                }
            }
            if let bad = mesh.indices.first(where: { Int($0) >= mesh.vertices.count }) {
                throw NightfallError.invalidScene("\(what) index \(bad) >= vertex count \(mesh.vertices.count)")
            }
        }
        for (i, mesh) in meshes.enumerated() {
            try check(mesh, "mesh \(i) '\(mesh.name)'")
            for (l, lod) in mesh.lods.enumerated() { try check(lod.mesh, "mesh \(i) '\(mesh.name)' LOD \(l + 1)") }
        }
        for (i, inst) in instances.enumerated() {
            if !meshes.indices.contains(inst.mesh.index) { throw NightfallError.invalidScene("instance \(i) uses missing mesh \(inst.mesh.index)") }
            for m in inst.materials ?? [] where !materials.indices.contains(m.index) {
                throw NightfallError.invalidScene("instance \(i) uses missing material \(m.index)")
            }
        }
        for (i, m) in materials.enumerated() {
            for t in [m.baseColorTexture, m.normalTexture, m.ormTexture, m.emissiveTexture].compactMap({ $0 }) where !textures.indices.contains(t.index) {
                throw NightfallError.invalidScene("material \(i) '\(m.name)' uses missing texture \(t.index)")
            }
        }
        for (i, light) in areaLights.enumerated() {
            if let t = light.texture, !textures.indices.contains(t.index) {
                throw NightfallError.invalidScene("area light \(i) uses missing texture \(t.index)")
            }
        }
        if let t = environment.cityEmissionMap, !textures.indices.contains(t.index) {
            throw NightfallError.invalidScene("environment uses missing city emission texture \(t.index)")
        }
        for (i, water) in waterSurfaces.enumerated() {
            if case .mesh(let mesh, _) = water.geometry, !meshes.indices.contains(mesh.index) {
                throw NightfallError.invalidScene("water surface \(i) uses missing mesh \(mesh.index)")
            }
        }
    }
}
