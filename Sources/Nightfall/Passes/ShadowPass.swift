import Metal

/// Stage 2 of the article: shadow maps.
///
/// STUB — writes "shadows disabled" and renders nothing.
///
/// Target: moon cascades (`settings.shadows.cascadeCount` × `cascadeResolution`,
/// reverse-Z orthographic, texel-snapped) into `shadowCascades`, and a cached
/// local-light atlas (`localAtlasResolution`², static fixtures cached,
/// `localUpdatesPerFrame` dynamic updates) into `shadowAtlas`. Fill
/// `shadowData` (NFShadowData) and `localShadows` (NFLocalShadow, indexed by
/// NFAreaLight.shadowIndex). Sampling with PCSS goes in Shadows.h.
///
/// Inputs:  scene geometry (draw with `shadow_depth_vertex`), area lights
///          with shadow modes, moon direction, camera frustum.
/// Outputs: shadowCascades, shadowAtlas, shadowData, localShadows.
public final class ShadowPass: RenderPass {
    public let name = "Shadow"
    public var isEnabled = true

    /// Capacity of `localShadows`.
    public static let maxLocalShadows = 256

    /// Depth-only pipeline for shadow casters (built so the shader stays valid; unused by the stub).
    let depthPipeline: MTLRenderPipelineState

    public init(context: RenderContext) throws {
        depthPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: "Shadow.metal", vertex: "shadow_depth_vertex", fragment: nil, colorFormats: [],
            depthFormat: .depth32Float, label: "Shadow.depth"))
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let s = resources.settings.shadows
        try resources.register(.shadowCascades, TextureSpec(.depth32Float, .fixed(width: s.cascadeResolution, height: s.cascadeResolution),
                                                            kind: .texture2DArray(layers: max(1, s.cascadeCount)),
                                                            usage: [.shaderRead, .renderTarget], clear: .depth(0)))
        try resources.register(.shadowAtlas, TextureSpec(.depth32Float, .fixed(width: s.localAtlasResolution, height: s.localAtlasResolution),
                                                         usage: [.shaderRead, .renderTarget], clear: .depth(0)))
        try resources.register(.shadowData, BufferSpec(length: MemoryLayout<NFShadowData>.stride, perFrame: true))
        try resources.register(.localShadows, BufferSpec(length: Self.maxLocalShadows * MemoryLayout<NFLocalShadow>.stride, perFrame: true))
    }

    public func execute(frame: FrameContext) throws {
        writeDisabled(frame)
    }

    public func writeNeutral(frame: FrameContext) throws {
        writeDisabled(frame)
    }

    private func writeDisabled(_ frame: FrameContext) {
        var data = NFShadowData()
        data.params = SIMD4(0, 0, 0, 0)   // w = 0: disabled
        frame.buffer(.shadowData).contents().storeBytes(of: data, as: NFShadowData.self)
    }
}
