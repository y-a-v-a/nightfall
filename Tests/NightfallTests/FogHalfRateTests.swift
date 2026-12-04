import XCTest
import simd
@testable import Nightfall

/// `Volumetrics.halfRateLighting`: the fog lights half of its froxels each
/// frame and carries the rest over from last frame. The picture must match
/// full-rate lighting, both standing still and right after the camera turns
/// (froxels that just came into view have no history and must be lit anyway).
final class FogHalfRateTests: XCTestCase {
    private static let size = SIMD2(320, 180)

    private func render(halfRate: Bool) throws -> (still: ImageExport.Image, turned: ImageExport.Image) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 0.5
        settings.volumetrics.halfRateLighting = halfRate
        settings.post.grain = 0
        settings.post.dither = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0

        // Thick ground fog lit by two lamps, so the lit haze fills much of the picture.
        let scene = Scene()
        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(0.1, 0.1, 0.1), roughness: 0.9))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(400, 400)).mesh(name: "ground", material: ground)))
        scene.add(AreaLight(shape: .disk(radius: 0.2), transform: simd_float4x4(translation: SIMD3(-3, 3, -12)), luminance: 20000))
        scene.add(AreaLight(shape: .disk(radius: 0.2), transform: simd_float4x4(translation: SIMD3(6, 2, -25)), luminance: 20000))
        scene.environment.fog.density = 0.02
        scene.environment.fog.heightFalloff = 0.05
        scene.environment.fog.baseHeight = 0

        var camera = Camera.lookingAt(eye: SIMD3(0, 1.7, 0), target: SIMD3(0, 1.5, -10))
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)
        for _ in 0..<48 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let still = try ImageExport.read(target, context: context)
        // Turn 25 degrees in one frame: a quarter of the froxels are new.
        camera = Camera.lookingAt(eye: SIMD3(0, 1.7, 0), target: SIMD3(0, 1.5, -10) + SIMD3(4.7, 0, 0))
        try renderer.render(scene: scene, camera: camera, to: target)
        renderer.waitUntilIdle()
        let turned = try ImageExport.read(target, context: context)
        return (still, turned)
    }

    /// PSNR over the columns from `fromX` (fraction of the width) to the right edge.
    private func psnr(_ a: ImageExport.Image, _ b: ImageExport.Image, fromX: Double = 0) -> Double {
        var se = 0.0, n = 0
        let x0 = Int(Double(a.width) * fromX)
        for y in 0..<a.height {
            for x in x0..<a.width {
                let i = y * a.width + x
                for c in 0..<3 {
                    let d = Double(a.pixels[4 * i + c]) - Double(b.pixels[4 * i + c])
                    se += d * d
                }
                n += 3
            }
        }
        let mse = se / Double(max(n, 1))
        return mse > 0 ? 10 * log10(255 * 255 / mse) : 99
    }

    func testHalfRateFogMatchesFullRate() throws {
        let full = try render(halfRate: false)
        let half = try render(halfRate: true)
        let still = psnr(full.still, half.still)
        // The camera turned right: the right edge of the picture just came into view.
        let revealed = psnr(full.turned, half.turned, fromX: 0.75)
        print("fog half rate vs full rate: still \(still) dB, newly revealed edge after a turn \(revealed) dB")
        XCTAssertGreaterThan(still, 50, "half-rate fog differs from full-rate fog")
        // Correct: identical (99 dB). Lit-anyway check missing: about 58 dB.
        XCTAssertGreaterThan(revealed, 75, "froxels that just came into view are missing or wrong")
    }
}
