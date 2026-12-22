import Foundation
import Nightfall
import simd

// Headless mode: renders off-screen, letting the temporal filters settle over
// `--frames`, and writes a PNG (or, with --stability, flicker maps).

extension Shell {
    func runHeadless() {
        let o = options
        do {
            let context = try DevSwitches.makeContext()
            let scene = try provider.makeScene()
            var settings = renderSettings(camera: o.camera, preset: o.preset ?? .film, context: context)
            // A still is rendered at one known scale (`--set dynres=1` to override).
            settings.dynamicResolution.enabled = false
            var cam = standing(camera(named: o.camera), in: o.stand == nil ? nil : provider.makeWalkWorld())
            applyPostOptions(o.post, settings: &settings, camera: &cam)
            let renderer = try Renderer(context: context, settings: settings, diagnostics: DevSwitches.diagnostics)
            renderer.debugView = o.view
            renderer.fixedTimeStep = 1.0 / 60.0
            let target = try ImageExport.makeTarget(context: context, width: o.width, height: o.height)
            let start = Date()
            try renderer.prepare(scene: scene)
            let uploadSeconds = Date().timeIntervalSince(start)
            let path = o.flyAt != nil ? try flythrough(start: cam) : nil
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
}
