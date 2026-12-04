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

    /// The ripple texture must wrap without a seam: every wave fits a whole number of
    /// wavelengths across the tile. The set must also stay inside the wavelengths the
    /// texture can hold, have no wave twice (or its mirror, which would cancel or double
    /// it), and add up to the curvature the caustics are tuned for.
    func testRippleWavesTileAndHaveTheIntendedSpectrum() {
        let waves = WaterRipples.waves
        XCTAssertEqual(waves.count, WaterRipples.waveCount)
        let step = 2 * Float.pi / WaterRipples.tile
        let texel = WaterRipples.tile / Float(WaterRipples.size)
        var seen = Set<SIMD2<Int32>>()
        var meanSquareCurvature: Float = 0
        for w in waves {
            let m = SIMD2<Float>(w.x, w.y) / step
            let mi = SIMD2<Int32>(Int32(m.x.rounded()), Int32(m.y.rounded()))
            XCTAssertEqual(m.x, Float(mi.x), accuracy: 1e-3)
            XCTAssertEqual(m.y, Float(mi.y), accuracy: 1e-3)
            XCTAssertFalse(seen.contains(mi) || seen.contains(SIMD2<Int32>.zero &- mi), "wave \(mi) twice")
            seen.insert(mi)
            let k = simd_length(SIMD2(w.x, w.y))
            let wavelength = 2 * Float.pi / k
            XCTAssertGreaterThan(wavelength, 4 * texel)       // well above the texture's limit
            XCTAssertLessThan(wavelength, 0.5)
            XCTAssertGreaterThan(w.z, 0)
            // A sine's curvature amplitude is a k^2; its mean square is half that squared.
            meanSquareCurvature += 0.5 * (w.z * k * k) * (w.z * k * k)
        }
        XCTAssertEqual(sqrtf(meanSquareCurvature), WaterRipples.curvature, accuracy: 0.01 * WaterRipples.curvature)
        XCTAssertEqual(WaterRipples.waves, WaterRipples.makeWaves())   // the same every run
    }
}
