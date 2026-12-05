import Metal
import simd

/// City lights at a distance. Not in the article; modelled on GTA V's distant
/// light LODs and needed for a city at night.
///
/// Each light is a point of luminous intensity I (cd). It delivers
/// illuminance E = I·T/d² at the camera (T = haze transmittance). That energy
/// is spread over a small Gaussian footprint integrated over each pixel's
/// square, so the weights sum to exactly one over the pixel grid at any
/// sub-pixel position, and every pixel divides by its own solid angle. The
/// total light in the picture is the same at any resolution and footprint.
///
/// Lights are drawn at OUTPUT resolution after the temporal resolve, with the
/// un-jittered projection. Point lights are what TAA and upscaling handle
/// worst: drawn before them they need a footprint of about 2 output pixels to
/// stay stable, and read as soft blobs. Drawn after, a far light is one sharp
/// pixel (minimum footprint `minFootprintPixels`, about 1 output pixel wide)
/// that sits still because its position is not jittered. The depth test still
/// reads the render-resolution depth, at the jittered position it was drawn
/// with; it is made steady by a wide footprint, a test that tolerates the
/// ground a light stands on, and a per-light history (`dl_depth_visibility`,
/// `dl_visibility_history`). Cost of the choice: screen-space reflections (water)
/// and glass, which run before the resolve, do not see the sprites; water
/// still gets them from `distantLightsPanorama`.
///
/// Work per frame, all on the GPU:
///   1. Cull the 250 m tiles against the frustum and the distance range. For
///      each far tile, choose how many of its lights to draw so that it puts at
///      most `maxLightsPerPixel` lights in an output pixel. Lights inside a tile
///      are stored in a stratified order (`SceneGPU.tileDistantLights`), so
///      "draw the first N" thins the tile evenly. The N drawn lights are made
///      brighter by count/N, and the last one fades with the fractional part,
///      so the total energy is exact and nothing pops.
///   2. Draw one point sprite per kept light (vertex pulling, instanced 32-light
///      chunks, indirect draw) onto `lit`, a copy of `resolved` that the
///      temporal resolve writes in its own pass (alpha 0). The point shader adds
///      to the pixel itself (it reads it from tile memory) and keeps the sum under
///      what a 16-bit float holds. Each light is dimmed by the haze between the
///      camera and the light's tile, from the fog's own medium in closed form
///      (Atmosphere.h `atmo_view_transmittance`, once per tile). A light brighter
///      than one 16-bit float pixel can hold (`peakRadiance`) gets a wider
///      footprint, so its energy never depends on where it sits inside a pixel.
///   2b. Diffraction stars (`GlareModel`): the vertex stage of step 2 lists
///      every light whose spikes would be visible at this exposure (longer than
///      `post.starMinimumLength`), and one thin quad per spike line is drawn for
///      each, from the light's exact position and energy. The spikes take
///      their light from the light's core. Being computed per light, a star
///      does not flicker as the light crosses pixel centres, and its spikes
///      are crisp at output resolution.
///   3. The haze aureole: the light each beam scatters forward into a small cone
///      around the light (fog albedo × the fog phase function's share of that
///      cone; the fog owns everything scattered at larger angles), plus the
///      optional artistic `haloStrength`. The points add its luminance into
///      `lit`'s alpha; it is downsampled to quarter size, blurred, and added by
///      OutputPass (`aureoleForOutput`) as it reads the picture.
///   4. `resolved` (and `postColor` when it aliases it) point to `lit` for the
///      rest of the frame. The temporal history keeps the clean `resolved`, so
///      the lights are never fed back into TAA. `DistantLightsPanoramaPass` clears
///      the override early in the next frame, before the temporal resolve.
///      There is no separate pass to combine the layers: one cost about 1 ms of
///      the frame at any render scale.
///   5. The same lights, thinned for a 2048×1024 panorama around the camera
///      (`distantLightsPanorama`), for reflections that leave the screen. It is
///      rebuilt only when the camera has moved more than `panoramaRebuildDistance`,
///      from a fixed position, a sixteenth of the tiles per frame into a back
///      buffer that is copied over the panorama when complete (a camera cut
///      rebuilds it at once).
///
/// Temporal stability: positions are un-jittered and continuous, the footprint
/// never drops below about one output pixel, twinkle is slow (about 0.4–3 Hz)
/// and thinning changes smoothly with distance.
///
/// Inputs:  scene distantLights + distantLightTiles, depth, resolved, `lit` (from the
///          temporal resolve), environment.
/// Outputs: resolved (overridden by `distantLights.lit` for the rest of the
///          frame), the aureole for OutputPass, distantLightsPanorama.
public final class DistantLightsPass: RenderPass {
    public let name = "DistantLights"
    public var isEnabled = true

    /// Size of `distantLightsPanorama` (layout in ForwardPanorama.h).
    public static let panoramaSize = SIMD2<Int>(2048, 1024)
    /// Lights per instanced chunk (`DL_CHUNK` in DistantLights.metal).
    static let chunk = 32
    /// The aureole is drawn at this fraction of the output resolution.
    static let haloScale: Float = 0.25
    /// Blur of the aureole, in its own texels.
    static let haloBlurSigma: Float = 1.5
    /// The panorama is rebuilt over this many frames.
    static let panoramaSlices = 16
    /// Camera movement (m) after which the panorama is rebuilt, and beyond which
    /// (a cut) it is rebuilt in one frame.
    static let panoramaRebuildDistance: Float = 2
    static let panoramaCutDistance: Float = 50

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
        /// Lights that got a diffraction star (may exceed the star capacity; the rest are not drawn).
        public var stars = 0
        /// Lights kept for the mirror planes (summed over planes; most are then hidden by the mirror mask).
        public var mirrorLights = 0
    }
    public private(set) var statistics = Statistics()

    private let reset: ComputeKernel
    private let cull: ComputeKernel
    private let haloBlur: ComputeKernel
    private let viewPipeline: MTLRenderPipelineState
    private let mirrorPipeline: MTLRenderPipelineState
    private let starPipeline: MTLRenderPipelineState
    /// The stars appended by `dl_view_vertex` this frame (`DLStar`, 32 bytes each).
    private let starBuffer: MTLBuffer
    private let haloDownsample: ComputeKernel
    private let panoramaPipeline: MTLRenderPipelineState
    private let copyBase: ComputeKernel
    private let copyBack: ComputeKernel
    private let args: MTLBuffer

    private var tileCapacity = 0
    private var workCapacity = 0
    private var viewTileInfo: MTLBuffer?
    private var panoramaTileInfo: MTLBuffer?
    private var viewWork: MTLBuffer?
    private var panoramaWork: MTLBuffer?
    /// Mirror lists: one row of tile info per mirror plane, and one chunk list for all planes.
    private var mirrorTileInfo: MTLBuffer?
    private var mirrorWork: MTLBuffer?
    private var mirrorWorkCapacity = 0
    /// Per scene light: its visibility averaged over frames (`dl_visibility_history`).
    private var visibilityHistory: MTLBuffer?
    /// This frame's mirror planes (`DLMirrors`), set by `prepare`; count 0 = no mirrored draw.
    private var mirrors = DLMirrors()

    static let haloKey: TextureKey = "distantLights.halo"
    static let haloTempKey: TextureKey = "distantLights.haloTemp"
    static let litKey: TextureKey = "distantLights.lit"
    /// Set (to `lit`) by the temporal resolve in a frame where it wrote `lit` = resolved itself.
    /// Never registered: a per-frame flag that the temporal resolve clears at the start of each frame.
    static let litBaseMarker: TextureKey = "distantLights.litBaseWritten"
    /// Set (to the blurred aureole) in a frame whose aureole OutputPass should add; cleared before
    /// the next frame's temporal resolve. Never registered.
    static let aureoleForOutput: TextureKey = "distantLights.aureoleForOutput"

    /// The texture the temporal resolve should also write its result into (alpha 0), so the lights
    /// can be drawn straight onto it; nil when the lights will not run this frame.
    static func litBaseTarget(_ frame: FrameContext) -> MTLTexture? {
        guard frame.settings.distantLights.enabled, frame.scene.distantLightTiles.count > 0 else { return nil }
        return frame.resources.textureIfPresent(litKey)
    }
    static let panoramaBuildKey: TextureKey = "distantLights.panoramaBuild"

    /// Panorama schedule.
    private struct PanoramaState {
        var valid = false
        var building = false
        var slice = 0
        var buildCamera = SIMD3<Float>(repeating: 0)
        var builtCamera = SIMD3<Float>(repeating: 0)
        var buildKey: [Float] = []
        var builtKey: [Float] = []
    }
    private var pano = PanoramaState()
    /// Whether `resolved` currently points at `distantLights.lit`.
    private var resolvedOverridden = false

    public init(context: RenderContext) throws {
        let file = "DistantLights.metal"
        reset = try ComputeKernel(context, file: file, function: "dl_reset")
        cull = try ComputeKernel(context, file: file, function: "dl_cull_tiles")
        haloBlur = try ComputeKernel(context, file: file, function: "dl_halo_blur")
        // The view, mirror and star fragments add to the pixel themselves (they read it from tile
        // memory and clamp the sum), so their pipelines do not blend.
        func points(_ vertex: String, _ fragment: String, _ blending: BlendMode) throws -> MTLRenderPipelineState {
            try context.shaders.renderPipeline(RenderPipelineDescription(
                file: file, vertex: vertex, fragment: fragment, colorFormats: [.rgba16Float], blending: [blending],
                topology: .point, label: "DistantLights.\(vertex)"))
        }
        viewPipeline = try points("dl_view_vertex", "dl_point_fragment", .opaque)
        mirrorPipeline = try points("dl_mirror_vertex", "dl_point_fragment", .opaque)
        starPipeline = try context.shaders.renderPipeline(RenderPipelineDescription(
            file: file, vertex: "dl_star_vertex", fragment: "dl_star_fragment", colorFormats: [.rgba16Float],
            blending: [.opaque], topology: .triangle, label: "DistantLights.stars"))
        starBuffer = try context.makeBuffer(length: Self.starCapacity * 32, label: "DistantLights.stars",
                                            options: .storageModePrivate)
        haloDownsample = try ComputeKernel(context, file: file, function: "dl_halo_downsample")
        panoramaPipeline = try points("dl_panorama_vertex", "dl_panorama_fragment", .additive)
        copyBase = try ComputeKernel(context, file: file, function: "dl_copy_base")
        copyBack = try ComputeKernel(context, file: file, function: "dl_copy_back")
        // Shared so `statistics` can read a recent frame's counts on the CPU. Layout: DL_ARG_* in DistantLights.metal.
        args = try context.makeBuffer(length: 24 * 4, label: "DistantLights.args", options: .storageModeShared)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        let p = Self.panoramaSize
        try resources.register(.distantLightsPanorama, TextureSpec(.rgba16Float, .fixed(width: p.x, height: p.y)))
        try resources.register(Self.panoramaBuildKey, TextureSpec(.rgba16Float, .fixed(width: p.x, height: p.y)))
        try resources.register(Self.litKey, TextureSpec(.rgba16Float, .output()))
        try resources.register(Self.haloKey, TextureSpec(.rgba16Float, .output(Self.haloScale)))
        try resources.register(Self.haloTempKey, TextureSpec(.rgba16Float, .output(Self.haloScale)))
        pano = PanoramaState()
        panoramaEmpty = false
    }

    private func ensureCapacity(context: RenderContext, tiles: Int, lights: Int) throws {
        // A tile with n kept lights emits ceil(n / chunk) chunks.
        let work = tiles + lights / Self.chunk + 16
        if (visibilityHistory?.length ?? 0) < max(lights, 1) * 4 {
            // Zero never matches a frame stamp, so every light starts without history.
            let b = try context.makeBuffer(length: max(lights, 1) * 4, label: "DistantLights.visibilityHistory",
                                           options: .storageModeShared)
            memset(b.contents(), 0, b.length)
            visibilityHistory = b
        }
        guard tiles > tileCapacity || work > workCapacity else { return }
        tileCapacity = max(tiles, 1)
        workCapacity = work
        viewTileInfo = try context.makeBuffer(length: tileCapacity * 16, label: "DistantLights.viewTileInfo", options: .storageModePrivate)
        panoramaTileInfo = try context.makeBuffer(length: tileCapacity * 16, label: "DistantLights.panoramaTileInfo", options: .storageModePrivate)
        viewWork = try context.makeBuffer(length: workCapacity * 8, label: "DistantLights.viewWork", options: .storageModePrivate)
        panoramaWork = try context.makeBuffer(length: workCapacity * 8, label: "DistantLights.panoramaWork", options: .storageModePrivate)
        // Mirrors list single lights (not chunks): at most every light in every plane, capped at 1 M
        // entries (8 MB). Thinning keeps the real count far below that (about 130 k on the interior view).
        let planes = PlanarMirrors.maxPlanes
        mirrorWorkCapacity = min(max(lights, 1) * planes, 1 << 20)
        mirrorTileInfo = try context.makeBuffer(length: tileCapacity * planes * 16, label: "DistantLights.mirrorTileInfo",
                                                options: .storageModePrivate)
        mirrorWork = try context.makeBuffer(length: mirrorWorkCapacity * 8, label: "DistantLights.mirrorWork",
                                            options: .storageModePrivate)
    }

    /// Frame index whose cull (and panorama, when it is on) is done, by `DistantLightsPanoramaPass` or by `execute`.
    private var preparedFrame = -1
    /// Frame index in which the panorama was made neutral (`DistantLightsPanoramaPass` disabled, or no lights):
    /// the cull still runs in that frame, without the panorama. Kept apart from `preparedFrame`, which once
    /// made `execute` skip the cull and draw last frame's chunk lists.
    private var panoramaNeutralFrame = -1
    /// Frame index whose cull was encoded (`preparedParams` and the chunk lists are this frame's).
    private var culledFrame = -1
    /// `distantLightsPanorama` is known to be empty (cleared, nothing drawn since). Reset on resize, where
    /// the texture may be recreated.
    private var panoramaEmpty = false
    /// Frame index of the last `clearOverride`: something undoes the `resolved` override before the next temporal
    /// resolve (DistantLightsPanoramaPass, enabled or not), so `execute` may override instead of copying back.
    private var overrideClearedFrame = -1
    private var preparedParams = DLParams()

    /// Points `resolved` back at the temporal pass's own texture. Must run before the temporal resolve.
    func clearOverride(frame: FrameContext) {
        overrideClearedFrame = frame.frameIndex
        frame.resources.setExternal(Self.aureoleForOutput, nil)
        guard resolvedOverridden else { return }
        frame.resources.setExternal(.resolved, nil)
        resolvedOverridden = false
    }

    /// What the panorama depends on besides the camera position.
    private static func panoramaKey(frame: FrameContext) -> [Float] {
        let env = frame.sceneModel.environment
        let s = frame.settings.distantLights
        return [env.fog.density, env.fog.heightFalloff, env.fog.baseHeight, env.fog.marineLayerDensity,
                env.fog.marineLayerTop, env.fog.marineLayerFade, env.atmosphere.mieScale, s.maxDistance,
                s.nearFadeStart, s.nearFadeEnd, Float(frame.scene.distantLightCount), Float(frame.scene.uploadID & 0xFF_FFFF)]
    }

    /// Step 1 and 5: cull the tiles and draw (a slice of) the panorama. `DistantLightsPanoramaPass` calls this
    /// early in the frame so reflections can read `distantLightsPanorama`; `execute` calls it itself when nothing did.
    func prepare(frame: FrameContext) throws {
        guard preparedFrame != frame.frameIndex else { return }
        preparedFrame = frame.frameIndex
        let scene = frame.scene
        let settings = frame.settings.distantLights
        let tiles = scene.distantLightTiles.count
        guard settings.enabled, tiles > 0 else { return try neutralPanorama(frame: frame) }
        // No panorama this frame when it was made neutral already (its pass is disabled) or is switched off.
        let panoramaOn = settings.panorama && panoramaNeutralFrame != frame.frameIndex
        try ensureCapacity(context: frame.context, tiles: tiles, lights: scene.distantLightCount)
        guard let viewTileInfo, let panoramaTileInfo, let viewWork, let panoramaWork,
              let mirrorTileInfo, let mirrorWork else { return }
        let words = args.contents().bindMemory(to: UInt32.self, capacity: 24)
        statistics = Statistics(viewLights: Int(words[8]), panoramaLights: Int(words[9]),
                                viewLightSlots: Int(words[1]) * Self.chunk, panoramaLightSlots: Int(words[5]) * Self.chunk,
                                tiles: tiles, sceneLights: scene.distantLightCount, stars: Int(words[13]),
                                mirrorLights: Int(words[10]))
        // Mirror planes: only when ForwardReflectionsPass writes the mirror mask this frame.
        mirrors = ForwardReflectionsPass.hasMirrorMask(frame) && frame.resources.textureIfPresent(.mirrorMask) != nil
            && tiles < (1 << 24)
            ? Self.makeMirrors(frame.visibility.planarMirrors, camera: frame.camera.position,
                               viewProjection: frame.uniforms.viewProjNoJitter, density: frame.settings.distantLights.mirrorDensity)
            : DLMirrors()

        // Panorama schedule: nothing, the whole panorama now, or the next slice of a rebuild.
        enum PanoramaWork { case none, full, slice(Int) }
        var work = PanoramaWork.none
        if panoramaOn {
            let camera = frame.camera.position
            let key = Self.panoramaKey(frame: frame)
            let moved = simd_distance(camera, pano.builtCamera)
            if !pano.valid || moved > Self.panoramaCutDistance || frame.historyInvalid || key != pano.builtKey {
                work = .full
                pano.building = false
                pano.buildCamera = camera
                pano.buildKey = key
            } else if pano.building {
                work = .slice(pano.slice)
            } else if moved > Self.panoramaRebuildDistance {
                pano.building = true
                pano.slice = 0
                pano.buildCamera = camera
                pano.buildKey = key
                work = .slice(0)
            }
        }

        let r = frame.resources
        let halo = r.texture(Self.haloKey)
        var p = Self.makeParams(frame: frame, settings: settings, tileCount: tiles, workCapacity: workCapacity,
                                halo: SIMD2(halo.width, halo.height))
        p.counts.w = UInt32(mirrorWorkCapacity)
        p.panoCamera = SIMD4(pano.buildCamera, 0)
        switch work {
        case .none: p.panorama.w = 0
        case .full: p.panoSlice = SIMD4(0, 1, 0, 0)
        case .slice(let s): p.panoSlice = SIMD4(UInt32(s), UInt32(Self.panoramaSlices), 0, 0)
        }
        preparedParams = p

        // 1. Cull tiles, build the chunk lists and the indirect draw arguments.
        let enc = try frame.makeComputeEncoder("cull")
        frame.bindCommon(enc)
        enc.setValue(p, index: NFBufferIndex.pass)
        enc.setBuffer(args, offset: 0, index: NFBufferIndex.pass + 1)
        reset.encode(enc, width: 1)
        enc.setBuffer(viewWork, offset: 0, index: NFBufferIndex.pass + 2)
        enc.setBuffer(viewTileInfo, offset: 0, index: NFBufferIndex.pass + 3)
        enc.setBuffer(panoramaWork, offset: 0, index: NFBufferIndex.pass + 4)
        enc.setBuffer(panoramaTileInfo, offset: 0, index: NFBufferIndex.pass + 5)
        enc.setValue(AtmosphereModel.params(frame: frame), index: NFBufferIndex.pass + 6)
        enc.setValue(mirrors, index: NFBufferIndex.pass + 7)
        enc.setBuffer(mirrorWork, offset: 0, index: NFBufferIndex.pass + 8)
        enc.setBuffer(mirrorTileInfo, offset: 0, index: NFBufferIndex.pass + 9)
        cull.encode(enc, width: tiles)
        enc.endEncoding()
        culledFrame = frame.frameIndex

        // 5. Panorama for reflections.
        guard panoramaOn else { return try neutralPanorama(frame: frame) }
        switch work {
        case .none:
            break
        case .full:
            panoramaEmpty = false
            try drawPoints(frame, pipeline: panoramaPipeline, target: r.texture(.distantLightsPanorama), load: .clear, params: p,
                           work: panoramaWork, tileInfo: panoramaTileInfo, argsOffset: 4 * 4, label: "panorama")
            pano.valid = true
            pano.builtCamera = pano.buildCamera
            pano.builtKey = pano.buildKey
        case .slice(let s):
            let build = r.texture(Self.panoramaBuildKey)
            try drawPoints(frame, pipeline: panoramaPipeline, target: build, load: s == 0 ? .clear : .load, params: p,
                           work: panoramaWork, tileInfo: panoramaTileInfo, argsOffset: 4 * 4, label: "panoramaSlice")
            pano.slice = s + 1
            if pano.slice >= Self.panoramaSlices {
                let blit = try frame.makeBlitEncoder("panoramaSwap")
                blit.copy(from: build, to: r.texture(.distantLightsPanorama))
                panoramaEmpty = false
                blit.endEncoding()
                pano.building = false
                pano.builtCamera = pano.buildCamera
                pano.builtKey = pano.buildKey
            }
        }
    }

    public func execute(frame: FrameContext) throws {
        let settings = frame.settings.distantLights
        guard settings.enabled, frame.scene.distantLightTiles.count > 0 else { return try writeNeutral(frame: frame) }
        try prepare(frame: frame)
        // Draw only from this frame's cull: it also reset the indirect arguments (dl_reset), so the star
        // count that dl_view_vertex appends to cannot carry over from an earlier frame.
        guard culledFrame == frame.frameIndex, let viewTileInfo, let viewWork else { return }
        let r = frame.resources
        let halo = r.texture(Self.haloKey), haloTemp = r.texture(Self.haloTempKey)
        var p = preparedParams
        // The front-most glass (fw.front, fw.frontDepth) and the mirror mask are read only when
        // ForwardReflectionsPass wrote them this frame; otherwise they hold an older frame's surfaces
        // (drawn with another jitter) and the lights would flicker. `prepare` may have run before that pass.
        let glassValid = ForwardReflectionsPass.ranThisFrame(frame)
            && r.textureIfPresent(ForwardReflectionsPass.frontKey) != nil
            && r.textureIfPresent(ForwardReflectionsPass.frontDepthKey) != nil
        p.counts.z = glassValid ? 1 : 0
        let mirrorsValid = mirrors.count.x > 0 && ForwardReflectionsPass.wroteMirrorMask(frame)
            && r.textureIfPresent(.mirrorMask) != nil
        // The cloud layer in front of the lights (CloudPass ran earlier in the frame; neutral when idle).
        let cloudsValid = CloudPass.isActive(frame) && r.textureIfPresent(.cloudLayer) != nil
            && r.textureIfPresent(.cloudLayerDepth) != nil
        p.panoSlice.z = cloudsValid ? UInt32(CloudPass.traceScale(frame.settings)) : 0

        // 2. Points onto `lit`, a copy of resolved (rgb = radiance added, a = aureole luminance, starting
        //    at 0). The temporal resolve normally wrote that copy in its own pass; otherwise copy it here.
        //    The vertex stage also lists the lights bright enough for a diffraction star, which are drawn
        //    in step 4. The lights seen in flat glass are drawn in the same render pass.
        let resolved = r.texture(.resolved)
        let lit = r.texture(Self.litKey)
        if r.textureIfPresent(Self.litBaseMarker) !== lit {
            try copyBase.dispatch(frame, width: lit.width, height: lit.height, label: "litBase") { e in
                e.setTextures([resolved, lit], startingAt: 0)
            }
        }
        r.setExternal(Self.litBaseMarker, nil)
        var draws = [PointDraw(pipeline: viewPipeline, work: viewWork, tileInfo: viewTileInfo, argsOffset: 0)]
        if mirrorsValid, let mirrorWork, let mirrorTileInfo {
            draws.append(PointDraw(pipeline: mirrorPipeline, work: mirrorWork, tileInfo: mirrorTileInfo, argsOffset: 16 * 4))
        }
        try drawPoints(frame, draws: draws, target: lit, load: .load, params: p, label: "view")

        // 3. Aureole: the light the haze scatters forward around each light, downsampled and blurred.
        let aureole = p.misc.w + p.halo.w > 0
        if aureole {
            try haloDownsample.dispatch(frame, width: halo.width, height: halo.height, label: "haloDownsample") { e in
                e.setTextures([lit, halo, resolved], startingAt: 0)
            }
            for (axis, src, dst) in [(SIMD2<UInt32>(1, 0), halo, haloTemp), (SIMD2<UInt32>(0, 1), haloTemp, halo)] {
                try haloBlur.dispatch(frame, width: halo.width, height: halo.height, label: "haloBlur") { e in
                    e.setValue(p, index: NFBufferIndex.pass)
                    e.setValue(axis, index: NFBufferIndex.pass + 1)
                    e.setTextures([src, dst], startingAt: 0)
                }
            }
        }

        // 4. Diffraction stars, onto lit. Downstream passes read lit as `resolved`. OutputPass adds the
        //    blurred aureole as it reads the picture: a full-size pass of its own here cost 0.75 ms.
        if p.star.w > 0 {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = lit
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            let enc = try frame.makeRenderEncoder(rp, "stars")
            enc.setRenderPipelineState(starPipeline)
            frame.bindCommon(enc)
            enc.setVertexValue(p, index: NFBufferIndex.pass)
            enc.setVertexBuffer(starBuffer, offset: 0, index: NFBufferIndex.pass + 1)
            enc.drawPrimitives(type: .triangle, indirectBuffer: args, indirectBufferOffset: 12 * 4)
            enc.endEncoding()
        }
        r.setExternal(Self.aureoleForOutput, aureole ? halo : nil)
        if overrideClearedFrame == frame.frameIndex {
            let postAliasesResolved = r.textureIfPresent(.postColor) === resolved
            r.setExternal(.resolved, lit)
            if postAliasesResolved { r.setExternal(.postColor, lit) }
            resolvedOverridden = true
        } else {
            // No DistantLightsPanoramaPass in the pass list (enabled or not) to undo an override before
            // the next temporal resolve: copy the lit image into `resolved` (the lights then also enter
            // the TAA history, which the default pass list avoids). Colour only: resolved's alpha is
            // the history's sample weight, lit's is the aureole.
            try copyBack.dispatch(frame, width: lit.width, height: lit.height, label: "litCopy") { e in
                e.setTextures([lit, resolved], startingAt: 0)
            }
        }
    }

    /// One indirect point draw: its pipeline, chunk list, tile info, and where its arguments are in `args`.
    private struct PointDraw {
        var pipeline: MTLRenderPipelineState
        var work: MTLBuffer
        var tileInfo: MTLBuffer
        var argsOffset: Int
    }

    private func drawPoints(_ frame: FrameContext, pipeline: MTLRenderPipelineState, target: MTLTexture, load: MTLLoadAction,
                            params: DLParams, work: MTLBuffer, tileInfo: MTLBuffer, argsOffset: Int, label: String) throws {
        try drawPoints(frame, draws: [PointDraw(pipeline: pipeline, work: work, tileInfo: tileInfo, argsOffset: argsOffset)],
                       target: target, load: load, params: params, label: label)
    }

    /// Several point draws into `target`, in one render pass.
    private func drawPoints(_ frame: FrameContext, draws: [PointDraw], target: MTLTexture, load: MTLLoadAction,
                            params: DLParams, label: String) throws {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = target
        rp.colorAttachments[0].loadAction = load
        rp.colorAttachments[0].storeAction = .store
        rp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        let enc = try frame.makeRenderEncoder(rp, label)
        frame.bindCommon(enc)
        enc.setVertexValue(params, index: NFBufferIndex.pass)
        let r = frame.resources
        enc.setVertexTexture(r.texture(.depth), index: 0)
        // The front-most glass at each pixel (ForwardReflections' pre-pass): lights behind a pane
        // are dimmed by it. Only read when that pass ran this frame (counts.z, set in makeParams).
        if let front = r.textureIfPresent(ForwardReflectionsPass.frontKey),
           let frontDepth = r.textureIfPresent(ForwardReflectionsPass.frontDepthKey) {
            enc.setVertexTextures([front, frontDepth], range: 4..<6)
        }
        for draw in draws {
            enc.setRenderPipelineState(draw.pipeline)
            enc.setVertexBuffer(draw.work, offset: 0, index: NFBufferIndex.pass + 1)
            enc.setVertexBuffer(draw.tileInfo, offset: 0, index: NFBufferIndex.pass + 2)
            if draw.pipeline === viewPipeline || draw.pipeline === mirrorPipeline {
                enc.setVertexBuffer(args, offset: 0, index: NFBufferIndex.pass + 3)
                enc.setVertexBuffer(starBuffer, offset: 0, index: NFBufferIndex.pass + 4)
                enc.setVertexBuffer(r.buffer(.exposure), offset: 0, index: NFBufferIndex.pass + 5)
            }
            if draw.pipeline === viewPipeline {
                enc.setVertexBuffer(visibilityHistory, offset: 0, index: NFBufferIndex.pass + 6)
                // Read only when panoSlice.z != 0 (set in execute).
                if let cloud = r.textureIfPresent(.cloudLayer), let cloudDepth = r.textureIfPresent(.cloudLayerDepth) {
                    enc.setVertexTextures([cloud, cloudDepth], range: 7..<9)
                }
            }
            if draw.pipeline === mirrorPipeline, let mask = r.textureIfPresent(.mirrorMask) {
                enc.setVertexValue(mirrors, index: NFBufferIndex.pass + 6)
                enc.setVertexTexture(mask, index: 6)
            }
            enc.drawPrimitives(type: .point, indirectBuffer: args, indirectBufferOffset: draw.argsOffset)
        }
        enc.endEncoding()
    }

    /// No lights this frame: no aureole, and an empty panorama.
    public func writeNeutral(frame: FrameContext) throws {
        frame.resources.setExternal(Self.aureoleForOutput, nil)
        try neutralPanorama(frame: frame)
    }

    /// No panorama this frame (lights off, panorama off, or `DistantLightsPanoramaPass` disabled): empty, and
    /// rebuilt from scratch when it comes back. Does not touch the cull: with only the panorama pass
    /// disabled, `execute` still culls and draws the lights.
    func neutralPanorama(frame: FrameContext) throws {
        guard panoramaNeutralFrame != frame.frameIndex else { return }
        panoramaNeutralFrame = frame.frameIndex
        pano = PanoramaState()
        try clearPanorama(frame: frame)
    }

    /// Clears the panorama (2048×1024 rgba16Float), once: it then stays empty until a panorama is drawn into
    /// it again, so a frame without lights or panorama encodes nothing.
    private func clearPanorama(frame: FrameContext) throws {
        guard !panoramaEmpty else { return }
        panoramaEmpty = true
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
        // Sprites are drawn at output resolution: footprints, thinning and solid angles are per output pixel.
        let pixelAngle = DistantLightMath.pixelAngle(tanHalfFovY: u.tanHalfFovY, renderHeight: Float(frame.outputSize.y))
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
        // The aureole cone: twice the blur radius of the halo, in output pixels, as an angle.
        let cone = 2 * haloBlurSigma / haloScale * pixelAngle
        let fog = frame.sceneModel.environment.fog
        let aureole = settings.aureole * DistantLightMath.aureoleFraction(
            g: fog.anisotropy, sharpG: AtmosphereModel.fogSharpLobeG, sharpWeight: AtmosphereModel.fogSharpLobeWeight,
            albedo: simd_reduce_add(fog.albedo) / 3, cone: cone)
        p.halo = SIMD4(Float(halo.x), Float(halo.y), haloBlurSigma, aureole)
        // z (glass in front of the lights) is set by `execute`, after ForwardReflectionsPass has run.
        p.counts = SIMD4(UInt32(tileCount), UInt32(workCapacity), 0, 0)

        // Diffraction stars (GlareModel): spike strength from the aperture and the f-number.
        let post = frame.settings.post
        let optics = GlareModel.optics(frame: frame)
        let spikes = GlareModel.spikeCount(blades: optics.blades)
        let k = GlareModel.spikeCoefficient(optics, intensity: post.starIntensity)
        let starsOn = post.lens && spikes > 0 && k.y > 0 && post.starMinimumLength > 0
        p.star = SIMD4(k.y, Float(spikes / 2), optics.rotationDegrees * .pi / 180,
                       starsOn ? max(post.starMinimumLength, 1) : 0)
        p.starColor = SIMD4(k / max(k.y, 1e-12), max(post.starLength * Float(frame.outputSize.x), 8))
        p.starLimits = SIMD4(starFadeRadiance, Float(starCapacity), Float(spikes), peakRadiance)
        return p
    }

    /// The mirror planes in the layout of `DLMirrors`: for each plane, the camera mirrored across it and the
    /// culling planes of the lights it can show (the frustum of the plane's screen rectangle carried across the
    /// mirror, then the mirror plane itself: only lights on the camera's side are reflected).
    static func makeMirrors(_ selections: [PlanarMirrors.Selection], camera: SIMD3<Float>,
                            viewProjection: simd_float4x4, density: Float = 0.25) -> DLMirrors {
        var out = DLMirrors()
        let chosen = selections.prefix(PlanarMirrors.maxPlanes)
        out.count = SIMD4(UInt32(chosen.count), max(density, 0).bitPattern, 0, 0)
        withUnsafeMutableBytes(of: &out.mirrors) { raw in
            let mirrors = raw.bindMemory(to: DLMirror.self)
            for (i, s) in chosen.enumerated() {
                var m = DLMirror()
                m.plane = s.plane
                // w: the plane's slot (1...4), what the mirror mask stores (MirrorMask.metal).
                m.camera = SIMD4(PlanarMirrors.reflect(camera, across: s.plane), Float(i + 1))
                let sub = PlanarMirrors.frustumPlanes(viewProjection: viewProjection, ndcRect: s.ndcRect)
                    .map { PlanarMirrors.reflectPlane($0, across: s.plane) }
                m.frustum0 = sub[0]; m.frustum1 = sub[1]; m.frustum2 = sub[2]; m.frustum3 = sub[3]; m.frustum4 = sub[4]
                m.frustum5 = s.plane
                mirrors[i] = m
            }
        }
        return out
    }

    /// Radiance after exposure at which a spike has faded out of sight (the star's drawn length).
    static let starFadeRadiance: Float = 0.012
    /// Most stars drawn in one frame.
    static let starCapacity = 32768
    /// Peak radiance (nits) of one light in one pixel; brighter lights get a wider footprint.
    static let peakRadiance: Float = 30000
}

/// Runs the cull and the panorama of a `DistantLightsPass` early in the frame (before DiffuseGIPass and
/// ReflectionPass), so `distantLightsPanorama` is current when reflections read it, and undoes the previous
/// frame's `resolved` override before the temporal resolve. The sprites themselves are drawn later by the
/// `DistantLightsPass`, after the temporal resolve.
public final class DistantLightsPanoramaPass: RenderPass {
    public let name = "DistantLightsPanorama"
    public var isEnabled = true
    public let lights: DistantLightsPass

    public init(lights: DistantLightsPass) { self.lights = lights }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        lights.clearOverride(frame: frame)
        guard lights.isEnabled else { return try lights.writeNeutral(frame: frame) }
        guard frame.settings.distantLights.enabled, frame.scene.distantLightTiles.count > 0 else {
            return try lights.writeNeutral(frame: frame)
        }
        try lights.prepare(frame: frame)
    }

    /// Disabled: no panorama this frame. The lights themselves still run (DistantLightsPass culls them
    /// when it executes); the override is still undone here, before the temporal resolve.
    public func writeNeutral(frame: FrameContext) throws {
        lights.clearOverride(frame: frame)
        try lights.neutralPanorama(frame: frame)
    }
}

/// Parameters of DistantLights.metal (`DLParams`). Every member is a 16-byte vector, so the
/// layout matches the Metal struct exactly (19 × 16 = 304 bytes).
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
    var panoCamera = SIMD4<Float>()
    var panoSlice = SIMD4<UInt32>()
    var star = SIMD4<Float>()
    var starColor = SIMD4<Float>()
    var starLimits = SIMD4<Float>()
}

/// `DLMirror` in DistantLights.metal (128 bytes).
struct DLMirror {
    var plane = SIMD4<Float>()
    var camera = SIMD4<Float>()
    var frustum0 = SIMD4<Float>(), frustum1 = SIMD4<Float>(), frustum2 = SIMD4<Float>()
    var frustum3 = SIMD4<Float>(), frustum4 = SIMD4<Float>(), frustum5 = SIMD4<Float>()
}

/// `DLMirrors` in DistantLights.metal (16 + 4 × 128 = 528 bytes).
struct DLMirrors {
    var count = SIMD4<UInt32>()
    var mirrors = (DLMirror(), DLMirror(), DLMirror(), DLMirror())
}

/// The energy and thinning maths of DistantLights.metal, on the CPU (for tests and tools).
enum DistantLightMath {
    /// Full width at half maximum of a Gaussian divided by its sigma: 2·sqrt(2·ln 2).
    static let fwhmPerSigma: Float = 2.354_82

    /// Share of the light a beam's haze scatters forward into a cone of half-angle `cone` (radians) around
    /// the light, per unit of light removed by the haze: albedo × the fog phase function's cumulative share of
    /// that cone. The fog phase is the user's Henyey-Greenstein lobe `g` mixed with a sharp lobe (`sharpG`,
    /// weight `sharpWeight`), as in Atmosphere.h `atmo_fog_phase`.
    static func aureoleFraction(g: Float, sharpG: Float, sharpWeight: Float, albedo: Float, cone: Float) -> Float {
        func share(_ g: Float) -> Float {
            let g = simd_clamp(g, -0.99, 0.99)
            if abs(g) < 1e-4 { return (1 - cos(cone)) * 0.5 }
            let a = 1 / (1 - g)
            let b = 1 / (1 + g * g - 2 * g * cos(cone)).squareRoot()
            return (1 - g * g) / (2 * g) * (a - b)
        }
        let s = (1 - sharpWeight) * share(g) + sharpWeight * share(sharpG)
        return max(albedo, 0) * simd_clamp(s, 0, 1)
    }

    /// Radians covered by one render pixel at the image centre.
    static func pixelAngle(tanHalfFovY: Float, renderHeight: Float) -> Float {
        2 * tanHalfFovY / renderHeight
    }

    /// Solid angle (sr) of the render pixel whose centre is at NDC `ndc`: pitch² · cos³θ.
    static func pixelSolidAngle(ndc: SIMD2<Float>, tanHalfFovY: Float, aspect: Float, renderHeight: Float) -> Float {
        let pitch = 2 * tanHalfFovY / renderHeight
        let t = ndc * SIMD2(tanHalfFovY * aspect, tanHalfFovY)
        let c = 1 / (1 + simd_dot(t, t)).squareRoot()
        return pitch * pitch * c * c * c
    }

    /// Illuminance (lux) that a light of `intensity` cd delivers at `distance` m through transmittance `t`.
    static func illuminance(intensity: Float, distance: Float, transmittance: Float = 1) -> Float {
        intensity * transmittance / max(distance * distance, 1e-6)
    }

    /// Weights a light centred at pixel position `centre` deposits into each pixel of its point sprite
    /// (mirror of `dl_finish` / `dl_point_fragment` for the view and `dl_panorama_vertex` /
    /// `dl_panorama_fragment` for the panorama): the Gaussian integrated over each pixel's square, on a
    /// point square of ceil(6 sigma + 1) pixels. They sum to 1 (less the 0.5 % beyond 3 sigma) for any
    /// sub-pixel position and width.
    static func footprintWeights(centre: SIMD2<Float>, sigma: Float) -> [(pixel: SIMD2<Int>, weight: Float)] {
        let size = (6 * sigma + 1).rounded(.up)
        let half = size * 0.5
        let s = 1 / (Float(2).squareRoot() * sigma)
        var out: [(SIMD2<Int>, Float)] = []
        let x0 = Int((centre.x - half).rounded(.down)), x1 = Int((centre.x + half).rounded(.up))
        let y0 = Int((centre.y - half).rounded(.down)), y1 = Int((centre.y + half).rounded(.up))
        for y in y0...y1 {
            for x in x0...x1 {
                let p = SIMD2(Float(x) + 0.5, Float(y) + 0.5)
                // Pixel centres strictly inside the point square are rasterised.
                guard abs(p.x - centre.x) < half, abs(p.y - centre.y) < half else { continue }
                let e0 = (SIMD2(Float(x), Float(y)) - centre) * s, e1 = e0 + s
                let share = 0.5 * (SIMD2(erf(e1.x), erf(e1.y)) - SIMD2(erf(e0.x), erf(e0.y)))
                out.append((SIMD2(x, y), share.x * share.y))
            }
        }
        return out
    }

    /// How many of a tile's `count` lights to draw so that at most `maxPerUnit` land in each unit of
    /// solid angle `unitSolidAngle`, blended in between `startDistance` and `fullDistance`
    /// (mirror of `dl_tile_keep`). Draw floor(k) lights fully and one with weight frac(k), each × count/k.
    static func tileKeep(count: Int, boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>, camera: SIMD3<Float>,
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
    static func drawnWeight(index: Int, count: Int, keep: Float) -> Float {
        let drawn = Int(keep.rounded(.up))
        guard index < drawn else { return 0 }
        let boost = Float(count) / keep
        return index + 1 == drawn ? boost * (keep - Float(drawn - 1)) : boost
    }

    /// Whether a tile's bounds intersect the view frustum and lie within the drawn distance range
    /// (mirror of `dl_cull_tiles`).
    static func tileVisible(boundsMin: SIMD3<Float>, boundsMax: SIMD3<Float>, frustum: Frustum,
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
