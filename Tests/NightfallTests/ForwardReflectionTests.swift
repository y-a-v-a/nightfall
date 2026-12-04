import XCTest
import simd
@testable import Nightfall

/// CPU-side pieces of the forward group's water and glass passes.
final class ForwardReflectionTests: XCTestCase {

    private func lamp(at p: SIMD3<Float>) -> AreaLight {
        AreaLight(shape: .disk(radius: 0.1), transform: simd_float4x4(translation: p), luminance: 1000)
    }

    /// The in-water glow loops only over the lamps WaterPass picks: those under the pool.
    func testUnderwaterLampsPicksOnlyLampsUnderThePool() {
        let scene = Scene()
        scene.add(WaterSurface(geometry: .plane(center: SIMD3(0, 0, 0), size: SIMD2(10, 4))))
        scene.add(lamp(at: SIMD3(100, 3, 0)))     // 0: far away
        scene.add(lamp(at: SIMD3(2, -0.5, 1)))    // 1: in the pool wall
        scene.add(lamp(at: SIMD3(0, 3, 0)))       // 2: above the pool
        scene.add(lamp(at: SIMD3(-4, -1, -1.5)))  // 3: in the pool, near a corner
        XCTAssertEqual(WaterPass.underwaterLamps(scene), [1, 3])
    }

    func testUnderwaterLampsStopsAtEight() {
        let scene = Scene()
        scene.add(WaterSurface(geometry: .plane(center: SIMD3(0, 0, 0), size: SIMD2(10, 10))))
        for i in 0..<12 { scene.add(lamp(at: SIMD3(Float(i % 4) - 2, -1, Float(i / 4) - 1))) }
        XCTAssertEqual(WaterPass.underwaterLamps(scene), Array(0..<8))
    }

    /// The Swift parameter structs must have the same size as their Metal versions.
    func testParameterLayoutsMatchTheShaders() {
        XCTAssertEqual(MemoryLayout<FWRParams>.stride, 40)     // ForwardReflections.metal FWRParams
        XCTAssertEqual(MemoryLayout<WaterParams>.stride, 64)   // Water.metal WaterParams
        XCTAssertEqual(MemoryLayout<TransparentParams>.stride, 32)
    }
}
