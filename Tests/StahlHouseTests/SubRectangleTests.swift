import Foundation
import Metal
@testable import Nightfall
import simd
@testable import StahlHouse
import XCTest

/// Dynamic resolution renders into the top-left part of textures allocated
/// at the largest scale (docs/ARCHITECTURE.md, "Render-size textures"). The
/// rest of each texture holds stale data and must never reach the picture.
///
/// The check: render the same frames twice, once with that unused part filled
/// with huge values (and depth at the near plane) and once with zeros (depth
/// at the far plane), while the scale steps up and down. Any pass that reads
/// outside the valid region makes the two pictures differ. The scenes cover
/// every pass that reads render-size textures: water, glass, mirrors, fog,
/// clouds, GI, reflections, distant lights, depth of field.
final class SubRectangleTests: XCTestCase {
    private static let size = SIMD2(320, 180)

    func testStahlUnusedRegionDoesNotLeak() throws {
        let provider = StahlScene(config: StahlConfig())
        let scene = try provider.makeScene()
        scene.environment.clouds.coverage = 0.5          // the clear night has no clouds
        for name in ["pool", "shulman", "interior"] {
            try check(scene: scene, camera: try XCTUnwrap(provider.cameras[name]), name: "stahl \(name)")
        }
    }

    func testForwardSceneUnusedRegionDoesNotLeak() throws {
        let provider = ForwardTestScene()
        let scene = try provider.makeScene()
        for name in ["pool", "poolgrazing", "glassgrazing"] {
            try check(scene: scene, camera: try XCTUnwrap(provider.cameras[name]), name: "forward \(name)")
        }
    }

    private func check(scene: Scene, camera: Camera, name: String) throws {
        let a = try render(scene: scene, camera: camera, fill: .loud)
        let b = try render(scene: scene, camera: camera, fill: .alternate)
        var worst = 0, differing = 0, clipped = 0
        for i in 0..<a.count where i % 4 != 3 {
            let d = abs(Int(a[i]) - Int(b[i]))
            worst = max(worst, d)
            if d > 8 { differing += 1 }
            if a[i] == 255 && b[i] != 255 { clipped += 1 }
        }
        let channels = a.count / 4 * 3
        print("\(name): worst difference \(worst), \(differing) of \(channels) channels differ by > 8, \(clipped) clipped only with the loud fill")
        // A leak shows as a band along the right or bottom edge (hundreds of
        // channels) or as clipped pixels. A few isolated differences are the
        // renderer's own run-to-run noise (GPU atomics in light lists).
        XCTAssertLessThan(differing, channels / 2000, "\(name): the unused region leaks into the output")
        XCTAssertLessThan(clipped, 20, "\(name): the huge fill value reached the output")
    }

    private func render(scene: Scene, camera: Camera, fill: RenderDiagnostics.UnusedRegionFill) throws -> [UInt8] {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.minScale = 0.4
        settings.dynamicResolution.maxScale = 0.67
        settings.dynamicResolution.step = 0.05
        settings.upscaling.jitterSequenceLength = 1
        let renderer = try Renderer(context: context, settings: settings)
        renderer.diagnostics.unusedRegionFill = fill
        renderer.fixedTimeStep = 1.0 / 30.0
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)
        var cam = camera
        try renderer.render(scene: scene, camera: cam, to: target)
        let controller = try XCTUnwrap(renderer.dynamicResolutionController)
        for level in [0, 2, 5, 1, 4, 0, 3] {
            controller.force(levelIndex: level)
            for _ in 0..<3 {
                cam.position.x += 0.01                   // a little motion: reprojection is used
                try renderer.render(scene: scene, camera: cam, to: target)
            }
        }
        renderer.waitUntilIdle()
        return try ImageExport.read(target, context: context).pixels
    }
}
