import XCTest
import Nightfall

/// RenderSettings.recommended: the real-time presets follow the GPU's ray tracing
/// hardware; film is the same everywhere.
final class RTTierTests: XCTestCase {
    private func capabilities(hardware: Bool) throws -> Capabilities {
        var caps = try RenderContext().capabilities
        caps.hasHardwareRayTracing = hardware
        return caps
    }

    func testSoftwareRayTracingHighUsesSparseTracing() throws {
        let s = RenderSettings.recommended(for: try capabilities(hardware: false), quality: .high)
        XCTAssertEqual(s.gi.traceFraction, .sixteenth)
        XCTAssertTrue(s.reflections.quarterResolution)
        XCTAssertTrue(s.gi.irradianceCache, "1/16 relies on the cache as the base")
    }

    func testHardwareRayTracingHighIsTheArticleSetting() throws {
        let s = RenderSettings.recommended(for: try capabilities(hardware: true), quality: .high)
        XCTAssertEqual(s.gi.traceFraction, .quarter)
        XCTAssertTrue(s.reflections.halfResolution)
        XCTAssertFalse(s.reflections.quarterResolution)
    }

    func testFilmIsTheSameOnEveryGPUAndTracesEveryPixel() throws {
        let soft = RenderSettings.recommended(for: try capabilities(hardware: false), quality: .film)
        let hard = RenderSettings.recommended(for: try capabilities(hardware: true), quality: .film)
        XCTAssertEqual(soft, hard)
        XCTAssertEqual(soft.gi.traceFraction, .full)
        XCTAssertGreaterThan(soft.gi.raysPerPixel, 1)
        XCTAssertGreaterThan(soft.gi.maxHistory, RenderSettings.preset(.high).gi.maxHistory)
        XCTAssertFalse(soft.reflections.halfResolution)
        XCTAssertFalse(soft.reflections.quarterResolution)
    }

    func testFilmPresetParsesFromItsName() {
        XCTAssertEqual(RenderSettings.Quality(rawValue: "film"), .film)
    }
}
