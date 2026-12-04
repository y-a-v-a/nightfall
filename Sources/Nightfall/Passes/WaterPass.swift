import Metal

/// Stage 7 of the article: water.
///
/// Plane water surfaces (`Scene.waterSurfaces`, `.plane` geometry) are drawn as
/// a 128×128 grid moved by Gerstner waves, shaded per pixel in Water.metal:
/// refraction checked against depth, Beer–Lambert absorption and in-scattering
/// (including the glow around underwater lamps), analytic caustics, exact
/// Fresnel with total internal reflection from below, reflections
/// (screen space → BVH → sky + distant-city panorama), and GGX specular from
/// the moon and the clustered area lights. Writes sceneColor, velocity and
/// depth, then rebuilds `linearDepthPyramid` from the new depth, so
/// TransparentPass, the temporal resolve (disocclusion test) and depth of field
/// all see the water surface rather than the pool floor.
///
/// `.mesh` water surfaces are not drawn yet.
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
    private let depthState: MTLDepthStencilState
    /// Rebuilds the depth pyramid after the water wrote depth.
    private let pyramid: DepthPyramidPass

    public init(context: RenderContext) throws {
        pipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Water.metal", vertex: "water_vertex", fragment: "water_fragment",
            colorFormats: [.rgba16Float, .rg16Float], depthFormat: .depth32Float, label: "Water"))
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
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: Self.grid * Self.grid * 6,
                           instanceCount: scene.waterSurfaceCount)
        enc.endEncoding()

        try pyramid.execute(frame: frame)
    }
}

/// Parameters of Water.metal (`WaterParams`).
struct WaterParams {
    var settings = SIMD4<Float>()
    var misc = SIMD4<Float>()
}
