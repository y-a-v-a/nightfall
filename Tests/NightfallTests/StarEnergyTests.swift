import XCTest
import Metal
import simd
@testable import Nightfall

/// Diffraction stars only move a light's energy from its core into its spikes:
/// the light in the picture is the same with stars off, at their physical
/// strength, and far past the cap on what spikes may take.
final class StarEnergyTests: XCTestCase {
    private static let size = SIMD2(1280, 720)
    private static let lightPosition = SIMD3<Float>(0, 0, -2000)

    /// Sum of the distant lights' own image (core + spikes), the part of it farther
    /// than 4 px from the light, and the number of lit pixels farther than 12 px
    /// (only spikes reach that far).
    private func render(starIntensity: Float, intensity: Float) throws -> (total: Double, outside: Double, far: Int) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.post.starIntensity = starIntensity
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        _ = scene.add(Material(name: "unused"))       // a scene needs a material
        scene.distantLights = [DistantLight(position: Self.lightPosition, color: SIMD3(1, 0.8, 0.6), intensity: intensity)]
        // Clear air: the default haze would dim a light 2 km away to about 5 %.
        scene.environment.fog.density = 0
        var camera = Camera.lookingAt(eye: .zero, target: Self.lightPosition)
        camera.focalLength = 50
        camera.aperture = 11                       // stopped down: strong spikes
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)
        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let direct = renderer.resources.texture(DistantLightsPass.directKey)
        let values = try readRGBA16(direct, context: context)
        let centre = SIMD2<Float>(Float(direct.width), Float(direct.height)) * 0.5
        var total = 0.0, outside = 0.0, peak = 0.0
        var lum = [Double](repeating: 0, count: values.count)
        for (i, v) in values.enumerated() {
            lum[i] = Double(0.2126 * v.x + 0.7152 * v.y + 0.0722 * v.z)
            total += lum[i]
            peak = max(peak, lum[i])
        }
        var far = 0
        for y in 0..<direct.height {
            for x in 0..<direct.width {
                let l = lum[y * direct.width + x]
                let d = simd_distance(SIMD2(Float(x) + 0.5, Float(y) + 0.5), centre)
                if d > 4 { outside += l }
                if d > 12 && l > 1e-6 * peak { far += 1 }
            }
        }
        return (total, outside, far)
    }

    func testStarsConserveTheLightsEnergy() throws {
        for intensity: Float in [2e5, 2e6] {
            let off = try render(starIntensity: 0, intensity: intensity)
            let physical = try render(starIntensity: 1, intensity: intensity)
            let capped = try render(starIntensity: 200, intensity: intensity)
            XCTAssertGreaterThan(off.total, 0, "the light is drawn")
            XCTAssertEqual(off.far, 0, "intensity \(intensity): without stars nothing reaches 12 px")
            // Spikes reach past 12 px: at physical strength only on the brighter light.
            XCTAssertGreaterThan(capped.far, 20, "intensity \(intensity): spikes are drawn")
            if intensity >= 2e6 { XCTAssertGreaterThan(physical.far, 20, "intensity \(intensity): spikes are drawn") }
            for (name, r) in [("physical", physical), ("capped", capped)] {
                let ratio = r.total / off.total
                print("intensity \(intensity), \(name) stars: total / stars-off total = \(ratio), outside 4 px \(r.outside / r.total), far pixels \(r.far)")
                XCTAssertEqual(ratio, 1, accuracy: 0.02, "intensity \(intensity), \(name) stars change the light's energy")
            }
            // 200 times the physical strength: the spikes take at most about half the light.
            XCTAssertLessThan(capped.outside / capped.total, 0.55)
        }
    }

    private func readRGBA16(_ texture: MTLTexture, context: RenderContext) throws -> [SIMD4<Float>] {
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
        return (0..<(w * h)).map { SIMD4(Float(p[$0 * 4]), Float(p[$0 * 4 + 1]), Float(p[$0 * 4 + 2]), Float(p[$0 * 4 + 3])) }
    }
}
