import Metal
import simd

/// Stage 2 of the article: shadow maps.
///
/// Moon: `settings.shadows.cascadeCount` cascades of `cascadeResolution`²,
/// fitted to slices of the view frustum (bounding spheres, see
/// `CascadeFitting`), reverse-Z orthographic. With `cascadeSnapFraction` > 0
/// the cascade only moves in steps of that fraction of its radius, so its
/// matrix stays the same for many frames and the map is cached: static casters
/// are drawn once into `shadow.cascadeStatic`, and a frame with moving casters
/// in the cascade copies that back and draws only the moving ones on top.
/// Far cascades (index 2 and up) take turns: at most
/// `farCascadeUpdatesPerFrame` of them are redrawn per frame.
///
/// Casters are drawn in chunks of about 4 k triangles (`ShadowGeometry`), each
/// culled against the cascade or light face, with a position-only depth
/// pipeline. A single huge mesh (the hillside) then costs only the chunks a
/// map can see.
///
/// Local lights: a `localAtlasResolution`² atlas of square tiles, one per face
/// (1 face for narrow spots, 5 for one-sided rect/disk lights, a 6-face cube
/// for spheres, tubes and two-sided lights; layout in Shadows.h). Tile size
/// follows how close the light is and how sharp its shadows are. Brightness
/// changes (flicker) do not invalidate a map. Lights with
/// `shadowMode == .cached` render their static casters once into a second
/// atlas (the cache); when a dynamic caster moves inside a cached light's
/// range, the static tile is copied back and only the dynamic casters are
/// drawn on top. Lights with `.dynamic` are fully redrawn. At most
/// `localUpdatesPerFrame` lights are (re)drawn per frame: first lights with
/// no map yet (most important first), then lights whose map is out of date
/// (longest waiting first), then moving casters and dynamic lights. A light
/// keeps its last complete map, with the matrices it was drawn with, until
/// the new one is drawn: after it moved, and after its tile was reallocated
/// (the old tile stays allocated until then, unless the atlas is too full).
///
/// Translucent casters (glass) go into half-resolution tint maps: the product
/// of their transmission tints plus the depth of the one nearest the light
/// (see Shadows.h). Glass is treated as static for local lights.
///
/// Inputs:  scene geometry, area lights with shadow modes, moon direction,
///          camera. Outputs: shadowCascades, shadowAtlas, the tint maps,
///          shadowData, localShadows, and `NFAreaLight.shadowIndex` in this
///          frame's area-light buffer.
public final class ShadowPass: RenderPass {
    public let name = "Shadow"
    public var isEnabled = true

    /// Capacity of `localShadows` (faces, not lights).
    public static let maxLocalShadows = 1024

    public static let cascadeTintKey: TextureKey = "shadow.cascadeTint"
    public static let cascadeTintDepthKey: TextureKey = "shadow.cascadeTintDepth"
    public static let atlasTintKey: TextureKey = "shadow.atlasTint"
    public static let atlasTintDepthKey: TextureKey = "shadow.atlasTintDepth"
    public static let atlasCacheKey: TextureKey = "shadow.atlasStatic"
    /// Static-only copy of the cascades, for cascades with moving casters in them.
    public static let cascadeCacheKey: TextureKey = "shadow.cascadeStatic"

    /// Bias settings written into NFShadowData / NFLocalShadow.
    public var cascadeDepthBias: Float = 0.01        // m
    public var cascadeNormalBias: Float = 1.0         // texels
    public var localDepthBias: Float = 0.008          // m
    public var localNormalBias: Float = 1.2           // texels
    /// Rasterisation bias for casters (negative: away from the light under reverse-Z).
    public var slopeScaleBias: Float = -2.0
    public var constantBias: Float = -64

    /// Statistics of the last frame (for tests and tuning).
    public private(set) var lastStats = Stats()
    public struct Stats: Equatable {
        public var shadowedLights = 0
        public var faces = 0
        public var fullUpdates = 0
        public var dynamicUpdates = 0
        public var atlasUsage: Float = 0
        /// Cascades redrawn this frame: all casters / only the moving ones.
        public var cascadeStaticRedraws = 0
        public var cascadeDynamicRedraws = 0
        /// Bit i set: cascade i's static casters were redrawn this frame.
        public var cascadeStaticRedrawMask: UInt32 = 0
    }
    private struct CascadeStats { var staticRedraws = 0; var dynamicRedraws = 0; var staticMask: UInt32 = 0 }
    private var lastCascadeStats = CascadeStats()
    private var cascadeRecords: [CascadeRecord?] = []

    /// Guard band (texels) around each local face, `NF_SHADOW_FACE_GUARD`.
    static let faceGuard: Float = 8
    static let localNear: Float = 0.05

    let depthPipeline: MTLRenderPipelineState
    private let positionPipeline: MTLRenderPipelineState
    private let alphaPipeline: MTLRenderPipelineState
    private let clearDepthPipeline: MTLRenderPipelineState
    private let clearTintPipeline: MTLRenderPipelineState
    private let tintDepthPipeline: MTLRenderPipelineState
    private let tintPipeline: MTLRenderPipelineState
    private let depthGreater: MTLDepthStencilState
    private let depthAlways: MTLDepthStencilState
    private let depthNone: MTLDepthStencilState

    // Local-light cache.
    private struct Record {
        var faceCount: Int
        var tile: Int
        var origins: [SIMD2<Int>]
        var lightKey: [Float]            // transform + shape, to notice a moved light
        var rendered = false             // main atlas tile is complete
        var cacheValid = false           // static tile in the cache atlas is valid
        var dynamicDirty = false         // a dynamic caster moved in range since the last draw
        var tintDirty = false            // ...and it was translucent (glass): redraw the tint tile too
        var lastSeenFrame = 0
        var lastDrawnFrame = -1
        /// The last complete map, which the shaders read until the tile is
        /// (re)drawn: after a move it holds the light where it was, after a
        /// reallocation it lives in `oldTile`. nil: nothing drawn yet.
        var shown: Shown?
        /// The previous allocation, kept (and `shown`) until the new tile
        /// has been drawn, then freed.
        var oldTile: (tile: Int, origins: [SIMD2<Int>])?
    }
    /// A complete map: where it is and the face matrices it was drawn with.
    private struct Shown {
        var tile: Int
        var origins: [SIMD2<Int>]
        var viewProj: [simd_float4x4]
    }
    private var records: [Int: Record] = [:]
    /// `scene.areaLights.count` last frame: a change may have shifted indices.
    private var lastLightCount = 0
    private var allocator: ShadowAtlasAllocator?
    /// The atlas and cache textures the records' contents live in.
    private var atlasTextures: [ObjectIdentifier] = []
    private var published: [Int: Int] = [:]
    /// Tests: caps the tile size (forces reallocations).
    var maxTileForTesting: Int?
    private weak var cachedScene: SceneGPU?
    private var casterCache: CasterCache?
    private var cascadeTintDirty = false
    // Diagnostics: with RenderDiagnostics.logShadowStats, logs what was drawn
    // (maps, draws, triangles) on the first frames and every 30th.
    private var debugTriangles = 0
    private var debugDraws = 0
    private var debugLog: [String] = []
    private var debugEnabled = false
    private func debugMark(_ what: String) {
        guard debugEnabled else { return }
        debugLog.append("\(what): \(debugDraws) draws \(debugTriangles / 1000)k tris")
        debugTriangles = 0; debugDraws = 0
    }

    /// True when any shadow-casting instance has a blended (glass-like)
    /// material, i.e. when the tint maps can be anything but white.
    public static func hasTranslucentCasters(scene gpu: SceneGPU, model: Scene) -> Bool {
        for inst in model.instances where inst.flags.contains(.castsShadow) {
            for lod in gpu.meshes[inst.mesh.index].lods {
                for k in 0..<lod.submeshCount {
                    let sub = lod.firstSubmesh + k
                    let mat: Int
                    if let over = inst.materials, k < over.count { mat = over[k].index } else { mat = Int(gpu.submeshes[sub].materialIndex) }
                    let m = gpu.materials[mat]
                    if AlphaMode(rawValue: m.alphaMode) == .blend && m.shadingModel != ShadingModel.unlitEmissive.rawValue { return true }
                }
            }
        }
        return false
    }

    public init(context: RenderContext) throws {
        let shaders = context.shaders
        depthPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_depth_vertex", fragment: nil, colorFormats: [],
            depthFormat: .depth32Float, label: "Shadow.depth"))
        positionPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_position_vertex", fragment: nil, colorFormats: [],
            depthFormat: .depth32Float, label: "Shadow.position"))
        alphaPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_caster_vertex", fragment: "shadow_alpha_fragment", colorFormats: [],
            depthFormat: .depth32Float, label: "Shadow.alpha"))
        clearDepthPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_clear_vertex", fragment: nil, colorFormats: [],
            depthFormat: .depth32Float, label: "Shadow.clearDepth"))
        clearTintPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_clear_vertex", fragment: "shadow_clear_tint_fragment", colorFormats: [.rgba8Unorm],
            depthFormat: .depth32Float, label: "Shadow.clearTint"))
        tintDepthPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_caster_vertex", fragment: "shadow_tint_fragment", colorFormats: [.rgba8Unorm],
            writeMasks: [0], depthFormat: .depth32Float, label: "Shadow.tintDepth"))
        tintPipeline = try shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_caster_vertex", fragment: "shadow_tint_fragment", colorFormats: [.rgba8Unorm],
            blending: [.multiply], depthFormat: .depth32Float, label: "Shadow.tint"))

        func depthState(_ compare: MTLCompareFunction, write: Bool, _ label: String) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            d.label = label
            guard let s = context.device.makeDepthStencilState(descriptor: d) else {
                throw NightfallError.resourceCreationFailed("depth state \(label)")
            }
            return s
        }
        depthGreater = try depthState(.greater, write: true, "Shadow.greater")
        depthAlways = try depthState(.always, write: true, "Shadow.always")
        depthNone = try depthState(.always, write: false, "Shadow.noWrite")
    }

    /// The shadow settings this pass uses: `cascadeCount` in 1...4,
    /// `cascadeResolution` in 256...16384, `localAtlasResolution` rounded down
    /// to a power of two in 256...16384 (the atlas is a quadtree of
    /// power-of-two tiles; any other size could place no tile at all).
    public static func sanitized(_ settings: RenderSettings.Shadows) -> RenderSettings.Shadows {
        var s = settings
        s.cascadeCount = min(max(s.cascadeCount, 1), NFConstants.maxShadowCascades)
        s.cascadeResolution = min(max(s.cascadeResolution, 256), 16384)
        var atlas = 256
        while atlas * 2 <= min(s.localAtlasResolution, 16384) { atlas *= 2 }
        s.localAtlasResolution = atlas
        s.localUpdatesPerFrame = max(s.localUpdatesPerFrame, 1)
        return s
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let s = Self.sanitized(resources.settings.shadows)
        let layers = s.cascadeCount
        let half = max(1, s.cascadeResolution / 2)
        try resources.register(.shadowCascades, TextureSpec(.depth32Float, .fixed(width: s.cascadeResolution, height: s.cascadeResolution),
                                                            kind: .texture2DArray(layers: layers),
                                                            usage: [.shaderRead, .renderTarget], clear: .depth(0)))
        try resources.register(Self.cascadeCacheKey, TextureSpec(.depth32Float, .fixed(width: s.cascadeResolution, height: s.cascadeResolution),
                                                                 kind: .texture2DArray(layers: layers),
                                                                 usage: [.renderTarget], clear: .depth(0)))
        cascadeRecords.removeAll()
        try resources.register(Self.cascadeTintKey, TextureSpec(.rgba8Unorm, .fixed(width: half, height: half),
                                                                kind: .texture2DArray(layers: layers),
                                                                usage: [.shaderRead, .renderTarget], clear: .one))
        try resources.register(Self.cascadeTintDepthKey, TextureSpec(.depth32Float, .fixed(width: half, height: half),
                                                                     kind: .texture2DArray(layers: layers),
                                                                     usage: [.shaderRead, .renderTarget], clear: .depth(0)))
        let atlas = s.localAtlasResolution
        try resources.register(.shadowAtlas, TextureSpec(.depth32Float, .fixed(width: atlas, height: atlas),
                                                         usage: [.shaderRead, .renderTarget], clear: .depth(0)))
        try resources.register(Self.atlasCacheKey, TextureSpec(.depth32Float, .fixed(width: atlas, height: atlas),
                                                               usage: [.renderTarget], clear: .depth(0)))
        try resources.register(Self.atlasTintKey, TextureSpec(.rgba8Unorm, .fixed(width: atlas / 2, height: atlas / 2),
                                                              usage: [.shaderRead, .renderTarget], clear: .one))
        try resources.register(Self.atlasTintDepthKey, TextureSpec(.depth32Float, .fixed(width: atlas / 2, height: atlas / 2),
                                                                   usage: [.shaderRead, .renderTarget], clear: .depth(0)))
        try resources.register(.shadowData, BufferSpec(length: MemoryLayout<NFShadowData>.stride, perFrame: true))
        try resources.register(.localShadows, BufferSpec(length: Self.maxLocalShadows * MemoryLayout<NFLocalShadow>.stride, perFrame: true))
        // A new atlas size: start the cache over. The same size keeps the
        // textures (FrameResources keeps a texture whose spec is unchanged)
        // and with them every map; renderLocalLights notices if they were
        // recreated anyway.
        if allocator?.size != atlas {
            allocator = ShadowAtlasAllocator(size: atlas, minTile: 64)
            records.removeAll()
        }
    }

    public func execute(frame: FrameContext) throws {
        guard frame.settings.shadows.enabled else { writeDisabled(frame); return }
        let (casters, changes) = try prepareCasters(frame)
        let log = frame.diagnostics.logShadowStats ? frame.context.log : nil
        debugEnabled = log != nil
        debugTriangles = 0; debugDraws = 0; debugLog = []
        try renderCascades(frame, casters: casters, changes: changes)
        try renderLocalLights(frame, casters: casters, changes: changes)
        if let log, frame.frameIndex == 0 {
            for c in casters {
                let tris = (c.opaque + c.masked).reduce(0) { $0 + Int($1.indexCount) / 3 }
                let name = frame.sceneModel.instances[Int(c.instance)].name
                log("  caster \(c.instance) \(name) \(tris / 1000)k tris chunks=\(c.opaque.count + c.masked.count) min=\(c.bounds.min) max=\(c.bounds.max) lods=\(frame.scene.meshes[frame.sceneModel.instances[Int(c.instance)].mesh.index].lods.count)")
            }
        }
        if let log, frame.frameIndex < 4 || frame.frameIndex % 30 == 0 {
            log("[shadow f\(frame.frameIndex)] casters \(casters.count) dyn \(casters.filter(\.isDynamic).count) | " + debugLog.joined(separator: " | "))
        }
    }

    public func writeNeutral(frame: FrameContext) throws {
        writeDisabled(frame)
    }

    private func writeDisabled(_ frame: FrameContext) {
        var data = NFShadowData()
        data.params = SIMD4(0, 0, 0, 0)   // w = 0: disabled
        frame.buffer(.shadowData).contents().storeBytes(of: data, as: NFShadowData.self)
        lastStats = Stats()
        published.removeAll()
    }

    // MARK: - Casters

    private struct DrawRef {
        var submesh: UInt32
        var material: UInt32
    }
    /// One spatial chunk of a caster submesh (see ShadowGeometry).
    private struct ChunkDraw {
        var submesh: UInt32
        var material: UInt32
        var indexOffset: UInt32   // in ShadowGeometry.indices
        var indexCount: UInt32
        var vertexOffset: UInt32
        var bounds: AABB          // world space (object space inside CasterCache.perInstance)
    }
    private struct Caster {
        var instance: UInt32
        var bounds: AABB
        var isDynamic: Bool
        var transform: simd_float4x4
        var opaque: [ChunkDraw]
        var masked: [ChunkDraw]
        var translucent: [DrawRef]
    }
    /// What changed since last frame, as world boxes.
    private struct Changes {
        /// Old and new bounds of dynamic casters that moved, appeared or vanished.
        var dynamic: [AABB] = []
        /// Bounds of static casters whose geometry changed (LOD switch).
        var staticGeometry: [AABB] = []
        /// The part of `dynamic` that comes from casters with translucent
        /// (tinting) geometry: those also need their tint maps redrawn.
        var translucentDynamic: [AABB] = []
    }
    /// Per scene upload: which chunks of each instance (per LOD) draw into which map.
    private final class CasterCache {
        weak var scene: SceneGPU?
        let geometry: ShadowGeometry
        var perInstance: [[(opaque: [ChunkDraw], masked: [ChunkDraw], translucent: [DrawRef])]] = []
        /// World-space chunk lists of static instances, key instance * 16 + LOD.
        var staticWorld: [Int: (opaque: [ChunkDraw], masked: [ChunkDraw])] = [:]
        var lastLOD: [Int: Int] = [:]
        var lastDynamic: [Int: (transform: simd_float4x4, bounds: AABB, translucent: Bool)] = [:]
        /// Static instances that cast last frame (to notice `.castsShadow` being toggled).
        var staticCasting: [Bool] = []
        init(scene: SceneGPU, geometry: ShadowGeometry) { self.scene = scene; self.geometry = geometry }
    }

    private func prepareCasters(_ frame: FrameContext) throws -> ([Caster], Changes) {
        let gpu = frame.scene
        let sceneModel = frame.sceneModel
        if casterCache?.scene !== gpu {
            // Which submeshes go where, per instance and LOD.
            var lists: [[(o: [DrawRef], m: [DrawRef], t: [DrawRef])]] = []
            var depthSubmeshes: [Int] = []
            for inst in sceneModel.instances {
                guard inst.flags.contains(.castsShadow) else { lists.append([]); continue }
                lists.append(gpu.meshes[inst.mesh.index].lods.map { lod in
                    var o: [DrawRef] = [], m: [DrawRef] = [], t: [DrawRef] = []
                    for k in 0..<lod.submeshCount {
                        let sub = lod.firstSubmesh + k
                        guard gpu.submeshes[sub].indexCount > 0 else { continue }
                        let mat: Int
                        if let over = inst.materials, k < over.count { mat = over[k].index } else { mat = Int(gpu.submeshes[sub].materialIndex) }
                        let material = gpu.materials[mat]
                        let ref = DrawRef(submesh: UInt32(sub), material: UInt32(mat))
                        switch AlphaMode(rawValue: material.alphaMode) ?? .opaque {
                        case .opaque: o.append(ref); depthSubmeshes.append(sub)
                        case .mask: m.append(ref); depthSubmeshes.append(sub)
                        case .blend:
                            // Glass and other blended surfaces tint light instead of blocking it.
                            if material.shadingModel != ShadingModel.unlitEmissive.rawValue { t.append(ref) }
                        }
                    }
                    return (o, m, t)
                })
            }
            let geometry = try ShadowGeometry(context: frame.context, scene: gpu, submeshes: depthSubmeshes)
            func chunked(_ refs: [DrawRef]) -> [ChunkDraw] {
                refs.flatMap { r -> [ChunkDraw] in
                    let s = gpu.submeshes[Int(r.submesh)]
                    return geometry.chunks(ofSubmesh: Int(r.submesh)).map {
                        ChunkDraw(submesh: r.submesh, material: r.material, indexOffset: $0.indexOffset, indexCount: $0.indexCount,
                                  vertexOffset: s.vertexOffset, bounds: $0.bounds)
                    }
                }
            }
            let cache = CasterCache(scene: gpu, geometry: geometry)
            cache.perInstance = lists.map { $0.map { (chunked($0.o), chunked($0.m), $0.t) } }
            casterCache = cache
            records.removeAll()
            cascadeRecords.removeAll()
            if let a = allocator { allocator = ShadowAtlasAllocator(size: a.size, minTile: a.minTile) }
            cachedScene = gpu
        }
        guard let cache = casterCache else { return ([], Changes()) }
        let view = frame.uniforms.view
        let projScaleY = frame.uniforms.proj.columns.1.y
        var changes = Changes()
        var out: [Caster] = []
        out.reserveCapacity(sceneModel.instances.count)
        var seenDynamic = Set<Int>()
        func toWorld(_ list: [ChunkDraw], _ m: simd_float4x4) -> [ChunkDraw] {
            list.map { var c = $0; c.bounds = $0.bounds.transformed(by: m); return c }
        }
        // Shadows follow `.castsShadow` only: an instance hidden with
        // `.visible` still casts (a shadow-only stand-in). An instance that
        // did not cast when the scene was uploaded has no caster geometry
        // and is skipped until the next upload (markStructureChanged).
        // A static instance that starts or stops casting changes the cached
        // static maps around it.
        if cache.staticCasting.count != cache.perInstance.count {
            cache.staticCasting = cache.perInstance.indices.map {
                !cache.perInstance[$0].isEmpty && $0 < sceneModel.instances.count && sceneModel.instances[$0].flags.contains(.isStatic)
            }
        }
        for (i, inst) in sceneModel.instances.enumerated() where i < cache.perInstance.count {
            let casts = inst.flags.contains(.castsShadow) && !cache.perInstance[i].isEmpty
            let staticCaster = casts && inst.flags.contains(.isStatic)
            if staticCaster != cache.staticCasting[i] {
                changes.staticGeometry.append(gpu.worldBounds(ofInstance: i))
                cache.staticCasting[i] = staticCaster
            }
            guard casts else { continue }
            let box = gpu.worldBounds(ofInstance: i)
            let mesh = gpu.meshes[inst.mesh.index]
            // Same LOD as the camera sees, so receivers and casters match.
            var lodIndex = 0
            if mesh.lods.count > 1 {
                let depth = -view.transformPoint(box.center).z
                let radius = simd_length(box.extent)
                let fraction = depth > radius ? radius * projScaleY / depth : .infinity
                for (li, lod) in mesh.lods.enumerated().dropFirst() where fraction < lod.screenFraction { lodIndex = li }
            }
            let isDynamic = !inst.flags.contains(.isStatic)
            let refs = cache.perInstance[i][lodIndex]
            let t = inst.transform
            let opaque: [ChunkDraw], masked: [ChunkDraw]
            if isDynamic {
                opaque = toWorld(refs.opaque, t)
                masked = toWorld(refs.masked, t)
                seenDynamic.insert(i)
                let translucent = !refs.translucent.isEmpty
                if let last = cache.lastDynamic[i] {
                    if last.transform != t {
                        changes.dynamic.append(last.bounds); changes.dynamic.append(box)
                        if translucent || last.translucent { changes.translucentDynamic += [last.bounds, box] }
                    }
                } else {
                    changes.dynamic.append(box)
                    if translucent { changes.translucentDynamic.append(box) }
                }
                cache.lastDynamic[i] = (t, box, translucent)
            } else {
                let key = i * 16 + lodIndex
                if let w = cache.staticWorld[key] {
                    (opaque, masked) = w
                } else {
                    opaque = toWorld(refs.opaque, t)
                    masked = toWorld(refs.masked, t)
                    cache.staticWorld[key] = (opaque, masked)
                }
                if let last = cache.lastLOD[i], last != lodIndex { changes.staticGeometry.append(box) }
                cache.lastLOD[i] = lodIndex
            }
            out.append(Caster(instance: UInt32(i), bounds: box, isDynamic: isDynamic, transform: t,
                              opaque: opaque, masked: masked, translucent: refs.translucent))
        }
        // Dynamic casters that stopped casting (removed, flags changed).
        for (i, last) in cache.lastDynamic where !seenDynamic.contains(i) {
            changes.dynamic.append(last.bounds)
            if last.translucent { changes.translucentDynamic.append(last.bounds) }
            cache.lastDynamic[i] = nil
        }
        return (out, changes)
    }

    private enum Layer { case all, staticOnly, dynamicOnly }

    private static func layerSkips(_ c: Caster, _ layer: Layer) -> Bool {
        switch layer {
        case .staticOnly: return c.isDynamic
        case .dynamicOnly: return !c.isDynamic
        case .all: return false
        }
    }

    /// Whether any caster of `layer` has depth geometry inside the volume.
    private func anyCaster(_ casters: [Caster], frustum: Frustum, sphere: (SIMD3<Float>, Float)?, layer: Layer) -> Bool {
        casters.contains { c in
            !Self.layerSkips(c, layer) && !(c.opaque.isEmpty && c.masked.isEmpty) && frustum.intersects(c.bounds)
                && (sphere.map { Self.box(c.bounds, intersectsSphere: $0.0, $0.1) } ?? true)
        }
    }

    /// Opaque and alpha-tested casters into the bound depth target, chunk by
    /// chunk, culled against the frustum (and the light's range sphere).
    private func drawDepth(_ enc: MTLRenderCommandEncoder, frame: FrameContext, casters: [Caster], viewProj: simd_float4x4,
                           sphere: (SIMD3<Float>, Float)?, layer: Layer) {
        guard let geometry = casterCache?.geometry else { return }
        let frustum = Frustum(viewProjection: viewProj)
        func visible(_ b: AABB) -> Bool {
            frustum.intersects(b) && (sphere.map { Self.box(b, intersectsSphere: $0.0, $0.1) } ?? true)
        }
        enc.setDepthStencilState(depthGreater)
        enc.setDepthBias(constantBias, slopeScale: slopeScaleBias, clamp: -0.05)

        // Opaque: positions only, one matrix per instance.
        enc.setRenderPipelineState(positionPipeline)
        enc.setVertexBuffer(geometry.positions, offset: 0, index: NFBufferIndex.pass + 2)
        for c in casters where !Self.layerSkips(c, layer) && !c.opaque.isEmpty && visible(c.bounds) {
            var mvp = viewProj * c.transform
            var bound = false
            for d in c.opaque where visible(d.bounds) {
                if !bound { enc.setVertexBytes(&mvp, length: MemoryLayout<simd_float4x4>.stride, index: NFBufferIndex.pass); bound = true }
                debugTriangles += Int(d.indexCount) / 3
                debugDraws += 1
                enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(d.indexCount), indexType: .uint32,
                                          indexBuffer: geometry.indices, indexBufferOffset: Int(d.indexOffset) * 4,
                                          instanceCount: 1, baseVertex: Int(d.vertexOffset), baseInstance: 0)
            }
        }
        // Alpha-tested: full vertex for the UV, material lookup in the fragment.
        if casters.contains(where: { !$0.masked.isEmpty }) {
            enc.setRenderPipelineState(alphaPipeline)
            enc.setVertexValue(viewProj, index: NFBufferIndex.pass + 1)
            for c in casters where !Self.layerSkips(c, layer) && !c.masked.isEmpty && visible(c.bounds) {
                for d in c.masked where visible(d.bounds) {
                    let data = NFDrawData(instanceIndex: c.instance, submeshIndex: d.submesh, materialIndex: d.material, flags: 0)
                    enc.setVertexValue(data, index: NFBufferIndex.pass)
                    debugTriangles += Int(d.indexCount) / 3
                    debugDraws += 1
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(d.indexCount), indexType: .uint32,
                                              indexBuffer: geometry.indices, indexBufferOffset: Int(d.indexOffset) * 4,
                                              instanceCount: 1, baseVertex: Int(d.vertexOffset), baseInstance: 0)
                }
            }
        }
        enc.setDepthBias(0, slopeScale: 0, clamp: 0)
    }

    /// Translucent casters into the bound tint colour + tint depth targets.
    private func drawTint(_ enc: MTLRenderCommandEncoder, frame: FrameContext, casters: [Caster], viewProj: simd_float4x4,
                          sphere: (SIMD3<Float>, Float)?) {
        let gpu = frame.scene
        let frustum = Frustum(viewProjection: viewProj)
        func drawAll() {
            for c in casters where !c.translucent.isEmpty && frustum.intersects(c.bounds) {
                if let (center, radius) = sphere, !Self.box(c.bounds, intersectsSphere: center, radius) { continue }
                for r in c.translucent {
                    let sub = gpu.submeshes[Int(r.submesh)]
                    let data = NFDrawData(instanceIndex: c.instance, submeshIndex: r.submesh, materialIndex: r.material, flags: 0)
                    enc.setVertexValue(data, index: NFBufferIndex.pass)
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(sub.indexCount), indexType: .uint32,
                                              indexBuffer: gpu.indexBuffer, indexBufferOffset: Int(sub.indexOffset) * 4,
                                              instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: 0)
                }
            }
        }
        enc.setVertexValue(viewProj, index: NFBufferIndex.pass + 1)
        // Depth of the translucent caster nearest the light...
        enc.setDepthStencilState(depthGreater)
        enc.setRenderPipelineState(tintDepthPipeline)
        drawAll()
        // ...and the product of every layer's tint.
        enc.setDepthStencilState(depthNone)
        enc.setRenderPipelineState(tintPipeline)
        drawAll()
    }

    /// Heights (world y) of the caster chunks that reach into the sphere, with half a metre of
    /// margin, rounded out to steps of radius / 32 (at least 25 cm) so the fitted cascade
    /// (`RenderSettings.Shadows.fitCascadeHeight`) changes only when they change by a step. Every
    /// receiver that also casts lies in between; one that does not and lies outside falls through
    /// to the next cascade. nil: nothing casts there.
    private static func casterHeights(_ casters: [Caster], center: SIMD3<Float>, radius: Float) -> ClosedRange<Float>? {
        var lo = Float.greatestFiniteMagnitude, hi = -Float.greatestFiniteMagnitude
        func add(_ b: AABB) {
            guard box(b, intersectsSphere: center, radius) else { return }
            lo = min(lo, b.min.y)
            hi = max(hi, b.max.y)
        }
        for c in casters where box(c.bounds, intersectsSphere: center, radius) {
            // Nothing new to learn from its chunks; or all of it is inside: its own bounds will do.
            if c.bounds.min.y >= lo && c.bounds.max.y <= hi { continue }
            let far = simd_max(abs(c.bounds.min - center), abs(c.bounds.max - center))
            if simd_length_squared(far) <= radius * radius { add(c.bounds); continue }
            for d in c.opaque { add(d.bounds) }
            for d in c.masked { add(d.bounds) }
            if !c.translucent.isEmpty { add(c.bounds) }
        }
        guard lo <= hi else { return nil }
        let step = max(0.25, radius / 32)
        return ((lo - 0.5) / step).rounded(.down) * step ... ((hi + 0.5) / step).rounded(.up) * step
    }

    private static func box(_ b: AABB, intersectsSphere c: SIMD3<Float>, _ r: Float) -> Bool {
        let q = simd_clamp(c, b.min, b.max)
        return simd_length_squared(q - c) <= r * r
    }

    // MARK: - Directional light cascades (sun or moon, Environment.directionalLight)

    /// What one cascade slice currently holds.
    private struct CascadeRecord {
        /// The cascade the map was drawn for (published to the shaders).
        var cascade: CascadeFitting.Cascade
        /// The map holds the static casters for `cascade`.
        var valid = false
        /// The static-only map is also in the cache array (needed to redraw
        /// moving casters without redrawing the static ones).
        var staticInCache = false
        /// Moving casters were drawn on top last time.
        var hadDynamic = false
        var tintValid = false
        /// A static caster changed inside the cascade since it was drawn.
        var staticPending = false
        /// Frame the static casters were last drawn (far cascades take turns by it).
        var lastStaticFrame = -1
    }

    /// Cascade centres snap to a grid of this fraction of their radius (see
    /// `CascadeFitting.fit`). Larger: fewer redraws, slightly coarser texels.
    public var cascadeSnapFraction: Float = 0.125
    /// At most this many (at least 1) of the far cascades (index 2 and up)
    /// are redrawn in one frame when they already hold a usable map, the one
    /// that waited longest first. The others keep their old matrix; points
    /// they no longer cover fall through to the next cascade in the shader.
    public var farCascadeUpdatesPerFrame = 1

    private func renderCascades(_ frame: FrameContext, casters: [Caster], changes: Changes) throws {
        let s = Self.sanitized(frame.settings.shadows)
        let light = frame.sceneModel.environment.directionalLight(cameraPosition: frame.uniforms.cameraPosition.xyz)
        let count = s.cascadeCount
        var data = NFShadowData()
        guard light.illuminance > 0 else {
            frame.buffer(.shadowData).contents().storeBytes(of: data, as: NFShadowData.self)
            return
        }
        var casterBounds = AABB.empty
        for c in casters { casterBounds.extend(c.bounds) }
        let u = frame.uniforms
        let fitted = CascadeFitting.fit(cameraView: u.view, tanHalfFovY: u.tanHalfFovY, aspect: u.aspect, near: u.nearPlane,
                                        maxDistance: s.maxDistance, count: count, resolution: s.cascadeResolution,
                                        towardsLight: light.direction, casterBounds: casterBounds,
                                        snapFraction: cascadeSnapFraction, splitLambda: s.splitLambda,
                                        heightRange: s.fitCascadeHeight ? { Self.casterHeights(casters, center: $0, radius: $1) } : nil)
        if cascadeRecords.count != count { cascadeRecords = Array(repeating: nil, count: count) }
        let depth = frame.texture(.shadowCascades)
        let cache = frame.texture(Self.cascadeCacheKey)
        let tint = frame.texture(Self.cascadeTintKey)
        let tintDepth = frame.texture(Self.cascadeTintDepthKey)
        let translucent = casters.contains { !$0.translucent.isEmpty }
        var stats = CascadeStats()

        func depthPass(_ target: MTLTexture, slice: Int, clear: Bool, _ label: String, _ body: (MTLRenderCommandEncoder) -> Void) throws {
            let rp = MTLRenderPassDescriptor()
            rp.depthAttachment.texture = target
            rp.depthAttachment.slice = slice
            rp.depthAttachment.loadAction = clear ? .clear : .load
            rp.depthAttachment.clearDepth = 0
            rp.depthAttachment.storeAction = .store
            let enc = try frame.makeRenderEncoder(rp, label)
            frame.bindCommon(enc)
            enc.setCullMode(.none)
            body(enc)
            enc.endEncoding()
        }
        func copySlice(_ i: Int) throws {
            let blit = try frame.makeBlitEncoder("cascadeRestore\(i)")
            blit.copy(from: cache, sourceSlice: i, sourceLevel: 0, to: depth, destinationSlice: i, destinationLevel: 0, sliceCount: 1, levelCount: 1)
            blit.endEncoding()
        }

        // Which cascades need their static casters redrawn. A static caster
        // that changed inside a cascade marks it until it is redrawn, so a
        // far cascade that has to wait its turn does not lose the change.
        var wantsStatic = [Bool](repeating: false, count: count)
        for i in 0..<count {
            var rec = cascadeRecords[i] ?? CascadeRecord(cascade: fitted[i])
            let oldFrustum = Frustum(viewProjection: rec.cascade.viewProj)
            if changes.staticGeometry.contains(where: { oldFrustum.intersects($0) }) { rec.staticPending = true }
            wantsStatic[i] = !rec.valid || rec.cascade.viewProj != fitted[i].viewProj || rec.staticPending
            cascadeRecords[i] = rec
        }
        // Far cascades that hold a usable map take turns, longest waiting first.
        let waiting = (min(2, count)..<count).filter { wantsStatic[$0] && cascadeRecords[$0]!.valid }
            .sorted { (cascadeRecords[$0]!.lastStaticFrame, $0) < (cascadeRecords[$1]!.lastStaticFrame, $1) }
        for i in waiting.dropFirst(max(farCascadeUpdatesPerFrame, 1)) { wantsStatic[i] = false }

        for i in 0..<count {
            let new = fitted[i]
            var rec = cascadeRecords[i]!
            let staticDirty = wantsStatic[i]
            if staticDirty {
                rec.cascade = new
                rec.staticPending = false
                rec.lastStaticFrame = frame.frameIndex
            }
            let frustum = Frustum(viewProjection: rec.cascade.viewProj)
            let hasDynamic = anyCaster(casters, frustum: frustum, sphere: nil, layer: .dynamicOnly)
            let dynamicDirty = (hasDynamic || rec.hadDynamic) && changes.dynamic.contains { frustum.intersects($0) }
                || hasDynamic != rec.hadDynamic
            if changes.translucentDynamic.contains(where: { frustum.intersects($0) }) { rec.tintValid = false }
            let vp = rec.cascade.viewProj

            if staticDirty {
                stats.staticRedraws += 1
                stats.staticMask |= 1 << UInt32(i)
                if hasDynamic {
                    // Static casters into the cache, copy, moving casters on top.
                    try depthPass(cache, slice: i, clear: true, "cascadeStatic\(i)") { enc in
                        drawDepth(enc, frame: frame, casters: casters, viewProj: vp, sphere: nil, layer: .staticOnly)
                    }
                    try copySlice(i)
                    try depthPass(depth, slice: i, clear: false, "cascadeDynamic\(i)") { enc in
                        drawDepth(enc, frame: frame, casters: casters, viewProj: vp, sphere: nil, layer: .dynamicOnly)
                    }
                    rec.staticInCache = true
                } else {
                    // Nothing moving here: draw straight into the map.
                    try depthPass(depth, slice: i, clear: true, "cascade\(i)") { enc in
                        drawDepth(enc, frame: frame, casters: casters, viewProj: vp, sphere: nil, layer: .staticOnly)
                    }
                    rec.staticInCache = false
                }
                rec.valid = true
                rec.tintValid = false
            } else if dynamicDirty {
                stats.dynamicRedraws += 1
                if !rec.staticInCache {
                    try depthPass(cache, slice: i, clear: true, "cascadeStatic\(i)") { enc in
                        drawDepth(enc, frame: frame, casters: casters, viewProj: vp, sphere: nil, layer: .staticOnly)
                    }
                    rec.staticInCache = true
                }
                try copySlice(i)
                if hasDynamic {
                    try depthPass(depth, slice: i, clear: false, "cascadeDynamic\(i)") { enc in
                        drawDepth(enc, frame: frame, casters: casters, viewProj: vp, sphere: nil, layer: .dynamicOnly)
                    }
                }
            }
            rec.hadDynamic = hasDynamic
            debugMark("c\(i) r=\(Int(rec.cascade.radius))m \(staticDirty ? "static" : dynamicDirty ? "dynamic" : "cached")")

            // Tint maps: only when the map was redrawn or moving glass touched
            // it, and only when glass casts shadows (cleared to white once if
            // it did before).
            if (!rec.tintValid) && (translucent || cascadeTintDirty) {
                let tp = MTLRenderPassDescriptor()
                tp.colorAttachments[0].texture = tint
                tp.colorAttachments[0].slice = i
                tp.colorAttachments[0].loadAction = .clear
                tp.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
                tp.colorAttachments[0].storeAction = .store
                tp.depthAttachment.texture = tintDepth
                tp.depthAttachment.slice = i
                tp.depthAttachment.loadAction = .clear
                tp.depthAttachment.clearDepth = 0
                tp.depthAttachment.storeAction = .store
                let te = try frame.makeRenderEncoder(tp, "cascadeTint\(i)")
                frame.bindCommon(te)
                te.setCullMode(.none)
                if translucent { drawTint(te, frame: frame, casters: casters, viewProj: vp, sphere: nil) }
                te.endEncoding()
                debugMark("tint\(i)")
            }
            rec.tintValid = true
            cascadeRecords[i] = rec
        }
        cascadeTintDirty = translucent
        lastCascadeStats = stats

        let published = cascadeRecords.map { $0!.cascade }
        withUnsafeMutableBytes(of: &data.cascadeViewProj) { raw in
            let m = raw.bindMemory(to: simd_float4x4.self)
            for (i, c) in published.enumerated() { m[i] = c.viewProj }
        }
        var splits = SIMD4<Float>(repeating: s.maxDistance), texels = SIMD4<Float>(repeating: 0)
        for (i, c) in published.enumerated() { splits[i] = c.splitFar; texels[i] = c.texelWorldSize }
        data.cascadeSplits = splits
        data.cascadeTexelWorldSize = texels
        // params.z is the normal bias in metres for cascade 0 (Shadows.h scales it
        // by each cascade's texel size).
        data.params = SIMD4(light.angularRadius, cascadeDepthBias, cascadeNormalBias * texels[0], 1)
        data.cascadeCount = UInt32(published.count)
        data.rayHitBias = s.rayHitBias
        if s.narrowFilterWithoutBlockers { data.flags |= NFShadowData.flagNarrowFilterWithoutBlockers }
        if s.fitCascadeHeight { data.flags |= NFShadowData.flagFittedHeight }
        frame.buffer(.shadowData).contents().storeBytes(of: data, as: NFShadowData.self)
    }

    // MARK: - Local lights

    /// Number of faces and the axes they look along, shared with Shadows.h.
    static func faceCount(_ light: AreaLight) -> Int {
        switch light.shape {
        case .spot(_, _, let outer): return cos(outer) >= 0.5 ? 1 : 5
        case .rect, .disk: return light.twoSided ? 6 : 5
        case .tube, .sphere: return 6
        }
    }

    /// Emitter half-size used for the penumbra (radius of a disc of the same area).
    static func penumbraSize(_ light: AreaLight) -> Float {
        let sx = simd_length(light.transform.columns.0.xyz), sy = simd_length(light.transform.columns.1.xyz)
        switch light.shape {
        case .rect(let w, let h): return (w * sx * h * sy / .pi).squareRoot()
        case .disk(let r), .spot(let r, _, _), .sphere(let r): return r * sx
        case .tube(let l, let r): return ((2 * r * l * sx + .pi * r * r) / .pi).squareRoot()
        }
    }

    /// View-projection of face `face` of a light (reverse-Z, infinite far plane).
    static func faceViewProj(_ light: AreaLight, face: Int, tile: Int) -> simd_float4x4 {
        let m = light.transform
        let pos = m.translation
        let r = simd_normalize(m.columns.0.xyz), u = simd_normalize(m.columns.1.xyz)
        let f = -simd_normalize(m.columns.2.xyz)
        let dirs: [(SIMD3<Float>, SIMD3<Float>)] = [(f, u), (r, u), (-r, u), (u, -f), (-u, f), (-f, u)]
        let (dir, up) = dirs[face]
        let guardScale = 1 / (1 - 2 * faceGuard / Float(tile))
        var tanHalf: Float = guardScale
        if case .spot(_, _, let outer) = light.shape, faceCount(light) == 1 {
            tanHalf = tan(min(outer + 0.05, 1.45)) * guardScale
        }
        let view = Projection.lookAt(eye: pos, target: pos + dir, up: up)
        let proj = Projection.reverseZInfinite(fovY: 2 * atan(tanHalf), aspect: 1, near: localNear)
        return proj * view
    }

    private static func lightKey(_ l: AreaLight) -> [Float] {
        let m = l.transform
        var key = [m.columns.0, m.columns.1, m.columns.2, m.columns.3].flatMap { [$0.x, $0.y, $0.z] }
        switch l.shape {
        case .rect(let w, let h): key += [0, w, h]
        case .disk(let r): key += [1, r]
        case .tube(let len, let r): key += [2, len, r]
        case .sphere(let r): key += [3, r]
        case .spot(let r, let i, let o): key += [4, r, i, o]
        }
        key += [l.range, l.twoSided ? 1 : 0]
        return key
    }

    private struct FaceJob {
        var lightIndex: Int
        var face: Int
        var viewProj: simd_float4x4
        var origin: SIMD2<Int>
        var tile: Int
        var sphere: (SIMD3<Float>, Float)
    }

    /// Frees a record's atlas tiles.
    private func release(_ rec: Record, _ allocator: ShadowAtlasAllocator) {
        for o in rec.origins { allocator.free(origin: o, tile: rec.tile) }
        if let old = rec.oldTile { for o in old.origins { allocator.free(origin: o, tile: old.tile) } }
    }

    /// The first entry in `localShadows` published for area light `light`
    /// last frame (its `shadowIndex`), nil when it was published unshadowed.
    public func publishedShadowIndex(light: Int) -> Int? { published[light] }

    /// `scene.areaLights` may change from frame to frame, and records are
    /// keyed by index. When the count changed (a light was removed or
    /// inserted, shifting the ones after it), a record drawn for a light
    /// that is now at another index moves there with it (matched by
    /// `lightKey`: transform and shape), so its map stays valid. Records of
    /// lights that are gone are freed.
    private func followLights(_ lights: [AreaLight], _ allocator: ShadowAtlasAllocator) {
        defer { lastLightCount = lights.count }
        if lights.count != lastLightCount && !records.isEmpty {
            var keys: [Int: [Float]] = [:]
            var lost: [[Float]: Int] = [:]   // key -> index of a record that no longer matches its light
            for (k, rec) in records {
                if k < lights.count {
                    let key = Self.lightKey(lights[k])
                    keys[k] = key
                    if key == rec.lightKey { continue }
                }
                lost[rec.lightKey] = k
            }
            var moves: [(from: Int, to: Int)] = []
            if !lost.isEmpty {
                for (i, l) in lights.enumerated() where l.shadowMode != .none {
                    let key = keys[i] ?? Self.lightKey(l)
                    if let rec = records[i], rec.lightKey == key { continue }
                    if let from = lost.removeValue(forKey: key), from != i { moves.append((from, i)) }
                }
            }
            var moved: [Int: Record] = [:]
            for m in moves { moved[m.to] = records.removeValue(forKey: m.from) }
            for (to, rec) in moved {
                // Whatever is left at the destination was drawn for another light.
                if let displaced = records.removeValue(forKey: to) { release(displaced, allocator) }
                records[to] = rec
            }
        }
        for (k, rec) in records where k >= lights.count {
            release(rec, allocator)
            records[k] = nil
        }
    }

    private func renderLocalLights(_ frame: FrameContext, casters: [Caster], changes: Changes) throws {
        guard let allocator else { return }
        let s = Self.sanitized(frame.settings.shadows)
        let lights = frame.sceneModel.areaLights
        followLights(lights, allocator)
        let atlas = frame.texture(.shadowAtlas)
        let cache = frame.texture(Self.atlasCacheKey)
        let textureIDs = [ObjectIdentifier(atlas), ObjectIdentifier(cache)]
        if textureIDs != atlasTextures {
            // New (cleared) textures: no map survives.
            for (k, var rec) in records {
                if let old = rec.oldTile { for o in old.origins { allocator.free(origin: o, tile: old.tile) } }
                rec.oldTile = nil
                rec.shown = nil
                rec.rendered = false
                rec.cacheValid = false
                records[k] = rec
            }
            atlasTextures = textureIDs
        }
        let atlasSize = allocator.size
        let cameraPos = frame.camera.position
        let frustum = frame.visibility.frustum
        var stats = Stats()
        stats.cascadeStaticRedraws = lastCascadeStats.staticRedraws
        stats.cascadeDynamicRedraws = lastCascadeStats.dynamicRedraws
        stats.cascadeStaticRedrawMask = lastCascadeStats.staticMask
        // Old and new boxes of moving casters: a caster that leaves a light's
        // range must clear its old shadow too.
        let moved = changes.dynamic

        // Candidates: shadowed lights whose range touches the view, by importance.
        struct Candidate { var index: Int; var importance: Float; var tile: Int; var inView = true }
        var candidates: [Candidate] = []
        for (i, l) in lights.enumerated() where l.shadowMode != .none && l.luminance > 0 && l.range > 0 {
            let p = l.transform.translation
            let reach = l.range + Self.penumbraSize(l) * 2
            guard frustum.intersects(sphereCenter: p, radius: reach) else { continue }
            let dist = simd_length(p - cameraPos)
            // Closer lights cast shadows that cover more of the screen; lights
            // out of view count half (only their light spills into view). Then
            // how sharp the shadows can be: a small emitter casts sharp shadows
            // that need texels, a big one (a luminous ceiling) soft ones that do not.
            let closeness = min(16, 8 / max(dist, 0.5))
            let inView = frustum.intersects(sphereCenter: p, radius: Self.penumbraSize(l)) ? Float(1) : 0.5
            let sharpness = min(2, max(0.25, 0.25 / max(Self.penumbraSize(l), 1e-3)))
            candidates.append(Candidate(index: i, importance: closeness * inView * sharpness, tile: 0, inView: inView == 1))
        }
        candidates.sort { $0.importance > $1.importance || ($0.importance == $1.importance && $0.index < $1.index) }

        // Tile size per face, from a texel budget (85 % of the atlas; the rest
        // absorbs quadtree fragmentation).
        // 1. Every light gets a minimum: 512 in view, 256 out of view, all
        //    halved together until they fit.
        // 2. Most important first, a light grows (up to a quarter of the atlas
        //    wide) while its importance asks for it (512 at 1, doubling per
        //    factor of 2) and the minimums of the lights after it still fit.
        // So lights near the camera get the resolution.
        let maxTile = max(allocator.minTile, min(atlasSize / 4, maxTileForTesting ?? .max))
        let texelBudget = Int(Double(atlasSize * atlasSize) * 0.85)
        var floors = candidates.map { min($0.inView ? 512 : 256, maxTile) }
        func floorTexels(from start: Int) -> Int {
            (start..<candidates.count).reduce(0) { $0 + Self.faceCount(lights[candidates[$1].index]) * floors[$1] * floors[$1] }
        }
        while floorTexels(from: 0) > texelBudget && floors.contains(where: { $0 > 64 }) {
            floors = floors.map { max(64, $0 / 2) }
        }
        var used = 0
        for k in candidates.indices {
            let faces = Self.faceCount(lights[candidates[k].index])
            let rest = floorTexels(from: k + 1)
            let want = Float(512) * candidates[k].importance
            var tile = floors[k]
            while tile * 2 <= maxTile && Float(tile * 2) <= want && used + faces * (tile * 2) * (tile * 2) + rest <= texelBudget {
                tile *= 2
            }
            used += faces * tile * tile
            candidates[k].tile = tile
        }

        // Keep, resize or allocate tiles.
        let candidateSet = Set(candidates.map(\.index))
        for (k, rec) in records where !candidateSet.contains(k) && frame.frameIndex - rec.lastSeenFrame > 120 {
            release(rec, allocator)
            records[k] = nil
        }
        /// `faces` tiles of `wanted` texels or smaller. Makes room by dropping
        /// lights that are not candidates this frame, then by trying smaller
        /// tiles, and when even the smallest does not fit, by taking back an
        /// old tile that a less important light still shows while its new
        /// one waits to be drawn (never the one of light `sparing`).
        func allocate(_ wanted: Int, faces: Int, sparing: Int) -> (tile: Int, origins: [SIMD2<Int>])? {
            while true {
                var tile = wanted
                while tile >= allocator.minTile {
                    var origins: [SIMD2<Int>] = []
                    for _ in 0..<faces {
                        if let o = allocator.allocate(tile) { origins.append(o) } else { break }
                    }
                    if origins.count == faces { return (tile, origins) }
                    for o in origins { allocator.free(origin: o, tile: tile) }
                    if let victim = records.filter({ !candidateSet.contains($0.key) }).min(by: { $0.value.lastSeenFrame < $1.value.lastSeenFrame }) {
                        release(victim.value, allocator)
                        records[victim.key] = nil
                        continue
                    }
                    tile /= 2
                }
                guard let k = candidates.reversed().first(where: { $0.index != sparing && records[$0.index]?.oldTile != nil })?.index,
                      let old = records[k]?.oldTile else { return nil }
                for o in old.origins { allocator.free(origin: o, tile: old.tile) }
                records[k]?.oldTile = nil
                records[k]?.shown = nil
            }
        }
        for cand in candidates {
            let l = lights[cand.index]
            let faces = Self.faceCount(l)
            let key = Self.lightKey(l)
            guard var rec = records[cand.index] else {
                if let (tile, origins) = allocate(cand.tile, faces: faces, sparing: cand.index) {
                    records[cand.index] = Record(faceCount: faces, tile: tile, origins: origins, lightKey: key, lastSeenFrame: frame.frameIndex)
                }
                continue
            }
            rec.lastSeenFrame = frame.frameIndex
            // Moved or reshaped: redraw. Until then the old map, with the
            // matrices it was drawn with, stays in use.
            if rec.lightKey != key { rec.lightKey = key; rec.cacheValid = false; rec.rendered = false }
            // Hysteresis: only reallocate when the size is off by more than 2x.
            let ratio = Float(cand.tile) / Float(rec.tile)
            if rec.faceCount == faces && ratio <= 2 && ratio >= 0.5 {
                records[cand.index] = rec
                continue
            }
            // Reallocate. The tile with the map stays allocated, and in use,
            // until the new one has been drawn (unless the face layout
            // changed: the old map cannot be read with the new layout).
            if let old = rec.oldTile {
                // Reallocated before and not drawn since: the map is in the
                // older tile and the current one holds nothing.
                for o in rec.origins { allocator.free(origin: o, tile: rec.tile) }
                (rec.tile, rec.origins) = old
                rec.oldTile = nil
            }
            let keepOld = rec.faceCount == faces && rec.shown != nil
            records[cand.index] = keepOld ? rec : nil
            if !keepOld { release(rec, allocator) }
            var placed = allocate(cand.tile, faces: faces, sparing: cand.index)
            if placed == nil && keepOld {
                if cand.tile > rec.tile {
                    // Growing, and no room: keep the smaller tile and its map.
                    continue
                }
                // Shrinking, and no room even for the smaller tile beside the
                // old one: give the old one up (the light is unshadowed until
                // its new tile is drawn, with the first draws of the frame).
                records[cand.index] = nil
                release(rec, allocator)
                rec.shown = nil
                placed = allocate(cand.tile, faces: faces, sparing: cand.index)
            }
            guard let (tile, origins) = placed else { records[cand.index] = nil; continue }
            var new = Record(faceCount: faces, tile: tile, origins: origins, lightKey: key, lastSeenFrame: frame.frameIndex)
            new.lastDrawnFrame = rec.lastDrawnFrame
            if keepOld, let shown = rec.shown {
                new.shown = shown
                new.oldTile = (rec.tile, rec.origins)
            }
            records[cand.index] = new
        }

        // Mark cached lights whose range a moving caster touched (only the
        // moving casters are redrawn), and lights whose static casters changed
        // (everything is redrawn). Intensity changes (a flickering fire) are not
        // part of the light key and invalidate nothing.
        for (k, var rec) in records where rec.rendered {
            let l = lights[k]
            let c = l.transform.translation
            let r = l.range + Self.penumbraSize(l)
            if changes.staticGeometry.contains(where: { Self.box($0, intersectsSphere: c, r) }) {
                rec.cacheValid = false
                rec.rendered = false
            } else if moved.contains(where: { Self.box($0, intersectsSphere: c, r) }) {
                rec.dynamicDirty = true
                if changes.translucentDynamic.contains(where: { Self.box($0, intersectsSphere: c, r) }) { rec.tintDirty = true }
            }
            records[k] = rec
        }

        // Choose this frame's updates within the budget.
        enum Update { case full, dynamicOnly }
        var updates: [(Int, Update)] = []
        let budget = max(s.localUpdatesPerFrame, 1)
        let order = candidates.map(\.index).filter { records[$0] != nil }
        // First lights with nothing to show (no map yet), most important
        // first; then lights showing an out-of-date map, longest waiting first.
        for k in order where updates.count < budget {
            let rec = records[k]!
            if !rec.rendered && rec.shown == nil { updates.append((k, .full)) }
        }
        let stale = order.filter { !records[$0]!.rendered && records[$0]!.shown != nil }
            .sorted { records[$0]!.lastDrawnFrame < records[$1]!.lastDrawnFrame }
        for k in stale where updates.count < budget { updates.append((k, .full)) }
        for k in order where updates.count < budget {
            let rec = records[k]!
            // Redrawing only the moving casters needs the static tile in the
            // cache (not there for a light that was `.dynamic` until now).
            if rec.rendered && lights[k].shadowMode == .cached && rec.dynamicDirty {
                updates.append((k, rec.cacheValid ? .dynamicOnly : .full))
            }
        }
        let dynamicLights = order.filter { records[$0]!.rendered && lights[$0].shadowMode == .dynamic }
            .sorted { records[$0]!.lastDrawnFrame < records[$1]!.lastDrawnFrame }
        for k in dynamicLights where updates.count < budget { updates.append((k, .full)) }

        // Build face jobs.
        func jobs(_ k: Int) -> [FaceJob] {
            let l = lights[k], rec = records[k]!
            return (0..<rec.faceCount).map { f in
                FaceJob(lightIndex: k, face: f, viewProj: Self.faceViewProj(l, face: f, tile: rec.tile), origin: rec.origins[f],
                        tile: rec.tile, sphere: (l.transform.translation, l.range + Self.penumbraSize(l)))
            }
        }
        let cachedFull = updates.filter { $0.1 == .full && lights[$0.0].shadowMode == .cached }.map(\.0)
        let dynamicFull = updates.filter { $0.1 == .full && lights[$0.0].shadowMode == .dynamic }.map(\.0)
        let dynamicOnly = updates.filter { $0.1 == .dynamicOnly }.map(\.0)
        let cachedFullJobs = cachedFull.flatMap(jobs)
        let dynamicFullJobs = dynamicFull.flatMap(jobs)
        let dynamicOnlyJobs = dynamicOnly.flatMap(jobs)

        func viewport(_ enc: MTLRenderCommandEncoder, _ j: FaceJob, scale: Int = 1) {
            let o = j.origin / scale, t = j.tile / scale
            enc.setViewport(MTLViewport(originX: Double(o.x), originY: Double(o.y), width: Double(t), height: Double(t), znear: 0, zfar: 1))
            enc.setScissorRect(MTLScissorRect(x: o.x, y: o.y, width: t, height: t))
        }
        func clearTile(_ enc: MTLRenderCommandEncoder) {
            enc.setRenderPipelineState(clearDepthPipeline)
            enc.setDepthStencilState(depthAlways)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        func depthPass(_ target: MTLTexture, _ label: String, _ body: (MTLRenderCommandEncoder) -> Void) throws {
            let rp = MTLRenderPassDescriptor()
            rp.depthAttachment.texture = target
            rp.depthAttachment.loadAction = .load
            rp.depthAttachment.storeAction = .store
            let enc = try frame.makeRenderEncoder(rp, label)
            frame.bindCommon(enc)
            enc.setCullMode(.none)
            body(enc)
            enc.endEncoding()
        }

        // 1. Static casters of cached lights into the cache atlas.
        if !cachedFullJobs.isEmpty {
            try depthPass(cache, "localStatic") { enc in
                for j in cachedFullJobs {
                    viewport(enc, j)
                    clearTile(enc)
                    drawDepth(enc, frame: frame, casters: casters, viewProj: j.viewProj, sphere: j.sphere, layer: .staticOnly)
                }
            }
        }
        // 2. Copy static tiles into the main atlas.
        let copyJobs = cachedFullJobs + dynamicOnlyJobs
        if !copyJobs.isEmpty {
            let blit = try frame.makeBlitEncoder("restoreStatic")
            for j in copyJobs {
                blit.copy(from: cache, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: j.origin.x, y: j.origin.y, z: 0),
                          sourceSize: MTLSize(width: j.tile, height: j.tile, depth: 1),
                          to: atlas, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: j.origin.x, y: j.origin.y, z: 0))
            }
            blit.endEncoding()
        }
        // 3. Dynamic casters on top; fully dynamic lights drawn from scratch.
        if !copyJobs.isEmpty || !dynamicFullJobs.isEmpty {
            try depthPass(atlas, "localDynamic") { enc in
                for j in copyJobs {
                    viewport(enc, j)
                    drawDepth(enc, frame: frame, casters: casters, viewProj: j.viewProj, sphere: j.sphere, layer: .dynamicOnly)
                }
                for j in dynamicFullJobs {
                    viewport(enc, j)
                    clearTile(enc)
                    drawDepth(enc, frame: frame, casters: casters, viewProj: j.viewProj, sphere: j.sphere, layer: .all)
                }
            }
        }
        // 4. Translucent casters into the tint atlas: full updates, and moving
        //    updates where moving glass touched the light.
        let tintJobs = cachedFullJobs + dynamicFullJobs + dynamicOnly.filter { records[$0]!.tintDirty }.flatMap(jobs)
        if !tintJobs.isEmpty {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = frame.texture(Self.atlasTintKey)
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            rp.depthAttachment.texture = frame.texture(Self.atlasTintDepthKey)
            rp.depthAttachment.loadAction = .load
            rp.depthAttachment.storeAction = .store
            let enc = try frame.makeRenderEncoder(rp, "localTint")
            frame.bindCommon(enc)
            enc.setCullMode(.none)
            for j in tintJobs {
                viewport(enc, j, scale: 2)
                enc.setRenderPipelineState(clearTintPipeline)
                enc.setDepthStencilState(depthAlways)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                drawTint(enc, frame: frame, casters: casters, viewProj: j.viewProj, sphere: j.sphere)
            }
            enc.endEncoding()
        }

        for k in cachedFull { records[k]?.cacheValid = true }
        for k in cachedFull + dynamicFull + dynamicOnly {
            guard var rec = records[k] else { continue }
            if let old = rec.oldTile { for o in old.origins { allocator.free(origin: o, tile: old.tile) } }
            rec.oldTile = nil
            rec.shown = Shown(tile: rec.tile, origins: rec.origins,
                              viewProj: (0..<rec.faceCount).map { Self.faceViewProj(lights[k], face: $0, tile: rec.tile) })
            records[k] = rec
            records[k]?.rendered = true
            records[k]?.dynamicDirty = false
            records[k]?.tintDirty = false
            records[k]?.lastDrawnFrame = frame.frameIndex
        }
        stats.fullUpdates = cachedFull.count + dynamicFull.count
        stats.dynamicUpdates = dynamicOnly.count
        debugMark("local cachedFull=\(cachedFull) dynFull=\(dynamicFull) dynOnly=\(dynamicOnly) moved=\(moved.count) cands=\(candidates.count) tiles=\(candidates.map { records[$0.index]?.tile ?? 0 })")

        // Publish: localShadows entries and each light's shadowIndex.
        let entries = frame.buffer(.localShadows).contents().bindMemory(to: NFLocalShadow.self, capacity: Self.maxLocalShadows)
        let gpuLights = frame.scene.areaLightBuffer.contents().bindMemory(to: NFAreaLight.self, capacity: max(1, frame.scene.areaLightCount))
        var next = 0
        published.removeAll(keepingCapacity: true)
        for cand in candidates {
            let l = lights[cand.index]
            let faces = Self.faceCount(l)
            guard let rec = records[cand.index], let shown = rec.shown, shown.viewProj.count == faces,
                  next + faces <= Self.maxLocalShadows, cand.index < frame.scene.areaLightCount else { continue }
            for f in 0..<faces {
                var e = NFLocalShadow()
                e.viewProj = shown.viewProj[f]
                let scale = 1 / Float(atlasSize)
                e.atlasRect = SIMD4(Float(shown.origins[f].x) * scale, Float(shown.origins[f].y) * scale,
                                    Float(shown.tile) * scale, Float(shown.tile) * scale)
                e.params = SIMD4(Self.localNear, localDepthBias, localNormalBias, Self.penumbraSize(l))
                entries[next + f] = e
            }
            gpuLights[cand.index].shadowIndex = Int32(next)
            published[cand.index] = next
            next += faces
            stats.shadowedLights += 1
        }
        stats.faces = next
        stats.atlasUsage = allocator.usage
        lastStats = stats

        // localShadowCount lives in shadowData.
        let dataPtr = frame.buffer(.shadowData).contents().bindMemory(to: NFShadowData.self, capacity: 1)
        dataPtr.pointee.localShadowCount = UInt32(next)
    }
}
