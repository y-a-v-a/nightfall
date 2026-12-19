@testable import DemoKit
import Foundation
import Nightfall
import simd
@testable import Tranquility
import XCTest

/// The site on foot (`TranquilityWalk`): ground, obstacles, body and start. Builds the walk
/// map on its own from the layout data (never `makeScene`), once for the whole class.
final class WalkTests: XCTestCase {
    private static let built: (world: WalkWorld, seconds: Double) = {
        // The terrain model exists before the map in the app (`makeScene` built it): time the map alone.
        let terrain = LunarTerrain.shared
        let t0 = Date()
        let w = TranquilityWalk.world(terrain: terrain)
        return (w, Date().timeIntervalSince(t0))
    }()

    private var world: WalkWorld { Self.built.world }
    private let terrain = LunarTerrain.shared
    private let dt: Float = 1.0 / 60

    /// Random plan points in the walkable disc (deterministic).
    private func points(_ count: Int, radius: Float = TranquilityWalk.radius - 0.5, seed: UInt64 = 7) -> [SIMD2<Float>] {
        var rng = SplitMix(seed: seed)
        return (0..<count).map { _ in
            let r = radius * rng.unit().squareRoot(), a = rng.range(0, 2 * .pi)
            return SIMD2(cos(a), sin(a)) * r
        }
    }

    /// Compass bearing from a to b (degrees).
    private func bearing(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let d = b - a
        let deg = atan2(d.x, -d.y) * 180 / .pi
        return deg < 0 ? deg + 360 : deg
    }

    private func angle(_ a: Float, _ b: Float) -> Float {
        let d = (a - b).truncatingRemainder(dividingBy: 360)
        return d > 180 ? d - 360 : (d < -180 ? d + 360 : d)
    }

    // MARK: Build

    func testBuildTimeSizeAndGroups() {
        let groups = TranquilityWalk.obstacleGroups(terrain: terrain)
        print(String(format: "walk map built in %.2f s; ", Self.built.seconds)
              + groups.map { "\($0.name): \($0.obstacles.count)" }.joined(separator: ", "))
        XCTAssertEqual(world.obstacles.count, groups.reduce(0) { $0 + $1.obstacles.count })
        let count = Dictionary(uniqueKeysWithValues: groups.map { ($0.name, $0.obstacles.count) })
        XCTAssertEqual(count["lander body"], 10)
        XCTAssertEqual(count["lander legs"], 4 * (8 + 2 * 2 + 1))
        XCTAssertEqual(count["lander ladder"], 6)
        XCTAssertEqual(count["lander MESA"], 1)
        XCTAssertGreaterThan(count["rocks"] ?? 0, 10)
        let grid = TranquilityWalk.HeightGrid(terrain: terrain, radius: 2, spacing: TranquilityWalk.spacing)
        XCTAssertEqual(grid.n, 41)
        // The full grid: 2,001² floats.
        let n = Int((2 * TranquilityWalk.radius / TranquilityWalk.spacing).rounded(.up)) + 1
        XCTAssertLessThan(n * n * 4, 50_000_000)
        XCTAssertLessThan(Self.built.seconds, 20)
    }

    // MARK: Start

    /// The start is free ground, the stage and the fallen flag are in a 35 mm frame
    /// (±27°) looking along the start yaw, and nothing tall stands close in front.
    func testStartIsStandableAndFramesTheStage() throws {
        let w = try XCTUnwrap(Walker(at: world.start, in: world))
        XCTAssertEqual(w.feet.y, terrain.height(x: world.start.x, z: world.start.y), accuracy: 0.05)
        // Yaw → compass bearing: yaw 0 looks north, positive turns west.
        let look = -world.startYaw * 180 / .pi
        let view = (look + 360).truncatingRemainder(dividingBy: 360)
        XCTAssertLessThan(abs(angle(bearing(world.start, .zero), view)), 10, "the stage near the middle")
        let flag = ItemLayout.footprints.first { $0.name == "flag" }!.centre
        XCTAssertLessThan(abs(angle(bearing(world.start, flag), view)), 25, "the flag in the frame")
        let companion = angle(bearing(world.start, VisitorLayout.companion), view)
        XCTAssertGreaterThan(companion, 5, "the companion right of the stage")
        XCTAssertLessThan(companion, 27)
        XCTAssertGreaterThan(simd_distance(world.start, VisitorLayout.companion), 3)
        // The same start by day and by night: the map does not read the config.
        XCTAssertEqual(TranquilityWalk.start, world.start)
    }

    // MARK: Ground

    /// The grid reads back the surface it sampled to within a centimetre, and that surface
    /// is the rendered ground less what is finer than a boot (prints, clods): measured
    /// against the terrain at the mesh's own footprint and at full detail.
    func testGroundMatchesTerrain() throws {
        var grid: [Float] = [], render: [Float] = [], full: [Float] = []
        var worst = (error: Float(0), at: SIMD2<Float>.zero, footprint: Float(0))
        for p in points(4000) {
            let g = try XCTUnwrap(world.ground(p))
            grid.append(abs(g - TranquilityWalk.surfaceHeight(p, terrain: terrain)))
            render.append(abs(g - terrain.height(x: p.x, z: p.y, footprint: TranquilityWalk.meshFootprint(p, terrain: terrain))))
            full.append(abs(g - terrain.height(x: p.x, z: p.y)))
            if full.last! > worst.error { worst = (full.last!, p, TranquilityWalk.meshFootprint(p, terrain: terrain)) }
        }
        print(String(format: "walk ground: largest difference from full detail %.3f m at (%.1f, %.1f), where the mesh footprint is %.2f m",
                     worst.error, worst.at.x, worst.at.y, worst.footprint))
        // The trampled ground near the stage, where the prints are.
        var near: [Float] = [], nearFull: [Float] = []
        for p in points(4000, radius: 15, seed: 11) {
            let g = try XCTUnwrap(world.ground(p))
            near.append(abs(g - terrain.height(x: p.x, z: p.y, footprint: TranquilityWalk.meshFootprint(p, terrain: terrain))))
            nearFull.append(abs(g - terrain.height(x: p.x, z: p.y)))
        }
        func stats(_ e: [Float]) -> (mean: Float, p99: Float, max: Float) {
            let s = e.sorted()
            return (e.reduce(0, +) / Float(e.count), s[Int(Float(s.count) * 0.99)], s.last!)
        }
        for (name, e) in [("grid vs sampled surface", grid), ("vs render footprint", render), ("vs full detail", full),
                          ("vs render footprint within 15 m", near), ("vs full detail within 15 m", nearFull)] {
            let s = stats(e)
            print(String(format: "walk ground %@: mean %.4f m, p99 %.4f m, max %.4f m", name, s.mean, s.p99, s.max))
        }
        XCTAssertLessThan(stats(grid).max, 0.01)
        XCTAssertLessThan(stats(render).p99, 0.03)
        XCTAssertLessThan(stats(render).max, 0.06)
        XCTAssertLessThan(stats(near).p99, 0.03)
        XCTAssertLessThan(stats(near).max, 0.06)
        // Full detail is finer than the rendered ground (the far mesh smooths small craters
        // away); near the stage, where the mesh is fine, they agree to a print's depth.
        XCTAssertLessThan(stats(nearFull).max, 0.08)
    }

    func testGroundEndsAtTheWalkableDisc() {
        let r = TranquilityWalk.radius
        for k in 0..<64 {
            let a = Float(k) / 64 * 2 * .pi
            let d = SIMD2(cos(a), sin(a))
            XCTAssertNotNil(world.ground(d * (r - 0.05)))
            XCTAssertNil(world.ground(d * (r + 0.05)))
            XCTAssertNil(world.ground(d * 5000))
        }
    }

    /// The window asks several times a frame on the main thread: well under 10 µs a call.
    func testGroundIsFast() {
        let pts = points(4096, seed: 3)
        let ground = world.ground
        var sum: Float = 0
        let rounds = 250
        let t0 = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<rounds { for p in pts { sum += ground(p) ?? 0 } }
        let ns = Double(DispatchTime.now().uptimeNanoseconds - t0) / Double(rounds * pts.count)
        print(String(format: "walk ground: %.3f µs per call (checksum %.1f)", ns / 1000, sum))
        XCTAssertLessThan(ns, 1000)
    }

    // MARK: Walking

    /// From the start straight at the stage: the walker stops against it and is never
    /// inside anything on the way.
    func testWalkToTheLanderStopsAtIt() throws {
        var w = try XCTUnwrap(Walker(at: world.start, in: world))
        let wish = -world.start
        var closest = Float.greatestFiniteMagnitude
        for frame in 0..<(20 * 60) {
            w.step(in: world, dt: dt, wish: wish)
            XCTAssertFalse(world.isBlocked(w.plan, feetY: w.feet.y), "inside an obstacle at frame \(frame), \(w.plan)")
            closest = min(closest, simd_length(w.plan))
        }
        print(String(format: "walk to the lander: stopped at (%.2f, %.2f), %.2f m from the centre", w.plan.x, w.plan.y,
                     simd_length(w.plan)))
        // Against the body: its faces are 1.94-2.06 m out (and lean 0.15 m east), plus the body's radius.
        XCTAssertLessThan(simd_length(w.plan), 2.8)
        XCTAssertGreaterThan(closest, 2.0)
        XCTAssertLessThan(simd_length(w.velocity), 0.05, "stopped, not sliding round it")
    }

    /// A minute's walk east from the start, over Little West's rim, across its floor 4 m down
    /// and out up its east wall: the feet stay on the map's ground, without ever falling.
    func testLongWalkKeepsFeetOnTheGround() throws {
        var w = try XCTUnwrap(Walker(at: world.start, in: world))
        var airborne = 0
        var low = Float.greatestFiniteMagnitude, high = -Float.greatestFiniteMagnitude
        let littleWest = SIMD2<Float>(69.5, -3)
        for _ in 0..<(60 * 60) {
            w.step(in: world, dt: dt, wish: littleWest - world.start)
            XCTAssertFalse(world.isBlocked(w.plan, feetY: w.feet.y))
            guard w.onGround else { airborne += 1; continue }
            let g = try XCTUnwrap(world.ground(w.plan))
            XCTAssertEqual(w.feet.y, g, accuracy: 1e-4)
            low = min(low, g)
            high = max(high, g)
        }
        let travelled = simd_distance(w.plan, world.start)
        print(String(format: "long walk: ended at (%.1f, %.1f), %.1f m from the start, ground %.2f…%.2f m, %d frames airborne",
                     w.plan.x, w.plan.y, travelled, low, high, airborne))
        XCTAssertEqual(airborne, 0)
        XCTAssertGreaterThan(travelled, 70)
        XCTAssertGreaterThan(high - low, 3, "down into Little West and out")
    }

    /// A standing jump: 0.6 m up, 1.72 s in the air (v = √(2gh), t = 2v/g with g = 1.62).
    func testJumpFollowsLunarGravity() throws {
        var w = try XCTUnwrap(Walker(at: world.start, in: world))
        let g0 = w.feet.y
        w.step(in: world, dt: dt, wish: .zero, jump: true)
        var peak = w.feet.y - g0
        var frames = 1
        while !w.onGround && frames < 600 {
            w.step(in: world, dt: dt, wish: .zero)
            peak = max(peak, w.feet.y - g0)
            frames += 1
        }
        let airtime = Float(frames) * dt
        let v = world.body.jumpSpeed
        print(String(format: "jump: %.3f m high, %.3f s in the air (expected %.3f m, %.3f s)", peak, airtime,
                     v * v / (2 * Site.gravity), 2 * v / Site.gravity))
        XCTAssertEqual(world.body.gravity, Site.gravity)
        XCTAssertEqual(peak, TranquilityWalk.jumpHeight, accuracy: 0.02)
        XCTAssertEqual(airtime, 2 * v / Site.gravity, accuracy: 0.05)
        XCTAssertTrue(w.onGround)
        XCTAssertEqual(w.feet.y, g0, accuracy: 0.01)
    }

    // MARK: Cameras

    /// Every named view taken from standing height (eye 1.4-1.75 m up) in the walkable disc
    /// is over the map's ground, and a walker can stand there. Five views are closer to
    /// something than a suited body's half width (the hero, `ground.visitor` and
    /// `visitor-shadow` a hand's breadth in front of the photographer's visor, `lander.plaque`
    /// against the ladder strut, `ground.double` 0.26 m from the PLSS on its side): there the
    /// walker stands beside the thing, within a metre of the camera.
    func testStandingCamerasAreOverGround() {
        let tooClose: Set<String> = ["hero", "ground.visitor", "visitor-shadow", "lander.plaque", "ground.double"]
        var checked: [String] = []
        for time in [SiteTime.day, .night] {
            for (name, cam) in TranquilityCameras.all(for: time).sorted(by: { $0.key < $1.key }) {
                let p = SIMD2(cam.position.x, cam.position.z)
                guard simd_length(p) < TranquilityWalk.radius - 1 else { continue }
                let eye = cam.position.y - terrain.height(x: p.x, z: p.y)
                guard eye >= 1.4 && eye <= 1.75 else { continue }
                if time == .day { checked.append(name) }
                guard let g = world.ground(p) else { XCTFail("\(name): no ground"); continue }
                XCTAssertEqual(cam.position.y - g, eye, accuracy: 0.05, name)
                guard let stand = Walker(underEye: cam.position, in: world) else {
                    XCTFail("\(name): a walker cannot stand there")
                    continue
                }
                XCTAssertFalse(world.isBlocked(stand.plan, feetY: stand.feet.y), name)
                if tooClose.contains(name) {
                    XCTAssertGreaterThan(simd_distance(stand.plan, p), 0.01, "\(name) is no longer against anything: take it off the list")
                    XCTAssertLessThan(simd_distance(stand.plan, p), 1, name)
                } else {
                    XCTAssertEqual(simd_distance(stand.plan, p), 0, accuracy: 1e-4, name)
                }
            }
        }
        print("standing cameras: " + checked.joined(separator: ", "))
        XCTAssertGreaterThan(checked.count, 10)
    }

    // MARK: Plan

    /// The plan round the stage, printed for checking by eye: the body, four legs with the
    /// ladder on the west-south-west one, the MESA, the experiments and the rocks. A few
    /// spot checks keep it honest.
    func testPlanAroundTheLander() {
        print("plan ±12 m at 0.25 m (north up, x east):\n" + world.plan(min: SIMD2(-12, -12), max: SIMD2(12, 12), cell: 0.25))
        print("plan ±15 m at 0.5 m:\n" + world.plan(min: SIMD2(-15, -15), max: SIMD2(15, 15), cell: 0.5))
        func blocked(_ p: SIMD2<Float>) -> Bool { world.isBlocked(p, feetY: world.ground(p)!) }
        XCTAssertTrue(blocked(.zero), "under the stage")
        for leg in 0..<4 {
            let bearing = Site.landerHeading + Float(leg) * 90
            // On the strut at the collar (3.6 m out) and between body and pad on the leg's line.
            XCTAssertTrue(blocked(Site.position(bearing: bearing, distance: 3.6)), "leg at \(bearing)°")
            XCTAssertTrue(blocked(Site.position(bearing: bearing, distance: 2.8)), "inside leg triangle at \(bearing)°")
            // Clear between the legs, 3.8 m out (the MESA reaches 3.2 m out on its quad).
            XCTAssertFalse(blocked(Site.position(bearing: bearing + 45, distance: 3.8)), "between legs at \(bearing + 45)°")
        }
        // The pads (5 cm proud) are walked over, beyond the strut.
        XCTAssertFalse(blocked(Site.position(bearing: Site.landerHeading + 90, distance: 4.25 + 0.5)))
        XCTAssertTrue(blocked(ItemLayout.psep))
        XCTAssertTrue(blocked(ItemLayout.tv))
        XCTAssertTrue(blocked(VisitorLayout.companion))
        XCTAssertFalse(blocked(ItemLayout.flagBase + SIMD2(0.5, 0)), "the fallen flag is stepped over")
    }
}
