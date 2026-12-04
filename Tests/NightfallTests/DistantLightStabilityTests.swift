import XCTest
import Metal
import simd
@testable import Nightfall

/// City lights standing on the ground, seen at a grazing angle from a still
/// camera, must not flicker. The depth buffer is drawn with a new sub-pixel
/// jitter every frame and the lights are drawn after the temporal resolve, so
/// any part of their depth test or haze that follows the jitter shows up as
/// flicker that nothing averages away.
final class DistantLightStabilityTests: XCTestCase {
    private static let size = SIMD2(640, 360)

    /// Total luminance of the lights' own image, one value per frame (after `settle` frames).
    private func lightTotals(frames: Int, settle: Int) throws -> [Double] {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 0.4
        settings.distantLights.twinkle = 0
        settings.distantLights.flickerFraction = 0
        settings.post.starIntensity = 0
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0

        // A large flat ground, and a grid of street lamps 4 m above it from 600 m to 5 km away.
        let scene = Scene()
        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(0.2, 0.2, 0.2), roughness: 0.9))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20_000, 20_000)).mesh(name: "ground", material: ground)))
        var lights: [DistantLight] = []
        for row in 0..<60 {
            for col in -40...40 {
                let z = -600 - Float(row * row) * 1.2
                lights.append(DistantLight(position: SIMD3(Float(col) * 25, 4, z), color: SIMD3(1, 0.8, 0.6),
                                           intensity: 3000, size: 0.3, flickerSeed: Float(row * 81 + col + 40) / 5000))
            }
        }
        scene.distantLights = lights
        let camera = Camera.lookingAt(eye: SIMD3(0, 40, 0), target: SIMD3(0, 0, -2000))
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)

        var totals: [Double] = []
        for frame in 0..<(settle + frames) {
            try renderer.render(scene: scene, camera: camera, to: target)
            guard frame >= settle else { continue }
            renderer.waitUntilIdle()
            let direct = renderer.resources.texture(DistantLightsPass.directKey)
            totals.append(try luminanceSum(direct, context: context))
        }
        return totals
    }

    func testLightsOnTheGroundDoNotFlickerWithAStillCamera() throws {
        let totals = try lightTotals(frames: 16, settle: 16)
        let mean = totals.reduce(0, +) / Double(totals.count)
        XCTAssertGreaterThan(mean, 0, "the lights are drawn")
        // Frame-to-frame change of the total light, relative to the mean.
        var worst = 0.0
        for i in 1..<totals.count { worst = max(worst, abs(totals[i] - totals[i - 1]) / mean) }
        print("distant lights on the ground: worst frame-to-frame change \(worst * 100) %")
        XCTAssertLessThan(worst, 0.01, "the lights' total brightness changes from frame to frame")
    }

    private func luminanceSum(_ texture: MTLTexture, context: RenderContext) throws -> Double {
        let w = texture.width, h = texture.height, rowBytes = w * 8
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 4)
        var sum = 0.0
        for i in 0..<(w * h) {
            sum += Double(0.2126 * Float(p[4 * i]) + 0.7152 * Float(p[4 * i + 1]) + 0.0722 * Float(p[4 * i + 2]))
        }
        return sum
    }
}
