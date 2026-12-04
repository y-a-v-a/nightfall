import Metal
import simd

/// City lights at a distance. Not in the article; modelled on GTA V's distant
/// light LODs and needed for a city at night.
///
/// Each light is a point of luminous intensity I (cd). It delivers
/// illuminance E = I·T/d² at the camera (T = haze transmittance). That energy
/// is spread over a Gaussian footprint whose weights sum to one over the pixel
/// grid, and every pixel divides by its own solid angle. So the total light in
/// the picture is the same at any render resolution and any footprint size.
/// Lights smaller than a pixel get a minimum footprint of 1.5 px (full width at
/// half maximum), which is what keeps them from shimmering.
///
/// Work per frame, all on the GPU:
///   1. Cull the 250 m tiles against the frustum and the distance range. For
///      each far tile, choose how many of its lights to draw so that it puts at
///      most `maxLightsPerPixel` lights in a pixel. Lights inside a tile are
///      stored in a stratified order (`SceneGPU.tileDistantLights`), so
///      "draw the first N" thins the tile evenly. The N drawn lights are made
///      brighter by count/N, and the last one fades with the fractional part,
///      so the total energy is exact and nothing pops.
///   2. Draw one point sprite per kept light (vertex pulling, instanced 32-light
///      chunks, indirect draw). The vertex shader projects the light and applies
///      the near fade, twinkle and flicker, a 2×2 depth test, and the fog: the
///      pass runs after VolumetricFogPass and dims each light by the fog's own
///      transmittance at the light's depth (Fog.h `nf_fog_transmittance`), so a
///      light is dimmed once, by the same amount as the surface behind it. The
///      fragment shader evaluates the normalised Gaussian, divides by the
///      pixel's solid angle and adds the result to sceneColor. No atomics:
///      blending happens in tile memory.
///   3. Optional halo (`haloStrength`, off by default): a fraction of the light
///      the fog removed from each beam, drawn as a soft glow at quarter
///      resolution. The fog already adds the city's scattered light (emission
///      map), so a non-zero halo adds energy on top of that.
///   4. The same lights, thinned for a 1024×512 panorama around the camera
///      (`distantLightsPanorama`), for reflections that leave the screen.
///
/// Temporal stability: lights are static on the city surface, so the velocity
/// the G-buffer wrote for the surface under them is already their motion; this
/// pass writes no velocity. Twinkle is slow (about 0.4–3 Hz) and limited in
/// strength, the footprint never drops below one pixel, and thinning changes
/// smoothly with distance, so the temporal resolve has nothing to reject.
///
/// Inputs:  scene distantLights + distantLightTiles, depth, fogVolume,
///          fogFarScatter, fogFarTransmittance, environment (panorama).
/// Outputs: sceneColor (additive, over the fogged scene), distantLightsPanorama.
public final class DistantLightsPass: RenderPass {
    public let name = "DistantLights"
    public var isEnabled = true

    /// Size of `distantLightsPanorama` (layout in ForwardPanorama.h).
    public static let panoramaSize = SIMD2<Int>(1024, 512)
    /// Lights per instanced chunk (`DL_CHUNK` in DistantLights.metal).
    static let chunk = 32
    /// The halo is drawn at this fraction of the render resolution.
    static let haloScale: Float = 0.25

    /// Counts from a recent frame (read back without waiting, so a frame or two old).
    public struct Statistics: Sendable {
        /// Lights kept after culling and thinning (each is drawn unless it is off screen or hidden).
        public var viewLights = 0
        public var panoramaLights = 0
        /// Light slots launched (chunks × 32), including the empty ends of chunks.
        public var viewLightSlots = 0
        public var panoramaLightSlots = 0
        public var tiles = 0
        public var sceneLights = 0
    }
    public private(set) var statistics = Statistics()

    private let reset: ComputeKernel
    private let cull: ComputeKernel
    private let haloBlur: ComputeKernel
    private let viewPipeline: MTLRenderPipelineState
    private let haloDownsample: ComputeKernel
    private let panoramaPipeline: MTLRenderPipelineState
    private let composite: FullscreenPass
    private let args: MTLBuffer

    private var tileCapacity = 0
    private var workCapacity = 0
    private var viewTileInfo: MTLBuffer?
    private var panoramaTileInfo: MTLBuffer?
    private var viewWork: MTLBuffer?
    private var panoramaWork: MTLBuffer?

    static let directKey: TextureKey = "distantLights.direct"
    static let haloKey: TextureKey = "distantLights.halo"
    static let haloTempKey: TextureKey = "distantLights.haloTemp"

    public init(context: RenderContext) throws {
        let file = "DistantLights.metal"
        reset = try ComputeKernel(context, file: file, function: "dl_reset")
        cull = try ComputeKernel(context, file: file, function: "dl_cull_tiles")
        haloBlur = try ComputeKernel(context, file: file, function: "dl_halo_blur")
        func points(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
            try context.shaders.renderPipeline(RenderPipelineDescription(
                file: file, vertex: vertex, fragment: fragment, colorFormats: [.rgba16Float], blending: [.additive],
                topology: .point, label: "DistantLights.\(vertex)"))
        }
        viewPipeline = try points("dl_view_vertex", "dl_point_fragment")
        haloDownsample = try ComputeKernel(context, file: file, function: "dl_halo_downsample")
        panoramaPipeline = try points("dl_panorama_vertex", "dl_panorama_fragment")
        composite = try FullscreenPass(context, file: file, fragment: "dl_composite", blending: [.additive],
                                           prewarm: [.rgba16Float])
        // Shared so `statistics` can read a recent frame's counts on the CPU.
        args = try context.makeBuffer(length: 16 * 4, label: "DistantLights.args", options: .storageModeShared)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let p = Self.panoramaSize
        try resources.register(.distantLightsPanorama, TextureSpec(.rgba16Float, .fixed(width: p.x, height: p.y)))
        try resources.register(Self.directKey, TextureSpec(.rgba16Float))
        try resources.register(Self.haloKey, TextureSpec(.rgba16Float, .render(Self.haloScale)))
        try resources.register(Self.haloTempKey, TextureSpec(.rgba16Float, .render(Self.haloScale)))
    }

    private func ensureCapacity(context: RenderContext, tiles: Int, lights: Int) throws {
        // A tile with n kept lights emits ceil(n / chunk) chunks.
        let work = tiles + lights / Self.chunk + 16
        guard tiles > tileCapacity || work > workCapacity else { return }
        tileCapacity = max(tiles, 1)
        workCapacity = work
        viewTileInfo = try context.makeBuffer(length: tileCapacity * 16, label: "DistantLights.viewTileInfo", options: .storageModePrivate)
        panoramaTileInfo = try context.makeBuffer(length: tileCapacity * 16, label: "DistantLights.panoramaTileInfo", options: .storageModePrivate)
        viewWork = try context.makeBuffer(length: workCapacity * 8, label: "DistantLights.viewWork", options: .storageModePrivate)
        panoramaWork = try context.makeBuffer(length: workCapacity * 8, label: "DistantLights.panoramaWork", options: .storageModePrivate)
    }

    /// Frame index whose cull and panorama are done (by `DistantLightsPanoramaPass` or by `execute`).
    private var preparedFrame = -1
    private var preparedParams = DLParams()

    /// Step 1 and 5: cull the tiles and draw the panorama. `DistantLightsPanoramaPass` calls this early in the
    /// frame so reflections can read `distantLightsPanorama`; `execute` calls it itself when nothing did.
    func prepare(frame: FrameContext) throws {
        guard preparedFrame != frame.frameIndex else { return }
        preparedFrame = frame.frameIndex
        let scene = frame.scene
        let settings = frame.settings.distantLights
        let tiles = scene.distantLightTiles.count
        guard settings.enabled, tiles > 0 else { return try clearPanorama(frame: frame) }
        try ensureCapacity(context: frame.context, tiles: tiles, lights: scene.distantLightCount)
        guard let viewTileInfo, let panoramaTileInfo, let viewWork, let panoramaWork else { return }
        let words = args.contents().bindMemory(to: UInt32.self, capacity: 16)
        statistics = Statistics(viewLights: Int(words[8]), panoramaLights: Int(words[9]),
                                viewLightSlots: Int(words[1]) * Self.chunk, panoramaLightSlots: Int(words[5]) * Self.chunk,
                                tiles: tiles, sceneLights: scene.distantLightCount)

        let r = frame.resources
        let halo = r.texture(Self.haloKey)
        let p = Self.makeParams(frame: frame, settings: settings, tileCount: tiles, workCapacity: workCapacity,
                                halo: SIMD2(halo.width, halo.height))
        preparedParams = p

        // 1. Cull tiles, build the chunk lists and the indirect draw arguments.
        let enc = try frame.makeComputeEncoder("cull")
        frame.bindCommon(enc)
        enc.setBuffer(args, offset: 0, index: NFBufferIndex.pass)
        reset.encode(enc, width: 1)
        enc.setValue(p, index: NFBufferIndex.pass)
        enc.setBuffer(args, offset: 0, index: NFBufferIndex.pass + 1)
        enc.setBuffer(viewWork, offset: 0, index: NFBufferIndex.pass + 2)
        enc.setBuffer(viewTileInfo, offset: 0, index: NFBufferIndex.pass + 3)
        enc.setBuffer(panoramaWork, offset: 0, index: NFBufferIndex.pass + 4)
        enc.setBuffer(panoramaTileInfo, offset: 0, index: NFBufferIndex.pass + 5)
        enc.setValue(AtmosphereModel.params(frame: frame), index: NFBufferIndex.pass + 6)
        cull.encode(enc, width: tiles)
        enc.endEncoding()

        // 5. Panorama for reflections.
        if settings.panorama {
            try drawPoints(frame, pipeline: panoramaPipeline, target: r.texture(.distantLightsPanorama), load: .clear, params: p,
                           work: panoramaWork, tileInfo: panoramaTileInfo, argsOffset: 4 * 4, label: "panorama")
        } else {
            try clearPanorama(frame: frame)
        }
    }

    public func execute(frame: FrameContext) throws {
        let settings = frame.settings.distantLights
        guard settings.enabled, frame.scene.distantLightTiles.count > 0 else { return try writeNeutral(frame: frame) }
        try prepare(frame: frame)
        guard let viewTileInfo, let viewWork else { return }
        let r = frame.resources
        let halo = r.texture(Self.haloKey), haloTemp = r.texture(Self.haloTempKey)
        let p = preparedParams

        // 2. Points into the pass's own target (rgb = radiance, a = halo luminance).
        let direct = r.texture(Self.directKey)
        try drawPoints(frame, pipeline: viewPipeline, target: direct, load: .clear, params: p,
                       work: viewWork, tileInfo: viewTileInfo, argsOffset: 0, label: "view")

        // 3. Halo: the light the haze scatters out of each beam, downsampled and blurred.
        if settings.haloStrength > 0 {
            try haloDownsample.dispatch(frame, width: halo.width, height: halo.height, label: "haloDownsample") { e in
                e.setTextures([direct, halo], startingAt: 0)
            }
            for (axis, src, dst) in [(SIMD2<UInt32>(1, 0), halo, haloTemp), (SIMD2<UInt32>(0, 1), haloTemp, halo)] {
                try haloBlur.dispatch(frame, width: halo.width, height: halo.height, label: "haloBlur") { e in
                    e.setValue(p, index: NFBufferIndex.pass)
                    e.setValue(axis, index: NFBufferIndex.pass + 1)
                    e.setTextures([src, dst], startingAt: 0)
                }
            }
        }

        // 4. sceneColor += direct + halo.
        try composite.draw(frame, to: [r.texture(.sceneColor)], load: .load, label: "composite") { e in
            e.setFragmentTextures([direct, halo], startingAt: 0)
            e.setFragmentValue(p, index: NFBufferIndex.pass)
        }
    }

    private func drawPoints(_ frame: FrameContext, pipeline: MTLRenderPipelineState, target: MTLTexture, load: MTLLoadAction,
                            params: DLParams, work: MTLBuffer, tileInfo: MTLBuffer, argsOffset: Int, label: String) throws {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = load
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let enc = try frame.makeRenderEncoder(rp, label)
        enc.setRenderPipelineState(pipeline)
        frame.bindCommon(enc)
        enc.setVertexValue(params, index: NFBufferIndex.pass)
        enc.setVertexBuffer(work, offset: 0, index: NFBufferIndex.pass + 1)
        enc.setVertexBuffer(tileInfo, offset: 0, index: NFBufferIndex.pass + 2)
        let r = frame.resources
        enc.setVertexTextures([r.texture(.depth), r.texture(.fogVolume), r.texture(.fogFarScatter),
                               r.texture(.fogFarTransmittance)], range: 0..<4)
        enc.drawPrimitives(type: .point, indirectBuffer: args, indirectBufferOffset: argsOffset)
        enc.endEncoding()
    }

    public func writeNeutral(frame: FrameContext) throws {
        guard preparedFrame != frame.frameIndex else { return }
        preparedFrame = frame.frameIndex
        try clearPanorama(frame: frame)
    }

    private func clearPanorama(frame: FrameContext) throws {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = frame.texture(.distantLightsPanorama)
        rp.colorAttachments[0].loadAction = .clear
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        try frame.makeRenderEncoder(rp, "clearPanorama").endEncoding()
    }

    static func makeParams(frame: FrameContext, settings: RenderSettings.DistantLights, tileCount: Int, workCapacity: Int,
                           halo: SIMD2<Int>) -> DLParams {
        let u = frame.uniforms
        let planes = Frustum(viewProjection: u.viewProjNoJitter).planes
        let pixelAngle = DistantLightMath.pixelAngle(tanHalfFovY: u.tanHalfFovY, renderHeight: Float(frame.renderSize.y))
        let sigmaMin = settings.minFootprintPixels / DistantLightMath.fwhmPerSigma
        var p = DLParams()
        p.plane0 = planes[0]; p.plane1 = planes[1]; p.plane2 = planes[2]
        p.plane3 = planes[3]; p.plane4 = planes[4]; p.plane5 = planes[5]
        p.camera = SIMD4(frame.camera.position, pixelAngle)
        p.thinning = SIMD4(settings.thinningStartDistance, settings.thinningStartDistance * 1.6, settings.maxLightsPerPixel,
                           pixelAngle * pixelAngle)
        p.fade = SIMD4(settings.nearFadeStart, max(settings.nearFadeEnd, settings.nearFadeStart + 1), settings.maxDistance, sigmaMin)
        p.twinkle = SIMD4(settings.twinkle, settings.twinkleStartDistance,
                          max(settings.twinkleFullDistance, settings.twinkleStartDistance + 1), settings.flickerFraction)
        // x: largest point size (px); larger lights are clamped (they are real geometry by then).
        p.misc = SIMD4(max(settings.maxPointSizePixels, 6 * sigmaMin),
                       frame.settings.volumetrics.froxelRange, u.time, settings.haloStrength)
        p.panorama = SIMD4(Float(panoramaSize.x), Float(panoramaSize.y), 2, settings.panorama ? 1 : 0)
        p.halo = SIMD4(Float(halo.x), Float(halo.y), 1.5, 0)
        p.counts = SIMD4(UInt32(tileCount), UInt32(workCapacity), 0, 0)
        return p
    }
}

/// Runs the cull and the panorama of a `DistantLightsPass` early in the frame (before DiffuseGIPass and
/// ReflectionPass), so `distantLightsPanorama` is this frame's when reflections read it. The sprites themselves
/// are drawn later by the `DistantLightsPass`, after the fog.
public final class DistantLightsPanoramaPass: RenderPass {
    public let name = "DistantLightsPanorama"
    public var isEnabled = true
    public let lights: DistantLightsPass

    public init(lights: DistantLightsPass) { self.lights = lights }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        guard lights.isEnabled else { return try lights.writeNeutral(frame: frame) }
        guard frame.settings.distantLights.enabled, frame.scene.distantLightTiles.count > 0 else {
            return try lights.writeNeutral(frame: frame)
        }
        try lights.prepare(frame: frame)
    }
}

/// Parameters of DistantLights.metal (`DLParams`). Every member is a 16-byte vector, so the
/// layout matches the Metal struct exactly (240 bytes).
struct DLParams {
    var plane0 = SIMD4<Float>(), plane1 = SIMD4<Float>(), plane2 = SIMD4<Float>()
    var plane3 = SIMD4<Float>(), plane4 = SIMD4<Float>(), plane5 = SIMD4<Float>()
    var camera = SIMD4<Float>()
    var thinning = SIMD4<Float>()
    var fade = SIMD4<Float>()
    var twinkle = SIMD4<Float>()
    var misc = SIMD4<Float>()
    var panorama = SIMD4<Float>()
    var halo = SIMD4<Float>()
    var counts = SIMD4<UInt32>()
}

/// The energy and thinning maths of DistantLights.metal, on the CPU (for tests and tools).
public enum DistantLightMath {
    /// Full width at half maximum of a Gaussian divided by its sigma: 2·sqrt(2·ln 2).
    public static let fwhmPerSigma: Float = 2.354_82

    /// Radians covered by one render pixel at the image centre.
    public static func pixelAngle(tanHalfFovY: Float, renderHeight: Float) -> Float {
        2 * tanHalfFovY / renderHeight
    }

    /// Solid angle (sr) of the render pixel whose centre is at NDC `ndc`: pitch² · cos³θ.
    public static func pixelSolidAngle(ndc: SIMD2<Float>, tanHalfFovY: Float, aspect: Float, renderHeight: Float) -> Float {
        let pitch = 2 * tanHalfFovY / renderHeight
        let t = ndc * SIMD2(tanHalfFovY * aspect, tanHalfFovY)
        let c = 1 / (1 + simd_dot(t, t)).squareRoot()
        return pitch * pitch * c * c * c
    }

    /// Illuminance (lux) that a light of `intensity` cd delivers at `distance` m through transmittance `t`.
    public static func illuminance(intensity: Float, distance: Float, transmittance: Float = 1) -> Float {
        intensity * transmittance / max(distance * distance, 1e-6)
    }

    /// Weights a light centred at pixel position `centre` deposits into each pixel of its point sprite
    /// (mirror of `dl_view_vertex` / `dl_point_fragment`): the Gaussian sampled at pixel centres,
    /// normalised by its continuous integral. They sum to ≈ 1 for any sub-pixel position.
    public static func footprintWeights(centre: SIMD2<Float>, sigma: Float) -> [(pixel: SIMD2<Int>, weight: Float)] {
        let size = (6 * sigma).rounded(.up) + 1
        let half = size * 0.5
        let norm = 1 / (2 * Float.pi * sigma * sigma * 0.9946)
        var out: [(SIMD2<Int>, Float)] = []
        let x0 = Int((centre.x - half).rounded(.down)), x1 = Int((centre.x + half).rounded(.up))
        let y0 = Int((centre.y - half).rounded(.down)), y1 = Int((centre.y + half).rounded(.up))
        for y in y0...y1 {
            for x in x0...x1 {
                let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                // Pixel centres strictly inside the point square are rasterised.
                guard abs(p.x - centre.x) < half, abs(p.y - centre.y) < half else { continue }
                let d = p - centre
                out.append((SIMD2(x, y), norm * exp(-simd_dot(d, d) / (2 * sigma * sigma))))
            }
        }
        return out
    }

    /// How many of a tile's `count` lights to draw so that at most `maxPerUnit` land in each unit of
    /// solid angle `unitSolidAngle`, blended in between `startDistance` and `fullDistance`
    /// (mirror of `dl_tile_keep`). Draw floor(k) lights fully and one with weight frac(k), each × count/k.
    public static func tileKeep(count: Int, boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>, camera: SIMD3<Float>,
                                distance: Float, unitSolidAngle: Float, maxPerUnit: Float,
                                startDistance: Float, fullDistance: Float) -> Float {
        let n = Float(count)
        let extent = simd_max(boundsMax - boundsMin, SIMD3(repeating: 1))
        let centre = (boundsMin + boundsMax) * 0.5
        let sinElevation = simd_clamp(abs(camera.y - centre.y) / max(distance, 1), 0.02, 1)
        let area = extent.x * extent.z * sinElevation + extent.y * max(extent.x, extent.z)
        let solidAngle = area / max(distance * distance, 1)
        let perUnit = n * unitSolidAngle / max(solidAngle, 1e-12)
        let keep = n * min(1, maxPerUnit / max(perUnit, 1e-9))
        let x = simd_clamp((distance - startDistance) / max(fullDistance - startDistance, 1e-6), 0, 1)
        let t = x * x * (3 - 2 * x)
        return max(n + (keep - n) * t, min(n, 1))
    }

    /// Weight of the i-th drawn light of a tile (boost included) for a real `keep` (mirror of `dl_fetch`).
    public static func drawnWeight(index: Int, count: Int, keep: Float) -> Float {
        let drawn = Int(keep.rounded(.up))
        guard index < drawn else { return 0 }
        let boost = Float(count) / keep
        return index + 1 == drawn ? boost * (keep - Float(drawn - 1)) : boost
    }

    /// Whether a tile's bounds intersect the view frustum and lie within the drawn distance range
    /// (mirror of `dl_cull_tiles`).
    public static func tileVisible(boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>, frustum: Frustum,
                                   camera: SIMD3<Float>, nearFadeStart: Float, maxDistance: Float) -> Bool {
        let lo = boundsMin - 1, hi = boundsMax + 1
        let nearest = simd_length(simd_clamp(camera, lo, hi) - camera)
        let centre = (lo + hi) * 0.5
        let far = SIMD3<Float>(camera.x < centre.x ? hi.x : lo.x, camera.y < centre.y ? hi.y : lo.y, camera.z < centre.z ? hi.z : lo.z)
        let farthest = simd_length(far - camera)
        if nearest > maxDistance || farthest < nearFadeStart { return false }
        return frustum.intersects(AABB(min: lo, max: hi))
    }
}
