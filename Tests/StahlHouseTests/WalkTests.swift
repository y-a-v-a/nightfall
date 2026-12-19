import DemoKit
import Foundation
import Nightfall
import simd
@testable import StahlHouse
import XCTest

/// The Stahl House walk map (HouseWalk): where a person stands, what stops them, and the
/// doors from the terrace into the rooms. Positions are in the house reference frame and
/// moved to world with `Site.origin`. `STAHL_WALK_PLAN=0.25` prints the plan at that cell size.
final class WalkTests: XCTestCase {
    typealias L = HouseLayout
    private static let world = HouseWalk.makeWorld()
    private var world: WalkWorld { Self.world }
    private let dt: Float = 1.0 / 60
    private let floorY = Site.origin.y

    /// World plan point of a reference-frame plan point, and back.
    private func w(_ x: Float, _ z: Float) -> SIMD2<Float> { SIMD2(x, z) + SIMD2(Site.origin.x, Site.origin.z) }
    private func ref(_ p: SIMD2<Float>) -> SIMD2<Float> { p - SIMD2(Site.origin.x, Site.origin.z) }

    /// The plan of the pad and the cantilevered living room, north at the top, each row
    /// labelled with its Z and a `|` above every whole 5 m of X (reference frame).
    private func plan(cell: Float) -> String {
        let lo = SIMD2<Float>(L.padMin.x - 0.5, L.padMin.y - 0.5), hi = SIMD2<Float>(L.padMax.x + 0.5, 21.9)
        let rows = world.plan(min: w(lo.x, lo.y), max: w(hi.x, hi.y), cell: cell).split(separator: "\n", omittingEmptySubsequences: false)
        var ruler = ""
        var x = lo.x + cell * 0.5
        while x < hi.x {
            // A mark on the cell whose span [x - cell/2, x + cell/2) holds a multiple of 5 m.
            ruler += ((x - cell * 0.5) / 5).rounded(.down) != ((x + cell * 0.5) / 5).rounded(.down) ? "|" : " "
            x += cell
        }
        var out = ["  x: |" + " at -20, -15, …, 5", "       " + ruler]
        for (j, row) in rows.enumerated() {
            out.append(String(format: "%6.2f ", lo.y + cell * (Float(j) + 0.5)) + row)
        }
        return out.joined(separator: "\n")
    }

    override func tearDown() {
        if let run = testRun, run.failureCount > 0 {
            print("Walk map (cell 0.25 m, x \(L.padMin.x - 0.5) → \(L.padMax.x + 0.5), z \(L.padMin.y - 0.5) → 21.9):\n" + plan(cell: 0.25))
        }
        super.tearDown()
    }

    func testPrintPlan() {
        guard let s = ProcessInfo.processInfo.environment["STAHL_WALK_PLAN"], let cell = Float(s) else { return }
        print("Walk map (cell \(cell) m, x \(L.padMin.x - 0.5) → \(L.padMax.x + 0.5), z \(L.padMin.y - 0.5) → 21.9):\n" + plan(cell: cell))
    }

    /// Steps the walker towards each point in turn at walking pace, checking it after every
    /// frame; true if it reached the last one within `seconds`.
    private func walk(_ walker: inout Walker, through points: [SIMD2<Float>], seconds: Float = 40,
                      each: (Walker) -> Void = { _ in }) -> Bool {
        var next = 0
        for _ in 0..<Int(seconds / dt) {
            while next < points.count && simd_distance(ref(walker.plan), points[next]) < 0.1 { next += 1 }
            if next == points.count { return true }
            walker.step(in: world, dt: dt, wish: w(points[next].x, points[next].y) - walker.plan)
            each(walker)
        }
        return false
    }

    private func walk(_ walker: inout Walker, wish: SIMD2<Float>, seconds: Float, each: (Walker) -> Void = { _ in }) {
        for _ in 0..<Int(seconds / dt) {
            walker.step(in: world, dt: dt, wish: wish)
            each(walker)
        }
    }

    /// Fails if the walker is inside an obstacle or off the ground.
    private func checkFree(_ walker: Walker, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(world.isBlocked(walker.plan, feetY: walker.feet.y), "inside an obstacle at \(ref(walker.plan))", file: file, line: line)
        XCTAssertNotNil(world.ground(walker.plan), "off the ground at \(ref(walker.plan))", file: file, line: line)
    }

    private func walker(at p: SIMD2<Float>) throws -> Walker {
        try XCTUnwrap(Walker(at: w(p.x, p.y), in: world), "nobody can stand at \(p)")
    }

    // MARK: Ground

    func testStartIsStandableAndLooksSouth() throws {
        let start = try XCTUnwrap(Walker(at: world.start, in: world))
        XCTAssertEqual(start.feet.y, floorY)
        // On the living wing's terrace, outside the glass.
        XCTAssertLessThan(ref(start.plan).x, 0)
        var cam = Camera(position: start.eye(in: world))
        cam.setYawPitch(yaw: world.startYaw, pitch: 0)
        let bearing = Site.bearing(of: SIMD2(cam.forward.x, cam.forward.z))
        XCTAssertEqual(bearing, HouseWalk.startBearing, accuracy: 0.01)
    }

    /// The named cameras a person could stand at: ground under the eye at a standing eye
    /// height, and a place to stand within `reach` of the eye's plan point. Not listed:
    /// pool (0.32 m over the water), house, aerial, plan, overview and cantilever (in the air
    /// or below the pad), hills and grid (beyond the pad's east and south edges).
    func testStandingCamerasAreOverGround() throws {
        let cameras = StahlCameras.all
        let reach: [String: Float] = [
            "terrace": 0,     // on the entry walk between the inlets
            "shulman": 0.5,   // the tripod is 0.12 m from the west glass: a walker stands 0.3 m further out
            "interior": 0.5,  // 0.12 m north of the fireplace planter
            "skyline": 0.6,   // exception: 0.2 m inside the west glass, beside the floor plant
        ]
        for (name, r) in reach {
            let eye = try XCTUnwrap(cameras[name]).position
            let p = SIMD2(eye.x, eye.z)
            let g = try XCTUnwrap(world.ground(p), "\(name): no ground under the camera at \(ref(p))")
            XCTAssertGreaterThan(eye.y - g, 1.2, name)
            XCTAssertLessThan(eye.y - g, 1.8, name)
            var nearest = Float.infinity
            for ring in 0...Int(r / 0.02) {
                let d = Float(ring) * 0.02
                for k in 0..<(ring == 0 ? 1 : 64) {
                    let a = Float(k) / 64 * 2 * .pi
                    if Walker(at: p + d * SIMD2(cos(a), sin(a)), in: world) != nil { nearest = min(nearest, d) }
                }
                if nearest < .infinity { break }
            }
            XCTAssertLessThanOrEqual(nearest, r, "\(name): nowhere to stand within \(r) m of \(ref(p))")
        }
        // The pool camera is over the water.
        let pool = try XCTUnwrap(cameras["pool"]).position
        XCTAssertNil(world.ground(SIMD2(pool.x, pool.z)))
    }

    func testNoGroundOverWaterOrPastTheEdge() {
        for r in L.waterRects where r.min.y >= L.poolNorth.min.y {
            XCTAssertNil(world.ground(w(r.center.x, r.center.y)), "pool at \(r.center)")
        }
        // The inlets have water either side of their footbridges.
        for inlet in [L.inlet1, L.inlet2] {
            let x = inlet.center.x
            XCTAssertNil(world.ground(w(x, inlet.min.y + 0.2)))
            XCTAssertNil(world.ground(w(x, inlet.max.y - 0.2)))
            XCTAssertEqual(world.ground(w(x, (L.bridgeZ0 + L.bridgeZ1) * 0.5)), floorY)
        }
        // Past the drop to the west and south, beyond the east strip, off the street side,
        // and south of the cantilevered living room.
        for p in [SIMD2<Float>(-20.5, 10), SIMD2(-10, 19.0), SIMD2(7.5, 10), SIMD2(-5, -3.3), SIMD2(3, 21.8), SIMD2(-1, 20)] {
            XCTAssertNil(world.ground(w(p.x, p.y)), "\(p)")
        }
        // Floors and terraces are all at the floor height.
        for p in [SIMD2<Float>(3, 14), SIMD2(-4, 3), SIMD2(-15, 3), SIMD2(-16, 14), SIMD2(-4, 16), SIMD2(-5, -1.5)] {
            XCTAssertEqual(world.ground(w(p.x, p.y)), floorY, "\(p)")
        }
    }

    // MARK: Walks

    func testClosedGlassStopsTheWalker() throws {
        // From the start straight east at the living room's west glass (a closed panel).
        var a = try walker(at: ref(world.start))
        walk(&a, wish: SIMD2(1, 0), seconds: 4) { w in
            self.checkFree(w)
            XCTAssertLessThan(self.ref(w.plan).x, -0.3, "through the west glass")
        }
        XCTAssertGreaterThan(ref(a.plan).x, -0.4, "did not reach the glass")
        // From the living room east at the east glass, over the drop.
        var b = try walker(at: SIMD2(5.3, 14.0))
        walk(&b, wish: SIMD2(1, 0), seconds: 4) { w in
            self.checkFree(w)
            XCTAssertLessThan(self.ref(w.plan).x, 6.096 - 0.3, "through the east glass")
        }
        XCTAssertGreaterThan(ref(b.plan).x, 6.096 - 0.4)
        // From the entry walk between the inlets north at the children's room glass.
        var c = try walker(at: SIMD2(-7.5, 7.35))
        walk(&c, wish: SIMD2(0, -1), seconds: 4) { w in
            self.checkFree(w)
            XCTAssertGreaterThan(self.ref(w.plan).y, 6.096 + 0.3, "through the bedroom glass")
        }
        XCTAssertLessThan(ref(c.plan).y, 6.096 + 0.4)
    }

    func testWalksThroughTheOpenDoorIntoTheLivingRoom() throws {
        var walker = try walker(at: ref(world.start))
        // South along the glass, east through the open panel by the dining table, past the
        // fireplace to the lounge chairs.
        let route = [SIMD2<Float>(-0.6, 12.75), SIMD2(0.6, 12.75), SIMD2(1.3, 14.0), SIMD2(1.4, 16.6)]
        XCTAssertTrue(walk(&walker, through: route) { self.checkFree($0) }, "stuck at \(ref(walker.plan))")
        XCTAssertTrue(L.livingInterior.contains(ref(walker.plan)))
        XCTAssertEqual(walker.feet.y, floorY)
    }

    func testWalksOverTheFootbridgeIntoTheMasterBedroom() throws {
        var walker = try walker(at: ref(world.start))
        // North to the entry walk, west over the second inlet's footbridge, north through the
        // master bedroom's open panel by the partition, into the room.
        let route = [SIMD2<Float>(-0.7, 7.35), SIMD2(-5.53, 7.35), SIMD2(-5.53, 5.4), SIMD2(-4.5, 4.4)]
        XCTAssertTrue(walk(&walker, through: route) { self.checkFree($0) }, "stuck at \(ref(walker.plan))")
        XCTAssertTrue(L.bedroomInterior.contains(ref(walker.plan)))
    }

    func testPoolEdgeStopsTheWalkerOnTheGround() throws {
        // West from the start: the pool's east end.
        var a = try walker(at: ref(world.start))
        walk(&a, wish: SIMD2(-1, 0), seconds: 4) { self.checkFree($0) }
        XCTAssertTrue(a.onGround)
        XCTAssertEqual(a.feet.y, floorY)
        XCTAssertEqual(ref(a.plan).x, L.poolNorth.max.x + HouseWalk.edgeMargin, accuracy: 0.05)
        // South from the entry walk between the inlets, at the pool's north side.
        var b = try walker(at: SIMD2(-6.0, 7.35))
        walk(&b, wish: SIMD2(0, 1), seconds: 4) { self.checkFree($0) }
        XCTAssertTrue(b.onGround)
        XCTAssertEqual(b.feet.y, floorY)
        XCTAssertEqual(ref(b.plan).y, L.poolNorth.min.y - HouseWalk.edgeMargin, accuracy: 0.05)
        // South off the side of the first inlet's footbridge: the walker stays on the bridge.
        var c = try walker(at: SIMD2(-10.7, 7.35))
        walk(&c, wish: SIMD2(0, 1), seconds: 2) { self.checkFree($0) }
        XCTAssertEqual(ref(c.plan).y, L.bridgeZ1 - HouseWalk.edgeMargin, accuracy: 0.05)
        // West between the planting pockets to the curb at the drop.
        var d = try walker(at: SIMD2(-17.0, 14.5))
        walk(&d, wish: SIMD2(-1, 0), seconds: 4) { self.checkFree($0) }
        XCTAssertGreaterThan(ref(d.plan).x, L.padMin.x + HouseSite.curbWidth)
        XCTAssertLessThan(ref(d.plan).x, L.padMin.x + HouseSite.curbWidth + 0.35)
        XCTAssertEqual(d.feet.y, floorY)
    }

    /// Everywhere a person should get to on foot from the start, and nowhere else: a flood
    /// over standable points 0.1 m apart.
    func testReachableRooms() {
        let cell: Float = 0.1
        let lo = SIMD2<Float>(L.padMin.x, L.padMin.y), hi = SIMD2<Float>(L.padMax.x, 21.5)
        let nx = Int((hi.x - lo.x) / cell), nz = Int((hi.y - lo.y) / cell)
        func index(_ p: SIMD2<Float>) -> Int {
            let i = Int(((p.x - lo.x) / cell).rounded()), j = Int(((p.y - lo.y) / cell).rounded())
            return j * nx + i
        }
        var standable = [Bool](repeating: false, count: nx * nz)
        for j in 0..<nz {
            for i in 0..<nx {
                let p = w(lo.x + Float(i) * cell, lo.y + Float(j) * cell)
                if let g = world.ground(p), !world.isBlocked(p, feetY: g) { standable[j * nx + i] = true }
            }
        }
        var reached = [Bool](repeating: false, count: nx * nz)
        let s = index(ref(world.start))
        XCTAssertTrue(standable[s])
        var queue = [s]
        reached[s] = true
        while let k = queue.popLast() {
            let i = k % nx, j = k / nx
            for (di, dj) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let a = i + di, b = j + dj
                guard a >= 0, b >= 0, a < nx, b < nz else { continue }
                let n = b * nx + a
                if standable[n] && !reached[n] { reached[n] = true; queue.append(n) }
            }
        }
        let places: [(String, SIMD2<Float>)] = [
            ("living room", SIMD2(1.4, 16.6)), ("kitchen", SIMD2(3.3, 9.0)), ("dining", SIMD2(4.9, 12.4)),
            ("master bedroom", SIMD2(-4.5, 4.4)), ("children's room", SIMD2(-9.0, 3.5)), ("core", SIMD2(3.0, 2.5)),
            ("carport", SIMD2(-15.2, 3.0)), ("street side", SIMD2(-5.0, -1.5)), ("west terrace", SIMD2(-17.0, 14.0)),
            ("south terrace", SIMD2(-8.0, 17.5)), ("pool terrace", SIMD2(-3.0, 16.0)), ("east strip", SIMD2(6.7, 12.0)),
        ]
        for (name, p) in places {
            XCTAssertTrue(standable[index(p)], "\(name) at \(p) is not standable")
            XCTAssertTrue(reached[index(p)], "\(name) at \(p) is not reachable from the start")
        }
    }
}
