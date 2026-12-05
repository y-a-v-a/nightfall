import Metal
import simd

/// Stage 6 of the article: subsurface scattering for skin.
///
/// Separable screen-space subsurface scattering (Jimenez et al. 2015) on skin
/// pixels (shading model `.skin`). Only diffuse light is blurred (direct
/// diffuse plus diffuse GI, recomputed the way LightingComposite adds them);
/// specular stays sharp. The blur kernel is the skin diffusion profile (a sum
/// of Gaussians, red reaching furthest), spans ±`Material.subsurfaceWidth`
/// metres on the surface, and is scaled to pixels by depth. Samples off the
/// skin or across a depth jump fall back to the centre value.
///
/// Per-material width without a G-buffer change: the skin draws are
/// rasterised once more into `skin.width` (r16Float), each with its material's
/// width (`settings.skin.defaultScatterWidth` when the material sets 0).
///
/// Adds (blurred − unblurred) diffuse light to sceneColor, so LightingComposite
/// needs no change.
///
/// Inputs:  sceneColor, directDiffuse, giDiffuse, gbufferAlbedo,
///          gbufferMaterial, linearDepthPyramid, depth, skin draws.
/// Outputs: sceneColor (skin pixels).
public final class SkinPass: RenderPass {
    public let name = "Skin"
    public var isEnabled = true

    static let widthKey: TextureKey = "skin.width"
    static let blurKey: TextureKey = "skin.blurX"

    private let widthPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let blurX: ComputeKernel
    private let composite: FullscreenPass
    private var kernel: [SIMD4<Float>] = []
    private var kernelSamples = 0

    public init(context: RenderContext) throws {
        let file = "Skin.metal"
        widthPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: file, vertex: "skin_width_vertex", fragment: "skin_width_fragment",
            colorFormats: [.r16Float], depthFormat: .depth32Float, label: "Skin.width"))
        let d = MTLDepthStencilDescriptor()
        d.depthCompareFunction = .greaterEqual     // reverse-Z: the skin surface itself passes
        d.isDepthWriteEnabled = false
        d.label = "Skin depth"
        guard let state = context.device.makeDepthStencilState(descriptor: d) else {
            throw NightfallError.resourceCreationFailed("skin depth state")
        }
        depthState = state
        blurX = try ComputeKernel(context, file: file, function: "skin_blur_x")
        composite = try FullscreenPass(context, file: file, fragment: "skin_composite", blending: [.additive],
                                       prewarm: [.rgba16Float])
    }

    /// Whether any material of the uploaded scene is skin (a scene upload's materials never change).
    private var skinCheckedUpload: UInt64?
    private var skinInScene = false

    private func sceneHasSkin(_ scene: SceneGPU) -> Bool {
        if skinCheckedUpload != scene.uploadID {
            skinCheckedUpload = scene.uploadID
            skinInScene = scene.materials.contains { $0.shadingModel == ShadingModel.skin.rawValue }
        }
        return skinInScene
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(Self.widthKey, TextureSpec(.r16Float))
        try resources.register(Self.blurKey, TextureSpec(.rgba16Float))
    }

    public func execute(frame: FrameContext) throws {
        let settings = frame.settings.skin
        // Most scenes have no skin at all: skip the per-frame filter of every opaque draw.
        guard settings.enabled, sceneHasSkin(frame.scene) else { return }
        let skinItems = frame.visibility.opaque.filter { $0.shadingModel == .skin }
        guard !skinItems.isEmpty else { return }
        let samples = max(3, settings.samples | 1)
        if samples != kernelSamples {
            kernel = Self.profileKernel(samples: samples)
            kernelSamples = samples
        }
        let r = frame.resources
        let widthTex = r.texture(Self.widthKey)

        // 1. Scatter width per pixel.
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = widthTex
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        rp.depthAttachment.texture = r.texture(.depth)
        rp.depthAttachment.loadAction = .load
        rp.depthAttachment.storeAction = .store
        let enc = try frame.makeRenderEncoder(rp, "width")
        enc.setRenderPipelineState(widthPipeline)
        enc.setDepthStencilState(depthState)
        frame.bindCommon(enc)
        let materials = frame.sceneModel.materials
        for item in skinItems {
            let sub = frame.scene.submeshes[Int(item.submeshIndex)]
            guard sub.indexCount > 0 else { continue }
            let m = Int(item.materialIndex)
            let own = m < materials.count ? materials[m].subsurfaceWidth : 0
            var draw = SkinDraw(draw: item.drawData, width: SIMD4(own > 0 ? own : settings.defaultScatterWidth, 0, 0, 0))
            enc.setCullMode(item.doubleSided ? .none : .back)
            enc.setFrontFacing(item.mirrored ? .clockwise : .counterClockwise)
            enc.setVertexBytes(&draw, length: MemoryLayout<SkinDraw>.stride, index: NFBufferIndex.pass)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: Int(sub.indexCount), indexType: .uint32,
                                      indexBuffer: frame.scene.indexBuffer, indexBufferOffset: Int(sub.indexOffset) * 4,
                                      instanceCount: 1, baseVertex: Int(sub.vertexOffset), baseInstance: 0)
        }
        enc.endEncoding()

        // 2–3. Blur along x, then y + composite.
        let u = frame.uniforms
        let p = SkinParams(misc: SIMD4(Float(frame.renderSize.y) / (2 * u.tanHalfFovY), Float(samples), 0, 0))
        let inputs = [r.texture(.directDiffuse), r.texture(.giDiffuse), r.texture(.gbufferAlbedo), r.texture(.gbufferMaterial),
                      r.texture(.linearDepthPyramid), widthTex]
        let blurred = r.texture(Self.blurKey)
        let kernel = self.kernel
        try blurX.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "blurX") { e in
            e.setValue(p, index: NFBufferIndex.pass)
            e.setBytes(kernel, length: kernel.count * MemoryLayout<SIMD4<Float>>.stride, index: NFBufferIndex.pass + 1)
            e.setTextures(inputs + [blurred], startingAt: 0)
        }
        try composite.draw(frame, to: [r.texture(.sceneColor)], load: .load, label: "composite") { e in
            e.setFragmentValue(p, index: NFBufferIndex.pass)
            e.setFragmentBytes(kernel, length: kernel.count * MemoryLayout<SIMD4<Float>>.stride, index: NFBufferIndex.pass + 1)
            e.setFragmentTextures(inputs + [blurred], startingAt: 0)
        }
    }

    /// Separable skin kernel after Jimenez's SeparableSSS: `samples` taps, rgb = weight per
    /// channel (each channel sums to 1), w = offset in [-1, 1] (× scatter width). Tap 0 is the
    /// centre. Offsets are packed towards the centre (quadratic spacing), where the profile is
    /// steep.
    static func profileKernel(samples n: Int) -> [SIMD4<Float>] {
        let range: Float = 3          // the profile below is evaluated in mm over ±3 mm
        // Diffusion profile of skin (d'Eon & Luebke): sum of Gaussians with variance in mm²,
        // per channel weights. The narrowest term (the sharp reflection) is left out.
        let terms: [(variance: Float, weight: SIMD3<Float>)] = [
            (0.0484, SIMD3(0.100, 0.336, 0.344)),
            (0.187, SIMD3(0.118, 0.198, 0.0)),
            (0.567, SIMD3(0.113, 0.007, 0.007)),
            (1.99, SIMD3(0.358, 0.004, 0.0)),
            (7.41, SIMD3(0.078, 0.0, 0.0)),
        ]
        func profile(_ r: Float) -> SIMD3<Float> {
            var s = SIMD3<Float>(repeating: 0)
            for t in terms {
                let falloff: Float = exp(-r * r / (2 * t.variance))
                let norm: Float = 1 / (2 * Float.pi * t.variance)
                s += t.weight * (falloff * norm)
            }
            return s
        }
        var offsets = [Float](repeating: 0, count: n)
        let step = 2 * range / Float(n - 1)
        for i in 0..<n {
            let o = -range + Float(i) * step
            offsets[i] = (o < 0 ? -1 : 1) * o * o / range
        }
        var taps: [SIMD4<Float>] = []
        var sum = SIMD3<Float>(repeating: 0)
        for i in 0..<n {
            let lo = i > 0 ? offsets[i - 1] : offsets[i]
            let hi = i < n - 1 ? offsets[i + 1] : offsets[i]
            let area = abs(hi - lo) * 0.5
            let w = profile(abs(offsets[i])) * area
            sum += w
            taps.append(SIMD4(w, offsets[i] / range))
        }
        for i in taps.indices {
            let w = SIMD3(taps[i].x, taps[i].y, taps[i].z) / simd_max(sum, SIMD3(repeating: 1e-9))
            taps[i] = SIMD4(w, taps[i].w)
        }
        // Centre tap first.
        let mid = n / 2
        let centre = taps.remove(at: mid)
        return [centre] + taps
    }
}

struct SkinParams {
    var misc: SIMD4<Float>
}

/// Mirrors `SkinDraw` in Skin.metal.
struct SkinDraw {
    var draw: NFDrawData
    var width: SIMD4<Float>
}
