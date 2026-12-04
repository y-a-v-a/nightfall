import Metal
import simd

/// Stage 2 of the article: shadow maps.
///
/// Moon: `settings.shadows.cascadeCount` cascades of `cascadeResolution`²,
/// fitted to slices of the view frustum (bounding spheres, texel-snapped, see
/// `CascadeFitting`), reverse-Z orthographic, redrawn every frame.
///
/// Local lights: a `localAtlasResolution`² atlas of square tiles, one per face
/// (1 face for narrow spots, 5 for one-sided rect/disk lights, a 6-face cube
/// for spheres, tubes and two-sided lights; layout in Shadows.h). Tile size
/// follows how much of the screen the light can touch. Lights with
/// `shadowMode == .cached` render their static casters once into a second
/// atlas (the cache); when a dynamic caster moves inside a cached light's
/// range, the static tile is copied back and only the dynamic casters are
/// drawn on top. Lights with `.dynamic` are fully redrawn. At most
/// `localUpdatesPerFrame` lights are (re)drawn per frame, most important first.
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
    public static let maxLocalShadows = 256

    public static let cascadeTintKey: TextureKey = "shadow.cascadeTint"
    public static let cascadeTintDepthKey: TextureKey = "shadow.cascadeTintDepth"
    public static let atlasTintKey: TextureKey = "shadow.atlasTint"
    public static let atlasTintDepthKey: TextureKey = "shadow.atlasTintDepth"
    public static let atlasCacheKey: TextureKey = "shadow.atlasStatic"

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
    }

    /// Guard band (texels) around each local face, `NF_SHADOW_FACE_GUARD`.
    static let faceGuard: Float = 8
    static let localNear: Float = 0.05

    let depthPipeline: MTLRenderPipelineState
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
        var lastSeenFrame = 0
        var lastDrawnFrame = -1
    }
    private var records: [Int: Record] = [:]
    private var allocator: ShadowAtlasAllocator?
    private weak var cachedScene: SceneGPU?
    private var lastDynamicTransforms: [Int: simd_float4x4] = [:]
    private var casterCache: CasterCache?
    private var cascadeTintDirty = false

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

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let s = resources.settings.shadows
        let layers = max(1, s.cascadeCount)
        let half = max(1, s.cascadeResolution / 2)
        try resources.register(.shadowCascades, TextureSpec(.depth32Float, .fixed(width: s.cascadeResolution, height: s.cascadeResolution),
                                                            kind: .texture2DArray(layers: layers),
                                                            usage: [.shaderRead, .renderTarget], clear: .depth(0)))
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
        // The atlas textures were (possibly) recreated: start the cache over.
        if allocator?.size != atlas {
            allocator = ShadowAtlasAllocator(size: atlas, minTile: 64)
            records.removeAll()
        } else {
            for k in records.keys { records[k]?.rendered = false; records[k]?.cacheValid = false }
        }
    }

    public func execute(frame: FrameContext) throws {
        guard frame.settings.shadows.enabled else { writeDisabled(frame); return }
        let casters = prepareCasters(frame)
        try renderCascades(frame, casters: casters)
        try renderLocalLights(frame, casters: casters)
    }

    public func writeNeutral(frame: FrameContext) throws {
        writeDisabled(frame)
    }

    private func writeDisabled(_ frame: FrameContext) {
        var data = NFShadowData()
        data.params = SIMD4(0, 0, 0, 0)   // w = 0: disabled
        frame.buffer(.shadowData).contents().storeBytes(of: data, as: NFShadowData.self)
        lastStats = Stats()
    }

    // MARK: - Casters

    private struct DrawRef {
        var submesh: UInt32
        var material: UInt32
    }
    private enum CasterKind { case opaque, masked, translucent }
    private struct Caster {
        var instance: UInt32
        var bounds: AABB
        var isDynamic: Bool
        var opaque: [DrawRef]
        var masked: [DrawRef]
        var translucent: [DrawRef]
    }
    /// Per scene upload: which submeshes of each instance (per LOD) draw into which map.
    private final class CasterCache {
        weak var scene: SceneGPU?
        var perInstance: [[(opaque: [DrawRef], masked: [DrawRef], translucent: [DrawRef])]] = []
        init(scene: SceneGPU) { self.scene = scene }
    }

    private func prepareCasters(_ frame: FrameContext) -> [Caster] {
        let gpu = frame.scene
        let sceneModel = frame.sceneModel
        if casterCache?.scene !== gpu {
            let cache = CasterCache(scene: gpu)
            cache.perInstance = sceneModel.instances.map { inst in
                gpu.meshes[inst.mesh.index].lods.map { lod in
                    var o: [DrawRef] = [], m: [DrawRef] = [], t: [DrawRef] = []
                    for k in 0..<lod.submeshCount {
                        let sub = lod.firstSubmesh + k
                        guard gpu.submeshes[sub].indexCount > 0 else { continue }
                        let mat: Int
                        if let over = inst.materials, k < over.count { mat = over[k].index } else { mat = Int(gpu.submeshes[sub].materialIndex) }
                        let material = gpu.materials[mat]
                        let ref = DrawRef(submesh: UInt32(sub), material: UInt32(mat))
                        switch AlphaMode(rawValue: material.alphaMode) ?? .opaque {
                        case .opaque: o.append(ref)
                        case .mask: m.append(ref)
                        case .blend:
                            // Glass and other blended surfaces tint light instead of blocking it.
                            if material.shadingModel != ShadingModel.unlitEmissive.rawValue { t.append(ref) }
                        }
                    }
                    return (o, m, t)
                }
            }
            casterCache = cache
            records.removeAll()
            lastDynamicTransforms.removeAll()
            if let a = allocator { allocator = ShadowAtlasAllocator(size: a.size, minTile: a.minTile) }
            cachedScene = gpu
        }
        guard let cache = casterCache else { return [] }
        let view = frame.uniforms.view
        let projScaleY = frame.uniforms.proj.columns.1.y
        var out: [Caster] = []
        out.reserveCapacity(sceneModel.instances.count)
        for (i, inst) in sceneModel.instances.enumerated() where inst.flags.contains(.castsShadow) {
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
            let refs = cache.perInstance[i][lodIndex]
            out.append(Caster(instance: UInt32(i), bounds: box, isDynamic: !inst.flags.contains(.isStatic),
                              opaque: refs.opaque, masked: refs.masked, translucent: refs.translucent))
        }
        return out
    }

    private enum Layer { case all, staticOnly, dynamicOnly }

    private func drawCasters(_ enc: MTLRenderCommandEncoder, frame: FrameContext, casters: [Caster], viewProj: simd_float4x4,
                             frustum: Frustum, sphere: (SIMD3<Float>, Float)?, layer: Layer, kind: CasterKind) {
        let gpu = frame.scene
        enc.setVertexValue(viewProj, index: NFBufferIndex.pass + 1)
        for c in casters {
            switch layer {
            case .staticOnly where c.isDynamic: continue
            case .dynamicOnly where !c.isDynamic: continue
            default: break
            }
            let refs: [DrawRef]
            switch kind {
            case .opaque: refs = c.opaque
            case .masked: refs = c.masked
            case .translucent: refs = c.translucent
            }
            if refs.isEmpty || !frustum.intersects(c.bounds) { continue }
            if let (center, radius) = sphere, !Self.box(c.bounds, intersectsSphere: center, radius) { continue }
            for r in refs {
                let sub = gpu.submeshes[Int(r.submesh)]
                let data = NFDrawData(instanceIndex: c.instance, submeshIndex: r.submesh, materialIndex: r.material, flags: 0)
                enc.setVertexValue(data, index: NFBufferIndex.pass)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(sub.indexCount), indexType: .uint32,
                                          indexBuffer: gpu.indexBuffer, indexBufferOffset: Int(sub.indexOffset) * 4,
                                          instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: 0)
            }
        }
    }

    /// Opaque and alpha-tested casters into the bound depth target.
    private func drawDepth(_ enc: MTLRenderCommandEncoder, frame: FrameContext, casters: [Caster], viewProj: simd_float4x4,
                           sphere: (SIMD3<Float>, Float)?, layer: Layer) {
        let frustum = Frustum(viewProjection: viewProj)
        enc.setDepthStencilState(depthGreater)
        enc.setDepthBias(constantBias, slopeScale: slopeScaleBias, clamp: -0.05)
        enc.setRenderPipelineState(depthPipeline)
        drawCasters(enc, frame: frame, casters: casters, viewProj: viewProj, frustum: frustum, sphere: sphere, layer: layer, kind: .opaque)
        enc.setRenderPipelineState(alphaPipeline)
        drawCasters(enc, frame: frame, casters: casters, viewProj: viewProj, frustum: frustum, sphere: sphere, layer: layer, kind: .masked)
        enc.setDepthBias(0, slopeScale: 0, clamp: 0)
    }

    /// Translucent casters into the bound tint colour + tint depth targets.
    private func drawTint(_ enc: MTLRenderCommandEncoder, frame: FrameContext, casters: [Caster], viewProj: simd_float4x4,
                          sphere: (SIMD3<Float>, Float)?) {
        let frustum = Frustum(viewProjection: viewProj)
        // Depth of the translucent caster nearest the light...
        enc.setDepthStencilState(depthGreater)
        enc.setRenderPipelineState(tintDepthPipeline)
        drawCasters(enc, frame: frame, casters: casters, viewProj: viewProj, frustum: frustum, sphere: sphere, layer: .all, kind: .translucent)
        // ...and the product of every layer's tint.
        enc.setDepthStencilState(depthNone)
        enc.setRenderPipelineState(tintPipeline)
        drawCasters(enc, frame: frame, casters: casters, viewProj: viewProj, frustum: frustum, sphere: sphere, layer: .all, kind: .translucent)
    }

    private static func box(_ b: AABB, intersectsSphere c: SIMD3<Float>, _ r: Float) -> Bool {
        let q = simd_clamp(c, b.min, b.max)
        return simd_length_squared(q - c) <= r * r
    }

    // MARK: - Moon cascades

    private func renderCascades(_ frame: FrameContext, casters: [Caster]) throws {
        let s = frame.settings.shadows
        let env = frame.sceneModel.environment
        let count = min(max(s.cascadeCount, 1), NFConstants.maxShadowCascades)
        var data = NFShadowData()
        guard env.moon.illuminance > 0 else {
            frame.buffer(.shadowData).contents().storeBytes(of: data, as: NFShadowData.self)
            return
        }
        var casterBounds = AABB.empty
        for c in casters { casterBounds.extend(c.bounds) }
        let u = frame.uniforms
        let cascades = CascadeFitting.fit(cameraView: u.view, tanHalfFovY: u.tanHalfFovY, aspect: u.aspect, near: u.nearPlane,
                                          maxDistance: s.maxDistance, count: count, resolution: s.cascadeResolution,
                                          towardsLight: env.moon.direction, casterBounds: casterBounds)
        let depth = frame.texture(.shadowCascades)
        let tint = frame.texture(Self.cascadeTintKey)
        let tintDepth = frame.texture(Self.cascadeTintDepthKey)
        for (i, c) in cascades.enumerated() {
            let rp = MTLRenderPassDescriptor()
            rp.depthAttachment.texture = depth
            rp.depthAttachment.slice = i
            rp.depthAttachment.loadAction = .clear
            rp.depthAttachment.clearDepth = 0
            rp.depthAttachment.storeAction = .store
            let enc = try frame.makeRenderEncoder(rp, "cascade\(i)")
            frame.bindCommon(enc)
            enc.setCullMode(.none)
            drawDepth(enc, frame: frame, casters: casters, viewProj: c.viewProj, sphere: nil, layer: .all)
            enc.endEncoding()

            // Tint maps: skipped when nothing translucent casts shadows (cleared
            // once to white if glass was drawn before).
            let translucent = casters.contains { !$0.translucent.isEmpty }
            guard translucent || cascadeTintDirty else { continue }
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
            if translucent { drawTint(te, frame: frame, casters: casters, viewProj: c.viewProj, sphere: nil) }
            te.endEncoding()
            if i == cascades.count - 1 { cascadeTintDirty = translucent }
        }
        withUnsafeMutableBytes(of: &data.cascadeViewProj) { raw in
            let m = raw.bindMemory(to: simd_float4x4.self)
            for (i, c) in cascades.enumerated() { m[i] = c.viewProj }
        }
        var splits = SIMD4<Float>(repeating: s.maxDistance), texels = SIMD4<Float>(repeating: 0)
        for (i, c) in cascades.enumerated() { splits[i] = c.splitFar; texels[i] = c.texelWorldSize }
        data.cascadeSplits = splits
        data.cascadeTexelWorldSize = texels
        // params.z is the normal bias in metres for cascade 0 (Shadows.h scales it
        // by each cascade's texel size).
        data.params = SIMD4(env.moon.angularRadius, cascadeDepthBias, cascadeNormalBias * texels[0], 1)
        data.cascadeCount = UInt32(cascades.count)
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

    private func renderLocalLights(_ frame: FrameContext, casters: [Caster]) throws {
        guard let allocator else { return }
        let s = frame.settings.shadows
        let lights = frame.sceneModel.areaLights
        let atlasSize = allocator.size
        let cameraPos = frame.camera.position
        let frustum = frame.visibility.frustum
        var stats = Stats()

        // Dynamic casters that moved since last frame.
        var moved: [AABB] = []
        for c in casters where c.isDynamic {
            let t = frame.sceneModel.instances[Int(c.instance)].transform
            if let last = lastDynamicTransforms[Int(c.instance)], last != t { moved.append(c.bounds) }
            lastDynamicTransforms[Int(c.instance)] = t
        }

        // Candidates: shadowed lights whose range touches the view, by importance.
        struct Candidate { var index: Int; var importance: Float; var tile: Int }
        var candidates: [Candidate] = []
        for (i, l) in lights.enumerated() where l.shadowMode != .none && l.luminance > 0 && l.range > 0 {
            let p = l.transform.translation
            let reach = l.range + Self.penumbraSize(l) * 2
            guard frustum.intersects(sphereCenter: p, radius: reach) else { continue }
            let dist = simd_length(p - cameraPos)
            let coverage = min(1, reach / max(dist, 0.1))
            candidates.append(Candidate(index: i, importance: coverage, tile: 0))
        }
        candidates.sort { $0.importance > $1.importance || ($0.importance == $1.importance && $0.index < $1.index) }

        // Desired tile size per face: up to a quarter of the atlas for the most
        // important single-face light, smaller for cubes; at least 64.
        let maxTile = atlasSize / 4
        for k in candidates.indices {
            let faces = Self.faceCount(lights[candidates[k].index])
            let cap = faces == 1 ? maxTile : maxTile / 2
            let want = Float(atlasSize) * 0.5 * candidates[k].importance
            var tile = 64
            while tile * 2 <= cap && Float(tile * 2) <= want { tile *= 2 }
            candidates[k].tile = tile
        }

        // Keep, resize or allocate tiles.
        let candidateSet = Set(candidates.map(\.index))
        for (k, rec) in records where !candidateSet.contains(k) && frame.frameIndex - rec.lastSeenFrame > 120 {
            for o in rec.origins { allocator.free(origin: o, tile: rec.tile) }
            records[k] = nil
        }
        for cand in candidates {
            let l = lights[cand.index]
            let faces = Self.faceCount(l)
            let key = Self.lightKey(l)
            if var rec = records[cand.index] {
                rec.lastSeenFrame = frame.frameIndex
                // Hysteresis: only reallocate when the size is off by more than 2x.
                let ratio = Float(cand.tile) / Float(rec.tile)
                if rec.faceCount == faces && ratio <= 2 && ratio >= 0.5 {
                    if rec.lightKey != key { rec.lightKey = key; rec.cacheValid = false; rec.rendered = false }
                    records[cand.index] = rec
                    continue
                }
                for o in rec.origins { allocator.free(origin: o, tile: rec.tile) }
                records[cand.index] = nil
            }
            var tile = cand.tile
            var origins: [SIMD2<Int>] = []
            while tile >= 64 {
                origins = []
                for _ in 0..<faces {
                    if let o = allocator.allocate(tile) { origins.append(o) } else { break }
                }
                if origins.count == faces { break }
                for o in origins { allocator.free(origin: o, tile: tile) }
                origins = []
                // Make room: drop lights that are not in view this frame, then try smaller.
                if let victim = records.filter({ !candidateSet.contains($0.key) }).min(by: { $0.value.lastSeenFrame < $1.value.lastSeenFrame }) {
                    for o in victim.value.origins { allocator.free(origin: o, tile: victim.value.tile) }
                    records[victim.key] = nil
                    continue
                }
                tile /= 2
            }
            guard origins.count == faces else { continue }
            records[cand.index] = Record(faceCount: faces, tile: tile, origins: origins, lightKey: key, lastSeenFrame: frame.frameIndex)
        }

        // Mark cached lights whose range a moving dynamic caster touched.
        for k in candidateSet {
            guard var rec = records[k], rec.rendered else { continue }
            let l = lights[k]
            let c = l.transform.translation
            if moved.contains(where: { Self.box($0, intersectsSphere: c, l.range) }) {
                rec.dynamicDirty = true
                records[k] = rec
            }
        }

        // Choose this frame's updates within the budget.
        enum Update { case full, dynamicOnly }
        var updates: [(Int, Update)] = []
        let budget = max(s.localUpdatesPerFrame, 1)
        let order = candidates.map(\.index).filter { records[$0] != nil }
        for k in order where updates.count < budget {
            let rec = records[k]!
            if !rec.rendered { updates.append((k, .full)) }
        }
        for k in order where updates.count < budget {
            let rec = records[k]!
            if rec.rendered && lights[k].shadowMode == .cached && rec.dynamicDirty { updates.append((k, .dynamicOnly)) }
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

        let atlas = frame.texture(.shadowAtlas)
        let cache = frame.texture(Self.atlasCacheKey)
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
        // 4. Translucent casters (treated as static) into the tint atlas.
        let tintJobs = cachedFullJobs + dynamicFullJobs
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
            records[k]?.rendered = true
            records[k]?.dynamicDirty = false
            records[k]?.lastDrawnFrame = frame.frameIndex
        }
        stats.fullUpdates = cachedFull.count + dynamicFull.count
        stats.dynamicUpdates = dynamicOnly.count

        // Publish: localShadows entries and each light's shadowIndex.
        let entries = frame.buffer(.localShadows).contents().bindMemory(to: NFLocalShadow.self, capacity: Self.maxLocalShadows)
        let gpuLights = frame.scene.areaLightBuffer.contents().bindMemory(to: NFAreaLight.self, capacity: max(1, frame.scene.areaLightCount))
        var next = 0
        for cand in candidates {
            guard let rec = records[cand.index], rec.rendered, next + rec.faceCount <= Self.maxLocalShadows,
                  cand.index < frame.scene.areaLightCount else { continue }
            let l = lights[cand.index]
            for f in 0..<rec.faceCount {
                var e = NFLocalShadow()
                e.viewProj = Self.faceViewProj(l, face: f, tile: rec.tile)
                let scale = 1 / Float(atlasSize)
                e.atlasRect = SIMD4(Float(rec.origins[f].x) * scale, Float(rec.origins[f].y) * scale,
                                    Float(rec.tile) * scale, Float(rec.tile) * scale)
                e.params = SIMD4(Self.localNear, localDepthBias, localNormalBias, Self.penumbraSize(l))
                entries[next + f] = e
            }
            gpuLights[cand.index].shadowIndex = Int32(next)
            next += rec.faceCount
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
