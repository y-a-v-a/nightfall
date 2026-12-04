import XCTest
import simd
@testable import Nightfall

/// Far procedural windows (city buildings) must not blink with a still
/// camera. Each window cell here is about one render pixel. The projection
/// gets a new sub-pixel jitter every frame, so a single sample per pixel
/// lands on different windows each frame. The total light of the picture then
/// jumps, and the temporal filter cannot hold it while the camera moves.
/// Averaging the pattern over the pixel (nf_procedural_windows_filtered)
/// keeps it steady.
final class ProceduralWindowStabilityTests: XCTestCase {
    private static let size = SIMD2(640, 360)

    func testFarWindowsKeepTheirTotalLightFromFrameToFrame() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 0.4
        settings.post.grain = 0
        settings.post.dither = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0

        // A big flat face covered in windows, seen straight from above, 300 m away.
        let scene = Scene()
        var material = Material(name: "facade", baseColor: SIMD3(0.05, 0.05, 0.05), roughness: 0.8)
        var windows = ProceduralWindows()
        windows.luminance = 40
        material.proceduralWindows = windows
        let facade = scene.add(material)
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(4000, 4000)).mesh(name: "facade", material: facade)))
        scene.environment.fog.density = 0
        let camera = Camera.lookingAt(eye: SIMD3(0, 300, 0), target: SIMD3(0, 0, 0), up: SIMD3(0, 0, -1))
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)

        var totals: [Double] = []
        for frame in 0..<24 {
            try renderer.render(scene: scene, camera: camera, to: target)
            guard frame >= 8 else { continue }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            var sum = 0.0
            for k in 0..<(image.width * image.height) {
                let g = Double(image.pixels[4 * k + 1]) / 255
                sum += g * g * 2.2   // rough linear light; only frame-to-frame ratios matter
            }
            totals.append(sum)
        }
        let mean = totals.reduce(0, +) / Double(totals.count)
        XCTAssertGreaterThan(mean / Double(Self.size.x * Self.size.y), 0.002, "the windows are visible")
        var worst = 0.0
        for i in 1..<totals.count { worst = max(worst, abs(totals[i] - totals[i - 1]) / mean) }
        print("far procedural windows: mean level \(mean / Double(Self.size.x * Self.size.y))")
        print("far procedural windows: worst frame-to-frame change of the total light \(worst * 100) %")
        // One sample per pixel: 0.28 %. Averaged over the pixel: 0.085 %.
        XCTAssertLessThan(worst, 0.0015, "far windows blink with the jitter")
    }
}
