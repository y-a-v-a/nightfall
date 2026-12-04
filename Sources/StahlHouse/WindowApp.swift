import AppKit
import MetalKit
import Nightfall
import simd

// Interactive mode: an AppKit window with an MTKView and a fly camera.
//
//   W A S D      move          Q / E    down / up       Shift   move faster
//   drag mouse   look          V        next debug view (Shift+V: previous)
//   P            save a PNG screenshot in the current directory
//   T            print GPU timings (Shift+T: per-pass timing on/off)
//   1-4          quality preset     R   reset camera     F   flythrough on/off
//   Esc          quit
//
// The title shows frames per second, GPU and CPU time per frame and the render
// scale. --flythrough, --log-timing, --quit-after and --drawable: see main.swift.

func runWindow(_ options: Options) {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = AppDelegate(options: options)
    app.delegate = delegate
    app.run()
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let options: Options
    var window: NSWindow?
    var controller: ViewController?

    init(options: Options) {
        self.options = options
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let context = try DevSwitches.makeContext()
            let controller = try ViewController(context: context, options: options)
            let frame = NSRect(x: 0, y: 0, width: 1600, height: 900)
            let view = FlyView(frame: frame, device: context.device)
            view.controller = controller
            view.colorPixelFormat = .bgra8Unorm_srgb
            view.depthStencilPixelFormat = .invalid
            view.framebufferOnly = true
            view.preferredFramesPerSecond = 60
            if let d = options.drawableSize {
                // Render and present at this size; the window scales it to fit.
                view.autoResizeDrawable = false
                view.drawableSize = CGSize(width: d.x, height: d.y)
            }
            view.delegate = controller
            let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
            window.title = provider.name
            window.contentView = view
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            controller.window = window
            self.window = window
            self.controller = controller
            buildMenu()
            NSApp.activate(ignoringOtherApps: true)
            if let t = options.quitAfter {
                DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                    controller.printSummary()
                    NSApp.terminate(nil)
                }
            }
        } catch {
            fail("\(error)")
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    private func buildMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit StahlHouse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = main
    }
}

final class ViewController: NSObject, MTKViewDelegate {
    let context: RenderContext
    let renderer: Renderer
    let scene: Scene
    weak var window: NSWindow?

    var camera: Camera
    var yaw: Float = 0
    var pitch: Float = 0
    var pressed: Set<String> = []
    var fast = false
    var lastTime = CACurrentMediaTime()
    let startTime = CACurrentMediaTime()
    var titleTime: CFTimeInterval = 0
    var frameCount = 0
    var failed = false
    var screenshotRequested = false
    let post: [(flag: String, value: String)]
    var flythrough: Flythrough?
    let logTiming: Bool
    var logTime: CFTimeInterval = 0
    var log = WindowTimingLog()
    var summary = WindowTimingLog()

    init(context: RenderContext, options: Options) throws {
        self.context = context
        scene = try provider.makeScene()
        cameraName = options.camera ?? provider.defaultCamera
        post = options.post
        var settings = settingsFor(camera: cameraName, preset: options.preset ?? .high, context: context)
        var cam = namedCamera(cameraName)
        applyPostOptions(post, settings: &settings, camera: &cam)
        renderer = try Renderer(context: context, settings: settings, diagnostics: DevSwitches.diagnostics)
        renderer.debugView = options.view
        camera = cam
        logTiming = options.logTiming
        super.init()
        (yaw, pitch) = camera.yawPitch
        if options.flythrough { flythrough = try Flythrough(start: camera) }
    }

    /// The named camera the fly camera started from; its look (white balance, ...) stays applied.
    let cameraName: String

    func resetCamera() {
        camera = namedCamera(cameraName)
        (yaw, pitch) = camera.yawPitch
        renderer.resetHistory()
    }

    func setQuality(_ quality: RenderSettings.Quality) {
        var settings = settingsFor(camera: cameraName, preset: quality, context: context)
        var cam = camera
        applyPostOptions(post, settings: &settings, camera: &cam)
        renderer.settings = settings
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !failed else { return }
        let now = CACurrentMediaTime()
        let interval = now - lastTime
        let dt = Float(min(interval, 0.1))
        lastTime = now
        defer {
            // CPU time of this callback: input, scene animation, drawable wait and encoding.
            let cpu = (CACurrentMediaTime() - now) * 1000
            log.add(interval: interval * 1000, cpu: cpu)
            summary.add(interval: interval * 1000, cpu: cpu)
        }

        // Fly camera.
        var move = SIMD3<Float>(0, 0, 0)
        if pressed.contains("w") { move += camera.forward }
        if pressed.contains("s") { move -= camera.forward }
        if pressed.contains("d") { move += camera.right }
        if pressed.contains("a") { move -= camera.right }
        if pressed.contains("e") { move += SIMD3(0, 1, 0) }
        if pressed.contains("q") { move -= SIMD3(0, 1, 0) }
        if simd_length_squared(move) > 0 {
            camera.position += simd_normalize(move) * (fast ? 25 : 4) * dt
        }
        camera.setYawPitch(yaw: yaw, pitch: pitch)
        if let path = flythrough {
            camera = path.camera(at: now - path.startTime)
            (yaw, pitch) = camera.yawPitch
        }

        provider.update(scene: scene, time: now - startTime)
        do {
            if screenshotRequested {
                screenshotRequested = false
                try saveScreenshot(size: view.drawableSize)
            }
            guard let drawable = view.currentDrawable else { return }
            try renderer.render(scene: scene, camera: camera, to: drawable)
        } catch {
            failed = true
            print("Render failed: \(error)")
            return
        }

        frameCount += 1
        if now - titleTime > 0.5 {
            let fps = Double(frameCount) / (now - titleTime)
            let size = view.drawableSize
            window?.title = String(format: "%@ — %@ — %.0f fps — GPU %.1f ms — CPU %.1f ms — scale %.2f of %dx%d — %@",
                                   provider.name, renderer.debugView.name, fps, renderer.timings.frameMilliseconds,
                                   renderer.timings.cpuMilliseconds, renderer.currentRenderScale,
                                   Int(size.width), Int(size.height), renderer.settings.quality.rawValue)
            titleTime = now
            frameCount = 0
        }
        if logTiming && now - logTime > 2 {
            if logTime > 0 { print(log.line(renderer: renderer, size: view.drawableSize)) }
            log = WindowTimingLog()
            logTime = now
        }
    }

    /// Whole-run numbers (printed on --quit-after).
    func printSummary() {
        guard logTiming else { return }
        print("summary " + summary.line(renderer: renderer, size: nil))
    }

    func saveScreenshot(size: CGSize) throws {
        let target = try ImageExport.makeTarget(context: context, width: Int(size.width), height: Int(size.height))
        try renderer.render(scene: scene, camera: camera, to: target)
        renderer.waitUntilIdle()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = URL(fileURLWithPath: "screenshot-\(formatter.string(from: Date())).png")
        try ImageExport.writePNG(target, to: url, context: context)
        print("Saved \(url.path)")
    }

    // MARK: Input

    func keyDown(_ key: String, shift: Bool) {
        switch key {
        case "v": renderer.debugView = shift ? renderer.debugView.previous() : renderer.debugView.next()
        case "p": screenshotRequested = true
        case "t" where shift:
            renderer.settings.debug.perPassTiming.toggle()
            print("per-pass timing \(renderer.settings.debug.perPassTiming ? "on (one command buffer per pass)" : "off")")
        case "t": print(renderer.timings.table)
        case "f":
            flythrough = flythrough == nil ? try? Flythrough(start: camera) : nil
            if flythrough == nil { renderer.resetHistory() }
        case "r": resetCamera()
        case "1": setQuality(.low)
        case "2": setQuality(.medium)
        case "3": setQuality(.high)
        case "4": setQuality(.ultra)
        default: pressed.insert(key)
        }
    }

    func keyUp(_ key: String) { pressed.remove(key) }

    func mouseDragged(dx: CGFloat, dy: CGFloat) {
        yaw -= Float(dx) * 0.004
        pitch = simd_clamp(pitch - Float(dy) * 0.004, -1.5, 1.5)
    }
}

final class FlyView: MTKView {
    weak var controller: ViewController?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return }
        if event.keyCode == 53 { NSApp.terminate(nil); return }   // Esc
        if event.isARepeat && !["w", "a", "s", "d", "q", "e"].contains(chars) { return }
        controller?.keyDown(chars, shift: event.modifierFlags.contains(.shift))
    }

    override func keyUp(with event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return }
        controller?.keyUp(chars)
    }

    override func flagsChanged(with event: NSEvent) {
        controller?.fast = event.modifierFlags.contains(.shift)
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.mouseDragged(dx: event.deltaX, dy: event.deltaY)
    }
}

/// Frame timing seen by the window: the time between frames (what the user
/// sees), the CPU time of each draw callback, and the renderer's GPU times.
struct WindowTimingLog {
    var intervals: [Double] = []
    var cpu: [Double] = []

    mutating func add(interval: Double, cpu c: Double) {
        intervals.append(interval)
        cpu.append(c)
    }

    func line(renderer: Renderer, size: CGSize?) -> String {
        guard !intervals.isEmpty else { return "no frames" }
        let n = Double(intervals.count)
        let total = intervals.reduce(0, +)
        let sorted = intervals.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(0.95 * Double(sorted.count - 1)))]
        // Frames that took longer than two 60 Hz refreshes (under 30 fps).
        let slow = intervals.filter { $0 > 1000.0 / 30 + 1 }.count
        let gpu = renderer.timings.frameSamples
        let gpuMean = gpu.isEmpty ? 0 : gpu.reduce(0, +) / Double(gpu.count)
        let gpuMax = gpu.max() ?? 0
        var s = String(format: "%.1f fps  frame p95 %.1f ms  slow %d/%d  GPU mean %.1f max %.1f ms  CPU draw %.2f ms (encode %.2f)  scale %.2f",
                       1000 * n / max(total, 1e-6), p95, slow, intervals.count, gpuMean, gpuMax,
                       cpu.reduce(0, +) / n, renderer.timings.cpuMilliseconds, renderer.currentRenderScale)
        if let size { s += String(format: "  %dx%d", Int(size.width), Int(size.height)) }
        return s
    }
}

/// A looping camera path through the scene's named viewpoints: the terrace,
/// across the pool, the glass corner of the living room, then up and out
/// over the city. Positions follow a closed Catmull-Rom spline; the view
/// direction turns smoothly from one viewpoint's to the next. The optics and
/// exposure stay those of the camera the window started with.
struct Flythrough {
    static let stops = ["terrace", "pool", "shulman", "interior", "house", "aerial"]
    static let secondsPerStop = 7.0

    let keys: [Camera]
    let start: Camera
    let startTime = CACurrentMediaTime()

    init(start: Camera) throws {
        let found = Self.stops.compactMap { provider.cameras[$0] }
        guard found.count >= 2 else { throw FlythroughError.notEnoughViewpoints }
        keys = found
        self.start = start
    }

    enum FlythroughError: Error { case notEnoughViewpoints }

    var duration: Double { Double(keys.count) * Self.secondsPerStop }

    func camera(at time: Double) -> Camera { Self.camera(keys: keys, start: start, at: time) }

    static func camera(keys: [Camera], start: Camera, at time: Double) -> Camera {
        let n = keys.count
        let duration = Double(n) * secondsPerStop
        let t = (time.truncatingRemainder(dividingBy: duration)) / secondsPerStop
        let i = Int(t) % n
        let f = Float(t - floor(t))
        func key(_ k: Int) -> Camera { keys[((k % n) + n) % n] }
        // Position: Catmull-Rom through the neighbouring stops.
        let p0 = key(i - 1).position, p1 = key(i).position, p2 = key(i + 1).position, p3 = key(i + 2).position
        let f2 = f * f, f3 = f2 * f
        var pos = 2 * p1 + (p2 - p0) * f
        pos += (2 * p0 - 5 * p1 + 4 * p2 - p3) * f2
        pos += (3 * p1 - p0 - 3 * p2 + p3) * f3
        pos *= 0.5
        // Never lower than the lower of the two stops. The spline overshoots where the path
        // comes down steeply: from the aerial view over the terrace it dipped under the pool's
        // water on its way to the low pool camera.
        pos.y = max(pos.y, min(p1.y, p2.y))
        // Direction: ease from this stop's view to the next one's.
        let e = f * f * (3 - 2 * f)
        let a = key(i).yawPitch, b = key(i + 1).yawPitch
        var dyaw = (b.yaw - a.yaw).truncatingRemainder(dividingBy: 2 * .pi)
        if dyaw > .pi { dyaw -= 2 * .pi }
        if dyaw < -.pi { dyaw += 2 * .pi }
        var c = start
        c.position = pos
        c.setYawPitch(yaw: a.yaw + dyaw * e, pitch: a.pitch + (b.pitch - a.pitch) * e)
        return c
    }
}
