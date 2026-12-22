import DemoKit
import Nightfall
import XCTest
import simd
@testable import Guggenheim

final class SceneTests: XCTestCase {
    func testSceneBuildsAndValidates() throws {
        let provider = GuggenheimScene()
        let scene = try provider.makeScene()
        try scene.validate()
        XCTAssertNotNil(provider.cameras[provider.defaultCamera])
        XCTAssertGreaterThanOrEqual(provider.flythroughStops.count, 2)
        for name in provider.benchmarkCameras { XCTAssertNotNil(provider.cameras[name], name) }
    }

    func testEveryBayHasItsWorkAndEveryLightFitsTheShadowBudget() {
        let f = Exhibition.build()
        let bays = Rotunda.turns * Rotunda.bays
        XCTAssertEqual(f.lights.count, bays + (Exhibition.columnTiers + 1) / 2 + 4)
        // Tube lights take a six-face cube each.
        XCTAssertLessThanOrEqual(f.lights.count * 6, ShadowPass.maxLocalShadows)
        // Neighbouring bays never share a colour, on a turn or between turns.
        for turn in 0..<Rotunda.turns {
            for bay in 0..<Rotunda.bays {
                let here = Exhibition.lamp(turn: turn, bay: bay)
                XCTAssertNotEqual(here, Exhibition.lamp(turn: turn, bay: bay + 1))
                XCTAssertNotEqual(here, Exhibition.lamp(turn: turn + 1, bay: bay))
            }
        }
    }

    func testLightsAreInsideTheBuilding() {
        for l in Exhibition.build().lights {
            let p = l.transform.columns.3
            let r = (p.x * p.x + p.z * p.z).squareRoot()
            XCTAssertLessThan(r, Rotunda.wallRadius(p.y))
            XCTAssertGreaterThan(p.y, 0)
            XCTAssertLessThan(p.y, RotundaBuilder.domeY(min(r, Rotunda.voidRadius)))
        }
    }

    func testRampGeometry() {
        let R = Rotunda.self
        XCTAssertEqual(R.rampY(R.totalEnd), Float(R.turns) * R.pitch, accuracy: 1e-4)
        // The void is widest away from the core and narrowest in front of it.
        XCTAssertEqual(R.voidEdge(0), R.voidRadius)
        XCTAssertEqual(R.voidEdge(R.coreAngle), R.voidRadius - R.bulgeDepth, accuracy: 1e-4)
        // Room to walk between the parapet and the web walls, and past the core, on every turn.
        for turn in 0..<R.turns {
            let y = R.rampY(Float(turn) * 2 * .pi)
            XCTAssertGreaterThan(R.webInnerRadius(y) - R.voidRadius - R.parapetThickness, 2.0)
        }
        XCTAssertGreaterThan(R.coreFaceRadius - (R.voidEdge(R.coreAngle) + R.parapetThickness), 2.0)
        // The dome's glass starts on its drum and rises to the middle.
        XCTAssertEqual(RotundaBuilder.domeY(R.voidRadius), RotundaBuilder.domeSpringY, accuracy: 1e-3)
        XCTAssertEqual(RotundaBuilder.domeY(0), RotundaBuilder.domeSpringY + RotundaBuilder.domeRise, accuracy: 1e-3)
    }
}
