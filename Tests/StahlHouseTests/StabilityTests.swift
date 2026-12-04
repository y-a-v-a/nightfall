import Nightfall
@testable import StahlHouse
import XCTest

/// The flicker measurement of `--stability` (Stability.swift) and the `freeze` switch.
final class StabilityTests: XCTestCase {
    private func image(_ value: UInt8, width: Int = 4, height: Int = 2) -> ImageExport.Image {
        ImageExport.Image(width: width, height: height, pixels: [UInt8](repeating: value, count: width * height * 4).enumerated()
            .map { $0.offset % 4 == 3 ? 255 : $0.element })
    }

    func testSteadyAndSmoothChangesHaveNoFlicker() {
        let acc = StabilityAccumulator(width: 4, height: 2)
        // A steady ramp of 3 levels per frame: big frame-to-frame difference, no flicker.
        for v: UInt8 in [10, 13, 16, 19, 22] { acc.add(image(v)) }
        XCTAssertEqual(acc.flickerMap.max()!, 0, accuracy: 1e-3)
        XCTAssertEqual(acc.diffMap.max()!, 3, accuracy: 1e-3)
    }

    func testAlternatingPixelsFlicker() {
        let acc = StabilityAccumulator(width: 4, height: 2)
        // 0, 8, 0, 8, ...: every second difference is 16, halved = 8 levels.
        for i in 0..<6 { acc.add(image(i % 2 == 0 ? 0 : 8)) }
        XCTAssertEqual(acc.flickerMap.min()!, 8, accuracy: 1e-3)
        XCTAssertEqual(acc.stddevMap.min()!, 4, accuracy: 1e-3)
        let stats = stabilityStats(acc.flickerMap, width: 4, crop: StabilityCrop(name: "c", x: 1, y: 0, w: 2, h: 2))
        XCTAssertEqual(stats.mean, 8, accuracy: 1e-3)
        XCTAssertEqual(stats.over2, 1, accuracy: 1e-6)
    }

    func testFreezeStopsTwinkle() {
        defer { contentAnimationFrozen = false }
        var settings = RenderSettings.high
        var camera = Camera()
        applyPostOptions([("--set", "freeze=1")], settings: &settings, camera: &camera)
        XCTAssertTrue(contentAnimationFrozen)
        XCTAssertEqual(settings.distantLights.twinkle, 0)
        XCTAssertEqual(settings.distantLights.flickerFraction, 0)
    }
}
