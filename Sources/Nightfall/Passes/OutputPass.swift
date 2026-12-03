import Metal

/// Presentation stage: exposure, tone mapping, film effects, output encoding,
/// and the debug views.
///
/// final = display(tonemap(exposure × (postColor + bloomStrength × bloom + lensFlare)))
/// with an AgX-style curve (log encoding + sigmoid: the filmic shoulder),
/// vignette, film grain and triangular dithering. sRGB targets get linear
/// values (hardware encodes); other 8-bit targets get sRGB-encoded values.
///
/// Inputs:  postColor, bloomPyramid mip 0, lensFlare, `exposure` buffer, and
///          the G-buffer / lighting textures / `debug` for debug views.
/// Outputs: final.
///
/// Not done yet: colour-grade LUT, EDR (rgba16Float) output.
public final class OutputPass: RenderPass {
    public let name = "Output"
    public var isEnabled = true

    private let fullscreen: FullscreenPass

    struct Params {
        var bloomStrength: Float
        var vignette: Float
        var grain: Float
        var flags: UInt32
    }

    public init(context: RenderContext) throws {
        fullscreen = try FullscreenPass(context, file: "Output.metal", fragment: "output_fragment",
                                        prewarm: [.bgra8Unorm_srgb])
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        let target = r.texture(.final)
        let post = frame.settings.post
        var flags: UInt32 = 0
        if target.pixelFormat.isSRGB { flags |= 1 }
        if post.dither && !target.pixelFormat.isFloat { flags |= 2 }
        if post.toneMapper == .clamp { flags |= 4 }
        let params = Params(bloomStrength: post.bloom ? post.bloomStrength : 0, vignette: post.vignette, grain: post.grain, flags: flags)
        try fullscreen.draw(frame, to: [target]) { enc in
            enc.setFragmentBuffer(r.buffer(.exposure), offset: 0, index: NFBufferIndex.pass)
            enc.setFragmentValue(params, index: NFBufferIndex.pass + 1)
            enc.setFragmentTextures([
                r.texture(.postColor), r.texture(.bloomPyramid), r.textureIfPresent(.lensFlare),
                r.texture(.gbufferAlbedo), r.texture(.gbufferNormal), r.texture(.gbufferMaterial), r.texture(.gbufferEmissive),
                r.texture(.velocity), r.texture(.linearDepthPyramid), r.texture(.directDiffuse), r.texture(.directSpecular),
                r.texture(.giDiffuse), r.texture(.reflections), r.texture(.shadowMask), r.texture(.debug), r.texture(.sceneColor),
            ], startingAt: 0)
        }
    }
}

extension MTLPixelFormat {
    var isSRGB: Bool {
        switch self {
        case .bgra8Unorm_srgb, .rgba8Unorm_srgb, .bgra10_xr_srgb, .bgr10_xr_srgb: return true
        default: return false
        }
    }

    var isFloat: Bool {
        switch self {
        case .rgba16Float, .rgba32Float, .rg11b10Float, .r16Float, .r32Float, .rg16Float: return true
        default: return false
        }
    }
}
