import DemoKit
import Foundation
import Nightfall
import simd

/// The steel frame, roof and solid walls (reference 2.2–2.5).
///
/// Construction logic:
///   - 4-inch H columns on the 20-ft grid, floor to the underside of the beams (2.44 m).
///   - 12-inch I-beams along every column line, continuous, running past the last
///     column into the overhangs so their cut I-shaped ends show at the roof edge.
///   - The 5-inch ribbed deck sits on the beams: its ribs are the ceiling (2.745 m),
///     running north–south in the bedroom wing (spanning between the Z = 0 and
///     Z = 6.096 beams, cantilevering south) and east–west in the living wing
///     (spanning between the X = 0 and X = 6.096 beams, cantilevering west).
///   - Insulation, roofing and gravel on top; a dark fascia band round the edge.
///   - The street (north) wall is clad outside in the same deck profile on end.
enum HouseStructure {
    typealias L = HouseLayout

    static func build(_ b: inout MeshBatch, _ m: HouseMaterials) {
        columns(&b, m)
        beams(&b, m)
        deck(&b, m)
        roof(&b, m)
        walls(&b, m)
    }

    /// Column positions and whether the flanges run along X (true) or Z (false).
    static var columnPositions: [(SIMD2<Float>, Bool)] {
        var c: [(SIMD2<Float>, Bool)] = []
        // Carport street side (visible) and the corner of the children's room.
        c.append((SIMD2(-18.288, 0), true))
        c.append((SIMD2(-12.192, 0), true))
        // Bedroom wing, south line.
        for x in [-18.288, -12.192, -6.096] as [Float] { c.append((SIMD2(x, 6.096), true)) }
        // Living wing, both lines.
        for x in [0, 6.096] as [Float] {
            for z in [6.096, 12.192, 18.288, 21.336] as [Float] { c.append((SIMD2(x, z), false)) }
        }
        return c
    }

    static func columns(_ b: inout MeshBatch, _ m: HouseMaterials) {
        for (p, alongX) in columnPositions {
            // Profile x maps to cross(up, +Y): up = +Z gives flanges parallel to X; up = +X gives flanges parallel to Z.
            let up: SIMD3<Float> = alongX ? SIMD3(0, 0, 1) : SIMD3(1, 0, 0)
            b.add(HG.wideFlange(from: SIMD3(p.x, 0, p.y), to: SIMD3(p.x, L.glassHead, p.y), up: up,
                                depth: L.columnDepth, width: L.columnFlange, flange: L.columnFlangeT, web: L.columnWebT), m.steel)
            // Base plate.
            b.add(HG.box(p.x - 0.09, 0, p.y - 0.09, p.x + 0.09, 0.012, p.y + 0.09), m.steel)
        }
    }

    /// Beam lines as (start, end) in plan.
    static var beamLines: [(SIMD2<Float>, SIMD2<Float>)] {
        var lines: [(SIMD2<Float>, SIMD2<Float>)] = []
        // Bedroom wing: east–west beams on the north and south lines, out to the east overhang.
        lines.append((SIMD2(L.roofBedMin.x, 0), SIMD2(L.roofBedMax.x, 0)))
        lines.append((SIMD2(L.roofBedMin.x, 6.096), SIMD2(L.roofBedMax.x, 6.096)))
        // Bedroom wing: north–south beams on the column lines, into the south overhang.
        for x in [-18.288, -12.192, -6.096] as [Float] { lines.append((SIMD2(x, 0), SIMD2(x, L.roofBedMax.y))) }
        // Living wing: north–south beams on X = 0 and X = 6.096, into the south overhang.
        for x in [0, 6.096] as [Float] { lines.append((SIMD2(x, 0), SIMD2(x, L.roofLivMax.y))) }
        // Living wing: east–west beams on the Z lines, from the west overhang's edge to the east overhang's edge.
        for z in [12.192, 18.288, 21.336] as [Float] { lines.append((SIMD2(L.roofLivMin.x, z), SIMD2(L.roofLivMax.x, z))) }
        return lines
    }

    static func beams(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let y = L.glassHead + L.beamDepth * 0.5
        for (s, e) in beamLines {
            b.add(HG.wideFlange(from: SIMD3(s.x, y, s.y), to: SIMD3(e.x, y, e.y), up: SIMD3(0, 1, 0),
                                depth: L.beamDepth, width: L.beamFlange, flange: L.beamFlangeT, web: L.beamWebT), m.steel)
        }
    }

    static func deck(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let pan = L.deckTop - 0.01                 // underside of the deck's top plate
        let depth = pan - L.ceiling               // ribs hang down to the top of the beams
        let down = SIMD3<Float>(0, -1, 0)
        let north = L.streetWallOuter
        // Bedroom wing (ribs along Z): west part to the inside corner, including the south overhang.
        b.add(HG.ribbedSheet(origin: SIMD3(L.roofBedMin.x, pan, north), across: SIMD3(1, 0, 0), along: SIMD3(0, 0, 1), out: down,
                             width: L.roofLivMin.x - L.roofBedMin.x, length: L.roofBedMax.y - north, depth: depth), m.steel)
        // Bedroom wing east part (over the master bedroom's east end and the NE core), to the Z = 6.096 beam.
        b.add(HG.ribbedSheet(origin: SIMD3(L.roofLivMin.x, pan, north), across: SIMD3(1, 0, 0), along: SIMD3(0, 0, 1), out: down,
                             width: L.roofBedMax.x - L.roofLivMin.x, length: 6.096 - north, depth: depth), m.steel)
        // Living wing (ribs along X), from the Z = 6.096 beam to the south overhang.
        b.add(HG.ribbedSheet(origin: SIMD3(L.roofLivMin.x, pan, 6.096), across: SIMD3(0, 0, 1), along: SIMD3(1, 0, 0), out: down,
                             width: L.roofLivMax.y - 6.096, length: L.roofLivMax.x - L.roofLivMin.x, depth: depth), m.steel)
    }

    /// The roof outline (union of the two roof slabs), counter-clockwise seen from above.
    static var roofOutline: [SIMD2<Float>] {
        let n = L.streetWallOuter
        return [SIMD2(L.roofBedMin.x, n), SIMD2(L.roofBedMin.x, L.roofBedMax.y), SIMD2(L.roofLivMin.x, L.roofBedMax.y),
                SIMD2(L.roofLivMin.x, L.roofLivMax.y), SIMD2(L.roofLivMax.x, L.roofLivMax.y), SIMD2(L.roofLivMax.x, n)]
    }

    static func roof(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let n = L.streetWallOuter
        // Insulation + roofing + gravel: two slabs (gravel texture on all faces; the sides hide behind the fascia).
        b.add(HG.box(L.roofBedMin.x, L.deckTop - 0.005, n, L.roofLivMin.x, L.roofTop, L.roofBedMax.y), m.gravel)
        b.add(HG.box(L.roofLivMin.x, L.deckTop - 0.005, n, L.roofLivMax.x, L.roofTop, L.roofLivMax.y), m.gravel)
        // Fascia: a dark painted steel band from the top of the beams to a little gravel stop above the roof.
        let y0 = L.ceiling - 0.005, y1 = L.roofTop + 0.035, t: Float = 0.012
        let o = roofOutline
        for i in 0..<o.count {
            let a = o[i], c = o[(i + 1) % o.count]
            let d = simd_normalize(c - a)
            let outward = SIMD2<Float>(-d.y, d.x)   // the outline runs west edge southwards first, so this points out
            var lo = simd_min(a, c), hi = simd_max(a, c)
            // Thicken outwards and extend over the corners.
            if abs(d.x) > 0.5 {
                lo.x -= t; hi.x += t
                if outward.y > 0 { hi.y += t } else { lo.y -= t }
            } else {
                lo.y -= t; hi.y += t
                if outward.x > 0 { hi.x += t } else { lo.x -= t }
            }
            b.add(HG.box(lo.x, y0, lo.y, hi.x, y1, hi.y), m.trim)
            // Gravel stop cap.
            b.add(HG.box(lo.x - 0.004, y1, lo.y - 0.004, hi.x + 0.004, y1 + 0.008, hi.y + 0.004), m.trim)
        }
        // Roof drains / vent stacks and the fireplace flue cap.
        let fc = (L.fireplaceMin + L.fireplaceMax) * 0.5
        b.add(Shapes.cylinder(from: SIMD3(fc.x, L.roofTop, fc.y), to: SIMD3(fc.x, L.roofTop + 0.9, fc.y), radius: 0.16, segments: 20), m.darkMetal)
        b.add(HG.box(fc.x - 0.24, L.roofTop + 0.9, fc.y - 0.24, fc.x + 0.24, L.roofTop + 0.94, fc.y + 0.24), m.darkMetal)
        for p in [SIMD2<Float>(2.2, 2.0), SIMD2<Float>(-3.0, 1.2)] {
            b.add(Shapes.cylinder(from: SIMD3(p.x, L.roofTop, p.y), to: SIMD3(p.x, L.roofTop + 0.35, p.y), radius: 0.05, segments: 12), m.darkMetal)
        }
    }

    /// The door in the core's south wall to the service porch (X range), and its head height.
    static let coreDoor: (x0: Float, x1: Float) = (4.35, 5.25)
    static let doorHead: Float = 2.13
    /// Width of the doorway left at the south end of the partition between the bedrooms.
    static let partitionDoor: Float = 0.9

    /// The solid gypsum walls as boxes (min, max) in the reference frame, in build order.
    /// Also the walk map's walls (`HouseWalk`).
    static var wallBoxes: [(SIMD3<Float>, SIMD3<Float>)] {
        let t = L.wallThickness * 0.5
        let top = L.deckTop - 0.01
        return [
            // Street wall (north side of the bedroom wing and core), X −12.192 → 6.096 at Z = 0.
            (SIMD3(-12.192, 0, -t + 0.03), SIMD3(6.096 + t, top, t)),
            // Children's room west wall (towards the carport), Z 0 → 6.096 at X = −12.192.
            (SIMD3(-12.192 - t, 0, 0), SIMD3(-12.192 + t, top, 6.096 - 0.06)),
            // NE core: solid east wall (Z 0 → 5.0 at X = 6.096).
            (SIMD3(6.096 - t, 0, 0), SIMD3(6.096 + t, top, L.coreSouth + t)),
            // Core south wall to the kitchen, with a door to the service porch.
            (SIMD3(0, 0, L.coreSouth - t), SIMD3(coreDoor.x0, top, L.coreSouth + t)),
            (SIMD3(coreDoor.x1, 0, L.coreSouth - t), SIMD3(6.096 - t, top, L.coreSouth + t)),
            (SIMD3(coreDoor.x0, doorHead, L.coreSouth - t), SIMD3(coreDoor.x1, top, L.coreSouth + t)),
            // Core west wall (bath side of the master bedroom), full height for privacy, Z 0 → 5.0.
            (SIMD3(-t, 0, 0), SIMD3(t, top, L.coreSouth - t)),
            // Partition between the children's room and the master bedroom: door height, glass above (2.5).
            (SIMD3(-6.096 - t * 0.7, 0, t), SIMD3(-6.096 + t * 0.7, doorHead, 6.096 - partitionDoor)),
        ]
    }

    static func walls(_ b: inout MeshBatch, _ m: HouseMaterials) {
        let t = L.wallThickness * 0.5
        for (lo, hi) in wallBoxes {
            b.add(HG.box(lo.x, lo.y, lo.z, hi.x, hi.y, hi.z), m.gypsum)
        }
        // Outside of the street wall: Robertson steel decking with vertical ribs, facing the street (−Z).
        b.add(HG.ribbedSheet(origin: SIMD3(-12.192 - t, 0, -t + 0.03), across: SIMD3(1, 0, 0), along: SIMD3(0, 1, 0), out: SIMD3(0, 0, -1),
                             width: 6.096 + 12.192 + 2 * t, length: L.ceiling, depth: 0.05), m.steel)
        // The same cladding outside the children's room west wall and the core's east wall.
        b.add(HG.ribbedSheet(origin: SIMD3(-12.192 - t, 0, 6.096 - 0.06), across: SIMD3(0, 0, -1), along: SIMD3(0, 1, 0), out: SIMD3(-1, 0, 0),
                             width: 6.096 - 0.06 + t, length: L.glassHead, depth: 0.05), m.steel)
        b.add(HG.ribbedSheet(origin: SIMD3(6.096 + t, 0, -t + 0.03), across: SIMD3(0, 0, 1), along: SIMD3(0, 1, 0), out: SIMD3(1, 0, 0),
                             width: L.coreSouth + 2 * t - 0.03, length: L.glassHead, depth: 0.05), m.steel)
        b.add(HG.box(-6.096 - t * 0.7, 2.10, t, -6.096 + t * 0.7, 2.16, 6.096 - 0.05), m.trim)   // head of the door-height partition
        // Wall plinth / skirting strips (dark) along the street wall inside.
        b.add(HG.box(-12.192 + t, 0, t, 6.096 - t, 0.08, t + 0.012), m.trim)
    }
}
