import Metal
import simd

/// Presentation stage: depth of field.
///
/// Off by default (`post.depthOfField`). When off it does nothing at all:
/// `postColor` stays aliased to `resolved` (TemporalResolvePass sets the
/// alias), and its textures are freed.
///
/// When on, it blurs at half resolution with a physical circle of confusion
/// from the camera (focal length, f-number, focus distance, and the height of
/// the image on the sensor, `Camera.imageHeight`):
/// radius = f²/(N·(s − f)) · (1 − s/d), far positive, near negative, capped at
/// `maxBokehRadius` (fraction of the output height). Steps: a stable CoC at
/// output resolution (jitter removed, accumulated in a small history so the
/// matte does not flicker with the TAA jitter), prefilter (colour + CoC, then a
/// mip chain), per-tile max CoC, an aperture-shaped gather with separate near
/// and far fields (each sized by its own radius), and a full-resolution
/// composite into `postColor`. See DepthOfField.metal for the details.
///
/// Aperture shape: `apertureBlades` (< 3 = circular), `apertureRotation`
/// (degrees), `apertureRoundness` (0 = straight blades, 1 = circle),
/// `bokehCatsEye` (clipping towards the frame edges).
///
/// Inputs:  resolved, linearDepthPyramid mip 0, velocity, camera, `dof.cocHistory`.
/// Outputs: postColor (a real texture while this pass runs), `dof.coc`.
public final class DepthOfFieldPass: RenderPass {
    public let name = "DepthOfField"
    public var isEnabled = true

    struct Params {
        var coc: SIMD4<Float>
        var shape: SIMD4<Float>
        var temporal: SIMD4<Float>
    }

    static let halfKey: TextureKey = "dof.half"
    static let tilesKey: TextureKey = "dof.tiles"
    static let farKey: TextureKey = "dof.far"
    static let nearKey: TextureKey = "dof.near"
    /// The stable circle of confusion (output size, r16Float, half-res px), a history pair.
    static let cocKey: TextureKey = "dof.coc"
    static let cocHistoryKey: TextureKey = "dof.cocHistory"
    /// Weight of this frame's CoC in the history for still pixels (about the jitter cycle).
    static let cocBlend: Float = 0.08
    static let mipCount = 5
    static let tileSize = 16

    private let stableCoC: ComputeKernel
    private let prefilter: ComputeKernel
    private let tiles: ComputeKernel
    private let gather: ComputeKernel
    private let composite: ComputeKernel
    private var kernelCache: (key: SIMD3<Float>, offsets: [SIMD2<Float>])?
    private var registered = false

    public init(context: RenderContext) throws {
        let file = "DepthOfField.metal"
        stableCoC = try ComputeKernel(context, file: file, function: "dof_stable_coc")
        prefilter = try ComputeKernel(context, file: file, function: "dof_prefilter")
        tiles = try ComputeKernel(context, file: file, function: "dof_tiles")
        gather = try ComputeKernel(context, file: file, function: "dof_gather")
        composite = try ComputeKernel(context, file: file, function: "dof_composite")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        // Textures are registered on first use (execute), so a disabled pass costs no memory.
        if registered { try register(resources) }
    }

    private func register(_ r: FrameResources) throws {
        try r.register(Self.halfKey, TextureSpec(.rgba16Float, .output(0.5), mips: .count(Self.mipCount)))
        try r.register(Self.farKey, TextureSpec(.rgba16Float, .output(0.5)))
        try r.register(Self.nearKey, TextureSpec(.rgba16Float, .output(0.5)))
        try r.register(Self.tilesKey, TextureSpec(.rg16Float, .output(1.0 / Float(2 * Self.tileSize))))
        try r.registerHistory(Self.cocKey, history: Self.cocHistoryKey, TextureSpec(.r16Float, .output()))
        registered = true
    }

    private func release(_ r: FrameResources) {
        for key in [Self.halfKey, Self.farKey, Self.nearKey, Self.tilesKey, Self.cocKey] { r.unregister(key) }
        registered = false
    }

    /// The 1-, 2-, 3- and 4-ring kernels back to back (7 + 19 + 37 + 61 offsets); the shader picks one by
    /// blur size.
    static func apertureKernels(blades: Int, rotationDegrees: Float, roundness: Float) -> [SIMD2<Float>] {
        (1...4).flatMap { apertureKernel(blades: blades, rotationDegrees: rotationDegrees, roundness: roundness, rings: $0) }
    }

    /// Unit-radius sample offsets: a centre sample plus rings of 6k samples (k = 1…rings), each pushed onto the
    /// aperture polygon (`blades` straight edges, rotated, blended towards a circle by `roundness`).
    public static func apertureKernel(blades: Int, rotationDegrees: Float, roundness: Float, rings: Int = 4) -> [SIMD2<Float>] {
        var offsets: [SIMD2<Float>] = [.zero]
        let rotation = rotationDegrees * .pi / 180
        for k in 1...rings {
            let n = 6 * k
            for j in 0..<n {
                let theta = (Float(j) + (k % 2 == 0 ? 0.5 : 0)) / Float(n) * 2 * .pi
                var radius = Float(k) / Float(rings)
                if blades >= 3 {
                    // Distance from the centre to the polygon edge in direction theta (circumradius 1).
                    let sector = 2 * Float.pi / Float(blades)
                    var a = (theta - rotation).truncatingRemainder(dividingBy: sector)
                    if a < 0 { a += sector }
                    let edge = cos(sector / 2) / cos(a - sector / 2)
                    radius *= edge + (1 - edge) * simd_clamp(roundness, 0, 1)
                }
                offsets.append(SIMD2(cos(theta), sin(theta)) * radius)
            }
        }
        return offsets
    }

    /// CoC radius in half-res pixels per unit of (1 − focus / distance): the diameter on the sensor
    /// (mm) for an object at infinity, over the height of the image on the sensor (not the whole
    /// sensor: a 16:9 image on a 3:2 sensor uses only 20.25 of its 24 mm), to output pixels, halved
    /// for a radius and again for half resolution.
    static func cocScale(camera: Camera, outputSize: SIMD2<Int>) -> Float {
        let f = camera.focalLength
        let s = max(camera.focusDistance * 1000, f * 1.001)
        let outputHeight = Float(max(outputSize.y, 1))
        let diameterMM = f * f / (Exposure.sane(camera.aperture, Exposure.apertureRange, fallback: 2) * (s - f))
        let imageHeightMM = camera.imageHeight(aspect: Float(max(outputSize.x, 1)) / outputHeight)
        return diameterMM / imageHeightMM * outputHeight * 0.25
    }

    public func execute(frame: FrameContext) throws {
        let r = frame.resources
        guard frame.settings.post.depthOfField else {
            if registered { release(r) }
            return
        }
        if !registered { try register(r) }
        let post = frame.settings.post
        let camera = frame.camera

        let outputHeight = Float(frame.outputSize.y)
        let cocScale = Self.cocScale(camera: camera, outputSize: frame.outputSize)
        let maxRadius = max(post.maxBokehRadius, 0) * outputHeight * 0.5

        let shapeKey = SIMD3(Float(post.apertureBlades), post.apertureRotation, post.apertureRoundness)
        if kernelCache?.key != shapeKey {
            kernelCache = (shapeKey, Self.apertureKernels(blades: post.apertureBlades, rotationDegrees: post.apertureRotation,
                                                          roundness: post.apertureRoundness))
        }
        let offsets = kernelCache!.offsets
        let reach = Float(Int((maxRadius / Float(Self.tileSize)).rounded(.up)))
        // Rim boost 0.3 (was 0.6). Small blur discs are gathered with only 7 samples (a centre and
        // one ring of 6), so a strong rim turned each small bright point into a ring of dots: the
        // "DOF rings" on the pool water. Real lens bokeh has only a faintly brighter edge.
        let historyValid = !frame.historyInvalid && r.isHistoryValid(Self.cocKey)
        let params = Params(coc: SIMD4(cocScale, camera.focusDistance, maxRadius, 0),
                            shape: SIMD4(0.3, simd_clamp(post.bokehCatsEye, 0, 1) * 0.6,
                                         Float(frame.outputSize.x) / outputHeight, reach),
                            temporal: SIMD4(historyValid ? 1 : 0, Self.cocBlend, 0, 0))

        let halfTex = r.texture(Self.halfKey)
        let depth = try r.mipView(.linearDepthPyramid, level: 0)
        let resolved = r.texture(.resolved)
        let coc = r.texture(Self.cocKey)
        let enc0 = try frame.makeComputeEncoder("dof.coc")
        frame.bindCommon(enc0)
        enc0.setTexture(depth, index: 0)
        enc0.setTexture(r.texture(.velocity), index: 1)
        enc0.setTexture(r.texture(Self.cocHistoryKey), index: 2)
        enc0.setTexture(coc, index: 3)
        enc0.setValue(params, index: NFBufferIndex.pass)
        stableCoC.encode(enc0, width: coc.width, height: coc.height)
        enc0.setTexture(resolved, index: 0)
        enc0.setTexture(coc, index: 1)
        enc0.setTexture(halfTex, index: 2)
        prefilter.encode(enc0, width: halfTex.width, height: halfTex.height)
        enc0.endEncoding()
        if halfTex.mipmapLevelCount > 1 {
            let blit = try frame.makeBlitEncoder("dof.mips")
            blit.generateMipmaps(for: halfTex)
            blit.endEncoding()
        }

        let tileTex = r.texture(Self.tilesKey)
        let farTex = r.texture(Self.farKey), nearTex = r.texture(Self.nearKey)
        let enc = try frame.makeComputeEncoder("dof")
        frame.bindCommon(enc)
        enc.setTexture(halfTex, index: 0)
        enc.setTexture(tileTex, index: 1)
        tiles.encode(enc, width: tileTex.width * 8, height: tileTex.height * 8)   // one 8×8 group per tile
        enc.setTexture(farTex, index: 2)
        enc.setTexture(nearTex, index: 3)
        enc.setValue(params, index: NFBufferIndex.pass)
        offsets.withUnsafeBytes { enc.setBytes($0.baseAddress!, length: $0.count, index: NFBufferIndex.pass + 1) }
        gather.encode(enc, width: halfTex.width, height: halfTex.height)

        // From here on postColor is its own texture (drop TemporalResolvePass's alias to resolved).
        r.setExternal(.postColor, nil)
        let post2 = r.texture(.postColor)
        enc.setTexture(resolved, index: 0)
        enc.setTexture(coc, index: 1)
        enc.setTexture(farTex, index: 2)
        enc.setTexture(nearTex, index: 3)
        enc.setTexture(post2, index: 4)
        composite.encode(enc, width: post2.width, height: post2.height)
        enc.endEncoding()
    }

    public func writeNeutral(frame: FrameContext) throws {
        if registered { release(frame.resources) }
    }
}
