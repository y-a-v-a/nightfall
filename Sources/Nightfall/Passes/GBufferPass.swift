import Metal

/// Stage 1 of the article: the deferred opaque pass.
///
/// Inputs:  `frame.visibility.opaque`, scene geometry and materials.
/// Outputs: depth (reverse-Z, cleared to 0, compare `greater`), gbufferAlbedo,
///          gbufferNormal, gbufferMaterial, gbufferEmissive, velocity
///          (un-jittered uv motion, current − previous, including sky pixels).
///
/// Normal mapping uses the vertex tangent frame. Alpha-masked materials are
/// alpha-tested; blended materials are left to TransparentPass. Parallax
/// occlusion mapping (optional in the contract) is not implemented.
public final class GBufferPass: RenderPass {
    public let name = "GBuffer"
    public var isEnabled = true

    private let pipeline: MTLRenderPipelineState
    private let skyVelocityPipeline: MTLRenderPipelineState
    private let depthWrite: MTLDepthStencilState
    private let depthEqualZero: MTLDepthStencilState
    private let context: RenderContext
    /// Large submeshes split into spatial chunks (built once per scene upload).
    private var chunks: RasterChunks?

    /// Submeshes with more triangles than this are drawn chunk by chunk.
    static let chunkThreshold = 32_768
    /// Triangles per chunk.
    static let chunkTriangles = 4096

    static let colorFormats: [MTLPixelFormat] = [.rgba8Unorm_srgb, .rg16Snorm, .rgba8Unorm, .rg11b10Float, .rg16Float]

    public init(context: RenderContext) throws {
        self.context = context
        pipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "GBuffer.metal", vertex: "gbuffer_vertex", fragment: "gbuffer_fragment",
            colorFormats: Self.colorFormats, depthFormat: .depth32Float, label: "GBuffer"))
        let velocityOnly: [UInt] = [0, 0, 0, 0, MTLColorWriteMask.all.rawValue]
        skyVelocityPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "GBuffer.metal", vertex: "nf_fullscreen_vertex", fragment: "gbuffer_sky_velocity",
            colorFormats: Self.colorFormats, writeMasks: velocityOnly, depthFormat: .depth32Float, label: "GBuffer.skyVelocity"))

        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .greater     // reverse-Z
        d.isDepthWriteEnabled = true
        d.label = "reverse-Z write"
        guard let write = context.device.makeDepthStencilState(descriptor: d) else {
            throw NightfallError.resourceCreationFailed("depth state")
        }
        depthWrite = write
        let e = MTLDepthStencilDescriptor()
        e.depthCompareFunction = .equal       // only pixels still at the clear value 0 (sky)
        e.isDepthWriteEnabled = false
        e.label = "depth == 0"
        guard let equal = context.device.makeDepthStencilState(descriptor: e) else {
            throw NightfallError.resourceCreationFailed("depth state")
        }
        depthEqualZero = equal
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    /// The chunked index buffer for this scene upload (nil if no submesh is large).
    private func chunkSet(for scene: SceneGPU) throws -> RasterChunks? {
        if let c = chunks, c.uploadID == scene.uploadID { return c.isEmpty ? nil : c }
        let large = scene.submeshes.indices.filter { Int(scene.submeshes[$0].indexCount) / 3 > Self.chunkThreshold }
        let built = ShadowGeometry.buildChunks(scene: scene, submeshes: large, targetTriangles: Self.chunkTriangles)
        let buffer = built.indices.isEmpty ? nil : try context.makeBuffer(array: built.indices, label: "GBuffer.chunkIndices")
        let c = RasterChunks(uploadID: scene.uploadID, indices: buffer, chunks: built.chunks, ranges: built.ranges)
        chunks = c
        return c.isEmpty ? nil : c
    }

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        let targets: [TextureKey] = [.gbufferAlbedo, .gbufferNormal, .gbufferMaterial, .gbufferEmissive, .velocity]
        let rp = MTLRenderPassDescriptor()
        for (i, key) in targets.enumerated() {
            rp.colorAttachments[i].texture = r.texture(key)
            rp.colorAttachments[i].loadAction = .clear
            rp.colorAttachments[i].storeAction = .store
            rp.colorAttachments[i].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        }
        rp.depthAttachment.texture = r.texture(.depth)
        rp.depthAttachment.loadAction = .clear
        rp.depthAttachment.storeAction = .store
        rp.depthAttachment.clearDepth = 0          // reverse-Z: 0 is infinitely far

        let enc = try frame.makeRenderEncoder(rp)
        enc.setRenderPipelineState(pipeline)
        enc.setDepthStencilState(depthWrite)
        frame.bindCommon(enc)

        let scene = frame.scene
        let indexBuffer = scene.indexBuffer
        let chunks = try chunkSet(for: scene)
        let frustum = frame.visibility.frustum
        let view = frame.uniforms.view
        var currentCull: MTLCullMode?
        var currentWinding: MTLWinding?
        for item in frame.visibility.opaque {
            let cull: MTLCullMode = item.doubleSided ? .none : .back
            if cull != currentCull { enc.setCullMode(cull); currentCull = cull }
            let winding: MTLWinding = item.mirrored ? .clockwise : .counterClockwise
            if winding != currentWinding { enc.setFrontFacing(winding); currentWinding = winding }
            let sub = scene.submeshes[Int(item.submeshIndex)]
            guard sub.indexCount > 0 else { continue }
            let data = item.drawData
            enc.setVertexValue(data, index: NFBufferIndex.pass)
            enc.setFragmentValue(data, index: NFBufferIndex.pass)
            if let list = chunks?.chunks(ofSubmesh: Int(item.submeshIndex)), !list.isEmpty,
               let chunkIndices = chunks?.indices {
                // A large mesh (the 2.5 M-triangle hillside is one instance):
                // draw only the chunks inside the frustum, nearest first.
                let model = frame.sceneModel.instances[Int(item.instanceIndex)].transform
                var visible: [(depth: Float, chunk: ShadowGeometry.Chunk)] = []
                visible.reserveCapacity(list.count)
                for c in list {
                    let box = c.bounds.transformed(by: model)
                    guard frustum.intersects(box) else { continue }
                    visible.append((-view.transformPoint(box.center).z, c))
                }
                visible.sort { $0.depth < $1.depth }
                for (_, c) in visible {
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(c.indexCount), indexType: .uint32,
                                              indexBuffer: chunkIndices, indexBufferOffset: Int(c.indexOffset) * 4,
                                              instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: 0)
                }
                continue
            }
            enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(sub.indexCount), indexType: .uint32,
                                      indexBuffer: indexBuffer, indexBufferOffset: Int(sub.indexOffset) * 4,
                                      instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: 0)
        }

        // Camera motion for sky pixels.
        enc.setRenderPipelineState(skyVelocityPipeline)
        enc.setDepthStencilState(depthEqualZero)
        enc.setCullMode(.none)
        enc.drawFullscreenTriangle()
        enc.endEncoding()
    }
}

/// Index buffer of a scene's large submeshes, reordered into spatial chunks
/// with their object-space bounds (ShadowGeometry.buildChunks).
final class RasterChunks {
    let uploadID: UInt64
    let indices: MTLBuffer?
    private let all: [ShadowGeometry.Chunk]
    private let ranges: [Int: Range<Int>]

    init(uploadID: UInt64, indices: MTLBuffer?, chunks: [ShadowGeometry.Chunk], ranges: [Int: Range<Int>]) {
        self.uploadID = uploadID
        self.indices = indices
        all = chunks
        self.ranges = ranges
    }

    var isEmpty: Bool { indices == nil }

    func chunks(ofSubmesh sub: Int) -> ArraySlice<ShadowGeometry.Chunk> {
        guard let r = ranges[sub] else { return [] }
        return all[r]
    }
}
