import Foundation
import Nightfall
import simd
@testable import StahlHouse
import XCTest

/// Builds the whole `stahl` scene once (house, hillside and city) and checks it as a unit.
final class SceneTests: XCTestCase {
    private static var cached: (scene: Scene, provider: StahlScene, seconds: Double)?

    private func full() throws -> (scene: Scene, provider: StahlScene, seconds: Double) {
        if let c = Self.cached { return c }
        let provider = StahlScene(config: StahlConfig())
        let t0 = Date()
        let scene = try provider.makeScene()
        let c = (scene, provider, Date().timeIntervalSince(t0))
        Self.cached = c
        return c
    }

    func testBuildsValidAndInBudget() throws {
        let (scene, _, seconds) = try full()
        try scene.validate()
        #if !DEBUG
        XCTAssertLessThan(seconds, 5, "scene must build in under 5 s")
        #endif
        let triangles = scene.meshes.reduce(0) { $0 + $1.indices.count / 3 }
        XCTAssertGreaterThan(triangles, 2_000_000)
        XCTAssertLessThan(triangles, 6_000_000)
        XCTAssertGreaterThanOrEqual(scene.distantLights.count, 1_000_000)
        XCTAssertLessThanOrEqual(scene.distantLights.count, 3_000_000)
        XCTAssertGreaterThanOrEqual(scene.areaLights.count, 12)
        XCTAssertLessThanOrEqual(scene.areaLights.count, 25)
        let draws = scene.instances.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
        XCTAssertLessThan(draws, 400)
    }

    /// Every distant light (city and hillside) falls inside the emission map rectangle.
    func testAllDistantLightsInsideEmissionMap() throws {
        let (scene, _, _) = try full()
        let lo = scene.environment.cityEmissionBoundsMin, hi = scene.environment.cityEmissionBoundsMax
        let outside = scene.distantLights.filter {
            $0.position.x < lo.x || $0.position.x > hi.x || $0.position.z < lo.y || $0.position.z > hi.y
        }
        XCTAssertEqual(outside.count, 0)
    }

    /// `update` moves the aircraft and flickers the fire.
    func testUpdateAnimates() throws {
        let (scene, provider, _) = try full()
        let planes = scene.instances.indices.filter { scene.instances[$0].name == "aircraft.nav" }
        XCTAssertFalse(planes.isEmpty)
        provider.update(scene: scene, time: 10)
        let a = planes.map { scene.instances[$0].transform.columns.3 }
        let fireA = scene.areaLights.map(\.luminance)
        provider.update(scene: scene, time: 12.5)
        let b = planes.map { scene.instances[$0].transform.columns.3 }
        let fireB = scene.areaLights.map(\.luminance)
        // Jets cover hundreds of metres in 2.5 s; the circling helicopters at least a few.
        let moved = zip(a, b).filter { simd_distance($0, $1) > 5 }.count
        XCTAssertEqual(moved, planes.count, "every aircraft moves in 2.5 s")
        XCTAssertNotEqual(fireA, fireB, "fire flicker changes some area light")
    }
}
