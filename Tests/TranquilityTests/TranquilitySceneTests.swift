import DemoKit
import Metal
import Nightfall
@testable import Tranquility
import simd
import XCTest

/// The Tranquility placeholder scene builds, validates and renders a lit frame.
final class TranquilitySceneTests: XCTestCase {
    func testSceneValidates() throws {
        let provider = TranquilityScene()
        let scene = try provider.makeScene()
        XCTAssertNoThrow(try scene.validate())
        XCTAssertNotNil(provider.cameras[provider.defaultCamera])
        XCTAssertGreaterThanOrEqual(provider.flythroughStops.count, 2)
    }

    /// Every stop of the walk-round stands above the ground, outside the lander, and the path is a real loop.
    func testFlythroughWalksRoundTheSiteAboveTheGround() {
        let stops = TranquilityCameras.flythrough
        XCTAssertGreaterThanOrEqual(stops.count, 8)
        for (i, stop) in stops.enumerated() {
            let ground = LunarTerrain.shared.height(x: stop.position.x, z: stop.position.z)
            XCTAssertGreaterThan(stop.position.y - ground, 1.0, "stop \(i) is too close to the ground")
            XCTAssertLessThan(stop.position.y - ground, 2.2, "stop \(i) is not at eye height")
            let distance = simd_length(SIMD2(stop.position.x, stop.position.z))
            XCTAssertGreaterThan(distance, 8, "stop \(i) is inside the keep-out ring round the descent stage")
        }
        // The stops go once round the descent stage: the bearings from it sweep close to a full turn.
        var swept: Float = 0
        for i in stops.indices {
            let a = stops[i].position, b = stops[(i + 1) % stops.count].position
            var d = atan2(b.x, -b.z) - atan2(a.x, -a.z)
            if d > .pi { d -= 2 * .pi }
            if d < -.pi { d += 2 * .pi }
            swept += d
        }
        XCTAssertEqual(abs(swept), 2 * .pi, accuracy: 0.01)
    }

    /// At night the daylight cameras open up about 13 stops for earthlight; the positions stay.
    func testNightCamerasAreExposedForEarthlight() throws {
        let day = TranquilityCameras.all(for: .day), night = TranquilityCameras.all(for: .night)
        XCTAssertEqual(Set(day.keys), Set(night.keys))
        func ev100(_ c: Camera) -> Float { log2(c.aperture * c.aperture / c.shutter) - log2(c.iso / 100) }
        let d = try XCTUnwrap(day["hero"]), n = try XCTUnwrap(night["hero"])
        XCTAssertEqual(d.position, n.position)
        XCTAssertEqual(ev100(d), 13.3, accuracy: 0.3)     // f/8, 1/250 s, ISO 160
        XCTAssertEqual(ev100(n), 1.0, accuracy: 0.1)
        for (name, camera) in night { XCTAssertLessThan(ev100(camera), 4, "\(name) is still exposed for sunlight at night") }
    }

    /// The Earth sits inside the frame of both Earth cameras.
    func testEarthCamerasFrameTheEarth() throws {
        let earth = TranquilityConfig().earthDirection
        for name in ["earth", "earthrise"] {
            let camera = try XCTUnwrap(TranquilityCameras.all[name])
            let angle = acos(min(1, simd_dot(simd_normalize(camera.forward), earth))) * 180 / .pi
            // Half the vertical field of a 36 x 20.25 mm frame, less the Earth's 1 degree radius.
            let halfField = atan(10.125 / camera.focalLength) * 180 / .pi
            XCTAssertLessThan(angle, halfField - 1, "\(name): the Earth is \(angle) degrees off axis")
        }
    }

    /// Renders a small frame headless through every pass: not black, no NaN in HDR colour.
    func testRendersALitFrame() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 30.0
        let provider = TranquilityScene()
        let scene = try provider.makeScene()
        let camera = try XCTUnwrap(provider.cameras["hero"])
        let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)
        for _ in 0..<8 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()

        let image = try ImageExport.read(target, context: context)
        var sum = 0
        for i in stride(from: 0, to: image.pixels.count, by: 4) {
            sum += Int(image.pixels[i]) + Int(image.pixels[i + 1]) + Int(image.pixels[i + 2])
        }
        let mean = Double(sum) / Double(image.width * image.height * 3)
        XCTAssertGreaterThan(mean, 10, "the final image is (nearly) black")

        for key in [TextureKey.sceneColor, .resolved] {
            let nonFinite = try countNonFinite(renderer.resources.texture(key), context: context)
            XCTAssertEqual(nonFinite, 0, "\(key.rawValue) has \(nonFinite) NaN/Inf values")
        }
    }

    /// Non-finite channel values in an rgba16Float texture.
    private func countNonFinite(_ texture: MTLTexture, context: RenderContext) throws -> Int {
        XCTAssertEqual(texture.pixelFormat, .rgba16Float)
        let w = texture.width, h = texture.height, rowBytes = w * 8
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "Probe")
        let cb = try context.makeCommandBuffer(label: "Probe")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                  sourceSize: MTLSize(width: w, height: h, depth: 1), to: buffer, destinationOffset: 0,
                  destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float16.self), count: w * h * 4)
        return values.reduce(0) { $0 + ($1.isFinite ? 0 : 1) }
    }
}
