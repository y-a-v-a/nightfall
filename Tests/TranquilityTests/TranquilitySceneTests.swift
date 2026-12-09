import DemoKit
import Metal
import Nightfall
@testable import Tranquility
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
