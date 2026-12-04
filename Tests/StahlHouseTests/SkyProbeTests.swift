import Foundation
import Metal
import Nightfall
import simd
@testable import StahlHouse
import XCTest

/// Measures the night sky of the real `stahl` scene in physical units: the
/// sky-view LUT (nits) towards the basin, Downtown and the ocean, and the
/// city emission map it is lit by. Prints the values and checks them against
/// photographs of Los Angeles from the hills (a luminous haze band on the
/// horizon over the city, a dark zenith).
final class SkyProbeTests: XCTestCase {
    func testStahlSkyGlow() throws {
        guard ProcessInfo.processInfo.environment["NF_SKY_PROBE"] != nil else {
            throw XCTSkip("set NF_SKY_PROBE=1 to measure the stahl sky (builds the whole scene)")
        }
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.gi.enabled = false
        settings.reflections.enabled = false
        if ProcessInfo.processInfo.environment["NF_PROBE_NOWATER"] != nil { settings.water.enabled = false }
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 30.0
        var config = StahlConfig()
        if let n = ProcessInfo.processInfo.environment["STAHL_NIGHT"], n == "hazy" { config.night = .hazy }
        let provider = StahlScene(config: config)
        let scene = try provider.makeScene()
        let env = scene.environment

        // Emission map statistics.
        if let id = env.cityEmissionMap, case .pixels(let bytes) = scene.textures[Int(id.index)].source {
            let tex = (width: scene.textures[Int(id.index)].width, height: scene.textures[Int(id.index)].height, pixels: bytes)
            let n = tex.width * tex.height
            var sum: Float = 0, peak: Float = 0, lit = 0
            tex.pixels.withUnsafeBytes { raw in
                let h = raw.bindMemory(to: Float16.self)
                for i in 0..<n {
                    let y = 0.2126 * Float(h[i * 4]) + 0.7152 * Float(h[i * 4 + 1]) + 0.0722 * Float(h[i * 4 + 2])
                    sum += y; peak = max(peak, y); if y > 0.02 { lit += 1 }
                }
            }
            print(String(format: "emission map %dx%d: mean %.4f nits, peak %.3f, lit texels (>0.02) %.1f%%, scale %.2f",
                         tex.width, tex.height, sum / Float(n), peak, Float(lit) / Float(n) * 100, env.cityEmissionScale))
        } else {
            print("emission map: none")
        }
        print("fog density \(env.fog.density) falloff \(env.fog.heightFalloff) base \(env.fog.baseHeight) g \(env.fog.anisotropy)")

        let camName = ProcessInfo.processInfo.environment["NF_PROBE_CAMERA"] ?? "terrace"
        let camera = provider.cameras[camName]!
        let target = try ImageExport.makeTarget(context: context, width: 480, height: 270)
        for _ in 0..<6 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        print(String(format: "camera %@ exposure %.4f (EV100 %.2f)", camName, camera.exposure, camera.ev100))

        let lutTex = renderer.resources.texture(.skyViewLUT)
        let lut = try AtmosphereProbe.readHalf(lutTex, context: context)
        func sky(_ bearing: Float, _ elevDeg: Float) -> Float {
            AtmosphereProbe.lutLuminance(lut, width: lutTex.width, height: lutTex.height,
                                         azimuth: bearing * .pi / 180, elevation: elevDeg * .pi / 180)
        }
        print(String(format: "zenith %.4f", sky(0, 89)))
        for (name, b) in [("downtown 117", Float(117)), ("basin 160", 160), ("south 190", 190), ("ocean 230", 230), ("north 0", 0)] {
            let row = [-2, 0, 1, 3, 6, 10, 20, 30].map { String(format: "%5.1f°:%.4f", $0, sky(b, $0)) }.joined(separator: "  ")
            print("LUT \(name): \(row)")
        }

        // Final HDR scene colour (after fog, before exposure) down the middle column.
        let color = renderer.resources.texture(.sceneColor)
        let px = try AtmosphereProbe.readHalf(color, context: context)
        let xf = Float(ProcessInfo.processInfo.environment["NF_PROBE_X"] ?? "0.5") ?? 0.5
        let x = min(color.width - 1, Int(xf * Float(color.width)))
        let r0 = Int(ProcessInfo.processInfo.environment["NF_PROBE_Y0"] ?? "0") ?? 0
        let r1 = Int(ProcessInfo.processInfo.environment["NF_PROBE_Y1"] ?? "\(color.height)") ?? color.height
        let rstep = Int(ProcessInfo.processInfo.environment["NF_PROBE_STEP"] ?? "\(max(1, color.height / 27))") ?? 10
        var rows: [String] = []
        for y in stride(from: r0, to: r1, by: rstep) {
            let c = px[y * color.width + x]
            rows.append(String(format: "y%3d %.4f", y, 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z))
        }
        print("sceneColor column (nits):\n  " + rows.joined(separator: "\n  "))

        // Depth and far fog down the same column (far fog is half resolution).
        let depth = renderer.resources.texture(.depth)
        let dbuf = try context.makeBuffer(length: depth.width * depth.height * 4, label: "depth readback")
        let cb = try context.makeCommandBuffer(label: "depth readback")
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: depth, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: depth.width, height: depth.height, depth: 1), to: dbuf, destinationOffset: 0,
                  destinationBytesPerRow: depth.width * 4, destinationBytesPerImage: depth.width * depth.height * 4)
        blit.endEncoding(); cb.commit(); cb.waitUntilCompleted()
        let dp = dbuf.contents().bindMemory(to: Float.self, capacity: depth.width * depth.height)
        let farS = try AtmosphereProbe.readHalf(renderer.resources.texture(.fogFarScatter), context: context)
        let farT = try AtmosphereProbe.readHalf(renderer.resources.texture(.fogFarTransmittance), context: context)
        let fw = renderer.resources.texture(.fogFarScatter).width
        let near = camera.nearPlane
        var lines: [String] = []
        for y in stride(from: r0, to: r1, by: rstep) {
            let d = dp[y * depth.width + x]
            let f = (y / 2) * fw + x / 2
            lines.append(String(format: "y%3d depth %.3g (lin %.0f m)  farEnd %.0f  farT %.3f  farS %.4f",
                                y, d, d > 0 ? near / d : -1, farS[f].w, farT[f].w,
                                0.2126 * farS[f].x + 0.7152 * farS[f].y + 0.0722 * farS[f].z))
        }
        print("depth / far fog column:\n  " + lines.joined(separator: "\n  "))
    }
}

/// GPU cost of the atmosphere passes on the real scene at 2560×1440. Setting variants are rendered in short
/// alternating blocks, so other work on the GPU affects them alike; prints the median and minimum per frame.
final class AtmosphereBenchTests: XCTestCase {
    func testAtmosphereTimings() throws {
        guard ProcessInfo.processInfo.environment["NF_ATMO_BENCH"] != nil else {
            throw XCTSkip("set NF_ATMO_BENCH=1 to time the atmosphere passes on the stahl scene")
        }
        let env = ProcessInfo.processInfo.environment
        let context = try RenderContext()
        var base = RenderSettings.high
        base.gi.enabled = env["NF_BENCH_GI"] != nil
        base.reflections.enabled = env["NF_BENCH_GI"] != nil
        base.debug.perPassTiming = false   // one command buffer per frame: honest totals
        var config = StahlConfig()
        if env["STAHL_NIGHT"] == "hazy" { config.night = .hazy }
        let provider = StahlScene(config: config)
        let scene = try provider.makeScene()
        let camera = provider.cameras[env["NF_PROBE_CAMERA"] ?? "terrace"]!
        let renderer = try Renderer(context: context, settings: base)
        renderer.fixedTimeStep = 1.0 / 30.0
        let target = try ImageExport.makeTarget(context: context, width: 2560, height: 1440)

        // Per-pass times are unreliable when command buffers overlap on the GPU, so each part is
        // measured as the drop in total GPU frame time when it is switched off.
        var variants: [(String, RenderSettings)] = [("default", base)]
        var noFog = base; noFog.volumetrics.enabled = false; variants.append(("fog off", noFog))
        var noFar = base; noFar.volumetrics.farRaymarch = false; variants.append(("farFog off", noFar))
        var noRT = base; noRT.volumetrics.rayTracedShadowFallback = false; variants.append(("fog RT shadows off", noRT))
        var grid = base; grid.volumetrics.froxelGrid = SIMD3(120, 66, 48); variants.append(("froxels 120x66x48", grid))
        var steps = base; steps.volumetrics.farSteps = 16; variants.append(("farSteps 16", steps))
        var noDL = base; noDL.distantLights.enabled = false; variants.append(("distantLights off", noDL))
        var noPano = base; noPano.distantLights.panorama = false; variants.append(("panorama off", noPano))
        var noSky = base; noSky.clouds.enabled = false; variants.append(("clouds off", noSky))
        var frames: [String: [Double]] = [:]
        for _ in 0..<30 { try renderer.render(scene: scene, camera: camera, to: target) }
        for _ in 0..<5 {
            for (name, s) in variants {
                renderer.settings = s
                for i in 0..<12 {
                    try renderer.render(scene: scene, camera: camera, to: target)
                    renderer.waitUntilIdle()
                    if i >= 4 { frames[name, default: []].append(renderer.timings.lastFrameMilliseconds) }
                }
            }
        }
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }
        let reference = median(frames["default"] ?? [])
        for (name, _) in variants {
            let m = median(frames[name] ?? [])
            print(String(format: "bench %@ frame %.2f ms (median), %+.2f ms vs default, min %.2f",
                         name.padding(toLength: 20, withPad: " ", startingAt: 0), m, m - reference,
                         (frames[name] ?? []).min() ?? 0))
        }
    }
}

/// Readback helpers (copies of the ones in NightfallTests/AtmosphereTests).
enum AtmosphereProbe {
    static func readHalf(_ texture: MTLTexture, context: RenderContext) throws -> [SIMD4<Float>] {
        let w = texture.width, h = texture.height
        let buffer = try context.makeBuffer(length: w * h * 8, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: w * 8, destinationBytesPerImage: w * h * 8)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 4)
        return (0..<(w * h)).map { SIMD4(Float(p[$0 * 4]), Float(p[$0 * 4 + 1]), Float(p[$0 * 4 + 2]), Float(p[$0 * 4 + 3])) }
    }

    static func lutLuminance(_ lut: [SIMD4<Float>], width: Int, height: Int, azimuth: Float, elevation: Float) -> Float {
        var u = (azimuth / (2 * .pi)).truncatingRemainder(dividingBy: 1)
        if u < 0 { u += 1 }
        let v = 0.5 - 0.5 * (elevation < 0 ? -1 : 1) * sqrt(abs(elevation) / (.pi / 2))
        let x = min(width - 1, max(0, Int(u * Float(width))))
        let y = min(height - 1, max(0, Int(v * Float(height))))
        let c = lut[y * width + x]
        return simd_dot(SIMD3(c.x, c.y, c.z), SIMD3(0.2126, 0.7152, 0.0722))
    }
}
