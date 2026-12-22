import DemoKit
import Nightfall
import XCTest
import simd
@testable import Guggenheim

final class WalkTests: XCTestCase {
    private let world = GuggenheimWalk.world(exhibition: Exhibition.build())
    private let R = Rotunda.self

    private func plan(_ r: Float, _ degrees: Float) -> SIMD2<Float> {
        let t = degrees * .pi / 180
        return SIMD2(r * cos(t), -r * sin(t))
    }

    /// Walks towards `target` (a function of the walker's place) for up to `seconds`.
    private func walk(_ w: inout Walker, seconds: Float, run: Bool = true, towards target: (Walker) -> SIMD2<Float>,
                      until done: (Walker) -> Bool = { _ in false }) {
        let dt: Float = 1.0 / 60
        var t: Float = 0
        while t < seconds, !done(w) {
            let d = target(w) - w.plan
            w.step(in: world, dt: dt, wish: simd_length(d) > 1e-4 ? simd_normalize(d) : .zero, run: run, jump: false)
            t += dt
        }
    }

    func testStartIsInTheEntranceFacingTheColumn() throws {
        let w = try XCTUnwrap(Walker(at: world.start, in: world))
        XCTAssertEqual(w.feet.y, 0)
        let forward = SIMD2(-sin(world.startYaw), -cos(world.startYaw))
        XCTAssertGreaterThan(simd_dot(forward, -simd_normalize(world.start)), 0.99)
    }

    func testStoreysUnderOnePoint() {
        // Mid-ramp at 90°: six turns above one another, a quarter of the pitch up each.
        let p = plan(11.5, 90)
        let ys = GuggenheimWalk.surfaces(at: p)
        XCTAssertEqual(ys.count, R.turns)
        for (k, y) in ys.enumerated() { XCTAssertEqual(y, R.pitch * (Float(k) + 0.25), accuracy: 1e-3) }
        XCTAssertEqual(world.ground(p, below: ys[3] + 0.3), ys[3])
        XCTAssertEqual(world.ground(p, below: ys[3] - 0.01), ys[2])
        XCTAssertNil(world.ground(p, below: ys[0] - 0.5))
        // The rotunda floor, the parapet, and under the solid part of the first turn.
        XCTAssertEqual(GuggenheimWalk.surfaces(at: plan(4, 90)), [0])
        XCTAssertTrue(GuggenheimWalk.surfaces(at: plan(R.voidRadius + 0.1, 90)).isEmpty)
        // The entrance: the floor, with the high end of the first turn and the turns above it overhead.
        XCTAssertEqual(GuggenheimWalk.surfaces(at: plan(11, 330)).first, 0)
    }

    func testParapetHoldsOverTheEntrance() throws {
        // Over the entrance the floor lies under every turn: the rail, not the ground's edge, stops a walker.
        for turn in 0..<R.turns {
            for degrees: Float in [303, 320, 335, 357] {
                let y = R.rampY((Float(turn) + degrees / 360) * 2 * .pi)
                var w = try XCTUnwrap(Walker(underEye: SIMD3(plan(11.5, degrees).x, y + 1.62, plan(11.5, degrees).y), in: world))
                XCTAssertEqual(w.feet.y, y, accuracy: 0.01)
                walk(&w, seconds: 6, towards: { _ in .zero })
                XCTAssertEqual(w.feet.y, y, accuracy: 0.05, "turn \(turn) at \(degrees)°")
                XCTAssertGreaterThan(simd_length(w.plan), R.voidEdge(degrees * .pi / 180) + R.parapetThickness)
            }
        }
        // On the ground the way from the entrance into the rotunda stays open under the first turn.
        var w = try XCTUnwrap(Walker(at: world.start, in: world))
        walk(&w, seconds: 10, towards: { _ in self.plan(4, 335) })
        XCTAssertLessThan(simd_length(w.plan), 5)
        XCTAssertEqual(w.feet.y, 0)
    }

    func testWalkFromTheEntranceToTheTopOfTheRamp() throws {
        var w = try XCTUnwrap(Walker(at: world.start, in: world))
        var highest: Float = 0
        var total: Float = 0          // angle walked up the ramp
        // Keep to the middle of the walkway, a little ahead round the ramp.
        walk(&w, seconds: 400, towards: { w in
            let theta = R.angle(of: w.plan)
            let turn = (w.feet.y / R.pitch - theta / (2 * .pi)).rounded()
            total = max(total, turn * 2 * .pi + theta)
            highest = max(highest, w.feet.y)
            let ahead = theta + 0.12
            let y = R.rampY(max(0, turn) * 2 * .pi + ahead)
            let r = (R.voidEdge(ahead) + R.parapetThickness + R.webInnerRadius(y)) / 2
            return SIMD2(r * cos(ahead), -r * sin(ahead))
        }, until: { $0.feet.y > R.rampY(R.totalEnd) - 0.15 })
        XCTAssertGreaterThan(w.feet.y, R.rampY(R.totalEnd) - 0.15, "got to \(highest) m, \(total) rad round the ramp")
        // The parapet across the top stops the walk: no stepping off onto the turn below.
        walk(&w, seconds: 8, towards: { $0.plan + SIMD2(0, -1) })
        XCTAssertGreaterThan(w.feet.y, R.rampY(R.totalEnd) - 0.1)
        XCTAssertGreaterThan(w.plan.y, R.parapetThickness)
    }

    func testParapetAndOuterWallBoundTheRamp() throws {
        let total = 3 * 2 * Float.pi + 75 * .pi / 180
        let y = R.rampY(total)
        var w = Walker(feet: SIMD3(11.5 * cos(total), y, -11.5 * sin(total)))
        walk(&w, seconds: 6, towards: { _ in .zero })
        XCTAssertEqual(w.feet.y, R.rampY(3 * 2 * .pi + R.angle(of: w.plan)), accuracy: 0.02)
        XCTAssertGreaterThan(simd_length(w.plan), R.voidRadius + R.parapetThickness + 0.25)
        walk(&w, seconds: 8, towards: { $0.plan * 2 })
        XCTAssertLessThan(simd_length(w.plan), R.wallRadius(w.feet.y) - 0.3)
        XCTAssertEqual(w.feet.y, R.rampY(3 * 2 * .pi + R.angle(of: w.plan)), accuracy: 0.02)
    }

    func testWebWallsCoreColumnAndBarrierBlock() throws {
        // A web wall on the fourth turn, walked at from inside the bay.
        let total = 3 * 2 * Float.pi + 50 * .pi / 180
        let y = R.rampY(total)
        let r = R.wallRadius(y) - 1.5
        var w = Walker(feet: SIMD3(r * cos(total), y, -r * sin(total)))
        walk(&w, seconds: 6, towards: { _ in self.plan(r, 75) })
        XCTAssertLessThan(R.angle(of: w.plan), 60 * .pi / 180 - 0.01)
        // The column.
        var c = try XCTUnwrap(Walker(at: plan(3, 300), in: world))
        walk(&c, seconds: 6, run: false, towards: { _ in .zero })
        XCTAssertGreaterThan(simd_length(c.plan), 0.5)
        // The barrier: from the middle of the floor towards the east wall.
        let mid = (Exhibition.barrierStart + Exhibition.barrierEnd) * 0.5
        let target = SIMD2(mid.x, mid.z) * 1.5
        var b = try XCTUnwrap(Walker(at: SIMD2(mid.x, mid.z) * 0.5, in: world))
        walk(&b, seconds: 2, run: false, towards: { _ in target })
        XCTAssertLessThan(simd_length(b.plan), simd_length(SIMD2(mid.x, mid.z)))
    }

    func testCamerasStandOnTheirFloor() {
        for name in ["rotunda", "spiral", "ramp", "across", "bay", "monument", "barrier"] {
            let eye = GuggenheimCameras.all[name]!.position
            XCTAssertNotNil(Walker(underEye: eye, in: world), name)
        }
        for (i, stop) in GuggenheimCameras.walkedStops.enumerated() {
            XCTAssertNotNil(Walker(underEye: stop.position, in: world), "flythrough stop \(i)")
        }
    }
}
