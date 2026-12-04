import Metal

/// Stage 7 of the article: water.
///
/// Water surfaces (`Scene.waterSurfaces`): `.plane` geometry is drawn as a
/// 128×128 grid moved by Gerstner waves; `.mesh` geometry (a pool's outline) is
/// drawn as the mesh itself, with the waves in the shading only. Both are
/// shaded per pixel in Water.metal:
/// refraction checked against depth, Beer–Lambert absorption and in-scattering
/// (including the glow around underwater lamps), analytic caustics, exact
/// Fresnel with total internal reflection from below, reflections
/// (screen space → BVH → sky + distant-city panorama), and GGX specular from
/// the moon and the clustered area lights. Writes sceneColor, velocity and
/// depth, then rebuilds `linearDepthPyramid` from the new depth, so
/// TransparentPass, the temporal resolve (disocclusion test) and depth of field
/// all see the water surface rather than the pool floor.
///
/// Inputs:  water surfaces, sceneColor, linearDepthPyramid, scene BVH,
///          skyViewLUT, distantLightsPanorama, fogVolume, lightingResources.
/// Outputs: sceneColor, velocity, depth (water pixels), linearDepthPyramid.
public final class WaterPass: RenderPass {
    public let name = "Water"
    public var isEnabled = true

    static let copyKey: TextureKey = "water.sceneCopy"
    static let grid = 128

    private let pipeline: MTLRenderPipelineState
    private let meshPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    /// Rebuilds the depth pyramid after the water wrote depth.
    private let pyramid: DepthPyramidPass

    public init(context: RenderContext) throws {
        pipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_vertex", fragment: "water_fragment",
            colorFormats: [.rgba16Float, .rg16Float], depthFormat: .depth32Float, label: "Water"))
        meshPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_mesh_vertex", fragment: "water_fragment",
            colorFormats: [.rgba16Float, .rg16Float], depthFormat: .depth32Float, label: "Water.mesh"))
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .greater          // reverse-Z
        d.isDepthWriteEnabled = true
        d.label = "Water depth"
        guard let state = context.device.makeDepthStencilState(descriptor: d) else {
            throw NightfallError.resourceCreationFailed("water depth state")
        }
        depthState = state
        pyramid = try DepthPyramidPass(context: context)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        // Mips blur the screen-space reflection by roughness.
        try resources.register(Self.copyKey, TextureSpec(.rgba16Float, mips: .count(6)))
    }

    public func execute(frame: FrameContext) throws {
        let scene = frame.scene
        guard frame.settings.water.enabled, scene.waterSurfaceCount > 0 else { return }
        let r = frame.resources
        let sceneColor = r.texture(.sceneColor)
        let copy = r.texture(Self.copyKey)

        // The surface refracts the lit opaque scene: copy it first.
        let blit = try frame.makeBlitEncoder("copy")
        blit.copy(from: sceneColor, sourceSlice: 0, sourceLevel: 0, to: copy, destinationSlice: 0, destinationLevel: 0,
                  sliceCount: 1, levelCount: 1)
        blit.generateMipmaps(for: copy)
        blit.endEncoding()

        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = sceneColor
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[1].texture = r.texture(.velocity)
        rp.colorAttachments[1].loadAction = .load
        rp.colorAttachments[1].storeAction = .store
        rp.depthAttachment.texture = r.texture(.depth)
        rp.depthAttachment.loadAction = .load
        rp.depthAttachment.storeAction = .store

        let s = frame.settings.water
        let u = frame.uniforms
        var p = WaterParams()
        p.settings = SIMD4(Float(s.reflectionSteps), s.rayTracedReflections ? 1 : 0, s.caustics ? 1 : 0, s.shorelineSoftness)
        p.misc = SIMD4(u.time, Float(frame.frameIndex % 1024),
                       DistantLightMath.pixelAngle(tanHalfFovY: u.tanHalfFovY, renderHeight: Float(frame.renderSize.y)), 0)

        let enc = try frame.makeRenderEncoder(rp)
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthState)
        enc.setCullMode(.none)                     // seen from above and from below
        frame.bindCommon(enc)
        enc.setVertexValue(p, index: NFBufferIndex.pass)
        enc.setFragmentValue(p, index: NFBufferIndex.pass)
        enc.setFragmentBuffer(frame.buffer(.lightingResources), offset: 0, index: NFBufferIndex.pass + 1)
        enc.setFragmentTextures([copy, r.texture(.linearDepthPyramid), r.texture(.skyViewLUT),
                                 r.texture(.distantLightsPanorama), r.texture(.fogVolume),
                                 r.texture(.fogFarScatter), r.texture(.fogFarTransmittance)], startingAt: 0)
        // Plane surfaces: the grid (the vertex shader culls mesh surfaces).
        let surfaces = frame.sceneModel.waterSurfaces
        if surfaces.contains(where: { if case .plane = $0.geometry { return true } else { return false } }) {
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Self.grid * Self.grid * 6,
                               instanceCount: scene.waterSurfaceCount)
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
        enc.endEncoding()

        try pyramid.execute(frame: frame)
    }
}

/// Parameters of Water.metal (`WaterParams`).
struct WaterParams {
    var settings = SIMD4<Float>()
    var misc = SIMD4<Float>()
}
