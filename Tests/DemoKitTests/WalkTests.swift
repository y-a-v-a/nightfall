@testable import DemoKit
import simd
import XCTest

/// The walker and its map (Walk.swift).
final class WalkTests: XCTestCase {
    private let dt: Float = 1.0 / 60

    /// A flat 40 m square at height 0 with the given obstacles.
    private func room(_ obstacles: [WalkWorld.Obstacle] = [], body: WalkWorld.Body = .init(),
                      ground: ((SIMD2<Float>) -> Float?)? = nil) -> WalkWorld {
        WalkWorld(ground: ground ?? { p in abs(p.x) < 20 && abs(p.y) < 20 ? 0 : nil },
                  obstacles: obstacles, body: body, start: SIMD2(0, 0))
    }

    private func walk(_ w: inout Walker, in world: WalkWorld, wish: SIMD2<Float>, seconds: Float, run: Bool = false,
                      each: ((Walker) -> Void)? = nil) {
        for _ in 0..<Int(seconds / dt) {
            w.step(in: world, dt: dt, wish: wish, run: run)
            each?(w)
        }
    }

    func testWalksAtWalkingSpeedAndStopsWithoutKeys() throws {
        let world = room()
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 4)
        // Four seconds at 1.5 m/s, less the first moments of getting up to speed.
        XCTAssertEqual(w.feet.x, 6, accuracy: 0.3)
        XCTAssertEqual(simd_length(w.velocity), world.body.walkSpeed, accuracy: 0.01)
        walk(&w, in: world, wish: SIMD2(0, 0), seconds: 1)
        XCTAssertLessThan(simd_length(w.velocity), 0.01)
    }

    func testRunsFasterAndIgnoresTheLengthOfTheWish() throws {
        let world = room()
        var a = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        var b = a
        walk(&a, in: world, wish: SIMD2(0, -1), seconds: 2, run: true)
        walk(&b, in: world, wish: SIMD2(0, -7), seconds: 2, run: true)
        XCTAssertEqual(a.feet.z, b.feet.z, accuracy: 1e-4)
        XCTAssertEqual(simd_length(a.velocity), world.body.runSpeed, accuracy: 0.01)
    }

    func testThinWallStopsARunner() throws {
        // 0.1 m of wall, the thinnest a map should use, across the path.
        let world = room([.wall(from: SIMD2(5, -10), to: SIMD2(5, 10), thickness: 0.1)])
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 5, run: true) { XCTAssertLessThan($0.feet.x, 5) }
        XCTAssertEqual(w.feet.x, 5 - 0.05 - world.body.radius, accuracy: 0.01)
    }

    func testThinWallStopsARunnerAtALowFrameRate() throws {
        let world = room([.wall(from: SIMD2(5, -10), to: SIMD2(5, 10), thickness: 0.1)])
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        // The window never passes more than 0.1 s.
        for _ in 0..<60 { w.step(in: world, dt: 0.1, wish: SIMD2(1, 0), run: true) }
        XCTAssertEqual(w.feet.x, 5 - 0.05 - world.body.radius, accuracy: 0.01)
    }

    func testSlidesAlongAWall() throws {
        let world = room([.wall(from: SIMD2(5, -10), to: SIMD2(5, 10), thickness: 0.2)])
        var w = try XCTUnwrap(Walker(at: SIMD2(4, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 1), seconds: 3)
        XCTAssertLessThan(w.feet.x, 5)
        // Still makes way along the wall, at the part of the speed that points that way.
        XCTAssertGreaterThan(w.feet.z, 2)
    }

    func testSlidesAlongATurnedWall() throws {
        // A wall at 30° to the axes: sliding must not depend on the wall lining up with X or Z.
        let a = SIMD2<Float>(2, -6), b = SIMD2<Float>(2 + 12 * cos(Float.pi / 6), -6 + 12 * sin(Float.pi / 6))
        let wall = WalkWorld.Obstacle.wall(from: a, to: b, thickness: 0.2)
        let world = room([wall])
        var w = try XCTUnwrap(Walker(at: SIMD2(4, -6.5), in: world))
        let start = w.plan
        walk(&w, in: world, wish: SIMD2(0, 1), seconds: 3) { XCTAssertFalse(world.isBlocked($0.plan, feetY: $0.feet.y)) }
        let along = simd_normalize(b - a)
        XCTAssertGreaterThan(simd_dot(w.plan - start, along), 1, "slid along the wall")
        // Never on the far side: the cross product with the wall direction keeps its sign.
        let side = { (p: SIMD2<Float>) in along.x * (p.y - a.y) - along.y * (p.x - a.x) }
        XCTAssertEqual(side(start) < 0, side(w.plan) < 0)
    }

    func testGoesRoundAColumn() throws {
        let world = room([.circle(SIMD2(3, 0.05), radius: 0.15)])
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 6) { XCTAssertFalse(world.isBlocked($0.plan, feetY: $0.feet.y)) }
        XCTAssertGreaterThan(w.feet.x, 6, "a column a little off the path is walked round")
    }

    func testInsideCornerHolds() throws {
        let world = room([.wall(from: SIMD2(5, -10), to: SIMD2(5, 5.1), thickness: 0.2),
                          .wall(from: SIMD2(-10, 5), to: SIMD2(5.1, 5), thickness: 0.2)])
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 1), seconds: 8, run: true) {
            XCTAssertLessThan($0.feet.x, 5)
            XCTAssertLessThan($0.feet.z, 5)
        }
        XCTAssertFalse(world.isBlocked(w.plan, feetY: w.feet.y))
    }

    func testEdgeOfTheGroundStopsAndSlides() throws {
        let world = room()
        var w = try XCTUnwrap(Walker(at: SIMD2(18, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0.5), seconds: 6) { XCTAssertNotNil(world.ground($0.plan)) }
        XCTAssertGreaterThan(w.feet.x, 19.8)
        XCTAssertGreaterThan(w.feet.z, 2, "slides along the edge")
    }

    func testStepsUpAKerbButNotALedge() throws {
        // A 0.2 m kerb at x = 3, a 0.6 m ledge at x = 6.
        let world = room(ground: { p in p.x < 3 ? 0 : p.x < 6 ? 0.2 : 0.8 })
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 8)
        XCTAssertEqual(w.feet.y, 0.2, accuracy: 1e-4)
        XCTAssertLessThan(w.feet.x, 6)
        XCTAssertGreaterThan(w.feet.x, 5.8)
    }

    func testEyeEasesOverAStep() throws {
        let world = room(ground: { p in p.x < 1 ? 0 : 0.25 })
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        var last = w.eye(in: world).y
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 3) {
            let y = $0.eye(in: world).y
            XCTAssertLessThan(abs(y - last), 0.06, "the eye does not jump with the feet")
            last = y
        }
        XCTAssertEqual(last, 0.25 + world.body.eyeHeight, accuracy: 0.01)
    }

    func testFollowsASlope() throws {
        let world = room(ground: { p in 0.5 * p.x })
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 3) {
            XCTAssertEqual($0.feet.y, 0.5 * $0.feet.x, accuracy: 1e-4)
            XCTAssertTrue($0.onGround)
        }
    }

    func testFallsOffALedgeUnderGravity() throws {
        let world = room(ground: { p in p.x < 2 ? 5 : 0 })
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        var airborne: Float = 0
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 6) { if !$0.onGround { airborne += self.dt } }
        XCTAssertEqual(w.feet.y, 0, accuracy: 1e-4)
        XCTAssertTrue(w.onGround)
        // 5 m at 9.81 m/s²: sqrt(2 h / g) = 1.01 s.
        XCTAssertEqual(airborne, 1.01, accuracy: 0.06)
    }

    func testJumpHeightAndAirtimeFollowGravity() throws {
        var body = WalkWorld.Body()
        body.gravity = 1.62
        body.jumpSpeed = 1.4
        let world = room(body: body)
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        w.step(in: world, dt: dt, wish: SIMD2(0, 0), jump: true)
        var top: Float = 0, airborne = dt
        walk(&w, in: world, wish: SIMD2(0, 0), seconds: 4) {
            top = max(top, $0.feet.y)
            if !$0.onGround { airborne += self.dt }
        }
        // v² / 2g = 0.605 m, 2v / g = 1.73 s.
        XCTAssertEqual(top, 0.605, accuracy: 0.005)
        XCTAssertEqual(airborne, 1.73, accuracy: 0.06)
        XCTAssertTrue(w.onGround)
    }

    func testPassesUnderARoofAndOverAKerbObstacle() throws {
        let world = room([.rect(min: SIMD2(2, -5), max: SIMD2(4, 5), bottom: 2.2, top: 3),      // a roof
                          .rect(min: SIMD2(6, -5), max: SIMD2(6.2, 5), bottom: 0, top: 0.15)])  // a kerb
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 6)
        XCTAssertGreaterThan(w.feet.x, 7)
    }

    func testLowBeamBlocks() throws {
        let world = room([.rect(min: SIMD2(2, -5), max: SIMD2(4, 5), bottom: 1.5, top: 3)])
        var w = try XCTUnwrap(Walker(at: SIMD2(0, 0), in: world))
        walk(&w, in: world, wish: SIMD2(1, 0), seconds: 4)
        XCTAssertLessThan(w.feet.x, 2)
    }

    func testWalkerCannotStartInAnObstacleOrOffTheGround() {
        let world = room([.circle(SIMD2(3, 3), radius: 1)])
        XCTAssertNil(Walker(at: SIMD2(3, 3), in: world))
        XCTAssertNil(Walker(at: SIMD2(30, 0), in: world))
        XCTAssertNotNil(Walker(at: SIMD2(0, 0), in: world))
    }

    func testWalkerUnderAnEye() throws {
        let world = room()
        // A camera on a tripod at 1.2 m: the walker stands under it and the eye rises to standing height.
        var w = try XCTUnwrap(Walker(underEye: SIMD3(1, 1.2, 2), in: world))
        XCTAssertEqual(w.eye(in: world).y, 1.2, accuracy: 1e-4)
        walk(&w, in: world, wish: SIMD2(0, 0), seconds: 1)
        XCTAssertEqual(w.eye(in: world).y, world.body.eyeHeight, accuracy: 0.01)
        // A camera 40 m up is not somebody standing there.
        XCTAssertNil(Walker(underEye: SIMD3(1, 40, 2), in: world))
        XCTAssertNil(Walker(underEye: SIMD3(1, 0.1, 2), in: world))
    }

    func testWalkerUnderAnEyeAgainstAnObstacleStandsBesideIt() throws {
        let world = room([.circle(SIMD2(3, 3), radius: 0.3), .rect(min: SIMD2(-12, -12), max: SIMD2(-6, -6))])
        // A lens 0.2 m from a post's centre: the walker stands just clear of the post.
        let w = try XCTUnwrap(Walker(underEye: SIMD3(3.2, 1.5, 3), in: world))
        XCTAssertFalse(world.isBlocked(w.plan, feetY: 0))
        XCTAssertEqual(simd_distance(w.plan, SIMD2(3, 3)), 0.3 + world.body.radius, accuracy: 1e-3)
        // The middle of a building is not beside anything.
        XCTAssertNil(Walker(underEye: SIMD3(-9, 1.5, -9), in: world))
    }

    func testManyObstaclesAreFoundThroughTheGrid() throws {
        // A field of posts 3 m apart: every one of them stops a walker, wherever it is.
        var posts: [WalkWorld.Obstacle] = []
        for i in -6...6 { for j in -6...6 { posts.append(.circle(SIMD2(Float(i) * 3, Float(j) * 3), radius: 0.2)) } }
        let world = room(posts)
        XCTAssertEqual(world.obstacles.count, 169)
        for o in posts {
            XCTAssertTrue(world.isBlocked(o.center + SIMD2(0.1, -0.1), feetY: 0))
            XCTAssertFalse(world.isBlocked(o.center + SIMD2(1.5, 1.5), feetY: 0))
        }
    }

    func testPlanShowsGroundObstaclesAndHoles() {
        let world = room([.rect(min: SIMD2(-1, -1), max: SIMD2(1, 1))],
                         ground: { p in abs(p.x) < 3 && abs(p.y) < 3 && !(p.x > 2 && p.y > 2) ? 0 : nil })
        let lines = world.plan(min: SIMD2(-3, -3), max: SIMD2(3, 3), cell: 1).split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines.count, 6)
        XCTAssertEqual(String(lines[0]), "......")
        XCTAssertEqual(String(lines[2]), "..##..", "cells whose centre is within a body radius of the box")
        XCTAssertEqual(String(lines[5]), "..... ", "the missing corner")
    }

    func testStoreysKeepAWalkerOnTheirOwnFloor() throws {
        // A gallery 3 m up over the east half of the room, reached by a ramp from x = -6 to x = 0.
        var world = room()
        func upper(_ p: SIMD2<Float>) -> Float? {
            guard abs(p.y) < 20, p.x > -6, p.x < 20 else { return nil }
            return p.x < 0 ? 3 * (p.x + 6) / 6 : 3
        }
        let lower = world.ground
        world.storeys = { p, y in
            let floors = [lower(p), upper(p)].compactMap { $0 }.sorted()
            return floors.last { $0 <= y }
        }
        // On the ground, walking east: under the gallery, never onto it.
        var low = try XCTUnwrap(Walker(at: SIMD2(2, 5), in: world))
        walk(&low, in: world, wish: SIMD2(1, 0), seconds: 4)
        XCTAssertEqual(low.feet.y, 0)
        XCTAssertGreaterThan(low.feet.x, 7)
        // Up the ramp from its foot: onto the gallery and along it.
        var up = try XCTUnwrap(Walker(at: SIMD2(-7, 0), in: world))
        walk(&up, in: world, wish: SIMD2(1, 0), seconds: 8)
        XCTAssertEqual(up.feet.y, 3, accuracy: 1e-3)
        XCTAssertGreaterThan(up.feet.x, 4)
        // A camera 1.6 m over the gallery stands on the gallery, one 1.6 m over the ground on the ground.
        XCTAssertEqual(try XCTUnwrap(Walker(underEye: SIMD3(5, 4.6, 0), in: world)).feet.y, 3)
        XCTAssertEqual(try XCTUnwrap(Walker(underEye: SIMD3(5, 1.6, 0), in: world)).feet.y, 0)
        // Off the north end of the gallery (z > 20 has no upper floor here, nor ground): stopped at the edge.
        var edge = Walker(feet: SIMD3(5, 3, 19))
        walk(&edge, in: world, wish: SIMD2(0, 1), seconds: 3)
        XCTAssertEqual(edge.feet.y, 3)
        XCTAssertLessThan(edge.feet.z, 20)
    }
}
