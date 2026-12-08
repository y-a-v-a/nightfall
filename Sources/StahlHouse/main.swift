import AppKit
import Foundation
import Nightfall

// StahlHouse — the Nightfall demo.
//
//   StahlHouse                         window with fly camera
//   StahlHouse --headless --out shot.png --width 2560 --height 1440 --frames 64 [--view name] [--camera name]
//
// Extra flags (both modes unless noted):
//   --preset low|medium|high|ultra|film
//                                     quality preset. Default: film for --headless (stills,
//                                     not time-bound), high for the window. The real-time
//                                     presets adapt to the GPU (RenderSettings.recommended):
//                                     use --preset high to time the real-time tier headless.
//   --motion dx,dy,dz[,yawDeg]        headless: move the camera by this much per frame (tests motion vectors)
//   --dolly metres[,yawDeg]           headless: move the camera this far along its view per frame and turn it
//                                     (the benchmark's moving case is --dolly 0.02,0.05)
//   --pan pixels                      headless: turn the camera so the picture's centre moves by exactly this
//                                     many output pixels per frame (whole pixels keep --stability's warp exact)
//   --timings                         headless: print the GPU timing table
//   --list                            print debug views and cameras, then exit
//   --bench [--cameras a,b] [--warmup n] [--frames n] [--bench-motion still|motion|both]
//           [--bench-out file.tsv] [--bench-images dir]
//                                     time a list of cameras off-screen (Benchmark.swift, Scripts/benchmark.sh)
//   --ev, --focus, --aperture, --set name=value   headless: post-chain options (PostOptions.swift)
//   --flythrough                      window: fly a looping path (terrace, pool, glass corner, over
//                                     the city) and print frame timing every 2 s
//   --log-timing                      window: print frame timing every 2 s
//   --quit-after seconds              window: quit after this long
//   --fly-at seconds                  headless: follow the flythrough path, the last frame at this
//                                     time (frames are 1/35 s apart, as in the window)
//   --video file.mov|file.mp4 [--fps 60] [--seconds s] [--warmup n]
//                                     render the flythrough path off-screen and encode it (HEVC), one
//                                     loop by default; 1920x1080 unless --width/--height (VideoExport.swift)
//   --drawable WxH                    window: render and present at this size whatever the window
//                                     size (e.g. 2560x1440 on a smaller display)
//   --stability n --stability-out dir [--crop name=x,y,w,h ...] [--stability-dump]
//                                     headless: map frame-to-frame flicker over the last n frames
//                                     (Stability.swift, Scripts/stability.sh)

/// The scene content: `--scene name`, see SceneRegistry.swift.
let requestedSceneName: String? = {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--scene"), i + 1 < args.count { return args[i + 1] }
    return nil
}()
let provider: SceneProvider = {
    guard let p = makeSceneProvider(named: requestedSceneName) else {
        FileHandle.standardError.write("StahlHouse: unknown scene. Scenes: \(sceneRegistry.keys.sorted().joined(separator: ", "))\n".data(using: .utf8)!)
        exit(2)
    }
    return p
}()

struct Options {
    var headless = false
    var out = "shot.png"
    var width = 2560
    var height = 1440
    var frames = 64
    var view: DebugView = .final
    var camera: String?
    /// nil: film when headless, high in the window.
    var preset: RenderSettings.Quality?
    var motion: SIMD4<Float>?
    var dolly: SIMD2<Float>?
    var pan: Float?
    var printTimings = false
    var list = false
    var post: [(flag: String, value: String)] = []   // see PostOptions.swift
    // Benchmark mode (Benchmark.swift).
    var bench = false
    var benchCameras: [String]?
    var warmup = 60
    var benchMotion = "both"
    var benchOut: String?
    var benchImages: String?
    // Window mode (WindowApp.swift).
    var flythrough = false
    var logTiming = false
    var quitAfter: Double?
    var drawableSize: SIMD2<Int>?
    /// Headless: render the flythrough path, ending at this time (s).
    var flyAt: Double?
    // Video mode (VideoExport.swift).
    var video: String?
    var fps = 60
    var seconds: Double?
    var sizeGiven = false
    // Stability mode (Stability.swift).
    var stability: Int?
    var stabilityOut = "stability"
    var crops: [StabilityCrop] = []
    var stabilityDump = false
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(("StahlHouse: " + message + "\n").data(using: .utf8)!)
    exit(1)
}

func parseOptions(_ args: [String]) -> Options {
    var o = Options()
    var i = 0
    func value(_ flag: String) -> String {
        i += 1
        guard i < args.count else { fail("\(flag) needs a value") }
        return args[i]
    }
    func int(_ flag: String) -> Int {
        let v = value(flag)
        guard let n = Int(v), n > 0 else { fail("\(flag) expects a positive integer, got '\(v)'") }
        return n
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "--headless": o.headless = true
        case "--out": o.out = value(a)
        case "--width": o.width = int(a); o.sizeGiven = true
        case "--height": o.height = int(a); o.sizeGiven = true
        case "--frames": o.frames = int(a)
        case "--view":
            let v = value(a)
            guard let view = DebugView(name: v) else { fail("unknown view '\(v)'. Views: \(DebugView.allCases.map(\.name).joined(separator: ", "))") }
            o.view = view
        case "--camera": o.camera = value(a)
        case "--scene": _ = value(a)
        case "--preset":
            let v = value(a)
            guard let q = RenderSettings.Quality(rawValue: v) else { fail("unknown preset '\(v)'") }
            o.preset = q
        case "--motion":
            let parts = value(a).split(separator: ",").compactMap { Float($0) }
            guard parts.count == 3 || parts.count == 4 else { fail("--motion expects dx,dy,dz[,yawDeg]") }
            o.motion = SIMD4(parts[0], parts[1], parts[2], parts.count == 4 ? parts[3] : 0)
        case "--dolly":
            let parts = value(a).split(separator: ",").compactMap { Float($0) }
            guard parts.count == 1 || parts.count == 2 else { fail("--dolly expects metres[,yawDeg]") }
            o.dolly = SIMD2(parts[0], parts.count == 2 ? parts[1] : 0)
        case "--pan":
            guard let px = Float(value(a)) else { fail("--pan expects pixels") }
            o.pan = px
        case "--timings": o.printTimings = true
        case "--list": o.list = true
        case "--bench": o.bench = true; o.frames = 120
        case "--cameras": o.benchCameras = value(a).split(separator: ",").map(String.init)
        case "--warmup": o.warmup = int(a)
        case "--bench-motion": o.benchMotion = value(a)
        case "--bench-out": o.benchOut = value(a)
        case "--bench-images": o.benchImages = value(a)
        case "--flythrough": o.flythrough = true; o.logTiming = true
        case "--log-timing": o.logTiming = true
        case "--fly-at":
            guard let t = Double(value(a)), t >= 0 else { fail("--fly-at expects seconds") }
            o.flyAt = t
        case "--video": o.video = value(a)
        case "--fps": o.fps = int(a)
        case "--seconds":
            guard let t = Double(value(a)), t > 0 else { fail("--seconds expects seconds") }
            o.seconds = t
        case "--quit-after":
            guard let t = Double(value(a)), t > 0 else { fail("--quit-after expects seconds") }
            o.quitAfter = t
        case "--drawable":
            let d = value(a).split(separator: "x").compactMap { Int($0) }
            guard d.count == 2, d[0] > 0, d[1] > 0 else { fail("--drawable expects WxH") }
            o.drawableSize = SIMD2(d[0], d[1])
        case "--stability": o.stability = int(a)
        case "--stability-out": o.stabilityOut = value(a)
        case "--crop": o.crops.append(parseCrop(value(a)))
        case "--stability-dump": o.stabilityDump = true
        case _ where postOptionFlags.contains(a): o.post.append((a, value(a)))
        case "-NSDocumentRevisionsDebugMode", "YES": break   // Xcode noise, harmless
        default: fail("unknown argument '\(a)'")
        }
        i += 1
    }
    if o.video != nil, !o.sizeGiven { o.width = 1920; o.height = 1080 }
    return o
}

/// The quality preset with the named camera's look applied on top.
func settingsFor(camera name: String?, preset: RenderSettings.Quality, context: RenderContext) -> RenderSettings {
    var settings = RenderSettings.recommended(for: context.capabilities, quality: preset)
    provider.look(forCamera: name ?? provider.defaultCamera).apply(to: &settings)
    return settings
}

func namedCamera(_ name: String?) -> Camera {
    let key = name ?? provider.defaultCamera
    guard let c = provider.cameras[key] else {
        fail("unknown camera '\(key)'. Cameras: \(provider.cameras.keys.sorted().joined(separator: ", "))")
    }
    return c
}

func runHeadless(_ o: Options) {
    do {
        let context = try DevSwitches.makeContext()
        let scene = try provider.makeScene()
        var settings = settingsFor(camera: o.camera, preset: o.preset ?? .film, context: context)
        // A still is rendered at one known scale (`--set dynres=1` to override).
        settings.dynamicResolution.enabled = false
        var cam = namedCamera(o.camera)
        applyPostOptions(o.post, settings: &settings, camera: &cam)
        let renderer = try Renderer(context: context, settings: settings, diagnostics: DevSwitches.diagnostics)
        renderer.debugView = o.view
        renderer.fixedTimeStep = 1.0 / 60.0
        let target = try ImageExport.makeTarget(context: context, width: o.width, height: o.height)
        let start = Date()
        try renderer.prepare(scene: scene)
        let uploadSeconds = Date().timeIntervalSince(start)
        let path = o.flyAt != nil ? try Flythrough(start: cam) : nil
        let startCamera = cam
        let analysed = min(o.stability ?? 0, o.frames)
        let stabilityDir = URL(fileURLWithPath: o.stabilityOut)
        let accumulator = analysed > 0 ? StabilityAccumulator(width: o.width, height: o.height) : nil
        var lastImage: ImageExport.Image?
        if accumulator != nil {
            try FileManager.default.createDirectory(at: stabilityDir.appendingPathComponent(o.stabilityDump ? "frames" : ""),
                                                    withIntermediateDirectories: true)
        }
        for frame in 0..<o.frames {
            provider.update(scene: scene, time: Double(frame) / 60.0)
            if let path, let end = o.flyAt {
                cam = path.camera(at: max(0, end - Double(o.frames - 1 - frame) / 35))
            }
            if let d = o.dolly {
                // Same path as the benchmark's moving case.
                let n = Float(frame)
                cam.position = startCamera.position + startCamera.forward * d.x * n
                cam.setYawPitch(yaw: startCamera.yawPitch.yaw + d.y * n * .pi / 180, pitch: startCamera.yawPitch.pitch)
            }
            if let px = o.pan {
                let tanX = tan(0.5 * startCamera.verticalFOV(aspect: Float(o.width) / Float(o.height))) * Float(o.width) / Float(o.height)
                let step = atan(px * 2 * tanX / Float(o.width))
                cam.setYawPitch(yaw: startCamera.yawPitch.yaw - step * Float(frame), pitch: startCamera.yawPitch.pitch)
            }
            if let m = o.motion, frame > 0 {
                cam.position += SIMD3(m.x, m.y, m.z)
                let yp = cam.yawPitch
                cam.setYawPitch(yaw: yp.yaw + m.w * .pi / 180, pitch: yp.pitch)
            }
            try renderer.render(scene: scene, camera: cam, to: target)
            if let acc = accumulator, frame >= o.frames - analysed {
                let image = try ImageExport.read(target, context: context)
                acc.add(image, camera: cam)
                lastImage = image
                if o.stabilityDump {
                    let name = String(format: "frames/%03d.png", frame - (o.frames - analysed))
                    try ImageExport.writePNG(image, to: stabilityDir.appendingPathComponent(name))
                }
            }
        }
        renderer.waitUntilIdle()
        if let acc = accumulator, let last = lastImage {
            print(String(format: "Stability: %d frames analysed, render scale %.2f, written to %@",
                         acc.frames, renderer.currentRenderScale, stabilityDir.path))
            _ = try writeStabilityReport(acc, last: last, crops: o.crops, to: stabilityDir)
            return
        }
        let url = URL(fileURLWithPath: o.out)
        try ImageExport.writePNG(target, to: url, context: context)
        print(String(format: "Wrote %@ (%dx%d, %d frames, view %@, scene upload %.2f s, GPU %.2f ms/frame)",
                     url.path, o.width, o.height, o.frames, o.view.name, uploadSeconds, renderer.timings.frameMilliseconds))
        if o.printTimings { print(renderer.timings.table) }
    } catch {
        fail("\(error)")
    }
}

let options = parseOptions(Array(CommandLine.arguments.dropFirst()))
if options.list {
    print("Debug views: " + DebugView.allCases.map(\.name).joined(separator: ", "))
    print("Cameras: " + provider.cameras.keys.sorted().joined(separator: ", "))
    exit(0)
}
if options.bench {
    runBenchmark(options)
} else if options.video != nil {
    runVideo(options)
} else if options.headless {
    runHeadless(options)
} else {
    runWindow(options)
}
