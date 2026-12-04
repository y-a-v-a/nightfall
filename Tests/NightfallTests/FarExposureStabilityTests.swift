import XCTest
import simd
@testable import Nightfall

/// The double exposure (`Post.farExposureOffset`) brightens what is far away.
/// Thin near objects in front of the far field (window frames in front of the
/// city) must not flicker with a still camera. The gain depends on depth, and
/// the depth is drawn with a new sub-pixel jitter every frame. If the gain is
/// applied after the temporal resolve, it is read at the wrong place each
/// frame and the edges flicker in step with the jitter.
final class FarExposureStabilityTests: XCTestCase {
    private static let size = SIMD2(320, 180)

    /// Mean flicker (second difference in time, 8-bit luma) over the edge pixels, and the far field's mean level.
    private func measure(farStops: Float) throws -> (flicker: Double, farLevel: Double) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 0.4
        settings.post.farExposureOffset = farStops
        settings.post.farExposureStart = 40
        settings.post.farExposureEnd = 400
        settings.post.grain = 0
        settings.post.dither = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0

        // A glowing wall 1 km away, and thin dark bars (a window frame) 4 m in front of the camera.
        let scene = Scene()
        let wall = scene.add(Material.emissive(name: "wall", color: SIMD3(1, 1, 1), nits: 2))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(4000, 4000, 1), center: SIMD3(0, 0, -1000))
            .mesh(name: "wall", material: wall)))
        let frame = scene.add(Material(name: "frame", baseColor: SIMD3(0.02, 0.02, 0.02), roughness: 0.9))
        for i in -3...3 {
            scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(0.013, 4, 0.05), center: SIMD3(Float(i) * 0.37 + 0.011, 0, -4))
                .mesh(name: "bar\(i)", material: frame)))
        }
        scene.environment.fog.density = 0
        let camera = Camera.lookingAt(eye: SIMD3(0, 0, 0), target: SIMD3(0, 0, -10))
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)

        var lumas: [[Double]] = []
        for i in 0..<40 {
            try renderer.render(scene: scene, camera: camera, to: target)
            guard i >= 24 else { continue }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            var y = [Double](repeating: 0, count: image.width * image.height)
            for k in 0..<y.count {
                let r = Double(image.pixels[4 * k]), g = Double(image.pixels[4 * k + 1]), b = Double(image.pixels[4 * k + 2])
                y[k] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
            lumas.append(y)
        }
        // Edge pixels: those that differ from the far field's level in the last frame (the bars and their edges).
        let last = lumas[lumas.count - 1]
        let farLevel = last.sorted()[last.count / 2]
        var sum = 0.0, count = 0
        for k in 0..<last.count where abs(last[k] - farLevel) > 2 {
            for t in 2..<lumas.count { sum += 0.5 * abs(lumas[t][k] - 2 * lumas[t - 1][k] + lumas[t - 2][k]) }
            count += lumas.count - 2
        }
        return (count > 0 ? sum / Double(count) : 0, farLevel)
    }

    func testFarFieldEdgesDoNotFlickerWithAStillCamera() throws {
        let off = try measure(farStops: 0)
        let on = try measure(farStops: 1)
        print("double exposure edges: flicker \(on.flicker) levels with, \(off.flicker) without; far level \(off.farLevel) -> \(on.farLevel)")
        XCTAssertGreaterThan(on.farLevel, off.farLevel + 10, "the far field is brighter with the double exposure")
        XCTAssertGreaterThan(off.farLevel, 20, "the far field is visible")
        // The double exposure may add a little flicker at the edges (they are brighter), not jitter-pattern flicker.
        XCTAssertLessThan(on.flicker, max(2 * off.flicker, 0.3), "the far-field gain flickers along near silhouettes")
    }
}
