import Foundation
import Metal
import QuartzCore
import simd

/// Runs the frame: uploads the scene, updates per-frame uniforms, executes the
/// ordered pass list from docs/ARCHITECTURE.md and presents.
///
/// ```swift
/// let context = try RenderContext()
/// let renderer = try Renderer(context: context, settings: .high)
/// try renderer.render(scene: scene, camera: camera, to: drawable)
/// ```
public final class Renderer {
    public let context: RenderContext
    public var settings: RenderSettings
    /// Developer switches (all off by default). See `RenderDiagnostics`.
    public var diagnostics: RenderDiagnostics
    public var debugView: DebugView = .final
    public let resources: FrameResources
    /// GPU time per pass and per frame.
    public let timings = GPUTimings()
    /// GPU time per encoder, filled while `diagnostics.encoderTiming` is on.
    public let encoderTimings = EncoderTimings()
    private var profiler: EncoderProfiler?
    /// Present while `settings.dynamicResolution.enabled`.
    private var dynamicResolution: DynamicResolutionController?
    /// GPU times of completed frames (ms, render scale), handed over from
    /// Metal's completion threads to the next `render` call.
    private let frameTimeInbox = FrameTimeInbox()
    /// Passes in execution order.
    public private(set) var passes: [RenderPass]
    public private(set) var frameIndex = 0
    /// When set, `time` advances by this many seconds per frame instead of
    /// following the wall clock (deterministic headless renders).
    public var fixedTimeStep: Double?

    private let allocator: FrameAllocator
    private let inFlight = DispatchSemaphore(value: NFConstants.framesInFlight)
    private var sceneGPU: SceneGPU?
    private weak var uploadedScene: Scene?
    private var frameSettings: RenderSettings
    private var appliedSettings: RenderSettings?
    private var appliedDiagnostics: RenderDiagnostics?
    private var historyResetRequested = true
    private var previous: PreviousFrame?
    private let startTime = CACurrentMediaTime()
    private var lastTime: Double = 0

    private struct PreviousFrame {
        var view: simd_float4x4
        var viewProj: simd_float4x4
        var viewProjNoJitter: simd_float4x4
        var cameraPosition: SIMD3<Float>
        var jitter: SIMD2<Float>
    }

    /// The contract's pass order (docs/ARCHITECTURE.md), plus the ray-traced
    /// debug view after the depth pyramid. Data flow that fixes the order:
    /// the sky LUTs and the distant-light panorama are built before GI and
    /// reflections, which sample them on a miss; the fog composite applies the
    /// clouds and fogs every pixel; water then glass are each
    /// fogged at its own depth over everything behind it; the distant lights
    /// are drawn after the temporal resolve, at output resolution, dimmed by
    /// the fog's own transmittance (so they stay sharp single pixels).
    public static func makeDefaultPasses(context: RenderContext) throws -> [RenderPass] {
        let distantLights = try DistantLightsPass(context: context)
        return [
            try SceneUpdatePass(context: context),
            try ShadowPass(context: context),
            try GBufferPass(context: context),
            try DepthPyramidPass(context: context),
            try DebugRayTracePass(context: context),
            try LightClusterPass(context: context),
            try DeferredLightingPass(context: context),
            try SkyPass(context: context),
            try CloudPass(context: context),
            DistantLightsPanoramaPass(lights: distantLights),
            try DiffuseGIPass(context: context),
            try ReflectionPass(context: context),
            try LightingCompositePass(context: context),
            try SkinPass(context: context),
            try VolumetricFogPass(context: context),
            try ForwardReflectionsPass(context: context),
            try WaterPass(context: context),
            try TransparentPass(context: context),
            try TemporalResolvePass(context: context),
            distantLights,
            try ExposurePass(context: context),
            try DepthOfFieldPass(context: context),
            try BloomPass(context: context),
            try LensPass(context: context),
            try OutputPass(context: context),
        ]
    }

    /// - Parameters:
    ///   - diagnostics: developer switches; the default changes nothing.
    ///   - passes: replaces the default pass list (for experiments and tests).
    public init(context: RenderContext, settings: RenderSettings = .high, diagnostics: RenderDiagnostics = RenderDiagnostics(),
                passes: [RenderPass]? = nil) throws {
        self.context = context
        self.settings = settings
        let sanitized = settings.sanitized()
        self.frameSettings = sanitized
        self.diagnostics = diagnostics
        resources = FrameResources(context: context, settings: sanitized)
        allocator = try FrameAllocator(device: context.device)
        self.passes = try passes ?? Self.makeDefaultPasses(context: context)
        try resources.registerStandardBuffers()
    }

    /// The first pass of the given type.
    public func pass<T: RenderPass>(_ type: T.Type) -> T? {
        passes.first { $0 is T } as? T
    }

    /// Discards temporal history next frame (camera cut).
    public func resetHistory() { historyResetRequested = true }

    /// Render scale of the last frame (render width / output width).
    public var currentRenderScale: Float {
        Float(resources.renderSize.x) / Float(max(1, resources.outputSize.x))
    }

    /// The render scale dynamic resolution has chosen (nil when it is off).
    public var dynamicRenderScale: Float? { dynamicResolution?.scale }

    /// The dynamic resolution controller (tests; nil until the first frame with it on).
    var dynamicResolutionController: DynamicResolutionController? { dynamicResolution }

    /// Starts dynamic resolution again from its largest scale.
    public func resetDynamicResolution() {
        dynamicResolution?.reset()
        frameTimeInbox.drain()
    }

    /// The render scale for the next frame: dynamic resolution's choice when
    /// it is on (and the mode upscales), otherwise `upscaling.effectiveRenderScale`.
    private func updateRenderScale() -> Float {
        let dyn = frameSettings.dynamicResolution
        guard dyn.enabled, frameSettings.upscaling.mode != .native else {
            dynamicResolution = nil
            frameTimeInbox.drain()
            return frameSettings.upscaling.effectiveRenderScale
        }
        if let controller = dynamicResolution {
            if controller.settings != dyn { controller.configure(dyn) }
        } else {
            dynamicResolution = DynamicResolutionController(settings: dyn)
        }
        let controller = dynamicResolution!
        for (ms, scale) in frameTimeInbox.drain() { controller.addSample(gpuMilliseconds: ms, scale: scale) }
        return controller.scale
    }

    /// Expands the sequence to maintain sub-pixel coverage when upscaling.
    static func jitterLength(base: Int, renderScale: Float) -> Int {
        let base = max(1, base)
        // A length of 1 asks for the same jitter every frame (tests that compare frames).
        if base == 1 { return 1 }
        guard renderScale.isFinite, renderScale > 0 else { return min(64, base) }
        if renderScale >= 1 { return base }
        let length = (Float(base) / (renderScale * renderScale)).rounded(.up)
        return Int(min(64, max(1, length)))
    }

    static func renderSize(output: SIMD2<Int>, scale s: Float) -> SIMD2<Int> {
        SIMD2(max(1, Int((Float(output.x) * s).rounded())), max(1, Int((Float(output.y) * s).rounded())))
    }

    /// Internal render size for an output size under `settings`.
    /// (Dynamic resolution, when on, picks the scale per frame instead.)
    public static func renderSize(output: SIMD2<Int>, settings: RenderSettings) -> SIMD2<Int> {
        renderSize(output: output, scale: settings.upscaling.effectiveRenderScale)
    }

    /// Uploads `scene` if it is new or structurally changed. Called by `render`;
    /// call it yourself to front-load the upload.
    @discardableResult
    public func prepare(scene: Scene) throws -> SceneGPU {
        if let gpu = sceneGPU, uploadedScene === scene, gpu.revision == scene.revision,
           gpu.rayTracingExcludedPrefixes == diagnostics.rayTracingExcludedPrefixes { return gpu }
        waitUntilIdle()
        sceneGPU = nil
        let gpu = try SceneGPU(context: context, scene: scene, diagnostics: diagnostics)
        sceneGPU = gpu
        uploadedScene = scene
        historyResetRequested = true
        return gpu
    }

    /// Blocks until every frame in flight has completed.
    public func waitUntilIdle() {
        for _ in 0..<NFConstants.framesInFlight { inFlight.wait() }
        for _ in 0..<NFConstants.framesInFlight { inFlight.signal() }
    }

    /// Renders into a drawable and presents it.
    public func render(scene: Scene, camera: Camera, to drawable: CAMetalDrawable) throws {
        try encodeFrame(scene: scene, camera: camera, target: drawable.texture, drawable: drawable, completion: nil)
    }

    /// Renders into an off-screen texture (`.renderTarget` usage, colour format
    /// such as `.rgba8Unorm_srgb` or `.bgra8Unorm_srgb`). `completion` runs when
    /// the GPU has finished the frame, on a Metal completion thread, after the
    /// renderer has released the frame's in-flight slot (so it may call
    /// `waitUntilIdle`). If `render` throws, `completion` is not called; the
    /// renderer stays usable and the next frame starts without history.
    public func render(scene: Scene, camera: Camera, to texture: MTLTexture,
                       completion: (@Sendable (MTLCommandBuffer) -> Void)? = nil) throws {
        try encodeFrame(scene: scene, camera: camera, target: texture, drawable: nil, completion: completion)
    }

    // MARK: - Frame

    /// Size render-size textures are allocated at: with dynamic resolution,
    /// the render size at the top of its ladder, so a scale step never
    /// reallocates; otherwise the render size itself.
    private func renderCapacity(output: SIMD2<Int>, render: SIMD2<Int>) -> SIMD2<Int> {
        guard let controller = dynamicResolution, let top = controller.levels.first else { return render }
        let c = Self.renderSize(output: output, scale: top)
        return SIMD2(max(c.x, render.x), max(c.y, render.y))
    }

    /// Resizes and re-applies settings when needed. Returns true when the
    /// temporal history must be discarded: the output size or the allocated
    /// render size changed, or the render size changed for any reason other
    /// than dynamic resolution. A dynamic-resolution step only moves the
    /// valid region inside the allocated textures: nothing is recreated, no
    /// pass is resized, the GPU is not waited for, and every history stays
    /// (passes reproject from last frame's region, `prevRenderSize`).
    private func applySizesAndSettings(output: SIMD2<Int>, scale: Float) throws -> Bool {
        let render = Self.renderSize(output: output, scale: scale)
        let capacity = renderCapacity(output: output, render: render)
        let renderChanged = render != resources.renderSize
        let capacityChanged = capacity != resources.renderCapacity
        let outputChanged = output != resources.outputSize
        let settingsChanged = appliedSettings != frameSettings || appliedDiagnostics != diagnostics
        guard capacityChanged || outputChanged || settingsChanged else {
            if renderChanged { try resources.setSizes(render: render, capacity: capacity, output: output) }
            return false
        }
        // Resizing replaces textures and residency sets that frames still on
        // the GPU may read (some only through argument buffers, which do not
        // keep them alive). Let those frames finish first.
        waitUntilIdle()
        resources.settings = frameSettings
        resources.diagnostics = diagnostics
        try resources.setSizes(render: render, capacity: capacity, output: output)
        try resources.registerStandardTextures()
        for pass in passes { try pass.resize(context: context, resources: resources) }
        appliedSettings = frameSettings
        appliedDiagnostics = diagnostics
        return outputChanged || capacityChanged || (renderChanged && dynamicResolution == nil)
    }

    private func encodeFrame(scene: Scene, camera: Camera, target: MTLTexture, drawable: MTLDrawable?,
                             completion: (@Sendable (MTLCommandBuffer) -> Void)?) throws {
        frameSettings = settings.sanitized()
        let cpuStart = CACurrentMediaTime()
        let gpu = try prepare(scene: scene)
        let output = SIMD2(target.width, target.height)
        let scale = updateRenderScale()
        if try applySizesAndSettings(output: output, scale: scale) { historyResetRequested = true }
        // Frame times go back to the controller tagged with the rung it chose,
        // not the measured ratio: rounding the size to whole pixels makes the
        // two differ (0.67 of 160 px is 107 px, 0.66875).
        let frameScale = scale

        let waitStart = CACurrentMediaTime()
        inFlight.wait()
        let waitSeconds = CACurrentMediaTime() - waitStart
        // From here on the frame-in-flight permit is ours. Every exit hands it to
        // the completion handler of a committed command buffer, or releases it.
        let slot = frameIndex % NFConstants.framesInFlight
        resources.frameSlot = slot
        allocator.begin(slot: slot)
        resources.setExternal(.final, target)
        if diagnostics.encoderTiming {
            if profiler == nil { profiler = EncoderProfiler(device: context.device, sink: encoderTimings) }
            profiler?.begin(slot: slot)
        } else {
            profiler = nil
        }

        let historyInvalid = historyResetRequested
        if historyInvalid { resources.invalidateHistory() }
        historyResetRequested = false

        // Time.
        let now: Double = fixedTimeStep.map { Double(frameIndex) * $0 } ?? (CACurrentMediaTime() - startTime)
        let dt = frameIndex == 0 ? (fixedTimeStep ?? 1.0 / 60.0) : max(0, now - lastTime)
        lastTime = now

        let usePerPassBuffers = frameSettings.debug.perPassTiming
        let bufferCount = usePerPassBuffers ? passes.count : 1
        let inbox = frameTimeInbox
        let reportsTime = dynamicResolution != nil
        var onFrame: (@Sendable (Double) -> Void)?
        if reportsTime {
            onFrame = { (ms: Double) in inbox.add(ms, scale: frameScale) }
        }
        let collector = FrameTimingCollector(count: bufferCount, sink: timings, onFrame: onFrame)
        let semaphore = inFlight

        // `encoding` is the command buffer being filled (never committed);
        // `submitted` is the last one committed.
        var encoding: MTLCommandBuffer?
        var submitted: MTLCommandBuffer?
        var debugGroupOpen = false
        do {
            let uniforms = makeUniforms(camera: camera, time: Float(now), deltaTime: Float(dt), historyInvalid: historyInvalid, hasRT: gpu.hasRayTracing)
            let uniformsSlice = try allocator.allocate(uniforms)
            var commandBuffer = try context.makeCommandBuffer(label: usePerPassBuffers ? (passes.first?.name ?? "Frame") : "Frame \(frameIndex)")
            encoding = commandBuffer
            resources.encodePendingClears(commandBuffer)
            if let fill = diagnostics.unusedRegionFill {
                resources.encodeUnusedRegionFill(commandBuffer, fill: fill, historyInvalid: historyInvalid)
            }
            let frame = FrameContext(context: context, commandBuffer: commandBuffer, resources: resources, scene: gpu,
                                     sceneModel: scene, camera: camera, settings: frameSettings, diagnostics: diagnostics, uniforms: uniforms,
                                     uniformsSlice: uniformsSlice, allocator: allocator, visibility: Visibility(),
                                     debugView: debugView, frameIndex: frameIndex, frameSlot: slot, historyInvalid: historyInvalid)
            frame.profiler = profiler

            var bufferIndex = 0
            for (i, pass) in passes.enumerated() {
                if usePerPassBuffers && i > 0 {
                    collector.attach(commandBuffer, index: bufferIndex, name: passes[i - 1].name)
                    commandBuffer.commit()
                    submitted = commandBuffer
                    encoding = nil
                    bufferIndex += 1
                    commandBuffer = try context.makeCommandBuffer(label: pass.name)
                    encoding = commandBuffer
                    frame.commandBuffer = commandBuffer
                }
                frame.passName = pass.name
                commandBuffer.pushDebugGroup(pass.name)
                debugGroupOpen = true
                if pass.isEnabled {
                    try pass.execute(frame: frame)
                } else {
                    try pass.writeNeutral(frame: frame)
                }
                commandBuffer.popDebugGroup()
                debugGroupOpen = false
            }

            collector.attach(commandBuffer, index: bufferIndex, name: usePerPassBuffers ? (passes.last?.name ?? "Frame") : "Frame")
            profiler?.finish(commandBuffer)
            if let drawable { commandBuffer.present(drawable) }
            // Release the permit before the caller's completion runs, so the
            // completion may itself wait for the renderer (`waitUntilIdle`).
            commandBuffer.addCompletedHandler { cb in
                semaphore.signal()
                completion?(cb)
            }
            commandBuffer.commit()
            encoding = nil

            previous = PreviousFrame(view: uniforms.view, viewProj: uniforms.viewProj, viewProjNoJitter: uniforms.viewProjNoJitter,
                                     cameraPosition: uniforms.cameraPosition.xyz, jitter: uniforms.jitter)
        } catch {
            // Submit what was encoded and release the permit once the GPU is
            // done with this slot. Move on to the next slot so a retry cannot
            // overwrite buffers this frame's GPU work may still read, and
            // start the next frame without temporal history.
            if let cb = encoding {
                if debugGroupOpen { cb.popDebugGroup() }
                cb.addCompletedHandler { _ in semaphore.signal() }
                cb.commit()
            } else if let cb = submitted {
                cb.waitUntilCompleted()
                semaphore.signal()
            } else {
                semaphore.signal()
            }
            resources.setExternal(.final, nil)
            resources.endFrame()
            historyResetRequested = true
            frameIndex += 1
            throw error
        }

        resources.swapHistory()
        resources.endFrame()
        resources.setExternal(.final, nil)
        frameIndex += 1
        let cpuSeconds = CACurrentMediaTime() - cpuStart - waitSeconds
        timings.recordCPU(encode: cpuSeconds * 1000, wait: waitSeconds * 1000)
    }

    /// Completed frames' GPU times, from completion handlers to the render thread.
    private final class FrameTimeInbox: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(Double, Float)] = []
        func add(_ ms: Double, scale: Float) {
            lock.lock(); items.append((ms, scale)); lock.unlock()
        }
        @discardableResult
        func drain() -> [(Double, Float)] {
            lock.lock(); defer { lock.unlock() }
            let out = items
            items.removeAll()
            return out
        }
    }

    private func makeUniforms(camera: Camera, time: Float, deltaTime: Float, historyInvalid: Bool, hasRT: Bool) -> NFFrameUniforms {
        let render = resources.renderSize
        let output = resources.outputSize
        let aspect = Float(render.x) / Float(render.y)
        let fovY = camera.verticalFOV(aspect: aspect)
        let proj = Projection.reverseZInfinite(fovY: fovY, aspect: aspect, near: camera.nearPlane)
        let jitterPixels = frameSettings.upscaling.jitterEnabled
            ? LowDiscrepancy.jitter(frame: frameIndex, length: Self.jitterLength(base: frameSettings.upscaling.jitterSequenceLength,
                                     renderScale: Float(render.x) / Float(output.x))) : .zero
        let jitter = Projection.ndcJitter(pixels: jitterPixels, size: render)
        let projJ = Projection.jittered(proj, ndcOffset: jitter)
        let view = camera.viewMatrix

        var u = NFFrameUniforms()
        u.view = view
        u.proj = projJ
        u.viewProj = projJ * view
        u.invView = view.inverse
        u.invProj = projJ.inverse
        u.invViewProj = u.viewProj.inverse
        u.viewProjNoJitter = proj * view
        u.invViewProjNoJitter = u.viewProjNoJitter.inverse
        let prev = (historyInvalid ? nil : previous) ?? PreviousFrame(view: view, viewProj: u.viewProj, viewProjNoJitter: u.viewProjNoJitter,
                                                                       cameraPosition: camera.position, jitter: jitter)
        u.prevView = prev.view
        u.prevViewProj = prev.viewProj
        u.prevViewProjNoJitter = prev.viewProjNoJitter
        u.cameraPosition = SIMD4(camera.position, camera.nearPlane)
        u.prevCameraPosition = SIMD4(prev.cameraPosition, 0)
        u.jitter = jitter
        u.prevJitter = prev.jitter
        u.jitterPixels = jitterPixels
        u.renderSize = SIMD2(Float(render.x), Float(render.y))
        u.invRenderSize = 1 / u.renderSize
        let capacity = resources.renderCapacity
        u.renderCapacity = SIMD2(Float(capacity.x), Float(capacity.y))
        u.invRenderCapacity = 1 / u.renderCapacity
        let prevRender = historyInvalid ? render : resources.previousRenderSize
        u.prevRenderSize = SIMD2(Float(prevRender.x), Float(prevRender.y))
        let post = frameSettings.post
        u.farExposure = SIMD4(post.farExposureOffset, max(post.farExposureStart, 0),
                              max(post.farExposureEnd, post.farExposureStart + 1), 0)
        u.outputSize = SIMD2(Float(output.x), Float(output.y))
        u.invOutputSize = 1 / u.outputSize
        u.time = time
        u.deltaTime = deltaTime
        u.ev100 = camera.ev100
        u.exposure = camera.exposure
        u.nearPlane = camera.nearPlane
        u.tanHalfFovY = tan(fovY * 0.5)
        u.aspect = aspect
        u.renderScale = Float(render.x) / Float(output.x)
        u.frameIndex = UInt32(truncatingIfNeeded: frameIndex)
        u.debugView = debugView.rawValue
        var flags: NFFrameFlags = []
        if historyInvalid { flags.insert(.historyInvalid) }
        if hasRT { flags.insert(.rayTracing) }
        if prevRender != render { flags.insert(.renderSizeChanged) }
        u.flags = flags.rawValue
        return u
    }
}
