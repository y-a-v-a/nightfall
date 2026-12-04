import AppKit
import MetalKit
import Nightfall
import simd

// Interactive mode: an AppKit window with an MTKView and a fly camera.
//
//   W A S D      move          Q / E    down / up       Shift   move faster
//   drag mouse   look          V        next debug view (Shift+V: previous)
//   P            save a PNG screenshot in the current directory
//   T            print GPU timings      1-4      quality preset     R   reset camera
//   Esc          quit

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

    init(context: RenderContext, options: Options) throws {
        self.context = context
        scene = try provider.makeScene()
        cameraName = options.camera ?? provider.defaultCamera
        renderer = try Renderer(context: context,
                                settings: settingsFor(camera: cameraName, preset: options.preset ?? .high, context: context),
                                diagnostics: DevSwitches.diagnostics)
        renderer.debugView = options.view
        camera = namedCamera(cameraName)
        super.init()
        (yaw, pitch) = camera.yawPitch
    }

    /// The named camera the fly camera started from; its look (white balance, ...) stays applied.
    let cameraName: String

    func resetCamera() {
        camera = namedCamera(cameraName)
        (yaw, pitch) = camera.yawPitch
        renderer.resetHistory()
    }

    func setQuality(_ quality: RenderSettings.Quality) {
        renderer.settings = settingsFor(camera: cameraName, preset: quality, context: context)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard !failed else { return }
        let now = CACurrentMediaTime()
        let dt = Float(min(now - lastTime, 0.1))
        lastTime = now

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
            window?.title = String(format: "%@ — %@ — %.0f fps — GPU %.2f ms — %@",
                                   provider.name, renderer.debugView.name, fps, renderer.timings.frameMilliseconds,
                                   renderer.settings.quality.rawValue)
            titleTime = now
            frameCount = 0
        }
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
        case "t": print(renderer.timings.table)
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
