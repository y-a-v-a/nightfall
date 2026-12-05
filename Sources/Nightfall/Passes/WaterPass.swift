import Metal
import simd

/// Stage 7 of the article: water.
///
/// Water surfaces (`Scene.waterSurfaces`): `.plane` geometry is drawn as a
/// 128×128 grid moved by Gerstner waves; `.mesh` geometry (a pool's outline) is
/// drawn as the mesh itself, with the waves in the shading only. Both are
/// shaded per pixel in Water.metal:
/// refraction checked against depth, Beer–Lambert absorption and in-scattering
/// (including the glow around underwater lamps), caustics from the moon and from
/// the pool's own lamps (see `WaterRipples` for the ripples that make them), exact
/// Fresnel with total internal reflection from below, the reflection traced by
/// ForwardReflectionsPass (front-most surface; sky + panorama behind glass), and
/// GGX specular from the moon and the clustered area lights that can make a
/// visible highlight. Writes sceneColor, velocity, depth and the water's linear
/// depth into `linearDepthPyramid` mip 0, so the temporal resolve (disocclusion
/// test) and depth of field see the water surface rather than the pool floor.
/// The coarser mips stay opaque-only: nothing after this pass reads them, and
/// rebuilding the whole pyramid cost about 2 ms on M2.
///
/// Inputs:  water surfaces, sceneColor, linearDepthPyramid mip 0 (copied first), skyViewLUT,
///          distantLightsPanorama, fogVolume, lightingResources, gbufferAlbedo,
///          gbufferNormal, fw.frontDepth, fw.reflAccum, fw.reflGuide, water.ripplesA/B
///          (ForwardReflectionsPass).
/// Outputs: sceneColor, velocity, depth, linearDepthPyramid mip 0 (water pixels).
public final class WaterPass: RenderPass {
    public let name = "Water"
    public var isEnabled = true

    static let copyKey: TextureKey = "water.sceneCopy"
    /// Opaque linear depth (linearDepthPyramid mip 0 before this pass writes the water into it).
    static let opaqueDepthKey: TextureKey = "water.opaqueDepth"
    static let grid = 128

    /// Whether the waves may move the grid's vertices: only when a grid cell is
    /// at most half the dominant wavelength. A cell of the 150 km ocean is
    /// 1.2 km wide; displacing it by a 40 m wave sampled that sparsely
    /// crumpled the plane into overlapping slivers that cost about 10 ms per
    /// frame on an M2 (in this pass and in ForwardReflectionsPass's pre-pass).
    /// Such a plane is drawn flat; its waves stay in the pixel shader's normals.
    /// (Drawing it with fewer, larger cells instead changed the pool's
    /// refraction in the terrace view, so the cell count stays.)
    static func displacesVertices(_ surface: WaterSurface) -> Bool {
        guard case .plane(_, let size) = surface.geometry else { return false }
        let cell = max(size.x, size.y) / Float(grid)
        return cell <= 0.5 * max(surface.waves.wavelength, 0.05)
    }

    private let pipeline: MTLRenderPipelineState
    private let meshPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState

    public init(context: RenderContext) throws {
        pipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_vertex", fragment: "water_fragment",
            colorFormats: [.rgba16Float, .rg16Float, .r32Float], depthFormat: .depth32Float, label: "Water"))
        meshPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_mesh_vertex", fragment: "water_fragment",
            colorFormats: [.rgba16Float, .rg16Float, .r32Float], depthFormat: .depth32Float, label: "Water.mesh"))
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .greater          // reverse-Z
        d.isDepthWriteEnabled = true
        d.label = "Water depth"
        guard let state = context.device.makeDepthStencilState(descriptor: d) else {
            throw NightfallError.resourceCreationFailed("water depth state")
        }
        depthState = state
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        // Mips blur the screen-space reflection by roughness.
        try resources.register(Self.copyKey, TextureSpec(.rgba16Float))   // level 0 only: nothing reads mips
        try resources.register(Self.opaqueDepthKey, TextureSpec(.r32Float))
    }

    public func execute(frame: FrameContext) throws {
        let scene = frame.scene
        guard frame.settings.water.enabled, scene.waterSurfaceCount > 0 else { return }
        let r = frame.resources
        let sceneColor = r.texture(.sceneColor)
        let copy = r.texture(Self.copyKey)

        // The surface refracts the lit opaque scene: copy it first. The pass also writes the
        // water's depth into linearDepthPyramid mip 0, so the opaque depth it reads must be a
        // copy too: reading a texture that is a colour attachment of the same render pass is
        // a race on a tile-based GPU. Tiles stored early handed later fragments the water's
        // depth instead of the pool floor's, which showed as dark rectangles on the pool.
        let opaqueDepth = r.texture(Self.opaqueDepthKey)
        let pyramid = r.texture(.linearDepthPyramid)
        // Only the valid region (this frame's render size). The water reads level 0 only.
        let valid = MTLSize(width: frame.renderSize.x, height: frame.renderSize.y, depth: 1)
        let blit = try frame.makeBlitEncoder("copy")
        blit.copy(from: sceneColor, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: valid,
                  to: copy, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.copy(from: pyramid, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: valid,
                  to: opaqueDepth, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = sceneColor
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[1].texture = r.texture(.velocity)
        rp.colorAttachments[1].loadAction = .load
        rp.colorAttachments[1].storeAction = .store
        rp.colorAttachments[2].texture = try r.mipView(.linearDepthPyramid, level: 0)
        rp.colorAttachments[2].loadAction = .load
        rp.colorAttachments[2].storeAction = .store
        rp.depthAttachment.texture = r.texture(.depth)
        rp.depthAttachment.loadAction = .load
        rp.depthAttachment.storeAction = .store

        let p = Self.params(frame: frame, reflections: ForwardReflectionsPass.ranThisFrame(frame))

        let enc = try frame.makeRenderEncoder(rp)
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.none)                     // seen from above and from below
        frame.bindCommon(enc)
        enc.setVertexValue(p, index: NFBufferIndex.pass)
        enc.setFragmentValue(p, index: NFBufferIndex.pass)
        enc.setFragmentBuffer(frame.buffer(.lightingResources), offset: 0, index: NFBufferIndex.pass + 1)
        enc.setFragmentTextures([copy, opaqueDepth, r.texture(.skyViewLUT),
                                 r.texture(.distantLightsPanorama), r.texture(.fogVolume),
                                 r.texture(.fogFarScatter), r.texture(.fogFarTransmittance),
                                 r.texture(ForwardReflectionsPass.frontDepthKey), r.texture(ForwardReflectionsPass.accumKey),
                                 r.texture(ForwardReflectionsPass.guideKey)], startingAt: 0)
        // The ripple field (filled by ForwardReflectionsPass this frame; params says whether it exists).
        if let a = r.textureIfPresent(WaterRipples.aKey), let b = r.textureIfPresent(WaterRipples.bKey) {
            enc.setFragmentTextures([a, b], range: 10..<12)
        }
        enc.setFragmentTextures([r.texture(.gbufferAlbedo), r.texture(.gbufferNormal)], range: 12..<14)
        Self.drawSurfaces(frame: frame, encoder: enc, grid: pipeline, mesh: meshPipeline)
        enc.endEncoding()
    }

    /// Shader parameters; `reflections` says whether ForwardReflectionsPass ran this frame.
    static func params(frame: FrameContext, reflections: Bool) -> WaterParams {
        let s = frame.settings.water
        let u = frame.uniforms
        var p = WaterParams()
        let ripples = frame.resources.textureIfPresent(WaterRipples.aKey) != nil
        p.settings = SIMD4(0, ripples ? WaterRipples.tile : 0, s.caustics ? 1 : 0, s.shorelineSoftness)
        p.misc = SIMD4(u.time, Float(frame.frameIndex % 1024),
                       DistantLightMath.pixelAngle(tanHalfFovY: u.tanHalfFovY, renderHeight: Float(frame.renderSize.y)),
                       reflections ? 1 : 0)
        let lamps = underwaterLamps(frame: frame)
        p.settings.x = Float(lamps.count)
        for (k, i) in lamps.enumerated() {
            if k < 4 { p.lampsA[k] = UInt32(i) } else { p.lampsB[k - 4] = UInt32(i) }
        }
        return p
    }

    /// `underwaterLamps` of the frame's scene, found once per frame (ForwardReflectionsPass's pre-pass and
    /// WaterPass both build the water parameters; the scan covers every area light).
    static func underwaterLamps(frame: FrameContext) -> [Int] {
        lampsLock.lock()
        defer { lampsLock.unlock() }
        if let cached = lampsFrame, cached === frame { return lampsCache }
        let lamps = underwaterLamps(frame.sceneModel)
        lampsFrame = frame
        lampsCache = lamps
        return lamps
    }

    private static let lampsLock = NSLock()
    private static weak var lampsFrame: FrameContext?
    private static var lampsCache: [Int] = []

    /// Up to 8 lights under a water surface (the in-water glow is computed only for
    /// these): inside the surface's outline (plus 1 m) and below its top. For mesh
    /// water the outline and top come from the mesh's bounding box.
    static func underwaterLamps(_ scene: Scene) -> [Int] {
        // Outline (min x, min z, max x, max z) and surface height of each water surface.
        var pools: [(lo: SIMD2<Float>, hi: SIMD2<Float>, top: Float)] = []
        for surface in scene.waterSurfaces {
            switch surface.geometry {
            case .plane(let centre, let size):
                let c = SIMD2(centre.x, centre.z)
                pools.append((c - size * 0.5, c + size * 0.5, centre.y))
            case .mesh(let id, let t):
                guard id.index < scene.meshes.count else { continue }
                let b = scene.meshes[id.index].bounds.transformed(by: t)
                pools.append((SIMD2(b.min.x, b.min.z), SIMD2(b.max.x, b.max.z), b.max.y))
            }
        }
        var out: [Int] = []
        for (i, light) in scene.areaLights.enumerated() {
            let c = light.transform.columns.3
            let xz = SIMD2(c.x, c.z)
            let under = pools.contains { pool in
                all(xz .>= pool.lo - 1) && all(xz .<= pool.hi + 1) && c.y <= pool.top + 0.01
            }
            if under { out.append(i) }
            if out.count == 8 { break }
        }
        return out
    }

    /// Draws every water surface: plane surfaces with the `grid` pipeline, mesh
    /// surfaces with the `mesh` pipeline. Also used by ForwardReflectionsPass.
    static func drawSurfaces(frame: FrameContext, encoder enc: MTLRenderCommandEncoder,
                             grid: MTLRenderPipelineState, mesh meshPipeline: MTLRenderPipelineState) {
        let scene = frame.scene
        // Plane surfaces: the grid (the vertex shader culls mesh surfaces).
        let surfaces = frame.sceneModel.waterSurfaces
        var gridSet = false
        for (i, surface) in surfaces.enumerated() {
            guard case .plane = surface.geometry else { continue }
            if !gridSet { enc.setRenderPipelineState(grid); gridSet = true }
            // x: cells per side; y: 1 = displace vertices by the waves.
            enc.setVertexValue(SIMD2<UInt32>(UInt32(Self.grid), Self.displacesVertices(surface) ? 1 : 0), index: NFBufferIndex.pass + 1)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Self.grid * Self.grid * 6, instanceCount: 1, baseInstance: i)
        }
        // Mesh surfaces: their LOD 0 submeshes; baseInstance carries the surface index.
        enc.setRenderPipelineState(meshPipeline)
        for (i, surface) in surfaces.enumerated() {
            guard case .mesh(let mesh, _) = surface.geometry, mesh.index < scene.meshes.count else { continue }
            let lod = scene.meshes[mesh.index].lods[0]
            for k in 0..<lod.submeshCount {
                let sub = scene.submeshes[lod.firstSubmesh + k]
                guard sub.indexCount > 0 else { continue }
                enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(sub.indexCount), indexType: .uint32,
                                          indexBuffer: scene.indexBuffer, indexBufferOffset: Int(sub.indexOffset) * 4,
                                          instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: i)
            }
        }
    }
}

/// The small ripples on every water surface, as a texture.
///
/// The big waves are a few sines evaluated per pixel. The ripples need many
/// more (40 here) to look like real water: with only a handful, their caustics
/// formed a regular diamond lattice on the pool floor. 40 sines per pixel, two
/// or three times per pixel, cost too much, so the ripples are added up once
/// per frame into a tileable 256×256 texture covering `tile` metres (8 mm texels):
///
/// - `water.ripplesA` (rgba16Float): dh/dx, dh/dz, d²h/dx², d²h/dz²
/// - `water.ripplesB` (rg16Float): d²h/dxdz, |∇h|²
///
/// with mipmaps. A mip level is the box average of the finer one, so it holds
/// the slopes and curvatures of the ripples blurred to that size, and
/// |∇h|² − |mean ∇h|² is the slope variance of the ripples too small to see,
/// which the shader turns into roughness. Water.metal samples the tile twice,
/// rotated and scaled, so it does not repeat visibly.
///
/// Every wave has a whole number of wavelengths across the tile (its wave
/// vector is on the tile's lattice), so the texture wraps without a seam.
/// The spectrum is set by curvature, not height: caustics on a pool floor
/// come from how strongly the ripples curve (light is focused at a distance
/// of about 1 / (curvature × (1 − 1/n))), and cells of 5–20 cm are what a
/// pool shows at night.
///
/// ForwardReflectionsPass computes the field at the start of its work each
/// frame (its pre-pass shades water normals too); WaterPass reads it.
final class WaterRipples {
    static let aKey: TextureKey = "water.ripplesA"
    static let bKey: TextureKey = "water.ripplesB"
    static let size = 256
    /// Side of the tile (m).
    static let tile: Float = 2
    static let waveCount = 40
    /// RMS curvature (1/m) of all ripples together.
    static let curvature: Float = 3

    /// The waves: (kx, kz) wave vector (rad/m), amplitude (m), phase (rad).
    static let waves: [SIMD4<Float>] = makeWaves()

    private let kernel: ComputeKernel

    init(context: RenderContext) throws {
        kernel = try ComputeKernel(context, file: "Water.metal", function: "water_ripple_field")
    }

    static func register(_ resources: FrameResources) throws {
        let size = TextureSize.fixed(width: Self.size, height: Self.size)
        try resources.register(aKey, TextureSpec(.rgba16Float, size, mips: .full))
        try resources.register(bKey, TextureSpec(.rg16Float, size, mips: .full))
    }

    /// Fills mip 0 for this frame's time and builds the mip chain.
    func update(frame: FrameContext) throws {
        let r = frame.resources
        let a = r.texture(Self.aKey), b = r.texture(Self.bKey)
        // x time (s, times the waves' speed), y tile (m), z wave count.
        let params = SIMD4<Float>(frame.uniforms.time * Self.speed(frame.sceneModel), Self.tile, Float(Self.waves.count), 0)
        try kernel.dispatch(frame, width: Self.size, height: Self.size, label: "ripples") { enc in
            enc.setTextures([a, b], startingAt: 0)
            enc.setValue(params, index: NFBufferIndex.pass)
            Self.waves.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: NFBufferIndex.pass + 1) }
        }
        let blit = try frame.makeBlitEncoder("ripple mips")
        blit.generateMipmaps(for: a)
        blit.generateMipmaps(for: b)
        blit.endEncoding()
    }

    /// The field is shared by all surfaces; it moves at the speed of the pool
    /// (the first mesh surface), else of the first surface.
    static func speed(_ scene: Scene) -> Float {
        let surfaces = scene.waterSurfaces
        let pool = surfaces.first { if case .mesh = $0.geometry { return true } else { return false } }
        return (pool ?? surfaces.first)?.waves.speed ?? 1
    }

    /// Wavelengths from 4 to 40 cm (at least 5 texels each), evenly spread on a log scale, in random
    /// directions, each snapped to the nearest wave vector that tiles. The
    /// curvature a·k² of each wave follows a bump around 12 cm, scaled so that
    /// the waves together have an RMS curvature of `curvature`.
    static func makeWaves() -> [SIMD4<Float>] {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Float {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(state >> 40) / Float(1 << 24)
        }
        let n = waveCount
        let lo: Float = 0.04, hi: Float = 0.40, peak: Float = 0.12
        var used = Set<SIMD2<Int32>>()
        var vectors: [SIMD2<Float>] = []
        var weights: [Float] = []
        for i in 0..<n {
            let u = (Float(i) + random()) / Float(n)
            let wavelength = lo * powf(hi / lo, u)
            let angle = random() * 2 * .pi
            let k = 2 * Float.pi / wavelength
            // Lattice vector nearest to k (cos, sin); step outwards until it is new.
            var m = SIMD2<Int32>(Int32((tile * k * cosf(angle) / (2 * .pi)).rounded()),
                                 Int32((tile * k * sinf(angle) / (2 * .pi)).rounded()))
            while m == .zero || used.contains(m) || used.contains(SIMD2<Int32>.zero &- m) { m &+= SIMD2(1, 0) }
            used.insert(m)
            let kv = SIMD2<Float>(Float(m.x), Float(m.y)) * (2 * .pi / tile)
            vectors.append(kv)
            let l = logf((2 * .pi / simd_length(kv)) / peak) / 0.6
            weights.append(expf(-0.5 * l * l))
        }
        // Mean squared curvature of a sine with curvature amplitude c is c²/2.
        let sumW2 = weights.reduce(0) { $0 + $1 * $1 }
        let scale = curvature * sqrtf(2 / sumW2)
        return zip(vectors, weights).map { kv, w in
            let k2 = simd_length_squared(kv)
            return SIMD4(kv.x, kv.y, scale * w / k2, random() * 2 * .pi)
        }
    }
}

/// Parameters of Water.metal (`WaterParams`).
struct WaterParams {
    var settings = SIMD4<Float>()
    var misc = SIMD4<Float>()
    var lampsA = SIMD4<UInt32>()
    var lampsB = SIMD4<UInt32>()
}
