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
    public var debugView: DebugView = .final
    public let resources: FrameResources
    /// GPU time per pass and per frame.
    public let timings = GPUTimings()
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
    private var appliedSettings: RenderSettings?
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

    /// - Parameter passes: replaces the default pass list (for experiments and tests).
    public init(context: RenderContext, settings: RenderSettings = .high, passes: [RenderPass]? = nil) throws {
        self.context = context
        self.settings = settings
        resources = FrameResources(context: context, settings: settings)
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

    /// Internal render size for an output size under `settings`.
    public static func renderSize(output: SIMD2<Int>, settings: RenderSettings) -> SIMD2<Int> {
        let s = settings.upscaling.effectiveRenderScale
        return SIMD2(max(1, Int((Float(output.x) * s).rounded())), max(1, Int((Float(output.y) * s).rounded())))
    }

    /// Uploads `scene` if it is new or structurally changed. Called by `render`;
    /// call it yourself to front-load the upload.
    @discardableResult
    public func prepare(scene: Scene) throws -> SceneGPU {
        if let gpu = sceneGPU, uploadedScene === scene, gpu.revision == scene.revision { return gpu }
        waitUntilIdle()
        sceneGPU = nil
        let gpu = try SceneGPU(context: context, scene: scene)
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
    /// the GPU has finished the frame.
    public func render(scene: Scene, camera: Camera, to texture: MTLTexture,
                       completion: (@Sendable (MTLCommandBuffer) -> Void)? = nil) throws {
        try encodeFrame(scene: scene, camera: camera, target: texture, drawable: nil, completion: completion)
    }

    // MARK: - Frame

    private func applySizesAndSettings(output: SIMD2<Int>) throws -> Bool {
        let render = Self.renderSize(output: output, settings: settings)
        let sizeChanged = render != resources.renderSize || output != resources.outputSize
        let settingsChanged = appliedSettings != settings
        guard sizeChanged || settingsChanged else { return false }
        resources.settings = settings
        try resources.setSizes(render: render, output: output)
        try resources.registerStandardTextures()
        for pass in passes { try pass.resize(context: context, resources: resources) }
        appliedSettings = settings
        return sizeChanged
    }

    private func encodeFrame(scene: Scene, camera: Camera, target: MTLTexture, drawable: MTLDrawable?,
                             completion: (@Sendable (MTLCommandBuffer) -> Void)?) throws {
        let gpu = try prepare(scene: scene)
        let output = SIMD2(target.width, target.height)
        if try applySizesAndSettings(output: output) { historyResetRequested = true }

        inFlight.wait()
        let slot = frameIndex % NFConstants.framesInFlight
        resources.frameSlot = slot
        allocator.begin(slot: slot)
        resources.setExternal(.final, target)

        let historyInvalid = historyResetRequested
        if historyInvalid { resources.invalidateHistory() }
        historyResetRequested = false

        // Time.
        let now: Double = fixedTimeStep.map { Double(frameIndex) * $0 } ?? (CACurrentMediaTime() - startTime)
        let dt = frameIndex == 0 ? (fixedTimeStep ?? 1.0 / 60.0) : max(0, now - lastTime)
        lastTime = now

        let uniforms = makeUniforms(camera: camera, time: Float(now), deltaTime: Float(dt), historyInvalid: historyInvalid, hasRT: gpu.hasRayTracing)
        let uniformsSlice = allocator.allocate(uniforms)

        let usePerPassBuffers = settings.debug.perPassTiming
        let bufferCount = usePerPassBuffers ? passes.count : 1
        let collector = FrameTimingCollector(count: bufferCount, sink: timings)
        let semaphore = inFlight

        var commandBuffer = try context.makeCommandBuffer(label: usePerPassBuffers ? passes[0].name : "Frame \(frameIndex)")
        resources.encodePendingClears(commandBuffer)
        let frame = FrameContext(context: context, commandBuffer: commandBuffer, resources: resources, scene: gpu,
                                 sceneModel: scene, camera: camera, settings: settings, uniforms: uniforms,
                                 uniformsSlice: uniformsSlice, allocator: allocator, visibility: Visibility(),
                                 debugView: debugView, frameIndex: frameIndex, frameSlot: slot, historyInvalid: historyInvalid)

        var bufferIndex = 0
        do {
            for (i, pass) in passes.enumerated() {
                if usePerPassBuffers && i > 0 {
                    collector.attach(commandBuffer, index: bufferIndex, name: passes[i - 1].name)
                    commandBuffer.commit()
                    bufferIndex += 1
                    commandBuffer = try context.makeCommandBuffer(label: pass.name)
                    frame.commandBuffer = commandBuffer
                }
                frame.passName = pass.name
                commandBuffer.pushDebugGroup(pass.name)
                if pass.isEnabled {
                    try pass.execute(frame: frame)
                } else {
                    try pass.writeNeutral(frame: frame)
                }
                commandBuffer.popDebugGroup()
            }
        } catch {
            // Finish what was encoded so the frame-in-flight slot is released.
            commandBuffer.addCompletedHandler { _ in semaphore.signal() }
            commandBuffer.commit()
            throw error
        }

        collector.attach(commandBuffer, index: bufferIndex, name: usePerPassBuffers ? passes[passes.count - 1].name : "Frame")
        if let drawable { commandBuffer.present(drawable) }
        commandBuffer.addCompletedHandler { cb in
            completion?(cb)
            semaphore.signal()
        }
        commandBuffer.commit()

        resources.swapHistory()
        resources.setExternal(.final, nil)
        previous = PreviousFrame(view: uniforms.view, viewProj: uniforms.viewProj, viewProjNoJitter: uniforms.viewProjNoJitter,
                                 cameraPosition: uniforms.cameraPosition.xyz, jitter: uniforms.jitter)
        frameIndex += 1
    }

    private func makeUniforms(camera: Camera, time: Float, deltaTime: Float, historyInvalid: Bool, hasRT: Bool) -> NFFrameUniforms {
        let render = resources.renderSize
        let output = resources.outputSize
        let aspect = Float(render.x) / Float(render.y)
        let fovY = camera.verticalFOV(aspect: aspect)
        let proj = Projection.reverseZInfinite(fovY: fovY, aspect: aspect, near: camera.nearPlane)
        let jitterPixels = settings.upscaling.jitterEnabled
            ? LowDiscrepancy.jitter(frame: frameIndex, length: settings.upscaling.jitterSequenceLength) : .zero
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
        u.flags = flags.rawValue
        return u
    }
}
