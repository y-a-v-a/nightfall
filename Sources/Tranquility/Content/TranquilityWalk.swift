import DemoKit
import Foundation
import simd

/// The site on foot: the walk map the window uses (`SceneProvider.makeWalkWorld`).
///
/// Built from the same layout data as the scene, without building any geometry:
///   - Ground: `LunarTerrain` sampled once into a 10 cm grid over a disc of `radius`
///     round the lander and read back bilinearly (the height model itself costs
///     microseconds a call, the window asks several times a frame). The heights are
///     the rendered mesh's (features finer than its footprint faded), smoothed to at
///     least a boot's 20 cm, so a walker rides over the bootprints rather than into each.
///   - Obstacles: the descent stage (body, engine bell, the four legs' struts, the ladder,
///     the MESA), the experiments, the TV camera, the solar wind staff, a PLSS on its side,
///     us (the two figures, the work lights and the stake) and every rock that stands more
///     than a step proud of the soil.
///   - Body: a suited visitor in lunar gravity.
///
/// The map does not depend on the time of day: day and night share the layout.
enum TranquilityWalk {
    /// Walkable disc round the lander (m). The site's detail cone has 0.5 m cells by 60 m
    /// and ~1 m at 100 m; this takes in all of Little West (its east rim crest is ~86 m
    /// out) and stops where the ground is only the far mesh.
    static let radius: Float = 100
    /// Grid spacing (m): 2,001² heights, 16 MB.
    static let spacing: Float = 0.1
    /// The ground under a boot is smoothed over at least this (m): prints and clods finer
    /// than a sole are not something the feet follow.
    static let minimumFootprint: Float = 0.2

    /// Where a walk starts: 1.5 m in front of the hero camera, a step to its left, so the
    /// photographer standing behind that camera is not in the way. The stage (13.6 m off)
    /// fills the middle of a 35 mm frame with the flag beyond its left side and our
    /// companion to the right; the morning sun is behind the right shoulder, our shadow
    /// runs off to the left. (Nearer, the stage overflows the frame, and on the hero line
    /// the companion stands in front of it.)
    static let start = SIMD2<Float>(8.0, 11.0)
    /// Looking along compass bearing 322° (yaw is anticlockwise from north, so +38°).
    static let startBearing: Float = 322

    struct Group {
        var name: String
        var obstacles: [WalkWorld.Obstacle]
    }

    // MARK: World

    static func world(terrain: LunarTerrain = .shared) -> WalkWorld {
        let grid = HeightGrid(terrain: terrain)
        let groups = obstacleGroups(terrain: terrain)
        contentLog(String(format: "walk map: ground %d² at %.2f m (%.1f MB) within %.0f m; obstacles: ", grid.n, spacing,
                          Double(grid.bytes) / 1e6, radius)
                   + groups.map { "\($0.name) \($0.obstacles.count)" }.joined(separator: ", "))
        return WalkWorld(ground: { grid.height($0) }, obstacles: groups.flatMap(\.obstacles), body: body, start: start,
                         startYaw: -startBearing * .pi / 180)
    }

    /// A suited visitor on the Moon. The real gait was slow (0.4 m/s, reference 5.9); this
    /// walks at an unhurried human pace and lopes at twice that, as Armstrong did to Little
    /// West. Low traction and a heavy suit: a quarter of a second to get going or stop, and
    /// almost no steering in the air. A 0.6 m hop takes 1.7 s.
    static var body: WalkWorld.Body {
        var b = WalkWorld.Body()
        b.gravity = Site.gravity
        b.walkSpeed = 1.5
        b.runSpeed = 3.0
        b.jumpSpeed = (2 * Site.gravity * jumpHeight).squareRoot()
        b.groundResponse = 4
        b.airResponse = 0.3
        // Suit and backpack: a little wider than a person in clothes.
        b.radius = 0.3
        return b
    }

    static let jumpHeight: Float = 0.6

    // MARK: Ground

    /// The surface the walk map follows at p: the terrain at the render mesh's own
    /// footprint there, or `minimumFootprint` where the mesh is finer.
    static func surfaceHeight(_ p: SIMD2<Float>, terrain: LunarTerrain) -> Float {
        terrain.height(x: p.x, z: p.y, footprint: max(minimumFootprint, meshFootprint(p, terrain: terrain)))
    }

    /// The footprint the ground mesh is built with at p (features finer than this are faded).
    static func meshFootprint(_ p: SIMD2<Float>, terrain: LunarTerrain) -> Float {
        TerrainMeshGenerator.footprint(cell: TerrainDetail.cell(p, layout: terrain.layout))
    }

    /// Heights on a square lattice over the walkable disc.
    final class HeightGrid: @unchecked Sendable {
        let n: Int
        let origin: SIMD2<Float>
        let inverseSpacing: Float
        let radiusSquared: Float
        let values: [Float]

        init(terrain: LunarTerrain, radius: Float = TranquilityWalk.radius, spacing: Float = TranquilityWalk.spacing) {
            let n = Int((2 * radius / spacing).rounded(.up)) + 1
            let origin = SIMD2<Float>(-radius, -radius)
            var v = [Float](repeating: 0, count: n * n)
            v.withUnsafeMutableBufferPointer { buf in
                let base = buf.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { j in
                    for i in 0..<n {
                        let p = origin + SIMD2(Float(i), Float(j)) * spacing
                        // Corners outside the disc are never read (beyond one cell past the edge).
                        guard simd_length(p) <= radius + 2 * spacing else { continue }
                        base[j * n + i] = TranquilityWalk.surfaceHeight(p, terrain: terrain)
                    }
                }
            }
            self.n = n
            self.origin = origin
            inverseSpacing = 1 / spacing
            radiusSquared = radius * radius
            values = v
        }

        /// Bilinear height at p, nil outside the disc.
        @inline(__always)
        func height(_ p: SIMD2<Float>) -> Float? {
            guard simd_length_squared(p) <= radiusSquared else { return nil }
            let u = (p.x - origin.x) * inverseSpacing, v = (p.y - origin.y) * inverseSpacing
            let i = min(Int(u), n - 2), j = min(Int(v), n - 2)
            let fx = u - Float(i), fz = v - Float(j)
            let k = j * n + i
            let a = values[k], b = values[k + 1], c = values[k + n], d = values[k + n + 1]
            return (a + (b - a) * fx) * (1 - fz) + (c + (d - c) * fx) * fz
        }

        var bytes: Int { values.count * MemoryLayout<Float>.stride }
    }

    // MARK: Obstacles

    typealias Obstacle = WalkWorld.Obstacle

    static func obstacleGroups(terrain: LunarTerrain) -> [Group] {
        let lander = landerObstacles(terrain: terrain)
        return [
            Group(name: "lander body", obstacles: lander.body),
            Group(name: "lander legs", obstacles: lander.legs),
            Group(name: "lander ladder", obstacles: lander.ladder),
            Group(name: "lander MESA", obstacles: lander.mesa),
            Group(name: "items", obstacles: itemObstacles(terrain: terrain)),
            Group(name: "visitors", obstacles: visitorObstacles(terrain: terrain)),
            Group(name: "rocks", obstacles: rockObstacles(terrain: terrain)),
        ]
    }

    /// A rod from a to b (world) as boxes in plan, one per height band, so a sloping strut
    /// blocks only where it is at body height. `halfWidth` is the half size across the rod
    /// in plan (its radius unless it carries something wider, like the ladder's rails).
    static func rod(_ a: SIMD3<Float>, _ b: SIMD3<Float>, radius: Float, halfWidth: Float? = nil, pieces: Int) -> [Obstacle] {
        let w = halfWidth ?? radius
        return (0..<pieces).map { i in
            let p = a + (b - a) * (Float(i) / Float(pieces)), q = a + (b - a) * (Float(i + 1) / Float(pieces))
            let pp = SIMD2(p.x, p.z), qq = SIMD2(q.x, q.z)
            let lo = min(p.y, q.y) - radius, hi = max(p.y, q.y) + radius
            let len = simd_distance(pp, qq)
            guard len > 1e-3 else { return .circle((pp + qq) * 0.5, radius: max(radius, w), bottom: lo, top: hi) }
            let u = (qq - pp) / len
            return .wall(from: pp - u * radius, to: qq + u * radius, thickness: 2 * w, bottom: lo, top: hi)
        }
    }

    static func plan(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2(p.x, p.z) }

    /// The descent stage, from `LanderLayout` through `Site.landerToWorld` (heading and tilt).
    ///
    /// Nobody walks under it: the base heat shield is 1.49 m above the ground under the
    /// engine (1.3-1.5 m in the world with the 4.4° tilt), below a 1.75 m visitor's head.
    /// Each leg's two secondary struts run at 1.2-1.4 m from the collar on the primary
    /// strut in to the body, closing a triangle with it; the primary strut is above head
    /// height only inside that triangle. The footpads stand 5 cm proud of the soil (they
    /// sank 6 cm into it), less than a step, and are walked over, like the bent probes.
    static func landerObstacles(terrain: LunarTerrain) -> (body: [Obstacle], legs: [Obstacle], ladder: [Obstacle], mesa: [Obstacle]) {
        let w = Site.world(lander:)
        let fits = LanderLayout.fitLegs(heightAt: { terrain.height(x: $0, z: $1) }, normalAt: { terrain.normal(x: $0, z: $1) },
                                        toWorld: Site.landerToWorld)

        // Body: the octagon at mid height in plan, as eight 0.4 m walls just inside its faces and
        // a disc filling the middle. From under the heat shield to above the deck's fittings.
        var body: [Obstacle] = []
        let oct = LanderLayout.octagon
        let mid: Float = 1.9
        let bottom = oct.map { w(SIMD3($0.x, LanderBody.sideBottom - 0.02, $0.y)).y }.min()!
        let top = oct.map { w(SIMD3($0.x, LanderLayout.upperDeck + 0.6, $0.y)).y }.max()!
        let centre = plan(w(SIMD3(0, mid, 0)))
        let wall: Float = 0.4
        for k in 0..<8 {
            let a = plan(w(SIMD3(oct[k].x, mid, oct[k].y))), b = plan(w(SIMD3(oct[(k + 1) % 8].x, mid, oct[(k + 1) % 8].y)))
            let inward = simd_normalize(centre - (a + b) * 0.5)
            body.append(.wall(from: a + inward * (wall / 2), to: b + inward * (wall / 2), thickness: wall, bottom: bottom, top: top))
        }
        body.append(.circle(centre, radius: LanderLayout.quadFaceDistance - wall / 2, bottom: bottom, top: top))
        // The engine bell: its exit 0.48 m up, 1.5 m across, up into the heat shield.
        let exitR = LanderLayout.nozzleExitDiameter / 2 + 0.02
        let rim = (0..<16).map { k -> SIMD3<Float> in
            let a = Float(k) / 16 * 2 * .pi
            return w(SIMD3(exitR * cos(a), LanderLayout.nozzleExitHeight, exitR * sin(a)))
        }
        body.append(.circle(plan(w(SIMD3(0, 1.0, 0))), radius: exitR, bottom: rim.map(\.y).min()!, top: bottom + 0.05))

        var legs: [Obstacle] = []
        var ladder: [Obstacle] = []
        for fit in fits {
            // Primary strut, ball joint to the outrigger (0.145 m outer cylinder with its blanket, collar fittings).
            legs += rod(w(fit.ballJoint), w(fit.strutTop), radius: LanderLayout.upperStrutDiameter / 2 + 0.02, pieces: 8)
            // Secondary struts, collar to the deployment truss, carried 0.2 m on into the body so the
            // triangle they make with it is closed.
            for side: Float in [-1, 1] {
                let a = fit.collar + fit.leg.tangent * (side * 0.075)
                let b = LanderGear.secondaryInboard(fit, side: side)
                let past = b + simd_normalize(b - a) * 0.2
                legs += rod(w(a), w(past), radius: 0.05, pieces: 2)
            }
            // The deployment truss inside that triangle, so the space between the struts is
            // not a pocket a walker could be put into (from the fly camera) and stay trapped in.
            legs += rod(w(fit.leg.radial * 1.9 + SIMD3(0, 1.35, 0)), w(fit.collar), radius: 0.2, pieces: 1)
            guard fit.leg == .forward else { continue }
            // The ladder: rails 20 in apart standing 0.15 m off the strut, from 0.2 m below the
            // first rung to the porch.
            let f = LanderLayout.ladderFrame(fit)
            let rungs = LanderLayout.rungCentres(fit)
            let tBottom = simd_dot(rungs[0] - f.origin, f.along) - 0.2
            let tTop = (2.64 - f.origin.y) / f.along.y
            ladder += rod(w(f.origin + f.along * tBottom), w(f.origin + f.along * tTop), radius: 0.04,
                          halfWidth: LanderLayout.railSpacing / 2 + 0.03, pieces: 6)
        }

        // The MESA pallet, swung down from quad IV: its lower end 0.6 m above the ground.
        let (h, ax, ln, up) = LanderEquipment.mesaFrame()
        let sz = LanderEquipment.mesaSize
        var corners: [SIMD3<Float>] = []
        for a in [-sz.x / 2, sz.x / 2] { for l in [0, sz.y] { for d in [0, sz.z] { corners.append(w(h + ax * a + ln * l + up * d)) } } }
        let across = simd_normalize(plan(w(h + ax) - w(h)))
        let along = SIMD2(-across.y, across.x)
        let pc = corners.map(plan)
        let us = pc.map { simd_dot($0, across) }, vs = pc.map { simd_dot($0, along) }
        let mc = across * (us.min()! + us.max()!) / 2 + along * (vs.min()! + vs.max()!) / 2
        let mesa = [Obstacle(.box(center: mc, halfSize: SIMD2(us.max()! - us.min()!, vs.max()! - vs.min()!) / 2,
                                  angle: atan2(across.y, across.x)),
                             bottom: corners.map(\.y).min()!, top: corners.map(\.y).max()!)]
        return (body, legs, ladder, mesa)
    }

    /// What the crew left, by `ItemLayout` and the builders' dimensions. Low things (bags,
    /// canisters, overshoes, tools, the cable, the fallen flag, the LRRR's cover) are stepped over.
    static func itemObstacles(terrain: LunarTerrain) -> [Obstacle] {
        func g(_ p: SIMD2<Float>) -> Float { terrain.height(x: p.x, z: p.y) }
        typealias L = ItemLayout
        var out: [Obstacle] = []
        // PSEP: the two solar wings, 1.86 m north-south, their outer edges 0.93 m east and west,
        // 0.35 m high; the pallet with its mast and the antenna aimed at the Earth, ~1.1 m.
        let psep = g(L.psep)
        out.append(.rect(min: L.psep - SIMD2(0.95, 0.95), max: L.psep + SIMD2(0.95, 0.95), bottom: psep - 0.1, top: psep + 0.37))
        out.append(.rect(min: L.psep - SIMD2(0.36, 0.36), max: L.psep + SIMD2(0.36, 0.36), bottom: psep - 0.1, top: psep + 1.15))
        // LRRR: the 0.66 m pallet, the array's high edge 0.36 m up.
        let lrrr = g(L.lrrr)
        out.append(.rect(min: L.lrrr - SIMD2(0.34, 0.34), max: L.lrrr + SIMD2(0.34, 0.34), bottom: lrrr - 0.1, top: lrrr + 0.36))
        // TV camera: tripod feet 0.43 m out, the legs ~0.32 m out at knee height, the camera at 1.32 m.
        out.append(.circle(L.tv, radius: 0.33, bottom: g(L.tv) - 0.1, top: g(L.tv) + 1.45))
        // The solar wind staff, 1.47 m.
        out.append(.circle(L.swc, radius: 0.03, bottom: g(L.swc) - 0.1, top: g(L.swc) + 1.5))
        // The PLSS on its side: 0.66 m long (its base towards the heading), 0.25 m deep on the
        // ground, 0.46 m high. (The one on its back is 0.25 m deep: a step.)
        let plss = L.item("plss.2")
        let along = L.bearingVector(plss.heading)
        out.append(Obstacle(.box(center: plss.position, halfSize: SIMD2(0.35, 0.15), angle: atan2(along.y, along.x)),
                            bottom: g(plss.position) - 0.1, top: g(plss.position) + 0.48))
        return out
    }

    /// Us: the companion and the photographer (suited figures), the two work-light tripods
    /// (feet 0.5 m out, the panel at 1.55 m) and the survey stake (1.1 m).
    static func visitorObstacles(terrain: LunarTerrain) -> [Obstacle] {
        func g(_ p: SIMD2<Float>) -> Float { terrain.height(x: p.x, z: p.y) }
        var out: [Obstacle] = []
        for p in [VisitorLayout.companion, VisitorLayout.photographerStand] {
            out.append(.circle(p, radius: 0.3, bottom: g(p) - 0.1, top: g(p) + 1.9))
        }
        for p in VisitorLayout.workLights {
            out.append(.circle(p, radius: 0.36, bottom: g(p) - 0.1, top: g(p) + 1.85))
        }
        out.append(.circle(VisitorLayout.stake, radius: 0.03, bottom: g(VisitorLayout.stake) - 0.1, top: g(VisitorLayout.stake) + 1.15))
        return out
    }

    /// A rock whose top stands more than this above the soil under it is an obstacle (m);
    /// smaller ones are stepped over (the body's step is 0.3 m).
    static let rockMinimumHeight: Float = 0.3

    /// Every rock in the walkable disc that stands `rockMinimumHeight` or more proud of the soil,
    /// placed as `RockMeshes.transform` places it: a box along its yaw, a little inside its
    /// full length and width (the shapes are rounded), from the bed to its top.
    static func rockObstacles(terrain: LunarTerrain) -> [Obstacle] {
        let reach = radius + 2
        // Exposed height is (1 − burial) · height; the transform's tilt and bed only move it a little.
        let candidates = terrain.layout.rocks.filter {
            simd_length($0.position) < reach + $0.radius && $0.size.y * (1 - $0.burial) > rockMinimumHeight - 0.1
        }
        return candidates.compactMap { r in
            let h = RockMeshes.restingHeights(r, terrain: terrain)
            guard h.top - h.ground > rockMinimumHeight else { return nil }
            return Obstacle(.box(center: r.position, halfSize: SIMD2(r.size.x, r.size.z) * 0.45, angle: r.yaw),
                            bottom: h.bottom, top: h.top)
        }
    }
}
