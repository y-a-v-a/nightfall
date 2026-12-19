import DemoKit
import Nightfall
@testable import StahlHouse
import XCTest

/// The Stahl scenes supply the flythrough path the window, `--fly-at` and `--video` follow.
final class StahlFlythroughTests: XCTestCase {
    func testStopsAreTheNamedViewpointsInOrder() {
        let night = StahlScene(config: StahlConfig())
        let names = ["terrace", "pool", "shulman", "interior", "house", "aerial"]
        let expected = names.map { night.cameras[$0]!.position }
        XCTAssertEqual(night.flythroughStops.map(\.position), expected)
        // Dusk flies the same path (its cameras differ only in exposure).
        XCTAssertEqual(StahlDuskScene().flythroughStops.map(\.position), expected)
    }
}
