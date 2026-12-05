import Metal
import MetalFX

/// Presentation stage of the article: temporal resolve and upscale (the PSSR role).
///
/// Two implementations behind `settings.upscaling.mode`:
///
/// - `.taa`: in-house temporal upscaling anti-aliasing (TemporalResolve.metal):
///   jitter-aware sample accumulation into the output-resolution history,
///   closest-depth velocity dilation, Catmull-Rom history, YCoCg variance clip
///   with a motion- and depth-confidence-adaptive box, anti-flicker for
///   isolated bright points, then RCAS sharpening.
/// - `.metalFX`: `MTLFXTemporalScaler` (falls back to `.taa` when the device
///   has none). Our motion vectors are UV units, current − previous; MetalFX
///   wants render pixels pointing to the previous position, so the scale is
///   −renderSize. Jitter is passed in render pixels as the renderer applies it
///   (+x right, +y down; the sign is checked by `TemporalResolveTests` in
///   PostReviewFixTests.swift: a still edge converges in place). Depth
///   is reverse-Z. Exposure is last frame's value from ExposurePass, in a 1×1
///   texture. History resets with `frame.historyInvalid`.
/// - `.native`: no jitter, render = output; a plain copy.
///
/// Inputs:  sceneColor (render size), velocity, depth, linearDepthPyramid,
///          sceneColorHistory (output size), `exposure` buffer (last frame's).
/// Outputs: resolved (output size; rgb colour, a = TAA sample weight).
///          `postColor` is aliased to `resolved` (FrameResources.setExternal),
///          so with depth of field off the post chain reads the resolve
///          output without a copy; DepthOfFieldPass removes the alias and
///          writes the real postColor when it runs. Output sharpening (RCAS,
///          `upscaling.sharpness`) happens in OutputPass, on the display path
///          only, so the history stays unsharpened. `resolved` and
///          `sceneColorHistory` are a history pair swapped by the renderer
///          after every frame.
public final class TemporalResolvePass: RenderPass {
    public let name = "TemporalResolve"
    public var isEnabled = true

    /// Which path ran last frame (for tests and the window title).
    public private(set) var activePath: RenderSettings.Upscaling.Mode = .taa

    struct Params {
        var jitter: SIMD4<Float>
        var sizes: SIMD4<Float>
        var minBlend: Float
        var antiFlicker: Float
        var historyValid: Float
        var litBase: Float
        var prevDepthValid: Float = 0
        var pad0: Float = 0, pad1: Float = 0, pad2: Float = 0
    }

    private let resolve: ComputeKernel
    private let passthrough: ComputeKernel
    private let exposureToTexture: ComputeKernel
    private let sanitize: ComputeKernel
    private let farExposure: ComputeKernel
    /// The frame whose sceneColor already has the far-field gain (execute and writeNeutral both apply it).
    private var farExposureFrame = -1
    private let supportsMetalFX: Bool

    private var scaler: MTLFXTemporalScaler?
    private var scalerSizes: (SIMD2<Int>, SIMD2<Int>)?
    /// The content-scale range the scaler was built for: nil without dynamic resolution, else the
    /// smallest fraction of the input it accepts (after clamping to what the device supports).
    private var scalerMinContentScale: Float?
    /// The frame whose linear depth is in `depthKey` (only the TAA path writes it).
    private var depthFrame = -2
    /// Whether the last TAA frame had last frame's depth for its disocclusion test (tests).
    private(set) var lastPrevDepthValid = false
    /// The scaler's smallest accepted content scale (tests; nil without a scaler or dynamic resolution).
    var metalFXContentMinScale: Float? { scalerMinContentScale.flatMap { _ in scaler?.inputContentMinScale } }
    private var exposureTexture: MTLTexture?
    /// MetalFX needs a fresh start after the in-house path ran (its history is stale).
    private var metalFXNeedsReset = true

    /// This frame's linear depth, kept for next frame's disocclusion test (a
    /// history pair: `prevDepthKey` holds last frame's, valid in last frame's region).
    static let depthKey: TextureKey = "taa.depth"
    static let prevDepthKey: TextureKey = "taa.prevDepth"
    static let sanitizedKey: TextureKey = "taa.metalFXInput"

    public init(context: RenderContext) throws {
        let file = "TemporalResolve.metal"
        resolve = try ComputeKernel(context, file: file, function: "taa_resolve")
        passthrough = try ComputeKernel(context, file: file, function: "taa_passthrough")
        exposureToTexture = try ComputeKernel(context, file: file, function: "taa_exposure_texture")
        sanitize = try ComputeKernel(context, file: file, function: "taa_sanitize")
        farExposure = try ComputeKernel(context, file: file, function: "taa_far_exposure")
        supportsMetalFX = context.capabilities.supportsMetalFXTemporal
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r16Float, width: 1, height: 1, mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        exposureTexture = try context.makeTexture(d, label: "taa.exposure1x1")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.registerHistory(Self.depthKey, history: Self.prevDepthKey,
                                      TextureSpec(.r32Float, .render(), clear: .color(Double(NFConstants.skyLinearDepth), 0, 0, 0)))
        let wantsMetalFX = resources.settings.upscaling.mode == .metalFX && supportsMetalFX
        if wantsMetalFX {
            try resources.register(Self.sanitizedKey, TextureSpec(.rgba16Float, .render()))
            // Built for the allocated size; each frame says how much of it is used (inputContentWidth).
            let sizes = (resources.renderCapacity, resources.outputSize)
            // With dynamic resolution the valid region moves inside the input textures: the scaler is
            // built for the ladder's range, so a change of minScale (not only of the sizes) rebuilds it.
            let dyn = resources.settings.dynamicResolution
            let minContentScale = dyn.enabled
                ? Self.contentMinScale(dyn, supported: MTLFXTemporalScalerDescriptor.supportedInputContentMinScale(device: context.device))
                : nil
            if scaler == nil || scalerSizes.map({ $0.0 != sizes.0 || $0.1 != sizes.1 }) ?? true || scalerMinContentScale != minContentScale {
                scaler = try Self.makeScaler(device: context.device, render: sizes.0, output: sizes.1, minContentScale: minContentScale)
                scalerMinContentScale = minContentScale
                scalerSizes = sizes
                metalFXNeedsReset = true
            }
        } else {
            resources.unregister(Self.sanitizedKey)
            scaler = nil
            scalerSizes = nil
            scalerMinContentScale = nil
        }
    }

    /// Smallest content scale (fraction of the input, which is allocated for `maxScale`) the
    /// dynamic-resolution ladder renders at, clamped to [the device's supported minimum, 1].
    static func contentMinScale(_ dyn: RenderSettings.DynamicResolution, supported: Float) -> Float {
        let levels = DynamicResolutionController.levels(for: dyn)
        let ratio = (levels.last ?? 1) / max(levels.first ?? 1, 0.01)
        return min(max(ratio, supported), 1)
    }

    /// - Parameter minContentScale: when set, the scaler accepts input content
    ///   from this fraction of the input size up to all of it (dynamic resolution).
    static func makeScaler(device: MTLDevice, render: SIMD2<Int>, output: SIMD2<Int>,
                           minContentScale: Float? = nil) throws -> MTLFXTemporalScaler {
        let d = MTLFXTemporalScalerDescriptor()
        d.inputWidth = render.x
        d.inputHeight = render.y
        d.outputWidth = output.x
        d.outputHeight = output.y
        d.colorTextureFormat = .rgba16Float
        d.depthTextureFormat = .depth32Float
        d.motionTextureFormat = .rg16Float
        d.outputTextureFormat = .rgba16Float
        d.isAutoExposureEnabled = false
        // Dynamic resolution renders into the top-left part of the input textures.
        if let minContentScale {
            d.isInputContentPropertiesEnabled = true
            let supported = MTLFXTemporalScalerDescriptor.supportedInputContentMinScale(device: device)
            d.inputContentMinScale = min(max(minContentScale, supported), 1)
            d.inputContentMaxScale = 1
        } else {
            d.isInputContentPropertiesEnabled = false
        }
        guard let scaler = d.makeTemporalScaler(device: device) else {
            throw NightfallError.resourceCreationFailed("MetalFX temporal scaler \(render.x)x\(render.y) -> \(output.x)x\(output.y)")
        }
        return scaler
    }

    private func params(_ frame: FrameContext) -> Params {
        let u = frame.settings.upscaling
        let r = frame.renderSize, o = frame.outputSize
        return Params(jitter: SIMD4(frame.uniforms.jitterPixels.x, frame.uniforms.jitterPixels.y, 0, 0),
                      sizes: SIMD4(Float(r.x), Float(r.y), Float(o.x), Float(o.y)),
                      minBlend: u.taaMinBlend, antiFlicker: u.taaAntiFlicker,
                      historyValid: frame.historyInvalid || !frame.resources.isHistoryValid(.resolved) ? 0 : 1,
                      litBase: 0)
    }

    public func execute(frame: FrameContext) throws {
        frame.resources.setExternal(DistantLightsPass.litBaseMarker, nil)
        try applyFarExposure(frame: frame)
        let mode = frame.settings.upscaling.mode
        if mode == .native {
            activePath = .native
            try writeNeutral(frame: frame)
            return
        }
        if mode == .metalFX, let scaler, metalFXAccepts(frame) {
            activePath = .metalFX
            try encodeMetalFX(frame: frame, scaler: scaler)
        } else {
            activePath = .taa
            metalFXNeedsReset = true
            try encodeTAA(frame: frame)
        }
        Self.aliasPostColor(frame)
    }

    /// False when this frame's render region is smaller than the scaler accepts (a rung below the
    /// device's supported minimum content scale): that frame goes through the in-house TAA instead.
    private func metalFXAccepts(_ frame: FrameContext) -> Bool {
        let render = frame.renderSize, capacity = frame.renderCapacity
        guard let minScale = scalerMinContentScale else { return render == capacity }
        let scale = min(Float(render.x) / Float(max(capacity.x, 1)), Float(render.y) / Float(max(capacity.y, 1)))
        return scale >= minScale - 1.0 / Float(max(capacity.x, capacity.y, 1))
    }

    /// Double exposure (`Post.farExposureOffset`): scales sceneColor by each pixel's far-field gain
    /// before any of the three paths reads it.
    private func applyFarExposure(frame: FrameContext) throws {
        guard frame.uniforms.farExposure.x != 0, farExposureFrame != frame.frameIndex else { return }
        farExposureFrame = frame.frameIndex
        let r = frame.resources
        try farExposure.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "farExposure") { enc in
            enc.setTexture(r.texture(.sceneColor), index: 0)
            enc.setTexture(r.texture(.linearDepthPyramid), index: 1)
        }
    }

    /// Points `postColor` at this frame's `resolved` (no copy). DepthOfFieldPass undoes it when it runs.
    static func aliasPostColor(_ frame: FrameContext) {
        frame.resources.setExternal(.postColor, frame.resources.texture(.resolved))
    }

    private func encodeTAA(frame: FrameContext) throws {
        let r = frame.resources
        let out = r.texture(.resolved)
        var p = params(frame)
        // taa.prevDepth holds last frame's depth only if last frame took this path.
        p.prevDepthValid = depthFrame == frame.frameIndex - 1 && r.isHistoryValid(Self.depthKey) ? 1 : 0
        depthFrame = frame.frameIndex
        lastPrevDepthValid = p.prevDepthValid > 0
        // The city lights will be drawn onto a copy of the result: write it here, in the same pass.
        let litBase = DistantLightsPass.litBaseTarget(frame)
        p.litBase = litBase != nil ? 1 : 0
        try resolve.dispatch(frame, width: out.width, height: out.height) { enc in
            enc.setTexture(r.texture(.sceneColor), index: 0)
            enc.setTexture(r.texture(.velocity), index: 1)
            enc.setTexture(r.texture(.depth), index: 2)
            enc.setTexture(r.texture(.sceneColorHistory), index: 3)
            enc.setTexture(r.texture(Self.prevDepthKey), index: 4)
            enc.setTexture(out, index: 5)
            enc.setTexture(litBase ?? out, index: 6)
            enc.setBuffer(r.buffer(.exposure), offset: 0, index: NFBufferIndex.pass)
            enc.setValue(p, index: NFBufferIndex.pass + 1)
        }
        if let litBase { r.setExternal(DistantLightsPass.litBaseMarker, litBase) }
        // Keep this frame's linear depth (its valid region) for next frame's disocclusion test.
        let valid = frame.renderSize
        let blit = try frame.makeBlitEncoder("prevDepth")
        blit.copy(from: r.texture(.linearDepthPyramid), sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: valid.x, height: valid.y, depth: 1),
                  to: r.texture(Self.depthKey), destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin())
        blit.endEncoding()
    }

    private func encodeMetalFX(frame: FrameContext, scaler: MTLFXTemporalScaler) throws {
        let r = frame.resources
        guard let exposureTexture else { return }
        try exposureToTexture.dispatch(frame, width: 1, height: 1) { enc in
            enc.setTexture(exposureTexture, index: 0)
            enc.setBuffer(r.buffer(.exposure), offset: 0, index: NFBufferIndex.pass)
        }
        // fp16 overflow from very bright emitters arrives as +inf; MetalFX's history must never see it.
        let input = r.texture(Self.sanitizedKey)
        try sanitize.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y) { enc in
            enc.setTexture(r.texture(.sceneColor), index: 0)
            enc.setTexture(input, index: 1)
        }
        let render = frame.renderSize
        scaler.colorTexture = input
        scaler.depthTexture = r.texture(.depth)
        scaler.motionTexture = r.texture(.velocity)
        scaler.outputTexture = r.texture(.resolved)
        scaler.exposureTexture = exposureTexture
        scaler.preExposure = 1
        scaler.inputContentWidth = render.x
        scaler.inputContentHeight = render.y
        // Jitter: render pixels, +x right, +y down, as the projection was offset (see Projection.ndcJitter).
        // Same sign and units as our jitter (render px, +y down): verified on the 3 mm fence, where the opposite
        // sign doubles and softens the wires (scratchpad c_aa_fence.png).
        scaler.jitterOffsetX = frame.uniforms.jitterPixels.x
        scaler.jitterOffsetY = frame.uniforms.jitterPixels.y
        // Motion: ours is UV, current - previous. MetalFX: pixels, pointing from current to previous.
        scaler.motionVectorScaleX = -Float(render.x)
        scaler.motionVectorScaleY = -Float(render.y)
        scaler.isDepthReversed = true
        scaler.reset = frame.historyInvalid || metalFXNeedsReset
        metalFXNeedsReset = false
        scaler.encode(commandBuffer: frame.commandBuffer)
        // MetalFX keeps its own history; resolved's alpha (TAA weight) is meaningless on this path.
    }

    /// Bilinear upscale of sceneColor into resolved (also the `.native` path); postColor aliases it.
    public func writeNeutral(frame: FrameContext) throws {
        frame.resources.setExternal(DistantLightsPass.litBaseMarker, nil)
        try applyFarExposure(frame: frame)
        let r = frame.resources
        let target = r.texture(.resolved)
        try passthrough.dispatch(frame, width: target.width, height: target.height) { enc in
            enc.setTexture(r.texture(.sceneColor), index: 0)
            enc.setTexture(target, index: 1)
        }
        Self.aliasPostColor(frame)
        metalFXNeedsReset = true
    }
}
