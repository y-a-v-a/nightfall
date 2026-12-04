import Nightfall
import simd
@testable import StahlHouse
import XCTest

final class TerrainTests: XCTestCase {
    let t = TerrainModel.shared

    func testSiteFrame() {
        XCTAssertEqual(Site.origin.y, 240)
        let south = Site.direction(bearing: 180)
        XCTAssertEqual(south.z, 1, accuracy: 1e-6)
        let p = Site.xz(bearing: 196.5, distance: 630)   // Sunset Tower, reference table: X −180, Z 605
        XCTAssertEqual(p.x, -179, accuracy: 3)
        XCTAssertEqual(p.y, 604, accuracy: 3)
        XCTAssertEqual(Site.bearing(of: SIMD2(10123, 5593)), 118.9, accuracy: 0.2)
    }

    func testHousePadAndDrop() {
        // Pad just under the 240 m floor.
        XCTAssertEqual(t.height(-6, 10), TerrainModel.poolHoleHeight, accuracy: 0.01)   // pool hole
        XCTAssertEqual(t.height(-17, 3), TerrainModel.padHeight, accuracy: 0.05)
        XCTAssertEqual(t.height(3, 14), TerrainModel.padHeight, accuracy: 0.05)
        // Reference 1: 234 m under the living-room slab edge, 205 m at ~44 m, 178 m at ~94 m, 119 m at Sunset.
        XCTAssertEqual(t.height(3, 21.3), 234, accuracy: 3)
        XCTAssertEqual(t.height(3, 65), 205, accuracy: 6)
        XCTAssertEqual(t.height(3, 115), 178, accuracy: 8)
        XCTAssertEqual(t.height(15, 441), 119, accuracy: 8)
    }

    func testFlatsElevations() {
        // Reference 1 table, flats south of the house.
        XCTAssertEqual(t.height(0, 1091), 81, accuracy: 6)
        XCTAssertEqual(t.height(0, 2716), 50.5, accuracy: 5)
        XCTAssertEqual(t.height(0, 4059), 44, accuracy: 5)
        XCTAssertEqual(t.height(0, 7231), 35.3, accuracy: 5)
        XCTAssertLessThan(t.hillMask(0, 2000), 0.1)
        XCTAssertGreaterThan(t.hillMask(0, -800), 0.9)
    }

    func testLandmarksAndCoast() {
        XCTAssertGreaterThan(t.height(-1115, 9318), 120)          // Baldwin Hills
        XCTAssertGreaterThan(t.height(3142, 39366), 330)          // San Pedro Hill
        XCTAssertLessThan(t.height(-15000, 20000), 0)             // Santa Monica Bay
        XCTAssertFalse(t.isLand(-15000, 20000))
        XCTAssertTrue(t.isLand(-11000, 10172))                    // just inland of the pier
        XCTAssertGreaterThan(t.height(-4696, 79336), 250)         // Catalina, Mt Orizaba
        // Hollywood Hills ridge behind Mt Lee ~520 m.
        XCTAssertEqual(t.height(4472, -3725), 520, accuracy: 160)
    }

    func testDeterministic() {
        let a = TerrainModel(), b = TerrainModel()
        for i in 0..<50 {
            let x = Float(i * 731 % 20000) - 10000, z = Float(i * 977 % 30000)
            XCTAssertEqual(a.height(x, z), b.height(x, z))
        }
    }
}
