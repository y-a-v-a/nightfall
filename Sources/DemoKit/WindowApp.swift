import AppKit
import MetalKit
import Nightfall
import simd

// Interactive mode: an AppKit window with an MTKView. In a scene with a walk
// map (SceneProvider.makeWalkWorld) the camera starts on foot; G switches
// between walking and the free fly camera.
//
//   W A S D      move          Shift    run (fly: move faster)
//   Space        jump          Q / E    down / up (fly camera only)
//   G            walk / fly    Tab      hold the pointer for mouse look (Tab or Esc lets go)
//   drag mouse   look          V        next debug view (Shift+V: previous)
//   P            save a PNG screenshot in the current directory
//   T            print GPU timings (Shift+T: per-pass timing on/off)
//   1-4          quality preset     R   reset camera     F   flythrough on/off
//   Esc          quit (first lets go of a held pointer)
//
// The title shows frames per second, GPU and CPU time per frame and the render
// scale. --flythrough, --log-timing, --quit-after and --drawable: see Options.swift.

extension Shell {
    func runWindow() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AppDelegate(shell: self)
        app.delegate = delegate
        app.run()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let shell: Shell
    var options: Options { shell.options }
    var window: NSWindow?
    var controller: ViewController?

    init(shell: Shell) {
        self.shell = shell
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let context = try DevSwitches.makeContext()
            let controller = try ViewController(context: context, shell: shell)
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
            window.title = shell.provider.name
            window.contentView = view
            window.center()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(view)
            window.acceptsMouseMovedEvents = true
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
        appMenu.addItem(withTitle: "Quit \(shell.appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        NSApp.mainMenu = main
    }
}

final class ViewController: NSObject, MTKViewDelegate {
    let context: RenderContext
    let shell: Shell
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
    /// The scene's walk map, and the walker while the camera is on foot (nil: fly camera).
    let walkWorld: WalkWorld?
    var walker: Walker?
    let logTiming: Bool
    var logTime: CFTimeInterval = 0
    var log = WindowTimingLog()
    var summary = WindowTimingLog()

    init(context: RenderContext, shell: Shell) throws {
        self.context = context
        self.shell = shell
        let options = shell.options
        scene = try shell.provider.makeScene()
        cameraName = options.camera ?? shell.provider.defaultCamera
        post = options.post
        var settings = shell.renderSettings(camera: cameraName, preset: options.preset ?? .high, context: context)
        walkWorld = shell.provider.makeWalkWorld()
        var cam = shell.standing(shell.camera(named: cameraName), in: walkWorld)
        applyPostOptions(post, settings: &settings, camera: &cam)
        renderer = try Renderer(context: context, settings: settings, diagnostics: DevSwitches.diagnostics)
        renderer.debugView = options.view
        camera = cam
        logTiming = options.logTiming
        super.init()
        (yaw, pitch) = camera.yawPitch
        if options.flythrough { flythrough = try shell.flythrough(start: camera) }
        if !options.fly && !options.flythrough { startOnFoot() }
    }

    // MARK: Walking

    /// How the window opens, and how R returns: at the walk map's start, or,
    /// with a camera or `--stand` asked for by name, on foot under that eye
    /// if a person could stand there. A named camera nobody could stand at
    /// (an overview from 30 m up) stays where it is, as the fly camera.
    func startOnFoot() {
        guard let world = walkWorld else { return }
        if shell.options.camera == nil && shell.options.stand == nil {
            startWalking(fromStart: true)
        } else {
            walker = Walker(underEye: camera.position, in: world)
            if walker == nil { print("Nobody could stand at camera \(cameraName); staying with the fly camera (G walks from the start).") }
        }
    }

    /// Puts the camera on foot: under the eye if a person could stand there,
    /// otherwise (or with `fromStart`) at the walk map's start. Returns false
    /// in a scene with no walk map.
    @discardableResult
    func startWalking(fromStart: Bool = false) -> Bool {
        guard let world = walkWorld else { return false }
        if !fromStart, let w = Walker(underEye: camera.position, in: world) {
            walker = w
            return true
        }
        guard let w = Walker(at: world.start, in: world) else {
            print("The walk map's start point is not a place to stand; staying with the fly camera.")
            return false
        }
        walker = w
        yaw = world.startYaw
        pitch = 0
        camera.position = w.eye(in: world)
        camera.setYawPitch(yaw: yaw, pitch: pitch)
        renderer.resetHistory()
        return true
    }

    func toggleWalking() {
        if walker != nil {
            walker = nil
            print("fly camera")
        } else if startWalking() {
            print("on foot")
        } else {
            print("This scene has no walk map.")
        }
    }

    /// The named camera the fly camera started from; its look (white balance, ...) stays applied.
    let cameraName: String

    func resetCamera() {
        camera = shell.standing(shell.camera(named: cameraName), in: walkWorld)
        (yaw, pitch) = camera.yawPitch
        renderer.resetHistory()
        if walker != nil {
            walker = nil
            startOnFoot()
        }
    }

    func setQuality(_ quality: RenderSettings.Quality) {
        var settings = shell.renderSettings(camera: cameraName, preset: quality, context: context)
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

        if flythrough == nil, let world = walkWorld, var w = walker {
            // On foot: the keys push along the view direction in the plan.
            let forward = SIMD2<Float>(-sin(yaw), -cos(yaw)), right = SIMD2<Float>(cos(yaw), -sin(yaw))
            var wish = SIMD2<Float>(0, 0)
            if pressed.contains("w") { wish += forward }
            if pressed.contains("s") { wish -= forward }
            if pressed.contains("d") { wish += right }
            if pressed.contains("a") { wish -= right }
            w.step(in: world, dt: dt, wish: wish, run: fast, jump: pressed.contains(" "))
            walker = w
            camera.position = w.eye(in: world)
        } else {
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
        }
        camera.setYawPitch(yaw: yaw, pitch: pitch)
        if let path = flythrough {
            camera = path.camera(at: now - path.startTime)
            (yaw, pitch) = camera.yawPitch
        }

        shell.provider.update(scene: scene, time: now - startTime)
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
            window?.title = String(format: "%@ — %@ — %.0f fps — GPU %.1f ms — CPU %.1f ms — scale %.2f of %dx%d — %@ — %@",
                                   shell.provider.name, renderer.debugView.name, fps, renderer.timings.frameMilliseconds,
                                   renderer.timings.cpuMilliseconds, renderer.currentRenderScale,
                                   Int(size.width), Int(size.height), renderer.settings.quality.rawValue,
                                   flythrough != nil ? "flythrough" : walker != nil ? "on foot" : "fly camera")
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
            if flythrough == nil, shell.provider.flythroughStops.count < 2 {
                print("This scene has no flythrough path.")
                return
            }
            flythrough = flythrough == nil ? try? shell.flythrough(start: camera) : nil
            if flythrough == nil {
                renderer.resetHistory()
                // The path ends in mid-air: carry on from there with the fly camera.
                walker = nil
            }
        case "g": toggleWalking()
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

    /// Drops the keys that are held, for when the window stops getting key-up events.
    func releaseKeys() {
        pressed.removeAll()
        fast = false
    }
}

final class FlyView: MTKView {
    weak var controller: ViewController?

    override var acceptsFirstResponder: Bool { true }

    /// The pointer is hidden and held in place, and moving the mouse turns the view.
    private(set) var pointerHeld = false

    func holdPointer(_ hold: Bool) {
        guard hold != pointerHeld else { return }
        pointerHeld = hold
        CGAssociateMouseAndMouseCursorPosition(hold ? 0 : 1)
        if hold { NSCursor.hide() } else { NSCursor.unhide() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // Another app in front: give the pointer back and forget the held keys.
        NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
            self?.holdPointer(false)
            self?.controller?.releaseKeys()
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {   // Esc
            if pointerHeld { holdPointer(false) } else { NSApp.terminate(nil) }
            return
        }
        if event.keyCode == 48 {   // Tab
            if !event.isARepeat { holdPointer(!pointerHeld) }
            return
        }
        guard let chars = event.charactersIgnoringModifiers?.lowercased() else { return }
        if event.isARepeat && !["w", "a", "s", "d", "q", "e", " "].contains(chars) { return }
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

    override func mouseMoved(with event: NSEvent) {
        if pointerHeld { controller?.mouseDragged(dx: event.deltaX, dy: event.deltaY) }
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
