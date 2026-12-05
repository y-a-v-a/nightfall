import Metal

/// Stage 7 of the article: forward-shaded transparents (glass).
///
/// Draws `frame.visibility.transparent` back to front (each item's back faces
/// first, then its front faces) over the lit, fogged scene. Each pane is a
/// thin glass slab: exact Fresnel with the inter-reflections of the slab,
/// and tinted transmission. Uses dual-source blending
/// (`result = added + transmittance × behind`) so tinted glass filters colour.
/// Every pane gets cheap shading (Fresnel, tint, frosting, fog, sky + panorama
/// reflection). Only the front-most pane at a pixel gets the reflection traced
/// by ForwardReflectionsPass, plus lamp highlights from the clustered LTC
/// lights and the moon (only lights that can make a visible highlight).
/// Frosted glass samples a blurred mip chain of the scene. Fog is applied per
/// pane at its own depth. Shading is in Transparent.metal.
///
/// Glass is thin-walled: model a window as one (double-sided) quad. A closed
/// mesh is a hollow shell, each wall a thin pane (a drinking glass: its near
/// and far walls). A solid block of glass is not modelled: its front and back
/// faces would each act as a whole pane.
///
/// Motion vectors: a second draw blends each pane's velocity into `velocity`
/// with weight = how much of the pixel is the pane (reflection, frosting)
/// rather than the scene behind it. Reflections use the motion of their virtual
/// image. Glass writes no depth.
///
/// Inputs:  transparent draws, sceneColor, depth, lightingResources, fogVolume,
///          skyViewLUT, distantLightsPanorama, fw.frontDepth, fw.reflAccum,
///          fw.reflGuide, fw.mirrorRaw (ForwardReflectionsPass).
/// Outputs: sceneColor (blended), velocity (blended).
public final class TransparentPass: RenderPass {
    public let name = "Transparent"
    public var isEnabled = true

    static let copyKey: TextureKey = "transparent.sceneCopy"
    static let copyMips = 8

    private let glassPipeline: MTLRenderPipelineState
    private let velocityPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let mips: RegionMips

    public init(context: RenderContext) throws {
        mips = try RegionMips(context: context)
        let file = "Transparent.metal"
        let d = MTLRenderPipelineDescriptor()
        d.label = "Transparent.glass"
        d.vertexFunction = try context.shaders.function("transparent_vertex", file: file)
        d.fragmentFunction = try context.shaders.function("transparent_fragment", file: file)
        d.depthAttachmentPixelFormat = .depth32Float
        let c = d.colorAttachments[0]!
        c.pixelFormat = .rgba16Float
        c.isBlendingEnabled = true
        // result = added + transmittance × behind (per channel).
        c.rgbBlendOperation = .add
        c.sourceRGBBlendFactor = .one
        c.destinationRGBBlendFactor = .source1Color
        c.alphaBlendOperation = .add
        c.sourceAlphaBlendFactor = .zero
        c.destinationAlphaBlendFactor = .one
        glassPipeline = try context.device.makeRenderPipelineState(descriptor: d)

        velocityPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: file, vertex: "transparent_vertex", fragment: "transparent_velocity_fragment",
            colorFormats: [.rg16Float], blending: [.alpha], depthFormat: .depth32Float, label: "Transparent.velocity"))

        let s = MTLDepthStencilDescriptor()
        s.depthCompareFunction = .greater          // reverse-Z; tested against opaque + water
        s.isDepthWriteEnabled = false
        s.label = "Transparent depth"
        guard let state = context.device.makeDepthStencilState(descriptor: s) else {
            throw NightfallError.resourceCreationFailed("transparent depth state")
        }
        depthState = state
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(Self.copyKey, TextureSpec(.rgba16Float, mips: .count(Self.copyMips)))
    }

    public func execute(frame: FrameContext) throws {
        let items = frame.visibility.transparent
        guard frame.settings.transparents.enabled, !items.isEmpty else { return }
        let r = frame.resources
        let sceneColor = r.texture(.sceneColor)
        let copy = r.texture(Self.copyKey)

        // Reflections and frosted glass read the scene before any glass: copy it with mips.
        // Only the valid region (this frame's render size), and mips built over it.
        let valid = frame.renderSize
        let blit = try frame.makeBlitEncoder("copy")
        blit.copy(from: sceneColor, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: valid.x, height: valid.y, depth: 1),
                  to: copy, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()
        try mips.encode(frame: frame, texture: copy, valid: valid)

        let u = frame.uniforms
        var p = TransparentParams()
        p.misc = SIMD4(Float(frame.frameIndex % 1024), Float(copy.mipmapLevelCount - 1),
                       DistantLightMath.pixelAngle(tanHalfFovY: u.tanHalfFovY, renderHeight: Float(frame.renderSize.y)),
                       ForwardReflectionsPass.ranThisFrame(frame) ? 1 : 0)
        // x: 1 when ForwardReflectionsPass wrote this frame's mirror mask. Glass in a mirror plane then leaves
        // the city lights out of its reflection: DistantLightsPass draws them there as mirrored points.
        let mirrors = ForwardReflectionsPass.wroteMirrorMask(frame)
        p.settings = SIMD4(mirrors ? 1 : 0, PlanarMirrors.maxRoughness + 0.005, 0, 0)

        // Colour.
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = sceneColor
        rp.colorAttachments[0].loadAction = .load
        rp.colorAttachments[0].storeAction = .store
        rp.depthAttachment.texture = r.texture(.depth)
        rp.depthAttachment.loadAction = .load
        rp.depthAttachment.storeAction = .store
        let enc = try frame.makeRenderEncoder(rp, "glass")
        enc.setRenderPipelineState(glassPipeline)
        enc.setDepthStencilState(depthState)
        frame.bindCommon(enc)
        enc.setFragmentValue(p, index: NFBufferIndex.pass + 1)
        enc.setFragmentBuffer(frame.buffer(.lightingResources), offset: 0, index: NFBufferIndex.pass + 2)
        enc.setFragmentTextures([copy, r.texture(.skyViewLUT), r.texture(.distantLightsPanorama), r.texture(.fogVolume),
                                 r.texture(.fogFarScatter), r.texture(.fogFarTransmittance),
                                 r.texture(ForwardReflectionsPass.frontDepthKey), r.texture(ForwardReflectionsPass.accumKey),
                                 r.texture(ForwardReflectionsPass.guideKey), r.texture(ForwardReflectionsPass.mirrorRawKey)],
                                startingAt: 0)
        Self.drawItems(items, encoder: enc, scene: frame.scene)
        enc.endEncoding()

        // Velocity.
        let vp = MTLRenderPassDescriptor()
        vp.colorAttachments[0].texture = r.texture(.velocity)
        vp.colorAttachments[0].loadAction = .load
        vp.colorAttachments[0].storeAction = .store
        vp.depthAttachment.texture = r.texture(.depth)
        vp.depthAttachment.loadAction = .load
        vp.depthAttachment.storeAction = .store
        let venc = try frame.makeRenderEncoder(vp, "velocity")
        venc.setRenderPipelineState(velocityPipeline)
        venc.setDepthStencilState(depthState)
        frame.bindCommon(venc)
        Self.drawItems(items, encoder: venc, scene: frame.scene)
        venc.endEncoding()
    }

    /// Back to front between items; within an item, back faces before front faces
    /// (a flat pane has only one side facing the eye, so it is drawn once; a closed
    /// shell such as a tumbler draws its far side first). Also used by
    /// ForwardReflectionsPass.
    static func drawItems(_ items: [DrawItem], encoder: MTLRenderCommandEncoder, scene: SceneGPU) {
        for item in items {
            let sub = scene.submeshes[Int(item.submeshIndex)]
            guard sub.indexCount > 0 else { continue }
            encoder.setFrontFacing(item.mirrored ? .clockwise : .counterClockwise)
            let data = item.drawData
            encoder.setVertexValue(data, index: NFBufferIndex.pass)
            encoder.setFragmentValue(data, index: NFBufferIndex.pass)
            for cull in [MTLCullMode.front, .back] {
                encoder.setCullMode(cull)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: Int(sub.indexCount), indexType: .uint32,
                                              indexBuffer: scene.indexBuffer, indexBufferOffset: Int(sub.indexOffset) * 4,
                                              instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: 0)
            }
        }
    }
}

/// Parameters of Transparent.metal (`TransparentParams`).
struct TransparentParams {
    var settings = SIMD4<Float>()
    var misc = SIMD4<Float>()
}
