import Metal
import simd

/// Presentation stage: display transform, colour grade, film effects, output
/// encoding, and the debug views.
///
/// final = encode(dither(grain(LUT(display(vignette(WB(exposure ·
///         (keep·postColor + bloom + lensFlare))))))))
///
/// bloom is the light the glare moved (BloomPass, already weighted). The
/// image gives up exactly what BloomPass reports it took (`BloomPass.Applied`:
/// its share per channel of the whole pixel, or with a bloom threshold of the
/// pixel's part over it), so the glare neither adds nor loses light, and takes
/// nothing when BloomPass is disabled.
///
/// - Display transform (`post.toneMapper`): `agx` (AgX-style log-domain
///   sigmoid with `toneContrast` / `toneShoulder`, solved in
///   `ColorGrading.toneCurve`), `aces` (Hill's ACES fit) or `clamp`; then
///   `hueRestore` brings the scene hue back (Oklab) and out-of-gamut colours
///   desaturate towards grey instead of clipping per channel.
/// - White balance `post.whiteBalance` (K) / `whiteBalanceTint`.
/// - 3D grade LUT (32³): `post.colorGrade` (`neutral`, `nightFilm`) blended by
///   `gradeIntensity`, or a custom LUT via `setCustomLUT`.
/// - Output sharpening (RCAS, `upscaling.sharpness`) after the temporal resolve.
/// - Vignette, film grain (∝ sqrt(ISO/800), zero at black and white; in EDR
///   on the SDR range), triangular dither of one step of the target's encoding
///   (8- or 10-bit) that never lifts black, optional lateral chromatic
///   aberration and distortion (sharpening still applies there).
/// - EDR: with `post.edr` and an rgba16Float target, writes extended linear
///   Rec.709 (1.0 = SDR white) up to `post.edrHeadroom`. Middle grey stays at
///   the SDR level for every tone mapper: AgX extends its shoulder into the
///   headroom, ACES (an SDR curve) stays within SDR white, and the grade LUT
///   is addressed with SDR white at 1, so mid-tones grade as in SDR.
///
/// Inputs:  postColor, bloomPyramid mip 0, lensFlare, `exposure` buffer, depth and
///          cloudLayer (the sun's glare), and
///          the G-buffer / lighting textures / `debug` for debug views.
/// Outputs: final.
public final class OutputPass: RenderPass {
    public let name = "Output"
    public var isEnabled = true

    private let fullscreen: FullscreenPass
    private let bake: ComputeKernel
    private let device: MTLDevice
    private let lutSize = 32
    private var lutTexture: MTLTexture
    /// The display transform baked over log2 scene colour (48³), rebuilt when its inputs change.
    private let bakedSize = 48
    private var bakedTexture: MTLTexture
    private var bakedKey: BakeKey?
    private var lutGeneration = 0
    private var lutContents: RenderSettings.Post.ColorGrade?
    private var customLUT: [SIMD4<Float>]?
    private var curveCache: (key: SIMD3<Float>, curve: ColorGrading.ToneCurve)?

    struct Params {
        var wbRow0: SIMD4<Float>
        var wbRow1: SIMD4<Float>
        var wbRow2: SIMD4<Float>
        var curveA: SIMD4<Float>
        var curveB: SIMD4<Float>
        var curveC: SIMD4<Float>
        var film: SIMD4<Float>
        var lens: SIMD4<Float>
        var sharpen: SIMD4<Float>
        var bloomKeep: SIMD4<Float>
        var flags: UInt32
        var ditherLSB: Float = 1.0 / 255.0
        var pad1: UInt32 = 0, pad2: UInt32 = 0
    }

    /// One step of the target's display encoding: the triangular dither is ±1 of it.
    static func ditherLSB(for format: MTLPixelFormat) -> Float {
        switch format {
        case .bgr10a2Unorm, .rgb10a2Unorm: return 1.0 / 1023.0
        // Extended range: 1024 steps over −0.752941…1.25098.
        case .bgra10_xr, .bgra10_xr_srgb, .bgr10_xr, .bgr10_xr_srgb: return 2.003921 / 1023.0
        case .rgba16Unorm: return 1.0 / 65535.0
        default: return 1.0 / 255.0
        }
    }

    /// What the baked display LUT depends on (rebuilt when it changes).
    private struct BakeKey: Equatable {
        var curveA: SIMD4<Float>, curveB: SIMD4<Float>, curveC: SIMD4<Float>
        var headroom: Float, inset: Float, log2Max: Float
        var flags: UInt32
        var lutGeneration: Int
    }

    /// Mirrors SunGlareParams in Output.metal.
    struct SunGlareParams {
        var dir = SIMD4<Float>.zero
        var excess = SIMD4<Float>.zero
        var weights: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                      SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
        var levels: UInt32 = 0
        var clouds: UInt32 = 0
        var pad1: UInt32 = 0, pad2: UInt32 = 0
    }
    private let sunVisibilityKernel: ComputeKernel
    /// float4: visible share of the sun's disc, its centre in output uv (written by the GPU each frame).
    private let sunVisibility: MTLBuffer

    /// The sun's glare for this frame (zero levels = none): the illuminance the sky pass had to
    /// clip off the disc (NF_RADIANCE_MAX), spread with the bloom levels' weights.
    func sunGlare(frame: FrameContext, glareApplied: Bool) -> SunGlareParams {
        var g = SunGlareParams()
        let env = frame.sceneModel.environment
        guard glareApplied, env.sunIlluminance > 0, frame.settings.post.bloom,
              let levels = frame.resources.textureIfPresent(BloomPass.downKey)?.mipmapLevelCount, levels > 1 else { return g }
        let atmo = AtmosphereModel.params(frame: frame)
        let r = atmo.sunDir.w
        // What the clamped disc still holds: NF_RADIANCE_MAX over its solid angle.
        let stored = Self.radianceMax * Float.pi * r * r
        let excess = simd_max(atmo.sunDisc.xyz - SIMD3(repeating: stored), .zero)
        guard excess.max() > 0 else { return g }
        let pixelAngle = 2 * frame.uniforms.tanHalfFovY / max(Float(frame.outputSize.y), 1)
        let post = frame.settings.post
        let w = GlareModel.bloomWeights(levels: levels, strength: post.bloomStrength, tail: post.bloomTail,
                                        halation: post.halation, halationRadius: post.halationRadius,
                                        optics: GlareModel.optics(frame: frame), diffraction: post.diffractionGlare)
        var list = [SIMD4<Float>](repeating: .zero, count: 8)
        for i in 0..<min(levels, 8) { list[i] = SIMD4(w[i], 0.75 * GlareModel.bloomLevelRadius(i)) }
        g.weights = (list[0], list[1], list[2], list[3], list[4], list[5], list[6], list[7])
        g.dir = SIMD4(atmo.sunDir.xyz, r)
        g.excess = SIMD4(excess / (pixelAngle * pixelAngle), atmo.horizon.x)
        g.levels = UInt32(min(levels, 8))
        return g
    }

    /// NF_RADIANCE_MAX in Common.h.
    static let radianceMax: Float = 60000

    public init(context: RenderContext) throws {
        sunVisibilityKernel = try ComputeKernel(context, file: "Output.metal", function: "output_sun_visibility")
        guard let vis = context.device.makeBuffer(length: 16, options: .storageModePrivate) else {
            throw NightfallError.resourceCreationFailed("output.sunVisibility")
        }
        vis.label = "output.sunVisibility"
        sunVisibility = vis
        device = context.device
        fullscreen = try FullscreenPass(context, file: "Output.metal", fragment: "output_fragment",
                                        prewarm: [.bgra8Unorm_srgb])
        lutTexture = try Self.makeLUTTexture(device: context.device, size: lutSize)
        let b = MTLTextureDescriptor()
        b.textureType = .type3D
        b.pixelFormat = .rgba16Float
        b.width = bakedSize; b.height = bakedSize; b.depth = bakedSize
        b.usage = [.shaderRead, .shaderWrite]
        b.storageMode = .private
        bakedTexture = try context.makeTexture(b, label: "output.displayLUT")
        bake = try ComputeKernel(context, file: "Output.metal", function: "output_bake_lut")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    /// Replaces the built-in grade with a custom LUT (`size`³ RGBA entries, red fastest, in gamma-2.2
    /// display encoding; `size` must be 32). Pass nil to go back to `post.colorGrade`.
    public func setCustomLUT(_ data: [SIMD4<Float>]?) throws {
        if let data, data.count != lutSize * lutSize * lutSize {
            throw NightfallError.unsupported("custom LUT with \(data.count) entries (must be 32³ = \(lutSize * lutSize * lutSize))")
        }
        if let data { try upload(data) }
        customLUT = data
        lutContents = nil
        lutGeneration += 1
    }

    private static func makeLUTTexture(device: MTLDevice, size: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .rgba16Float
        d.width = size; d.height = size; d.depth = size
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw NightfallError.resourceCreationFailed("output.gradeLUT") }
        t.label = "output.gradeLUT"
        return t
    }

    /// Writes `data` into a new LUT texture. Frames still in flight keep
    /// reading the old one (their command buffers hold it), so a grade change
    /// never mixes two LUTs.
    private func upload(_ data: [SIMD4<Float>]) throws {
        let lutTexture = try Self.makeLUTTexture(device: device, size: lutSize)
        self.lutTexture = lutTexture
        var halfs = [Float16](repeating: 0, count: data.count * 4)
        for (i, v) in data.enumerated() {
            halfs[i * 4] = Float16(v.x); halfs[i * 4 + 1] = Float16(v.y); halfs[i * 4 + 2] = Float16(v.z); halfs[i * 4 + 3] = 1
        }
        halfs.withUnsafeBytes { raw in
            lutTexture.replace(region: MTLRegionMake3D(0, 0, 0, lutSize, lutSize, lutSize), mipmapLevel: 0, slice: 0,
                               withBytes: raw.baseAddress!, bytesPerRow: lutSize * 8, bytesPerImage: lutSize * lutSize * 8)
        }
    }

    private func toneCurve(_ post: RenderSettings.Post, headroom: Float) -> ColorGrading.ToneCurve {
        let key = SIMD3(post.toneContrast, post.toneShoulder, headroom)
        if let c = curveCache, c.key == key { return c.curve }
        let curve = ColorGrading.toneCurve(contrast: post.toneContrast, shoulder: post.toneShoulder, headroom: headroom)
        curveCache = (key, curve)
        return curve
    }

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        let target = r.texture(.final)
        let post = frame.settings.post
        let edr = post.edr && target.pixelFormat.isFloat
        if customLUT == nil && lutContents != post.colorGrade {
            try upload(ColorGrading.lut(post.colorGrade, size: lutSize))
            lutContents = post.colorGrade
            lutGeneration += 1
        }
        var flags: UInt32 = 0
        if target.pixelFormat.isSRGB { flags |= 1 }
        if post.dither && !target.pixelFormat.isFloat { flags |= 2 }
        if post.toneMapper == .clamp { flags |= 4 }
        if post.toneMapper == .aces { flags |= 8 }
        if edr { flags |= 16 }
        if post.gradeIntensity > 0 { flags |= 32 }
        if post.chromaticAberration != 0 || post.distortion != 0 { flags |= 64 }
        let aureole = frame.resources.textureIfPresent(DistantLightsPass.aureoleForOutput)
        if aureole != nil { flags |= 128 }
        let headroom = edr ? max(post.edrHeadroom, 1) : 1
        // AgX extends its shoulder into the headroom (middle grey kept); ACES stays SDR in EDR (Output.metal).
        let curve = toneCurve(post, headroom: post.toneMapper == .agx ? headroom : 1)
        let wb = ColorGrading.whiteBalanceMatrix(kelvin: post.whiteBalance, tint: post.whiteBalanceTint).transpose
        let iso = max(frame.camera.iso, 25)
        // Exactly the share BloomPass took (zero when it did not run, is disabled or bloom is off).
        let glare = BloomPass.consumeApplied(frame)
        let glareApplied = glare.strength.max() > 0
        let aspect = Float(target.width) / Float(target.height)
        let params = Params(
            wbRow0: SIMD4(wb.columns.0, 0), wbRow1: SIMD4(wb.columns.1, 0), wbRow2: SIMD4(wb.columns.2, 0),
            curveA: SIMD4(curve.pivotX, curve.pivotY, curve.slope, curve.log2Min),
            curveB: SIMD4(curve.log2Max, curve.toePower, curve.shoulderPower, curve.toeScale),
            curveC: SIMD4(curve.shoulderScale, simd_clamp(post.hueRestore, 0, 1), simd_clamp(post.gradeIntensity, 0, 1), Float(lutSize)),
            film: SIMD4(glareApplied ? 1 : 0, post.vignette, post.grain * sqrt(iso / 800), headroom),
            lens: SIMD4(post.chromaticAberration, post.distortion, aspect, simd_clamp(post.toneInset, 0, 1)),
            sharpen: SIMD4(frame.settings.upscaling.mode == .native ? 0 : simd_clamp(frame.settings.upscaling.sharpness, 0, 1),
                           -15, 5 + log2(headroom), Float(bakedSize)),
            bloomKeep: SIMD4(SIMD3(repeating: 1) - glare.strength, glare.threshold),
            flags: flags, ditherLSB: Self.ditherLSB(for: target.pixelFormat))
        // Re-bake the display LUT when anything it depends on changed.
        let key = BakeKey(curveA: params.curveA, curveB: params.curveB, curveC: params.curveC, headroom: params.film.w,
                          inset: params.lens.w, log2Max: params.sharpen.z, flags: flags & (4 | 8 | 16 | 32), lutGeneration: lutGeneration)
        if key != bakedKey {
            try bake.dispatch(frame, width: bakedSize, height: bakedSize, depth: bakedSize) { enc in
                enc.setTexture(bakedTexture, index: 0)
                enc.setTexture(lutTexture, index: 1)
                enc.setValue(params, index: NFBufferIndex.pass)
            }
            bakedKey = key
        }
        var sun = sunGlare(frame: frame, glareApplied: glareApplied && frame.debugView == .final)
        if sun.levels > 0 {
            // Clouds in front of the sun dim its glare as they dim its disc.
            let clouds = CloudPass.isActive(frame) ? r.textureIfPresent(.cloudLayer) : nil
            sun.clouds = clouds == nil ? 0 : 1
            try sunVisibilityKernel.dispatch(frame, width: 1, label: "sunVisibility") { enc in
                enc.setTexture(r.texture(.depth), index: 0)
                enc.setTexture(clouds ?? r.texture(.postColor), index: 1)
                enc.setValue(sun, index: NFBufferIndex.pass)
                enc.setBuffer(sunVisibility, offset: 0, index: NFBufferIndex.pass + 1)
            }
        }
        try fullscreen.draw(frame, to: [target]) { enc in
            enc.setFragmentBuffer(r.buffer(.exposure), offset: 0, index: NFBufferIndex.pass)
            enc.setFragmentValue(params, index: NFBufferIndex.pass + 1)
            enc.setFragmentValue(sun, index: NFBufferIndex.pass + 2)
            enc.setFragmentBuffer(sunVisibility, offset: 0, index: NFBufferIndex.pass + 3)
            // One call per slot (an array literal here was a heap allocation every frame).
            enc.setFragmentTexture(r.texture(.postColor), index: 0)
            enc.setFragmentTexture(r.texture(.bloomPyramid), index: 1)
            enc.setFragmentTexture(r.textureIfPresent(.lensFlare), index: 2)
            enc.setFragmentTexture(r.texture(.gbufferAlbedo), index: 3)
            enc.setFragmentTexture(r.texture(.gbufferNormal), index: 4)
            enc.setFragmentTexture(r.texture(.gbufferMaterial), index: 5)
            enc.setFragmentTexture(r.texture(.gbufferEmissive), index: 6)
            enc.setFragmentTexture(r.texture(.velocity), index: 7)
            enc.setFragmentTexture(r.texture(.linearDepthPyramid), index: 8)
            enc.setFragmentTexture(r.texture(.directDiffuse), index: 9)
            enc.setFragmentTexture(r.texture(.directSpecular), index: 10)
            enc.setFragmentTexture(r.texture(.giDiffuse), index: 11)
            enc.setFragmentTexture(r.texture(.reflections), index: 12)
            enc.setFragmentTexture(r.texture(.shadowMask), index: 13)
            enc.setFragmentTexture(r.texture(.debug), index: 14)
            enc.setFragmentTexture(r.texture(.sceneColor), index: 15)
            enc.setFragmentTexture(bakedTexture, index: 16)
            enc.setFragmentTexture(aureole ?? r.texture(.debug), index: 17)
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
