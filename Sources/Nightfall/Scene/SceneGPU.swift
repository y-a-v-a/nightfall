import Foundation
import Metal
import simd

/// The uploaded form of a `Scene`.
///
/// Layout (all reachable from the `NFSceneResources` argument buffer that
/// `FrameContext.bindCommon` binds at `NFBufferIndexScene`):
///   - one shared vertex buffer (`NFVertex`) and one shared index buffer (UInt32,
///     mesh-local indices; add `NFSubmesh.vertexOffset`)
///   - `submeshes` (`NFSubmesh`), `materials` (`NFMaterial`), `instanceMaterials`
///     (UInt32 material index per instance submesh)
///   - `instances` (`NFInstance`, rewritten per frame in flight)
///   - `areaLights` (`NFAreaLight`, per frame), `distantLights` sorted by tile
///     plus `distantLightTiles`, `waterSurfaces`
///   - a texture table (`NFTextureEntry`, indexed by material texture ids)
///   - the instance acceleration structure: one compacted BLAS per mesh (LOD 0),
///     one geometry per submesh, TLAS instance i == scene instance i, refit
///     every frame when dynamic instances exist.
///
/// A ray hit maps back to data like this (see RayTracing.h):
///   instance = instances[hit.instance_id]
///   submesh  = submeshes[instance.firstSubmesh + hit.geometry_id]
///   material = materials[instanceMaterials[instance.materialOffset + hit.geometry_id]]
///   index k  = indices[submesh.indexOffset + 3 * hit.primitive_id + k]
///   vertex   = vertices[submesh.vertexOffset + index k]
///
/// Every resource is in a residency set attached to the command queue, so
/// passes never call `useResource` for scene data.
public final class SceneGPU {
    public struct LODEntry: Sendable {
        public var firstSubmesh: Int
        public var submeshCount: Int
        /// Use this level when the projected bounding sphere is smaller than this fraction of the image height.
        public var screenFraction: Float
    }

    public struct MeshEntry: Sendable {
        /// Level 0 first.
        public var lods: [LODEntry]
        public var bounds: AABB
        public var blasIndex: Int?
    }

    public let context: RenderContext
    /// `Scene.revision` this upload corresponds to.
    public let revision: Int
    /// Different for every upload in the process (revisions are per scene, so
    /// two scenes can share one). Key caches of scene content on this.
    public let uploadID: UInt64
    /// `RenderDiagnostics.rayTracingExcludedPrefixes` this upload was made with.
    public let rayTracingExcludedPrefixes: [String]
    private static let uploadCounter = UploadCounter()

    public let vertexBuffer: MTLBuffer
    public let indexBuffer: MTLBuffer
    public let submeshBuffer: MTLBuffer
    public let materialBuffer: MTLBuffer
    public let instanceMaterialBuffer: MTLBuffer
    public let textureTableBuffer: MTLBuffer
    public let distantLightBuffer: MTLBuffer
    public let distantLightTileBuffer: MTLBuffer
    public let waterBuffer: MTLBuffer
    public let textures: [MTLTexture]

    /// CPU copies of what was uploaded.
    public let submeshes: [NFSubmesh]
    public let materials: [NFMaterial]
    /// Per scene mesh: its LOD submesh ranges, bounds and BLAS index.
    public private(set) var meshes: [MeshEntry]
    public let instanceMaterialOffsets: [UInt32]
    /// TLAS mask of each instance when it is ray traced (`NF_RT_MASK_*`), from its LOD 0 materials.
    public let instanceRayMasks: [UInt32]
    /// Opacity override of each instance in the TLAS. The BLAS marks a submesh
    /// opaque or not from the mesh's own material; an instance whose material
    /// overrides turn glass into opaque (or the reverse) needs `.opaque` or
    /// `.nonOpaque` so ray queries treat it like its shading does.
    let instanceOpacityOptions: [MTLAccelerationStructureInstanceOptions]
    /// Some ray-traced instance has alpha-tested submeshes (`NF_SCENE_FLAG_CUTOUTS`):
    /// the trace helpers then run their second, alpha-testing query.
    public let hasCutouts: Bool
    public let distantLightTiles: [NFDistantLightTile]
    public let distantLightCount: Int
    public let waterSurfaceCount: Int

    public private(set) var blas: [MTLAccelerationStructure] = []
    public private(set) var accelerationStructure: MTLAccelerationStructure?
    public var hasRayTracing: Bool { accelerationStructure != nil }

    // Per frame in flight.
    private var instanceBuffers: [MTLBuffer] = []
    private var instanceDescriptorBuffers: [MTLBuffer] = []
    private var areaLightBuffers: [MTLBuffer] = []
    private var areaLightCapacity = 0
    private let uniformBuffers: [MTLBuffer]
    private let resourceBuffers: [MTLBuffer]
    private var slotNeedsFullWrite: [Bool]
    private var refitScratch: MTLBuffer?
    /// Scratch for rebuilding the TLAS in place (scenes with dynamic instances).
    private var rebuildScratch: MTLBuffer?
    /// Where each instance's bounds were centred, and their size, when the
    /// TLAS was last built (refits keep the tree built for those positions).
    private var buildCentres: [SIMD3<Float>] = []
    private var buildSizes: [Float] = []
    /// Refits since the TLAS was last built.
    private var refitsSinceBuild = 0
    /// How many times the TLAS was rebuilt after the first build (tests, diagnostics).
    public private(set) var tlasRebuildCount = 0
    private let logRayTracingStats: Bool
    private var tlasDescriptor: MTLInstanceAccelerationStructureDescriptor?
    private var residency: MTLResidencySet?
    private var retired: [MTLBuffer] = []

    private var instanceCount: Int
    private var lastTransforms: [simd_float4x4]
    private var worldBounds: [AABB]
    private var hasDynamicInstances = false
    private var firstFrame = true
    /// `cull`'s lists from its last call, kept for their storage.
    private var cullOpaque: [DrawItem] = []
    private var cullTransparent: [DrawItem] = []

    public private(set) var frameSlot = 0
    public private(set) var areaLightCount = 0

    public var instanceBuffer: MTLBuffer { instanceBuffers[frameSlot] }
    public var areaLightBuffer: MTLBuffer { areaLightBuffers[frameSlot] }
    public var sceneUniformsBuffer: MTLBuffer { uniformBuffers[frameSlot] }
    /// The `NFSceneResources` argument buffer for the current frame.
    public var resourcesSlice: BufferSlice { BufferSlice(buffer: resourceBuffers[frameSlot]) }
    public var totalInstanceCount: Int { instanceCount }

    /// Size (m) of a distant-light tile along X and Z.
    public static let distantLightTileSize: Float = 250

    public init(context: RenderContext, scene: Scene, diagnostics: RenderDiagnostics = RenderDiagnostics()) throws {
        try scene.validate()
        self.context = context
        rayTracingExcludedPrefixes = diagnostics.rayTracingExcludedPrefixes
        logRayTracingStats = diagnostics.logRayTracingStats
        revision = scene.revision
        uploadID = Self.uploadCounter.next()

        // Geometry: every mesh and LOD into one vertex and one index buffer.
        var vertices: [NFVertex] = []
        var indices: [UInt32] = []
        var submeshes: [NFSubmesh] = []
        var meshes: [MeshEntry] = []
        func appendMesh(_ mesh: Mesh) -> (Int, Int) {
            let first = submeshes.count
            let vbase = UInt32(vertices.count)
            let ibase = UInt32(indices.count)
            vertices.append(contentsOf: mesh.vertices)
            indices.append(contentsOf: mesh.indices)
            for s in mesh.submeshes {
                var g = NFSubmesh()
                g.indexOffset = ibase + UInt32(s.indexStart)
                g.indexCount = UInt32(s.indexCount)
                g.vertexOffset = vbase
                g.materialIndex = UInt32(s.material.index)
                submeshes.append(g)
            }
            return (first, mesh.submeshes.count)
        }
        for mesh in scene.meshes {
            var lods: [LODEntry] = []
            let (f0, c0) = appendMesh(mesh)
            lods.append(LODEntry(firstSubmesh: f0, submeshCount: c0, screenFraction: .infinity))
            for lod in mesh.lods {
                let (f, c) = appendMesh(lod.mesh)
                lods.append(LODEntry(firstSubmesh: f, submeshCount: c, screenFraction: lod.screenFraction))
            }
            meshes.append(MeshEntry(lods: lods, bounds: mesh.bounds, blasIndex: nil))
        }
        self.submeshes = submeshes
        vertexBuffer = try context.makeBuffer(array: vertices, label: "Scene.vertices")
        indexBuffer = try context.makeBuffer(array: indices, label: "Scene.indices")
        submeshBuffer = try context.makeBuffer(array: submeshes, label: "Scene.submeshes")

        // Materials and per-instance material tables.
        let gpuMaterials = scene.materials.map(\.gpu)
        materials = gpuMaterials
        materialBuffer = try context.makeBuffer(array: gpuMaterials, label: "Scene.materials")
        var instanceMaterials: [UInt32] = []
        var offsets: [UInt32] = []
        for inst in scene.instances {
            offsets.append(UInt32(instanceMaterials.count))
            let lod0 = meshes[inst.mesh.index].lods[0]
            for k in 0..<lod0.submeshCount {
                if let o = inst.materials, k < o.count {
                    instanceMaterials.append(UInt32(o[k].index))
                } else {
                    instanceMaterials.append(submeshes[lod0.firstSubmesh + k].materialIndex)
                }
            }
        }
        instanceMaterialOffsets = offsets
        instanceRayMasks = scene.instances.indices.map { i in
            let lod0 = meshes[scene.instances[i].mesh.index].lods[0]
            var mask: UInt32 = 0
            for k in 0..<lod0.submeshCount where submeshes[lod0.firstSubmesh + k].indexCount > 0 {
                mask |= Self.rayMask(gpuMaterials[Int(instanceMaterials[Int(offsets[i]) + k])])
            }
            // Cutout instances carry only their own bit: the fast queries mask
            // them out and a second query alpha-tests them (RayTracing.h).
            if mask & NFConstants.rtMaskCutout != 0 { return NFConstants.rtMaskCutout }
            return mask == 0 ? NFConstants.rtMaskOpaque : mask
        }
        let rayMasks = instanceRayMasks
        instanceOpacityOptions = scene.instances.indices.map { i in
            // Cutout instances: every triangle is a candidate, classified by its
            // resolved material (RayTracing.h, nf_rt_classify_candidate). The
            // mesh's acceleration structure may mark a submesh opaque that an
            // override made a cutout; the traversal would then commit it
            // without the alpha test.
            if rayMasks[i] == NFConstants.rtMaskCutout { return .nonOpaque }
            let lod0 = meshes[scene.instances[i].mesh.index].lods[0]
            var mismatch = false, allOpaque = true, allClear = true
            for k in 0..<lod0.submeshCount where submeshes[lod0.firstSubmesh + k].indexCount > 0 {
                let own = Int(submeshes[lod0.firstSubmesh + k].materialIndex)
                let ownOpaque = own >= gpuMaterials.count || Self.isOpaqueForRays(gpuMaterials[own])
                let resolved = gpuMaterials[Int(instanceMaterials[Int(offsets[i]) + k])]
                let opaque = Self.isOpaqueForRays(resolved)
                mismatch = mismatch || opaque != ownOpaque
                allOpaque = allOpaque && opaque
                allClear = allClear && !opaque
            }
            // A mesh mixing glass and opaque submeshes whose overrides change
            // only some of them cannot be expressed per instance; it keeps the
            // mesh's own opacity (rare: overrides usually swap like for like).
            guard mismatch else { return [] }
            if allOpaque { return .opaque }
            if allClear { return .nonOpaque }
            return []
        }
        instanceMaterialBuffer = try context.makeBuffer(array: instanceMaterials, label: "Scene.instanceMaterials")
        let masks = instanceRayMasks, excluded = diagnostics.rayTracingExcludedPrefixes
        hasCutouts = scene.instances.indices.contains { i in
            masks[i] == NFConstants.rtMaskCutout && scene.instances[i].flags.contains(.rayTraced)
                && !excluded.contains { scene.instances[i].name.hasPrefix($0) }
        }

        // Textures.
        textures = try Self.uploadTextures(scene.textures, context: context)
        textureTableBuffer = try context.makeBuffer(length: max(16, textures.count * 8), label: "Scene.textureTable")
        for (i, t) in textures.enumerated() {
            textureTableBuffer.contents().storeBytes(of: t.gpuResourceID, toByteOffset: i * 8, as: MTLResourceID.self)
        }

        // Distant lights, bucketed into XZ tiles.
        let (sortedLights, tiles) = Self.tileDistantLights(scene.distantLights, tileSize: Self.distantLightTileSize)
        distantLightBuffer = try context.makeBuffer(array: sortedLights, label: "Scene.distantLights")
        distantLightTileBuffer = try context.makeBuffer(array: tiles, label: "Scene.distantLightTiles")
        distantLightTiles = tiles
        distantLightCount = sortedLights.count

        let water = scene.waterSurfaces.map(\.gpu)
        waterBuffer = try context.makeBuffer(array: water, label: "Scene.waterSurfaces")
        waterSurfaceCount = water.count

        // Per-frame buffers.
        instanceCount = scene.instances.count
        var ub: [MTLBuffer] = [], rb: [MTLBuffer] = []
        for i in 0..<NFConstants.framesInFlight {
            instanceBuffers.append(try context.makeBuffer(length: max(1, instanceCount) * MemoryLayout<NFInstance>.stride, label: "Scene.instances[\(i)]"))
            ub.append(try context.makeBuffer(length: MemoryLayout<NFSceneUniforms>.stride, label: "Scene.uniforms[\(i)]"))
            rb.append(try context.makeBuffer(length: MemoryLayout<NFSceneResources>.stride, label: "Scene.resources[\(i)]"))
        }
        uniformBuffers = ub
        resourceBuffers = rb
        slotNeedsFullWrite = Array(repeating: true, count: NFConstants.framesInFlight)
        lastTransforms = scene.instances.map(\.transform)
        worldBounds = scene.instances.map { meshes[$0.mesh.index].bounds.transformed(by: $0.transform) }
        hasDynamicInstances = scene.instances.contains { !$0.flags.contains(.isStatic) }
        self.meshes = meshes
        try ensureAreaLightCapacity(max(64, scene.areaLights.count * 2))

        // Acceleration structures.
        if context.capabilities.supportsRayTracing && !scene.instances.isEmpty {
            try buildAccelerationStructures(scene: scene)
        }
        try makeResidencySet()
    }

    deinit {
        if let residency { context.commandQueue.removeResidencySet(residency) }
    }

    // MARK: - Per frame

    /// Uploads per-frame data for `slot` and refits the TLAS. Called by SceneUpdatePass.
    /// `fogRange` is the froxel range (`settings.volumetrics.froxelRange`), stored in
    /// `NFSceneUniforms.fogAlbedo.w` for passes that apply the fog (Fog.h).
    /// `cameraPosition` picks the directional light (`Environment.directionalLight`).
    public func update(scene: Scene, slot: Int, time: Float, fogRange: Float = 160,
                       cameraPosition: SIMD3<Float> = .zero, exactSkyAboveScene: Bool = false,
                       commandBuffer: MTLCommandBuffer) throws {
        frameSlot = slot
        guard scene.instances.count == instanceCount else {
            throw NightfallError.invalidScene("instance count changed from \(instanceCount) to \(scene.instances.count) without a re-upload")
        }

        // Instances.
        let full = slotNeedsFullWrite[slot] || firstFrame
        let ptr = instanceBuffers[slot].contents().bindMemory(to: NFInstance.self, capacity: max(1, instanceCount))
        let descriptors = instanceDescriptorBuffers.isEmpty ? nil :
            instanceDescriptorBuffers[slot].contents().bindMemory(to: MTLAccelerationStructureInstanceDescriptor.self, capacity: max(1, instanceCount))
        var anyDynamicMoved = false
        // How far a dynamic instance has moved from where the TLAS was built,
        // in units of its own size (see the rebuild below).
        var maxDrift: Float = 0
        let trackDrift = !buildCentres.isEmpty
        // Borrowed access: copying an Instance (name, material overrides)
        // retains and releases its storage, for every instance every frame.
        // Static instances are skipped on their flags alone once written.
        try scene.instances.withUnsafeBufferPointer { instances in
            for i in 0..<instanceCount {
                let flags = instances[i].flags
                let isStatic = flags.contains(.isStatic)
                if isStatic && !full { continue }
                let meshIndex = instances[i].mesh.index
                guard meshes.indices.contains(meshIndex) else {
                    throw NightfallError.invalidScene("instance \(i) now uses mesh \(meshIndex); call markStructureChanged() after changing an instance's mesh")
                }
                let transform = instances[i].transform
                let lod0 = meshes[meshIndex].lods[0]
                let prev = firstFrame ? transform : lastTransforms[i]
                if !isStatic {
                    worldBounds[i] = meshes[meshIndex].bounds.transformed(by: transform)
                    if prev != transform { anyDynamicMoved = true }
                    lastTransforms[i] = transform
                    if trackDrift {
                        maxDrift = max(maxDrift, simd_length(worldBounds[i].center - buildCentres[i]) / buildSizes[i])
                    }
                }
                var g = NFInstance()
                g.modelMatrix = transform
                g.prevModelMatrix = isStatic ? transform : prev
                g.normalMatrix = transform.normalMatrix
                g.boundsMin = SIMD4(worldBounds[i].min, 0)
                g.boundsMax = SIMD4(worldBounds[i].max, 0)
                g.firstSubmesh = UInt32(lod0.firstSubmesh)
                g.submeshCount = UInt32(lod0.submeshCount)
                g.materialOffset = instanceMaterialOffsets[i]
                g.flags = flags.rawValue
                ptr[i] = g
                if let descriptors {
                    descriptors[i] = Self.instanceDescriptor(instances[i], blasIndex: meshes[meshIndex].blasIndex, mask: instanceRayMasks[i],
                                                             options: instanceOpacityOptions[i],
                                                             excludedPrefixes: rayTracingExcludedPrefixes)
                }
            }
        }
        slotNeedsFullWrite[slot] = false

        // TLAS refit: transforms of dynamic instances changed.
        if let tlas = accelerationStructure, let desc = tlasDescriptor, let scratch = refitScratch,
           hasDynamicInstances, anyDynamicMoved || full {
            desc.instanceDescriptorBuffer = instanceDescriptorBuffers[slot]
            // Skipping the refit would leave rays hitting last frame's transforms.
            guard let encoder = commandBuffer.makeAccelerationStructureCommandEncoder() else {
                throw NightfallError.resourceCreationFailed("acceleration structure encoder for the TLAS refit")
            }
            // A refit keeps the tree that was built for the old positions and
            // only grows its boxes: once instances have travelled far from
            // there (or after many refits) the boxes overlap and traversal
            // slows down. Then rebuild instead, in place: same descriptor and
            // instance count, so the same allocation and resource ID (the
            // argument buffers and the residency set stay valid). Like the
            // refit, the build is ordered after earlier frames' reads of the
            // TLAS by Metal's hazard tracking, so frames in flight are safe.
            let rebuild = (maxDrift > Self.tlasRebuildDrift || refitsSinceBuild >= Self.tlasRebuildInterval) && rebuildScratch != nil
            if rebuild, let buildScratch = rebuildScratch {
                encoder.label = "SceneUpdate.rebuildTLAS"
                encoder.build(accelerationStructure: tlas, descriptor: desc, scratchBuffer: buildScratch, scratchBufferOffset: 0)
                refitsSinceBuild = 0
                tlasRebuildCount += 1
                recordBuildPositions(scene)
            } else {
                encoder.label = "SceneUpdate.refitTLAS"
                encoder.refit(sourceAccelerationStructure: tlas, descriptor: desc, destinationAccelerationStructure: nil, scratchBuffer: scratch, scratchBufferOffset: 0)
                refitsSinceBuild += 1
            }
            encoder.endEncoding()
        }

        // Area lights.
        try ensureAreaLightCapacity(scene.areaLights.count)
        areaLightCount = scene.areaLights.count
        let lights = areaLightBuffers[slot].contents().bindMemory(to: NFAreaLight.self, capacity: max(1, areaLightCapacity))
        for (i, l) in scene.areaLights.enumerated() { lights[i] = l.gpu }

        // Scene uniforms.
        let light = scene.environment.directionalLight(cameraPosition: cameraPosition)
        var u = scene.environment.uniforms(time: time, fogRange: fogRange, light: light)
        u.areaLightCount = UInt32(areaLightCount)
        u.distantLightCount = UInt32(distantLightCount)
        u.distantLightTileCount = UInt32(distantLightTiles.count)
        u.instanceCount = UInt32(instanceCount)
        u.materialCount = UInt32(materials.count)
        u.waterSurfaceCount = UInt32(waterSurfaceCount)
        u.textureCount = UInt32(textures.count)
        // The top of the scene: a ray above it going up can only reach the sky (rt_far_radiance;
        // RenderSettings.GI.exactSkyAboveScene).
        var top = -Float.greatestFiniteMagnitude
        for b in worldBounds where b.min.y <= b.max.y { top = max(top, b.max.y) }
        if exactSkyAboveScene && top > -Float.greatestFiniteMagnitude {
            for w in scene.waterSurfaces {
                // Mesh water is an instance (in worldBounds); a plane is not: its level plus its waves.
                if case .plane(let c, _) = w.geometry { top = max(top, c.y + 4 * max(w.waves.amplitude, 0) + 1) }
            }
            u.sceneExtent = SIMD4(top, 1, 0, 0)
        }
        // NF_SCENE_FLAG_RAY_TRACING, NF_SCENE_FLAG_CUTOUTS, NF_SCENE_FLAG_SUN_KEY
        u.flags = (hasRayTracing ? 1 : 0) | (hasRayTracing && hasCutouts ? 2 : 0) | (light.source == .sun ? 4 : 0)
        uniformBuffers[slot].contents().storeBytes(of: u, as: NFSceneUniforms.self)

        // Argument buffer.
        var r = NFSceneResources()
        r.uniforms = uniformBuffers[slot].gpuAddress
        r.vertices = vertexBuffer.gpuAddress
        r.indices = indexBuffer.gpuAddress
        r.submeshes = submeshBuffer.gpuAddress
        r.instances = instanceBuffers[slot].gpuAddress
        r.instanceMaterials = instanceMaterialBuffer.gpuAddress
        r.materials = materialBuffer.gpuAddress
        r.areaLights = areaLightBuffers[slot].gpuAddress
        r.distantLights = distantLightBuffer.gpuAddress
        r.distantLightTiles = distantLightTileBuffer.gpuAddress
        r.waterSurfaces = waterBuffer.gpuAddress
        r.textures = textureTableBuffer.gpuAddress
        if let tlas = accelerationStructure {
            r.accelerationStructure = withUnsafeBytes(of: tlas.gpuResourceID) { $0.load(as: UInt64.self) }
        }
        resourceBuffers[slot].contents().storeBytes(of: r, as: NFSceneResources.self)
        firstFrame = false
    }

    /// Rebuild the TLAS when a dynamic instance's bounds centre has moved more
    /// than this many times its own size (at least 0.5 m) from where it was
    /// at the last build.
    static let tlasRebuildDrift: Float = 4
    /// ... or after this many refits (slow drift of many instances).
    static let tlasRebuildInterval = 600

    /// Remembers the dynamic instances' bounds as of a TLAS build.
    private func recordBuildPositions(_ scene: Scene) {
        if buildCentres.count != instanceCount {
            buildCentres = Array(repeating: .zero, count: instanceCount)
            buildSizes = Array(repeating: 1, count: instanceCount)
        }
        scene.instances.withUnsafeBufferPointer { instances in
            for i in 0..<instanceCount where !instances[i].flags.contains(.isStatic) {
                buildCentres[i] = worldBounds[i].center
                buildSizes[i] = max(simd_length(worldBounds[i].extent) * 2, 0.5)
            }
        }
    }

    /// Makes acceleration-structure reads in `encoder` wait for this frame's
    /// refit. `FrameContext.bindCommon` calls this.
    public func useAccelerationStructure(_ encoder: MTLComputeCommandEncoder) {
        if let tlas = accelerationStructure { encoder.useResource(tlas, usage: .read) }
    }

    public func useAccelerationStructure(_ encoder: MTLRenderCommandEncoder) {
        if let tlas = accelerationStructure { encoder.useResource(tlas, usage: .read, stages: [.vertex, .fragment]) }
    }

    // MARK: - Culling

    /// World-space bounds of instance `i` as of the last `update`.
    public func worldBounds(ofInstance i: Int) -> AABB { worldBounds[i] }

    /// Frustum-culls every visible instance and returns draw items with the LOD
    /// chosen by projected size. `projectionScaleY` is `proj[1][1]` (cot(fovY/2)).
    public func cull(scene: Scene, frustum: Frustum, viewMatrix: simd_float4x4, projectionScaleY: Float,
                     requireFlags: InstanceFlags = .visible) -> (opaque: [DrawItem], transparent: [DrawItem], visibleInstances: Int) {
        // Reuse last call's storage: once the caller has dropped last frame's
        // lists they are uniquely referenced again, so nothing is allocated.
        var opaque = cullOpaque, transparent = cullTransparent
        cullOpaque = []; cullTransparent = []
        opaque.removeAll(keepingCapacity: true)
        transparent.removeAll(keepingCapacity: true)
        opaque.reserveCapacity(instanceCount)
        var visible = 0
        scene.instances.withUnsafeBufferPointer { instances in
            for i in 0..<instanceCount {
                let flags = instances[i].flags
                guard flags.isSuperset(of: requireFlags) else { continue }
                let box = worldBounds[i]
                guard frustum.intersects(box) else { continue }
                visible += 1
                let meshIndex = instances[i].mesh.index
                let centerView = viewMatrix.transformPoint(box.center)
                let depth = -centerView.z
                var lod = meshes[meshIndex].lods[0]
                let lodCount = meshes[meshIndex].lods.count
                if lodCount > 1 {
                    let radius = simd_length(box.extent)
                    let fraction = depth > radius ? radius * projectionScaleY / depth : .infinity
                    for l in 1..<lodCount where fraction < meshes[meshIndex].lods[l].screenFraction { lod = meshes[meshIndex].lods[l] }
                }
                let mirrored = simd_determinant(instances[i].transform.upperLeft3x3) < 0
                let isDynamic = !flags.contains(.isStatic)
                let overrides = instances[i].materials
                for k in 0..<lod.submeshCount {
                    let sub = lod.firstSubmesh + k
                    let materialIndex: Int
                    if let o = overrides, k < o.count { materialIndex = o[k].index } else { materialIndex = Int(submeshes[sub].materialIndex) }
                    let m = materials[materialIndex]
                    let item = DrawItem(instanceIndex: UInt32(i), submeshIndex: UInt32(sub), materialIndex: UInt32(materialIndex),
                                        alphaMode: AlphaMode(rawValue: m.alphaMode) ?? .opaque,
                                        shadingModel: ShadingModel(rawValue: m.shadingModel) ?? .defaultLit,
                                        doubleSided: (m.flags & 1) != 0, mirrored: mirrored, isDynamic: isDynamic, viewDepth: depth)
                    if item.alphaMode == .blend { transparent.append(item) } else { opaque.append(item) }
                }
            }
        }
        opaque.sort { $0.viewDepth < $1.viewDepth }
        transparent.sort { $0.viewDepth > $1.viewDepth }
        cullOpaque = opaque
        cullTransparent = transparent
        return (opaque, transparent, visible)
    }

    // MARK: - Building

    private func ensureAreaLightCapacity(_ count: Int) throws {
        guard count > areaLightCapacity else { return }
        let capacity = max(64, count * 2)
        retired.append(contentsOf: areaLightBuffers)
        areaLightBuffers = try (0..<NFConstants.framesInFlight).map {
            try context.makeBuffer(length: capacity * MemoryLayout<NFAreaLight>.stride, label: "Scene.areaLights[\($0)]")
        }
        areaLightCapacity = capacity
        if let residency {
            for b in areaLightBuffers { residency.addAllocation(b) }
            residency.commit()
        }
    }

    private func makeResidencySet() throws {
        let desc = MTLResidencySetDescriptor()
        desc.label = "Scene"
        var allocations: [MTLAllocation] = [vertexBuffer, indexBuffer, submeshBuffer, materialBuffer, instanceMaterialBuffer,
                                            textureTableBuffer, distantLightBuffer, distantLightTileBuffer, waterBuffer]
        allocations += instanceBuffers as [MTLAllocation]
        allocations += instanceDescriptorBuffers as [MTLAllocation]
        allocations += areaLightBuffers as [MTLAllocation]
        allocations += uniformBuffers as [MTLAllocation]
        allocations += resourceBuffers as [MTLAllocation]
        allocations += textures as [MTLAllocation]
        allocations += blas as [MTLAllocation]
        if let tlas = accelerationStructure { allocations.append(tlas) }
        desc.initialCapacity = allocations.count + 16
        let set = try context.device.makeResidencySet(descriptor: desc)
        set.addAllocations(allocations)
        set.commit()
        set.requestResidency()
        context.commandQueue.addResidencySet(set)
        residency = set
    }

    /// `RenderDiagnostics.logRayTracingStats`: triangles per ray-traced instance
    /// (TLAS contents), largest first, to `RenderContext.log`.
    private func logRayTracingStats(scene: Scene, meshes: [MeshEntry]) {
        guard let log = context.log else { return }
        var rows: [(name: String, tris: Int)] = []
        for inst in scene.instances where inst.flags.contains(.rayTraced) {
            let mesh = meshes[inst.mesh.index]
            guard mesh.blasIndex != nil, let lod0 = mesh.lods.first else { continue }
            var tris = 0
            for k in 0..<lod0.submeshCount { tris += Int(submeshes[lod0.firstSubmesh + k].indexCount) / 3 }
            rows.append((inst.name.isEmpty ? "mesh \(inst.mesh.index)" : inst.name, tris))
        }
        rows.sort { $0.tris > $1.tris }
        let total = rows.reduce(0) { $0 + $1.tris }
        log("Ray tracing: \(rows.count) instances, \(total) triangles")
        for r in rows { log(String(format: "  %9d  %5.1f%%  %@", r.tris, 100 * Double(r.tris) / Double(max(total, 1)), r.name)) }
    }

    /// `NF_RT_MASK_*` bit for a material: glass (alpha blend), cutout (alpha
    /// tested), water (shading model), else opaque.
    static func rayMask(_ m: NFMaterial) -> UInt32 {
        if m.alphaMode == AlphaMode.blend.rawValue { return NFConstants.rtMaskGlass }
        if m.alphaMode == AlphaMode.mask.rawValue { return NFConstants.rtMaskCutout }
        if m.shadingModel == ShadingModel.water.rawValue { return NFConstants.rtMaskWater }
        return NFConstants.rtMaskOpaque
    }

    /// Opaque BLAS geometry: everything but glass (alpha blend) and cutouts
    /// (alpha tested), which ray queries must see as candidates.
    static func isOpaqueForRays(_ m: NFMaterial) -> Bool {
        m.alphaMode != AlphaMode.blend.rawValue && m.alphaMode != AlphaMode.mask.rawValue
    }

    static func instanceDescriptor(_ inst: Instance, blasIndex: Int?, mask: UInt32 = NFConstants.rtMaskOpaque,
                                   options: MTLAccelerationStructureInstanceOptions = [],
                                   excludedPrefixes: [String] = []) -> MTLAccelerationStructureInstanceDescriptor {
        var d = MTLAccelerationStructureInstanceDescriptor()
        let m = inst.transform
        d.transformationMatrix = MTLPackedFloat4x3(columns: (
            MTLPackedFloat3Make(m.columns.0.x, m.columns.0.y, m.columns.0.z),
            MTLPackedFloat3Make(m.columns.1.x, m.columns.1.y, m.columns.1.z),
            MTLPackedFloat3Make(m.columns.2.x, m.columns.2.y, m.columns.2.z),
            MTLPackedFloat3Make(m.columns.3.x, m.columns.3.y, m.columns.3.z)))
        // Glass and alpha-tested geometry is marked non-opaque in the BLAS, so
        // ray queries can cull or test it. Only instances whose material
        // overrides change that get an override (`instanceOpacityOptions`).
        // Queries that use force_opacity(opaque) still see everything as before.
        // The instance mask (NF_RT_MASK_*) selects by kind; see RayTracing.h.
        d.options = options
        let excluded = !excludedPrefixes.isEmpty && excludedPrefixes.contains { inst.name.hasPrefix($0) }
        // Not in the shadow maps, so not in ray-traced shadows either: the
        // kind bits move to the no-shadow nibble (ShaderTypes.h).
        let kinds = inst.flags.contains(.castsShadow) ? mask : mask << NFConstants.rtMaskNoShadowShift
        d.mask = (inst.flags.contains(.rayTraced) && blasIndex != nil && !excluded) ? kinds : 0
        d.intersectionFunctionTableOffset = 0
        d.accelerationStructureIndex = UInt32(blasIndex ?? 0)
        return d
    }

    private func buildAccelerationStructures(scene: Scene) throws {
        let device = context.device
        var mutableMeshes = meshes
        // One primitive descriptor per mesh with triangles; one geometry per submesh.
        var descriptors: [(Int, MTLPrimitiveAccelerationStructureDescriptor)] = []
        for (mi, mesh) in mutableMeshes.enumerated() {
            let lod0 = mesh.lods[0]
            var geometries: [MTLAccelerationStructureTriangleGeometryDescriptor] = []
            for k in 0..<lod0.submeshCount {
                let s = submeshes[lod0.firstSubmesh + k]
                let g = MTLAccelerationStructureTriangleGeometryDescriptor()
                g.vertexBuffer = vertexBuffer
                g.vertexBufferOffset = Int(s.vertexOffset) * MemoryLayout<NFVertex>.stride
                g.vertexStride = MemoryLayout<NFVertex>.stride
                g.vertexFormat = .float3
                g.indexBuffer = indexBuffer
                g.indexBufferOffset = Int(s.indexOffset) * 4
                g.indexType = .uint32
                g.triangleCount = Int(s.indexCount) / 3
                // Blend (glass) materials are non-opaque so rays can skip them
                // cheaply; alpha-tested ones so the cutout query can test them.
                let mat = Int(s.materialIndex)
                g.opaque = mat >= materials.count || Self.isOpaqueForRays(materials[mat])
                geometries.append(g)
            }
            // Keep geometry indices equal to submesh indices: empty submeshes still get a slot.
            guard geometries.contains(where: { $0.triangleCount > 0 }) else { continue }
            let d = MTLPrimitiveAccelerationStructureDescriptor()
            d.geometryDescriptors = geometries
            d.usage = []
            descriptors.append((mi, d))
        }
        guard !descriptors.isEmpty else { return }

        // Build, read compacted sizes, compact.
        var built: [MTLAccelerationStructure] = []
        var maxScratch = 0
        for (_, d) in descriptors {
            let sizes = device.accelerationStructureSizes(descriptor: d)
            guard let a = device.makeAccelerationStructure(size: sizes.accelerationStructureSize) else {
                throw NightfallError.resourceCreationFailed("BLAS (\(sizes.accelerationStructureSize) bytes)")
            }
            built.append(a)
            maxScratch = max(maxScratch, sizes.buildScratchBufferSize)
        }
        let scratch = try context.makeBuffer(length: maxScratch, label: "BLAS scratch", options: .storageModePrivate)
        let sizeBuffer = try context.makeBuffer(length: descriptors.count * 4, label: "BLAS compacted sizes")
        // A shared scratch buffer serialises the builds; one encoder per build keeps that explicit.
        let cb = try context.makeCommandBuffer(label: "Build BLAS")
        for (i, (_, d)) in descriptors.enumerated() {
            guard let e = cb.makeAccelerationStructureCommandEncoder() else { throw NightfallError.resourceCreationFailed("AS encoder") }
            e.build(accelerationStructure: built[i], descriptor: d, scratchBuffer: scratch, scratchBufferOffset: 0)
            e.writeCompactedSize(accelerationStructure: built[i], buffer: sizeBuffer, offset: i * 4, sizeDataType: .uint)
            e.endEncoding()
        }
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw NightfallError.resourceCreationFailed("BLAS build: \(error)") }

        let sizes = sizeBuffer.contents().bindMemory(to: UInt32.self, capacity: descriptors.count)
        let cb2 = try context.makeCommandBuffer(label: "Compact BLAS")
        guard let e2 = cb2.makeAccelerationStructureCommandEncoder() else { throw NightfallError.resourceCreationFailed("AS encoder") }
        var compacted: [MTLAccelerationStructure] = []
        for (i, (mi, _)) in descriptors.enumerated() {
            guard let c = device.makeAccelerationStructure(size: Int(sizes[i])) else {
                throw NightfallError.resourceCreationFailed("compacted BLAS")
            }
            c.label = "BLAS \(scene.meshes[mi].name)"
            e2.copyAndCompact(sourceAccelerationStructure: built[i], destinationAccelerationStructure: c)
            compacted.append(c)
            mutableMeshes[mi].blasIndex = i
        }
        e2.endEncoding()
        cb2.commit()
        cb2.waitUntilCompleted()
        if let error = cb2.error { throw NightfallError.resourceCreationFailed("BLAS compaction: \(error)") }
        blas = compacted
        if logRayTracingStats { logRayTracingStats(scene: scene, meshes: mutableMeshes) }

        // Instance descriptors (one ring buffer per frame in flight) and the TLAS.
        let stride = MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride
        for i in 0..<NFConstants.framesInFlight {
            let b = try context.makeBuffer(length: max(1, instanceCount) * stride, label: "TLAS instances[\(i)]")
            let p = b.contents().bindMemory(to: MTLAccelerationStructureInstanceDescriptor.self, capacity: max(1, instanceCount))
            for (k, inst) in scene.instances.enumerated() {
                p[k] = Self.instanceDescriptor(inst, blasIndex: mutableMeshes[inst.mesh.index].blasIndex, mask: instanceRayMasks[k],
                                               options: instanceOpacityOptions[k],
                                               excludedPrefixes: rayTracingExcludedPrefixes)
            }
            instanceDescriptorBuffers.append(b)
        }
        let tdesc = MTLInstanceAccelerationStructureDescriptor()
        tdesc.instancedAccelerationStructures = compacted
        tdesc.instanceCount = instanceCount
        tdesc.instanceDescriptorBuffer = instanceDescriptorBuffers[0]
        tdesc.instanceDescriptorType = .default
        tdesc.usage = hasDynamicInstances ? .refit : []
        let tsizes = device.accelerationStructureSizes(descriptor: tdesc)
        guard let tlas = device.makeAccelerationStructure(size: tsizes.accelerationStructureSize) else {
            throw NightfallError.resourceCreationFailed("TLAS")
        }
        tlas.label = "TLAS"
        let tscratch = try context.makeBuffer(length: max(tsizes.buildScratchBufferSize, 16), label: "TLAS scratch", options: .storageModePrivate)
        let cb3 = try context.makeCommandBuffer(label: "Build TLAS")
        guard let e3 = cb3.makeAccelerationStructureCommandEncoder() else { throw NightfallError.resourceCreationFailed("AS encoder") }
        e3.build(accelerationStructure: tlas, descriptor: tdesc, scratchBuffer: tscratch, scratchBufferOffset: 0)
        e3.endEncoding()
        cb3.commit()
        cb3.waitUntilCompleted()
        if let error = cb3.error { throw NightfallError.resourceCreationFailed("TLAS build: \(error)") }
        accelerationStructure = tlas
        tlasDescriptor = tdesc
        if hasDynamicInstances {
            refitScratch = try context.makeBuffer(length: max(tsizes.refitScratchBufferSize, 16), label: "TLAS refit scratch", options: .storageModePrivate)
            rebuildScratch = tscratch
            recordBuildPositions(scene)
        }
        meshes = mutableMeshes
    }

    // MARK: - Textures

    static func uploadTextures(_ assets: [TextureAsset], context: RenderContext) throws -> [MTLTexture] {
        guard !assets.isEmpty else { return [] }
        // Check every asset before encoding anything. Pixel uploads take
        // uncompressed colour formats only: anything else (block compressed,
        // packed, integer, depth) has no simple row layout here, or cannot be
        // sampled as float by the shaders.
        for asset in assets {
            guard case .pixels(let bytes) = asset.source else { continue }
            guard let bpp = Self.bytesPerPixel(asset.format) else {
                throw NightfallError.unsupported("texture '\(asset.name)': pixel format \(asset.format.rawValue) cannot be uploaded from pixels")
            }
            let rowBytes = asset.width * bpp
            guard bytes.count >= rowBytes * asset.height else {
                throw NightfallError.invalidScene("texture '\(asset.name)' has \(bytes.count) bytes, needs \(rowBytes * asset.height)")
            }
        }
        var result: [MTLTexture] = []
        var staging: [MTLBuffer] = []
        let cb = try context.makeCommandBuffer(label: "Upload textures")
        guard let blit = cb.makeBlitCommandEncoder() else { throw NightfallError.resourceCreationFailed("blit encoder") }
        do {
            for asset in assets {
                switch asset.source {
                case .texture(let t):
                    result.append(t)
                case .pixels(let bytes):
                    let rowBytes = asset.width * (Self.bytesPerPixel(asset.format) ?? 0)
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: asset.format, width: asset.width, height: asset.height,
                                                                     mipmapped: asset.generateMipmaps)
                    d.storageMode = .private
                    d.usage = [.shaderRead]
                    let t = try context.makeTexture(d, label: asset.name)
                    let b = try context.makeBuffer(array: bytes, label: "staging \(asset.name)")
                    staging.append(b)
                    blit.copy(from: b, sourceOffset: 0, sourceBytesPerRow: rowBytes, sourceBytesPerImage: rowBytes * asset.height,
                              sourceSize: MTLSize(width: asset.width, height: asset.height, depth: 1),
                              to: t, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
                    if asset.generateMipmaps && t.mipmapLevelCount > 1 { blit.generateMipmaps(for: t) }
                    result.append(t)
                }
            }
        } catch {
            blit.endEncoding()
            throw error
        }
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        _ = staging
        if let error = cb.error { throw NightfallError.resourceCreationFailed("texture upload: \(error)") }
        return result
    }

    /// Bytes per pixel of the formats `uploadTextures` accepts from pixels
    /// (uncompressed, filterable colour formats); nil for any other.
    static func bytesPerPixel(_ f: MTLPixelFormat) -> Int? {
        switch f {
        case .r8Unorm, .r8Unorm_srgb, .r8Snorm: return 1
        case .rg8Unorm, .rg8Unorm_srgb, .rg8Snorm, .r16Unorm, .r16Snorm, .r16Float: return 2
        case .rgba8Unorm, .rgba8Unorm_srgb, .rgba8Snorm, .bgra8Unorm, .bgra8Unorm_srgb,
             .rg16Unorm, .rg16Snorm, .rg16Float, .r32Float, .rgb10a2Unorm, .rg11b10Float: return 4
        case .rgba16Unorm, .rgba16Snorm, .rgba16Float, .rg32Float: return 8
        case .rgba32Float: return 16
        default: return nil
        }
    }

    // MARK: - Distant lights

    static func tileDistantLights(_ lights: [DistantLight], tileSize: Float) -> ([NFDistantLight], [NFDistantLightTile]) {
        guard !lights.isEmpty else { return ([], []) }
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        for l in lights {
            lo = simd_min(lo, SIMD2(l.position.x, l.position.z))
            hi = simd_max(hi, SIMD2(l.position.x, l.position.z))
        }
        let nx = max(1, Int(((hi.x - lo.x) / tileSize).rounded(.down)) + 1)
        let nz = max(1, Int(((hi.y - lo.y) / tileSize).rounded(.down)) + 1)
        func tileIndex(_ p: SIMD3<Float>) -> Int {
            let ix = min(nx - 1, max(0, Int((p.x - lo.x) / tileSize)))
            let iz = min(nz - 1, max(0, Int((p.z - lo.y) / tileSize)))
            return iz * nx + ix
        }
        // Counting sort by tile.
        var counts = [Int](repeating: 0, count: nx * nz)
        for l in lights { counts[tileIndex(l.position)] += 1 }
        var starts = [Int](repeating: 0, count: nx * nz)
        var running = 0
        for i in 0..<counts.count { starts[i] = running; running += counts[i] }
        var sorted = [NFDistantLight](repeating: NFDistantLight(), count: lights.count)
        var cursor = starts
        var bounds = [AABB](repeating: .empty, count: nx * nz)
        for l in lights {
            let t = tileIndex(l.position)
            sorted[cursor[t]] = l.gpu
            cursor[t] += 1
            bounds[t].extend(l.position)
        }
        // Within each tile, order lights so that every prefix is spread evenly over the tile:
        // DistantLightsPass thins far tiles by drawing only their first N lights (and making
        // those brighter). Sort the tile along a Morton (Z-order) curve, then read that list in
        // bit-reversed index order: the first light is at the start of the curve, the second
        // half-way along it, the next two at the quarter points, and so on.
        for t in 0..<counts.count where counts[t] > 2 {
            let ix = t % nx, iz = t / nx
            let origin = SIMD2<Float>(lo.x + Float(ix) * tileSize, lo.y + Float(iz) * tileSize)
            let range = starts[t]..<(starts[t] + counts[t])
            var keyed: [(UInt32, NFDistantLight)] = range.map { k in
                let p = sorted[k].positionSize
                let q = simd_clamp((SIMD2(p.x, p.z) - origin) / tileSize, SIMD2(repeating: 0), SIMD2(repeating: 0.99999))
                return (Self.mortonCode(UInt32(q.x * 65536), UInt32(q.y * 65536)), sorted[k])
            }
            keyed.sort { $0.0 < $1.0 }
            var j = range.lowerBound
            for r in Self.stratifiedOrder(count: keyed.count) {
                sorted[j] = keyed[r].1
                j += 1
            }
        }
        var tiles: [NFDistantLightTile] = []
        for i in 0..<counts.count where counts[i] > 0 {
            var tile = NFDistantLightTile()
            tile.boundsMin = SIMD4(bounds[i].min, 0)
            tile.boundsMax = SIMD4(bounds[i].max, 0)
            tile.firstLight = UInt32(starts[i])
            tile.lightCount = UInt32(counts[i])
            tiles.append(tile)
        }
        return (sorted, tiles)
    }

    /// Morton (Z-order) code of two 16-bit coordinates.
    static func mortonCode(_ x: UInt32, _ y: UInt32) -> UInt32 {
        func spread(_ v: UInt32) -> UInt32 {
            var v = v & 0xFFFF
            v = (v | (v << 8)) & 0x00FF_00FF
            v = (v | (v << 4)) & 0x0F0F_0F0F
            v = (v | (v << 2)) & 0x3333_3333
            v = (v | (v << 1)) & 0x5555_5555
            return v
        }
        return spread(x) | (spread(y) << 1)
    }

    /// The indices 0..<count in bit-reversed (van der Corput) order: 0, n/2, n/4, 3n/4, …
    /// Every prefix of the result is spread evenly over 0..<count.
    static func stratifiedOrder(count: Int) -> [Int] {
        guard count > 1 else { return Array(0..<count) }
        var bits = 0
        while (1 << bits) < count { bits += 1 }
        var order: [Int] = []
        order.reserveCapacity(count)
        for i in 0..<(1 << bits) {
            let r = Int(UInt32(i).bitReversed >> UInt32(32 - bits))
            if r < count { order.append(r) }
        }
        return order
    }
}

private extension UInt32 {
    var bitReversed: UInt32 {
        var v = self
        v = ((v >> 1) & 0x5555_5555) | ((v & 0x5555_5555) << 1)
        v = ((v >> 2) & 0x3333_3333) | ((v & 0x3333_3333) << 2)
        v = ((v >> 4) & 0x0F0F_0F0F) | ((v & 0x0F0F_0F0F) << 4)
        v = ((v >> 8) & 0x00FF_00FF) | ((v & 0x00FF_00FF) << 8)
        return (v >> 16) | (v << 16)
    }
}

/// Process-wide counter for `SceneGPU.uploadID`.
private final class UploadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UInt64 = 0
    func next() -> UInt64 {
        lock.lock(); defer { lock.unlock() }
        value += 1
        return value
    }
}
