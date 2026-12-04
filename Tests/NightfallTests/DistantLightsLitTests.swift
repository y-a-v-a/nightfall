import XCTest
import simd
@testable import Nightfall

/// The city lights are drawn straight onto `distantLights.lit`, a copy of the temporal resolve's
/// output that the resolve writes in its own pass. These tests check three things:
/// - very bright lights piled onto the same pixels stay finite (the point shader adds to the
///   pixel by hand and clamps, instead of fixed-function blending that would overflow);
/// - the clean picture kept for the temporal history has no lights in it;
/// - when the resolve does not write the copy (native upscaling), the lights pass makes it
///   itself, and the lights look the same.
final class DistantLightsLitTests: XCTestCase {
    private static let size = SIMD2(320, 180)

    private func render(mode: RenderSettings.Upscaling.Mode, lights: [DistantLight])
        throws -> (lights: [SIMD4<Float>], clean: [SIMD4<Float>]) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.mode = mode
        settings.upscaling.renderScale = mode == .native ? 1 : 0.5
        settings.distantLights.twinkle = 0
        settings.distantLights.flickerFraction = 0
        settings.post.starIntensity = 0
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        _ = scene.add(Material(name: "unused"))       // a scene needs a material
        scene.distantLights = lights
        scene.environment.fog.density = 0
        var camera = Camera.lookingAt(eye: .zero, target: SIMD3(0, 0, -1500))
        camera.focalLength = 50
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)
        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try distantLightsImage(renderer, context: context)
        let clean = try readRGBA16Float(renderer.resources.texture(.sceneColorHistory), context: context)
        return (image.pixels, clean)
    }

    private func luminance(_ v: SIMD4<Float>) -> Double { Double(0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z) }

    func testPiledUpBrightLightsStayFiniteAndOutOfTheHistory() throws {
        // 40 lights at almost the same spot, each bright enough to fill a 16-bit float pixel.
        let lights = (0..<40).map { i in
            DistantLight(position: SIMD3(Float(i % 4) * 0.02, Float(i / 4) * 0.02, -1500), color: SIMD3(1, 0.9, 0.8),
                         intensity: 5e9)
        }
        let r = try render(mode: .taa, lights: lights)
        var peak: Float = 0
        for v in r.lights {
            XCTAssertTrue(v.x.isFinite && v.y.isFinite && v.z.isFinite, "a pixel overflowed")
            peak = max(peak, v.x, v.y, v.z)
        }
        XCTAssertGreaterThan(peak, 1000, "the lights are drawn")
        XCTAssertLessThanOrEqual(peak, 60000, "a pixel went past the clamp")
        let cleanPeak = r.clean.map(luminance).max() ?? 0
        XCTAssertLessThan(cleanPeak, 1, "the lights got into the temporal history")
    }

    func testLightsLookTheSameWhenTheLightsPassMakesTheCopyItself() throws {
        let lights = (0..<30).map { i in
            DistantLight(position: SIMD3(Float(i % 6) * 60 - 150, Float(i / 6) * 40 - 80, -1500), color: SIMD3(1, 0.8, 0.6),
                         intensity: 2e5)
        }
        let taa = try render(mode: .taa, lights: lights)          // the temporal resolve writes the copy
        let native = try render(mode: .native, lights: lights)    // the lights pass copies it
        let a = taa.lights.reduce(0) { $0 + luminance($1) }
        let b = native.lights.reduce(0) { $0 + luminance($1) }
        print("distant lights total: copy written by the temporal resolve \(a), by the lights pass \(b)")
        XCTAssertGreaterThan(a, 0, "the lights are drawn")
        XCTAssertEqual(b / a, 1, accuracy: 0.01)
    }
}
