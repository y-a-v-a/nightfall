import Metal

/// Stage 7 of the article: water.
///
/// Water surfaces (`Scene.waterSurfaces`): `.plane` geometry is drawn as a
/// 128×128 grid moved by Gerstner waves; `.mesh` geometry (a pool's outline) is
/// drawn as the mesh itself, with the waves in the shading only. Both are
/// shaded per pixel in Water.metal:
/// refraction checked against depth, Beer–Lambert absorption and in-scattering
/// (including the glow around underwater lamps), analytic caustics, exact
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
///          distantLightsPanorama, fogVolume, lightingResources, fw.frontDepth,
///          fw.reflAccum, fw.reflGuide (ForwardReflectionsPass).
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
        try resources.register(Self.copyKey, TextureSpec(.rgba16Float, mips: .count(6)))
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
        let blit = try frame.makeBlitEncoder("copy")
        blit.copy(from: sceneColor, sourceSlice: 0, sourceLevel: 0, to: copy, destinationSlice: 0, destinationLevel: 0,
                  sliceCount: 1, levelCount: 1)
        if copy.mipmapLevelCount > 1 { blit.generateMipmaps(for: copy) }
        blit.copy(from: pyramid, sourceSlice: 0, sourceLevel: 0, to: opaqueDepth, destinationSlice: 0, destinationLevel: 0,
                  sliceCount: 1, levelCount: 1)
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

        let p = Self.params(frame: frame, reflections: ForwardReflectionsPass.isActive(frame))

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
        Self.drawSurfaces(frame: frame, encoder: enc, grid: pipeline, mesh: meshPipeline)
        enc.endEncoding()
    }

    /// Shader parameters; `reflections` says whether ForwardReflectionsPass ran this frame.
    static func params(frame: FrameContext, reflections: Bool) -> WaterParams {
        let s = frame.settings.water
        let u = frame.uniforms
        var p = WaterParams()
        p.settings = SIMD4(0, 0, s.caustics ? 1 : 0, s.shorelineSoftness)
        p.misc = SIMD4(u.time, Float(frame.frameIndex % 1024),
                       DistantLightMath.pixelAngle(tanHalfFovY: u.tanHalfFovY, renderHeight: Float(frame.renderSize.y)),
                       reflections ? 1 : 0)
        let lamps = underwaterLamps(frame.sceneModel)
        p.settings.x = Float(lamps.count)
        for (k, i) in lamps.enumerated() {
            if k < 4 { p.lampsA[k] = UInt32(i) } else { p.lampsB[k - 4] = UInt32(i) }
        }
        return p
    }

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

/// Parameters of Water.metal (`WaterParams`).
struct WaterParams {
    var settings = SIMD4<Float>()
    var misc = SIMD4<Float>()
    var lampsA = SIMD4<UInt32>()
    var lampsB = SIMD4<UInt32>()
}
