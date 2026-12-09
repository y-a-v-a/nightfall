import Foundation
import Nightfall
import simd

// Benchmark mode: renders a fixed list of cameras off-screen, still and
// moving, in one process (the scene is built and uploaded once), and prints
// GPU and CPU frame times. Scripts/benchmark.sh drives it.
//
//   App --bench [--cameras a,b,c] [--warmup 60] [--frames 120]
//       [--bench-motion still|motion|both] [--bench-out results.tsv]
//       [--bench-images dir] [--preset high] [--width 2560 --height 1440] [--set ...]
//
// Whole-frame timing (one command buffer per frame) unless `--set passTiming=1`.
// The moving case is a slow dolly along the view direction plus a yaw, the
// honest case for temporal filters and caches.

struct BenchCase {
    var camera: String
    var moving: Bool
    var gpuMean: Double
    var gpuMedian: Double
    var gpuP95: Double
    var gpuMax: Double
    var cpuEncode: Double
    var renderScale: Float
    var passes: [GPUTimings.Entry]
}

/// Default camera list of the benchmark: every real camera of the stahl scene.
let benchmarkCameras = ["shulman", "pool", "interior", "terrace", "house", "aerial", "grid", "skyline"]

/// Dolly speed (m per frame at 60 fps) and yaw (degrees per frame) of the moving case.
let benchDolly: Float = 0.02
let benchYaw: Float = 0.05

func pad(_ s: String, _ n: Int) -> String { s.padding(toLength: max(n, s.count), withPad: " ", startingAt: 0) }

func percentile(_ values: [Double], _ p: Double) -> Double {
    guard !values.isEmpty else { return 0 }
    let sorted = values.sorted()
    let i = min(sorted.count - 1, max(0, Int((p * Double(sorted.count - 1)).rounded())))
    return sorted[i]
}

extension Shell {
    func runBenchmark() {
        let o = options
        do {
            let context = try DevSwitches.makeContext()
            let scene = try provider.makeScene()
            let target = try ImageExport.makeTarget(context: context, width: o.width, height: o.height)
            let cameras = o.benchCameras ?? benchmarkCameras.filter { provider.cameras[$0] != nil }
            let motions: [Bool] = o.benchMotion == "still" ? [false] : o.benchMotion == "motion" ? [true] : [false, true]
            var renderer: Renderer?
            var results: [BenchCase] = []
            var frameTime = 0.0
            for name in cameras {
                for moving in motions {
                    var settings = renderSettings(camera: name, preset: o.preset ?? .high, context: context)
                    var cam = camera(named: name)
                    applyPostOptions(o.post, settings: &settings, camera: &cam)
                    let r: Renderer
                    if let existing = renderer {
                        r = existing
                        r.settings = settings
                    } else {
                        r = try Renderer(context: context, settings: settings, diagnostics: DevSwitches.diagnostics)
                        r.fixedTimeStep = 1.0 / 60.0
                        try r.prepare(scene: scene)
                        renderer = r
                    }
                    r.timings.window = max(o.frames, 1)
                    r.resetHistory()
                    r.resetDynamicResolution()
                    let start = cam
                    let trace = ProcessInfo.processInfo.environment["NIGHTFALL_BENCH_TRACE"] == "1"
                    var scales: [Float] = []
                    for frame in 0..<(o.warmup + o.frames) {
                        if frame == o.warmup {
                            r.waitUntilIdle()
                            r.timings.reset()
                            r.encoderTimings.reset()
                        }
                        provider.update(scene: scene, time: frameTime)
                        frameTime += 1.0 / 60.0
                        if moving {
                            let n = Float(frame)
                            cam.position = start.position + start.forward * benchDolly * n
                            let yp = start.yawPitch
                            cam.setYawPitch(yaw: yp.yaw + benchYaw * n * .pi / 180, pitch: yp.pitch)
                        }
                        try r.render(scene: scene, camera: cam, to: target)
                        if trace, frame >= o.warmup { scales.append(r.currentRenderScale) }
                    }
                    r.waitUntilIdle()
                    let gpu = r.timings.frameSamples
                    if trace {
                        for (i, ms) in gpu.enumerated() {
                            print(String(format: "trace %@ %d %.2f %.2f", name, i, ms, i < scales.count ? scales[i] : 0))
                        }
                    }
                    let cpu = r.timings.cpuSamples
                    let c = BenchCase(camera: name, moving: moving,
                                      gpuMean: gpu.isEmpty ? 0 : gpu.reduce(0, +) / Double(gpu.count),
                                      gpuMedian: percentile(gpu, 0.5), gpuP95: percentile(gpu, 0.95), gpuMax: gpu.max() ?? 0,
                                      cpuEncode: percentile(cpu, 0.5), renderScale: r.currentRenderScale,
                                      passes: r.settings.debug.perPassTiming ? r.timings.passes : [])
                    results.append(c)
                    print(pad(name, 9) + " " + pad(moving ? "motion" : "still", 6)
                          + String(format: " GPU mean %6.2f  p50 %6.2f  p95 %6.2f  max %6.2f ms   CPU %5.2f ms   scale %.2f",
                                 c.gpuMean, c.gpuMedian, c.gpuP95, c.gpuMax, c.cpuEncode, c.renderScale))
                    if r.diagnostics.encoderTiming { print(r.encoderTimings.table) }
                    fflush(stdout)
                    if let dir = o.benchImages {
                        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name)_\(moving ? "motion" : "still").png")
                        try ImageExport.writePNG(target, to: url, context: context)
                    }
                }
            }
            print(benchmarkTable(results))
            if let out = o.benchOut {
                try benchmarkTSV(results).write(toFile: out, atomically: true, encoding: .utf8)
            }
        } catch {
            fail("\(error)")
        }
    }
}

/// Human-readable summary: one row per camera and motion; per-pass columns when measured.
func benchmarkTable(_ results: [BenchCase]) -> String {
    var lines: [String] = []
    let passNames = results.first(where: { !$0.passes.isEmpty })?.passes.map(\.name) ?? []
    if passNames.isEmpty {
        lines.append("camera     motion   mean    p50    p95    max   CPU  scale")
        for c in results {
            lines.append(pad(c.camera, 10) + " " + pad(c.moving ? "motion" : "still", 6)
                         + String(format: " %6.1f %6.1f %6.1f %6.1f %5.2f  %.2f", c.gpuMean, c.gpuMedian, c.gpuP95, c.gpuMax,
                                c.cpuEncode, c.renderScale))
        }
        let worst = results.map(\.gpuMean).max() ?? 0
        let mean = results.isEmpty ? 0 : results.map(\.gpuMean).reduce(0, +) / Double(results.count)
        lines.append(String(format: "average %.1f ms, worst %.1f ms", mean, worst))
    } else {
        // Passes as rows, cases as columns; drop passes that cost nothing everywhere.
        let header = "pass".padding(toLength: 22, withPad: " ", startingAt: 0)
            + results.map { ($0.camera.prefix(7) + ($0.moving ? "*" : "")).padding(toLength: 9, withPad: " ", startingAt: 0) }.joined()
        lines.append(header)
        for name in passNames {
            let values = results.map { c in c.passes.first { $0.name == name }?.milliseconds ?? 0 }
            guard values.contains(where: { $0 >= 0.05 }) else { continue }
            lines.append(name.padding(toLength: 22, withPad: " ", startingAt: 0)
                         + values.map { String(format: "%-9.2f", $0) }.joined())
        }
        lines.append("total".padding(toLength: 22, withPad: " ", startingAt: 0)
                     + results.map { String(format: "%-9.2f", $0.gpuMean) }.joined())
        lines.append("(* = moving; per-pass command buffers, so the total is not the honest frame time)")
    }
    return lines.joined(separator: "\n")
}

func benchmarkTSV(_ results: [BenchCase]) -> String {
    var lines = ["camera\tmotion\tgpu_mean\tgpu_p50\tgpu_p95\tgpu_max\tcpu_encode\trender_scale\tpasses"]
    for c in results {
        let passes = c.passes.map { String(format: "%@=%.3f", $0.name as NSString, $0.milliseconds) }.joined(separator: ",")
        lines.append(String(format: "%@\t%@\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%@", c.camera as NSString,
                            (c.moving ? "motion" : "still") as NSString, c.gpuMean, c.gpuMedian, c.gpuP95, c.gpuMax,
                            c.cpuEncode, c.renderScale, passes as NSString))
    }
    return lines.joined(separator: "\n") + "\n"
}
