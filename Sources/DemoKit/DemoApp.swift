import Foundation
import Nightfall

/// A demo executable built on the shell: its name, its scenes and the scene
/// used when none is named. An app's main.swift is one line:
///
///     DemoApp(name: "StahlHouse", scenes: sceneRegistry, defaultScene: "stahl").run()
///
/// `run()` reads the command line and starts the window, a headless still,
/// the benchmark or a video (see Options.swift for the flags). The name
/// prefixes error messages and content log lines, and names the Quit menu item.
package struct DemoApp {
    /// Makes a scene. A registry maps `--scene` names to these.
    package typealias SceneFactory = () -> SceneProvider

    package let name: String
    package let scenes: [String: SceneFactory]
    package let defaultScene: String

    package init(name: String, scenes: [String: SceneFactory], defaultScene: String) {
        self.name = name
        self.scenes = scenes
        self.defaultScene = defaultScene
    }

    /// The scene name in effect: `requested` (`--scene`), else the NIGHTFALL_SCENE
    /// environment variable, else `defaultScene`.
    func sceneName(requested: String?) -> String {
        requested ?? ProcessInfo.processInfo.environment["NIGHTFALL_SCENE"] ?? defaultScene
    }

    /// Parses `arguments` (the program name first, as in `CommandLine.arguments`) and runs the
    /// mode they ask for. In window mode this returns when the app quits.
    package func run(arguments: [String] = CommandLine.arguments) {
        demoAppName = name
        let args = Array(arguments.dropFirst())
        var requestedScene: String?
        if let i = args.firstIndex(of: "--scene"), i + 1 < args.count { requestedScene = args[i + 1] }
        let scene = sceneName(requested: requestedScene)
        guard let provider = scenes[scene]?() else {
            FileHandle.standardError.write("\(name): unknown scene. Scenes: \(scenes.keys.sorted().joined(separator: ", "))\n".data(using: .utf8)!)
            exit(2)
        }
        let options = parseOptions(args)
        let shell = Shell(appName: name, provider: provider, options: options)
        if options.list {
            print("Debug views: " + DebugView.allCases.map(\.name).joined(separator: ", "))
            print("Cameras: " + provider.cameras.keys.sorted().joined(separator: ", "))
            exit(0)
        }
        if options.flythrough || options.flyAt != nil || options.video != nil, provider.flythroughStops.count < 2 {
            let flag = options.video != nil ? "--video" : options.flyAt != nil ? "--fly-at" : "--flythrough"
            fail("\(flag) needs a flythrough path, and the scene '\(scene)' has none")
        }
        if options.bench {
            shell.runBenchmark()
        } else if options.video != nil {
            shell.runVideo()
        } else if options.headless {
            shell.runHeadless()
        } else {
            shell.runWindow()
        }
    }
}

/// One run of an app: the chosen scene and the parsed command line. The modes
/// (window, headless, benchmark, video) are its methods, in their own files.
struct Shell {
    let appName: String
    let provider: SceneProvider
    let options: Options

    /// The quality preset with the named camera's look applied on top.
    func renderSettings(camera name: String?, preset: RenderSettings.Quality, context: RenderContext) -> RenderSettings {
        var settings = RenderSettings.recommended(for: context.capabilities, quality: preset)
        provider.configure(settings: &settings)
        provider.look(forCamera: name ?? provider.defaultCamera).apply(to: &settings)
        return settings
    }

    /// The named camera (the scene's default for nil); fails on an unknown name.
    func camera(named name: String?) -> Camera {
        let key = name ?? provider.defaultCamera
        guard let c = provider.cameras[key] else {
            fail("unknown camera '\(key)'. Cameras: \(provider.cameras.keys.sorted().joined(separator: ", "))")
        }
        return c
    }

    /// `camera` moved to `--stand`'s plan point, at eye height on the walk map's
    /// ground. Unchanged without the flag; fails if the scene has no walk map
    /// or nobody can stand there.
    func standing(_ camera: Camera, in world: WalkWorld?) -> Camera {
        guard let stand = options.stand else { return camera }
        guard let world else { fail("--stand needs a walk map, and this scene has none") }
        guard let walker = Walker(at: stand.point, in: world) else {
            fail("--stand: nobody can stand at x \(stand.point.x), z \(stand.point.y) (no ground there, or inside an obstacle)")
        }
        var cam = camera
        cam.position = walker.eye(in: world)
        let view = cam.yawPitch
        cam.setYawPitch(yaw: stand.yaw.map { $0 * .pi / 180 } ?? view.yaw, pitch: stand.pitch.map { $0 * .pi / 180 } ?? 0)
        return cam
    }

    /// The scene's flythrough, starting from `start`'s optics and exposure.
    func flythrough(start: Camera) throws -> Flythrough {
        try Flythrough(stops: provider.flythroughStops, start: start)
    }
}
