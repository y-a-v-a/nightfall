@testable import DemoKit
import Nightfall
import simd
import XCTest

/// The fly-through path (Flythrough.swift).
final class FlythroughTests: XCTestCase {
    private func key(_ x: Float, _ y: Float, _ z: Float) -> Camera {
        var c = Camera()
        c.position = SIMD3(x, y, z)
        return c
    }

    func testPathPassesThroughTheStops() {
        let keys = [key(0, 2, 0), key(10, 0.3, 0), key(20, 1.5, 5), key(0, 300, 40)]
        for (i, k) in keys.enumerated() {
            let c = Flythrough.camera(keys: keys, start: Camera(), at: Double(i) * Flythrough.secondsPerStop)
            XCTAssertLessThan(simd_distance(c.position, k.position), 1e-3, "stop \(i)")
        }
    }

    func testPathNeverDipsBelowItsStops() {
        // A high stop before a low one: the plain spline undershoots the low stop's height.
        let keys = [key(0, 1.6, 0), key(8, 0.3, 2), key(14, 1.5, 6), key(0, 300, 60)]
        for step in 0..<400 {
            let time = Double(step) / 400 * Double(keys.count) * Flythrough.secondsPerStop
            let i = Int(time / Flythrough.secondsPerStop) % keys.count
            let floor = min(keys[i].position.y, keys[(i + 1) % keys.count].position.y)
            let y = Flythrough.camera(keys: keys, start: Camera(), at: time).position.y
            XCTAssertGreaterThanOrEqual(y, floor - 1e-4, "t = \(time)")
        }
    }

    func testFewerThanTwoStopsIsNoPath() {
        XCTAssertThrowsError(try Flythrough(stops: [], start: Camera()))
        XCTAssertThrowsError(try Flythrough(stops: [key(0, 1, 0)], start: Camera()))
        XCTAssertNoThrow(try Flythrough(stops: [key(0, 1, 0), key(5, 1, 0)], start: Camera()))
    }
}
