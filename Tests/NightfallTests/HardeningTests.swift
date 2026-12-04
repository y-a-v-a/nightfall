import XCTest
import Metal
import simd
@testable import Nightfall

/// A history pair whose producer was switched off this frame is not valid
/// history next frame.
final class HistoryValidityTests: XCTestCase {
    func testSwitchedOffProducersDoNotLeaveValidHistory() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        let keys: [TextureKey] = ["refl.accum", "gi.accum", .fogFarScatter]
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        for key in keys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) after normal frames") }
        renderer.pass(ReflectionPass.self)?.isEnabled = false
        renderer.settings.gi.enabled = false
        renderer.settings.volumetrics.enabled = false
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        for key in keys { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) while its producer is off") }
        renderer.pass(ReflectionPass.self)?.isEnabled = true
        renderer.settings.gi.enabled = true
        renderer.settings.volumetrics.enabled = true
        try renderer.render(scene: scene, camera: camera, to: target)
        for key in keys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) once written again") }
        renderer.waitUntilIdle()
    }
}

/// Caches of scene content (irradiance cache, city light pyramid, distant
/// light panorama) are keyed on the upload, not on `Scene.revision`, which
/// two different scenes can share.
final class SceneIdentityTests: XCTestCase {
    func testTwoScenesWithTheSameRevisionGetDifferentUploads() throws {
        let context = try RenderContext()
        let a = RenderSmokeTests().makeScene()
        let b = RenderSmokeTests().makeScene()
        XCTAssertEqual(a.revision, b.revision, "the premise: revisions are per scene")
        let renderer = try Renderer(context: context, settings: .low)
        let first = try renderer.prepare(scene: a).uploadID
        let second = try renderer.prepare(scene: b).uploadID
        let again = try renderer.prepare(scene: a).uploadID
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(second, again)
        XCTAssertNotEqual(first, again, "uploading the same scene again is a new upload")
    }
}
