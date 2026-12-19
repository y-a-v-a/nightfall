import DemoKit
import Foundation
import simd

/// The walk map of the house and its pad (`SceneProvider.makeWalkWorld`).
///
/// Built in the reference frame from the same numbers the geometry builders use, then
/// moved to world by `Site.origin`. Ground is the pad as `HouseSite.classify` sees it:
/// terraces, lips, footbridges and interior floors at floor height (all at Y = 0 in the
/// reference frame, so there are no steps), nothing over the pool and the inlets or beyond
/// the pad's edge. The street side ends at the pad's north edge: the terrain past it is not
/// modelled as a place to walk. Obstacles are the walls, columns, every glass panel as drawn
/// (`HouseGlazing.openPanels` leaves the two doors open), the fireplace, kitchen, the larger
/// furniture, the diving board, the pool ladder, the curbs along the drop and the planting pockets.
enum HouseWalk {
    typealias L = HouseLayout
    typealias I = HouseInterior
    typealias O = WalkWorld.Obstacle

    /// Where a walk starts: on the living wing's terrace by the pool's east end, a step west
    /// of Shulman's tripod, looking south (bearing 172°) past the glass living room's corner
    /// to the city, with the pool on the right. The open door is 3 m ahead on the left.
    static let start = SIMD2<Float>(-0.7, 9.9)
    static let startBearing: Float = 172

    /// How far a walker's centre keeps from the edge of the ground (water, the drop): the
    /// toes reach about this far past the centre, so nobody stands with an eye over the pool.
    static let edgeMargin: Float = 0.15

    static func makeWorld() -> WalkWorld {
        let shift = SIMD2(Site.origin.x, Site.origin.z), up = Site.origin.y
        let obstacles = Self.obstacles().map { moved($0, by: shift, up: up) }
        return WalkWorld(ground: { p in groundHeight(p - shift).map { $0 + up } }, obstacles: obstacles,
                         start: start + shift, startYaw: -startBearing * .pi / 180)
    }

    // MARK: Ground

    /// Height of the surface a person stands on at a plan point (reference frame), ignoring
    /// the edge margin; nil over water and off the pad.
    static func surface(_ p: SIMD2<Float>) -> Float? {
        var cell = HouseSite.classify(p)
        // The pad and the cantilevered slab meet at Z = padMax.y, a line both leave out (their
        // rectangles are open): on it, take the slab, or the floor would have a crack there.
        if cell == .outside && p.y == L.padMax.y { cell = HouseSite.classify(SIMD2(p.x, p.y + 0.001)) }
        switch cell {
        case .terrace, .interior, .lip, .bridge: return 0
        case .planter: return HouseSite.planterSoil
        case .water, .outside: return nil
        }
    }

    /// Standing height at a plan point (reference frame): the surface, or nil within
    /// `edgeMargin` of where it ends.
    static func groundHeight(_ p: SIMD2<Float>) -> Float? {
        guard let h = surface(p) else { return nil }
        let m = edgeMargin
        for d in [SIMD2<Float>(m, 0), SIMD2(-m, 0), SIMD2(0, m), SIMD2(0, -m)] where surface(p + d) == nil {
            return nil
        }
        return h
    }

    // MARK: Obstacles

    /// Every obstacle in the reference frame (floor = 0).
    static func obstacles() -> [O] {
        var o: [O] = []
        o += structure()
        o += glass()
        o += fittings()
        o += furniture()
        o += site()
        return o
    }

    /// Columns and the solid walls (with the 50 mm steel cladding outside them: every wall
    /// is grown by that much all round, which keeps the doorways at 0.8 m or more).
    static func structure() -> [O] {
        var o: [O] = []
        // A 4-inch H column is 106 × 103 mm: a 75 mm circle holds it.
        for (p, _) in HouseStructure.columnPositions {
            o.append(.circle(p, radius: 0.075, bottom: 0, top: L.glassHead))
        }
        let clad: Float = 0.05
        for (lo, hi) in HouseStructure.wallBoxes {
            o.append(.rect(min: SIMD2(lo.x, lo.z) - clad, max: SIMD2(hi.x, hi.z) + clad, bottom: lo.y, top: hi.y))
        }
        return o
    }

    /// Each sliding panel as drawn, as a strip across both tracks: an open panel overlaps its
    /// neighbour and leaves its own place empty, so the doorway falls out of the glazing.
    static func glass() -> [O] {
        let G = HouseGlazing.self
        let thickness = 2 * (G.trackOffset + G.frameDepth * 0.5)
        var o: [O] = []
        for (li, line) in G.lines.enumerated() {
            for bi in line.bays.indices {
                for (pa, pb, _) in G.panels(line: li, bay: bi) {
                    let a = line.world(pa, 0, 0), b = line.world(pb, 0, 0)
                    o.append(.wall(from: SIMD2(a.x, a.z), to: SIMD2(b.x, b.z), thickness: thickness, bottom: 0, top: L.glassHead))
                }
            }
        }
        return o
    }

    /// Fireplace, its planter, the kitchen counters and the master bedroom's storage wall.
    static func fittings() -> [O] {
        var o: [O] = []
        // Fire-box, steel angles and the hood down to 1.5 m: one block from floor to ceiling
        // (the 20 mm cap stone and the hood's angle band stand proud of the footprint).
        o.append(.rect(min: L.fireplaceMin - 0.02, max: L.fireplaceMax + 0.02, bottom: 0, top: L.ceiling))
        // Stone planter on its east side with leafy plants.
        o.append(.rect(min: SIMD2(L.fireplaceMax.x, L.fireplaceMin.y), max: SIMD2(L.firePlanterMaxX, L.fireplaceMax.y), bottom: 0, top: 1.2))
        // Island run (the stainless top overhangs 10–20 mm), and the back run with the pink
        // tower at its north end (its handle stands 30 mm proud).
        let z = I.counterZ
        o.append(.rect(min: SIMD2(L.kitchenMin.x - 0.02, z.z0 - 0.02), max: SIMD2(L.kitchenMin.x + I.counterDepth + 0.02, z.z1 + 0.02),
                       bottom: 0, top: 0.95))
        o.append(.rect(min: SIMD2(L.kitchenMax.x - I.towerDepth - 0.03, z.z0), max: SIMD2(L.kitchenMax.x + 0.01, z.z1 + 0.02),
                       bottom: 0, top: 2.0))
        // Master bedroom storage along the street wall.
        let t = L.wallThickness * 0.5
        o.append(.rect(min: SIMD2(-6.096 + t, t), max: SIMD2(-t, t + I.storageDepth), bottom: 0, top: L.ceiling))
        return o
    }

    /// The furniture a person walks round (rugs, lamps' bases on tables and small things are not).
    static func furniture() -> [O] {
        var o: [O] = []
        func plan(_ p: SIMD3<Float>) -> SIMD2<Float> { SIMD2(p.x, p.z) }
        // Dining table with its six chairs (their backs 0.27 m out from the chair centres).
        let d = plan(I.diningCentre)
        let dh = SIMD2(I.diningChairOffset + 0.27, I.diningTableSize.y * 0.5)
        o.append(.rect(min: d - dh, max: d + dh, bottom: 0, top: 0.86))
        // Living room.
        let ct = plan(I.coffeeTableAt), ch = I.coffeeTableSize * 0.5
        o.append(.rect(min: ct - ch, max: ct + ch, bottom: 0, top: 0.41))
        o.append(placed(I.sofaAt, yaw: .pi, centre: .zero, half: SIMD2(I.sofaLength * 0.5 + 0.03, 0.42), top: 0.75))
        // Hi-fi console (0.42 m deep) and the LP sleeves leaning against its front.
        o.append(placed(I.consoleAt, yaw: .pi, centre: SIMD2(0, 0.08), half: SIMD2(I.consoleWidth * 0.5, 0.29), top: 0.75))
        for (at, yaw) in I.livingChairs { o.append(loungeChair(at, yaw)) }
        let st = plan(I.sofaSideTableAt)
        o.append(.rect(min: st - 0.25, max: st + 0.25, bottom: 0, top: 0.96))
        o.append(placed(I.magazineRackAt, yaw: .pi / 2, centre: .zero, half: SIMD2(0.22, 0.18), top: 0.43))
        // The philodendron: its pot and the stems that reach a walker's legs.
        o.append(.circle(plan(I.floorPlantAt), radius: 0.25, bottom: 0, top: 1.1))
        // Bedrooms: beds (2 m long, the cover hanging 10 mm over the sides), night table, desk and its chair.
        for (c, w) in [(I.masterBed, I.masterBedWidth)] + I.childBeds.map({ ($0, I.childBedWidth) }) {
            o.append(.rect(min: SIMD2(c.x - w * 0.5 - 0.01, c.y - 1.0), max: SIMD2(c.x + w * 0.5 + 0.01, c.y + 1.01), bottom: 0, top: 0.6))
        }
        let (n0, n1) = I.nightTable
        o.append(.rect(min: plan(n0), max: plan(n1), bottom: 0, top: n1.y + 0.48))
        let desk = plan(I.deskAt)
        o.append(.rect(min: SIMD2(desk.x - I.deskSize.x * 0.5, desk.y - I.deskSize.y * 0.5),
                       max: SIMD2(desk.x + I.deskSize.x * 0.5, I.deskChairAt.z + 0.27), bottom: 0, top: 0.86))
        // Terrace: chaises (back raised to ~0.85 m), the round side table, the west terrace's
        // lounge chairs and table, and the bowl planters with their agave and succulents.
        for (at, yaw) in I.chaises {
            o.append(placed(at, yaw: yaw, centre: .zero, half: SIMD2(0.38, 0.96), top: 0.9))
        }
        o.append(.circle(plan(I.poolSideTableAt), radius: 0.25, bottom: 0, top: 0.44))
        for (at, yaw) in I.terraceChairs { o.append(loungeChair(at, yaw)) }
        let tt = plan(I.terraceTableAt), th = I.terraceTableSize * 0.5
        o.append(.rect(min: tt - th, max: tt + th, bottom: 0, top: 0.4))
        for (at, r, h) in I.bowlPlanters {
            o.append(.circle(plan(at), radius: r, bottom: 0, top: h + r))
        }
        return o
    }

    /// Diving board, pool ladder, the curbs along the drop and the planting pockets.
    static func site() -> [O] {
        let S = HouseSite.self
        var o: [O] = []
        // The board's pedestal and the part of the board over the terrace (its top is 0.42 m:
        // over a step, so a walker goes round it).
        let poolEdge = L.poolWest.max.y + L.lip
        o.append(.rect(min: SIMD2(S.divingBoardX - 0.3, poolEdge), max: SIMD2(S.divingBoardX + 0.3, S.divingPedestalZ.z1),
                       bottom: 0, top: S.divingBoardTop))
        // Ladder rails: they arch over the edge and come down 0.34 m onto the terrace.
        o.append(.rect(min: SIMD2(S.ladderX[0] - 0.03, poolEdge), max: SIMD2(S.ladderX[1] + 0.03, poolEdge + 0.36),
                       bottom: 0, top: S.ladderTop + 0.02))
        // Curbs (0.32 m, over a step) along the south edge west of the living room and the west edge.
        // The east one is 0.19 m: a walker steps over it, and the pad ends behind it anyway.
        let w = S.curbWidth
        o.append(.rect(min: SIMD2(L.padMin.x, L.padMax.y - w), max: SIMD2(-0.07, L.padMax.y), bottom: 0, top: S.curbHeight))
        o.append(.rect(min: SIMD2(L.padMin.x, 8.45), max: SIMD2(L.padMin.x + w, L.padMax.y - w), bottom: 0, top: S.curbHeight))
        // Planting pockets: succulent mounds up to ~0.4 m, not walked on.
        for r in L.planters {
            o.append(.rect(min: r.min, max: r.max, bottom: S.planterSoil, top: 0.4))
        }
        return o
    }

    /// The Van Keppel-Green lounge chair (rod frame ±0.39 m wide with the arm caps, front legs
    /// 0.37 m forward, back cushion reclined to 0.52 m behind the centre).
    static func loungeChair(_ at: SIMD3<Float>, _ yaw: Float) -> O {
        placed(at, yaw: yaw, centre: SIMD2(0, -0.075), half: SIMD2(0.40, 0.45), top: 0.9)
    }

    /// A box in a piece's own frame (`HouseFurniture.place`: origin at `at`, turned by `yaw`
    /// about +Y, front towards local +Z), with its centre and half size in that frame.
    static func placed(_ at: SIMD3<Float>, yaw: Float, centre: SIMD2<Float>, half: SIMD2<Float>, top: Float) -> O {
        // Rotation about +Y takes local (x, z) to (x cos + z sin, −x sin + z cos): the plan
        // box's angle (counter-clockwise from X towards Z) is −yaw.
        let c = cos(yaw), s = sin(yaw)
        let world = SIMD2(at.x, at.z) + SIMD2(centre.x * c + centre.y * s, -centre.x * s + centre.y * c)
        return O(.box(center: world, halfSize: half, angle: -yaw), bottom: at.y, top: at.y + top)
    }

    /// An obstacle moved in plan and in height.
    static func moved(_ o: O, by d: SIMD2<Float>, up: Float) -> O {
        var o = o
        switch o.shape {
        case .circle(let c, let r): o.shape = .circle(center: c + d, radius: r)
        case .box(let c, let h, let a): o.shape = .box(center: c + d, halfSize: h, angle: a)
        }
        o.bottom += up
        o.top += up
        return o
    }
}
