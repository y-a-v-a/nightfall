import DemoKit
import Foundation
import Nightfall
import simd

/// Floor-to-ceiling glass (reference 2.5): every glass panel is a Bellevue steel
/// sliding door, two per 20-ft bay (~3.05 m × 2.44 m), on two tracks, with
/// ~50 mm welded steel frames and a central meeting stile. Flush sills.
/// Frames go into the structure batch; panes into a separate glass batch
/// (forward-shaded glass material).
enum HouseGlazing {
    typealias L = HouseLayout

    /// A straight glass line: `fixed` is the constant coordinate (x for lines running
    /// along Z, z for lines along X), `alongX` says which way it runs, `out` is the
    /// sign of the outside direction on the fixed axis.
    struct Line {
        var fixed: Float
        var alongX: Bool
        var out: Float
        var bays: [(Float, Float, Int)]   // start, end, panel count

        func world(_ s: Float, _ y: Float, _ a: Float) -> SIMD3<Float> {
            alongX ? SIMD3(s, y, fixed + a) : SIMD3(fixed + a, y, s)
        }
    }

    static var lines: [Line] {
        [
            // Bedroom wing south glass, facing the pool.
            Line(fixed: 6.096, alongX: true, out: 1, bays: [(-12.192, -6.096, 2), (-6.096, 0, 2)]),
            // Living wing west glass (entry door in the first bay, at Z ≈ 7.3).
            Line(fixed: 0, alongX: false, out: -1, bays: [(6.096, 12.192, 2), (12.192, 18.288, 2), (18.288, 21.336, 1)]),
            // Living room south glass: two panels and the central meeting stile seen in Shulman's frame.
            Line(fixed: 21.336, alongX: true, out: 1, bays: [(0, 6.096, 2)]),
            // Living wing east glass, from the NE core's wall to the south corner.
            Line(fixed: 6.096, alongX: false, out: 1, bays: [(L.coreSouth + 0.08, 6.096, 1), (6.096, 12.192, 2), (12.192, 18.288, 2), (18.288, 21.336, 1)]),
        ]
    }

    static let stile: Float = 0.05        // frame face width
    static let frameDepth: Float = 0.04
    static let bottomRail: Float = 0.09
    static let trackOffset: Float = 0.032  // panels on two tracks, ± from the column line
    static let columnClear: Float = 0.056  // half the column's extent along the line, plus a gap
    static let panelBottom: Float = 0.008
    static var panelTop: Float { L.glassHead - 0.065 }

    /// Sliding panels drawn open, so a walker can get from the terrace into the rooms
    /// (`HouseWalk`): glass line and bay (indices into `lines` and its `bays`), panel (0 = the
    /// one at the bay's start, on the outer track), and how far it is slid along the line (m,
    /// + towards the bay's end, over its neighbour on the other track). Each leaves ~1.2 m clear
    /// between the column and the slid panel's stile. Every other panel is drawn closed; an
    /// empty list closes them all.
    static let openPanels: [(line: Int, bay: Int, panel: Int, slide: Float)] = [
        // Master bedroom to the entry walk and the pool: its west panel, by the partition.
        (line: 0, bay: 1, panel: 0, slide: 1.2),
        // Living room to the pool terrace: the north panel of the middle west bay, by the
        // dining table. Shulman's frame looks south along this glass nearly edge on, so the
        // change there is a sliver beside the column.
        (line: 1, bay: 1, panel: 0, slide: 1.2),
    ]

    static func build(frames b: inout MeshBatch, glass g: inout MeshBatch, _ m: HouseMaterials) {
        for (li, line) in lines.enumerated() {
            for (bi, (s0, s1, count)) in line.bays.enumerated() {
                bay(line: line, s0: s0, s1: s1, count: count, panels: panels(line: li, bay: bi), &b, &g, m)
            }
        }
        // Transom glass above the door-height partition between the bedrooms.
        let t = L.wallThickness * 0.5
        g.add(MeshBuilder.quad(center: SIMD3(-6.096, (2.16 + L.ceiling) * 0.5, 3.07), u: SIMD3(0, 0, 1), v: SIMD3(0, 1, 0),
                               halfU: (6.0 - t) * 0.5, halfV: (L.ceiling - 2.16) * 0.5), m.glass)
    }

    /// Glass pane rectangles (for tests): line index, centre and size along the line.
    static func panes() -> [(SIMD3<Float>, Float, Float)] {
        var out: [(SIMD3<Float>, Float, Float)] = []
        for (li, line) in lines.enumerated() {
            for bi in line.bays.indices {
                for p in panels(line: li, bay: bi) {
                    let y0 = panelBottom + bottomRail, y1 = panelTop - stile
                    out.append((line.world((p.0 + p.1) * 0.5, (y0 + y1) * 0.5, p.2 * line.out), p.1 - p.0 - 2 * stile, y1 - y0))
                }
            }
        }
        return out
    }

    /// Panel extents along the line and their track offset (outer = +1, inner = −1), all closed.
    static func panels(s0: Float, s1: Float, count: Int) -> [(Float, Float, Float)] {
        let a = s0 + columnClear, b = s1 - columnClear
        if count == 1 { return [(a, b, 0)] }
        let mid = (a + b) * 0.5
        return [(a, mid + stile * 0.5, trackOffset), (mid - stile * 0.5, b, -trackOffset)]
    }

    /// The panels of one bay as drawn: closed, except those slid open by `openPanels`.
    static func panels(line li: Int, bay bi: Int) -> [(Float, Float, Float)] {
        let (s0, s1, count) = lines[li].bays[bi]
        var out = panels(s0: s0, s1: s1, count: count)
        for o in openPanels where o.line == li && o.bay == bi {
            out[o.panel].0 += o.slide
            out[o.panel].1 += o.slide
        }
        return out
    }

    static func bay(line: Line, s0: Float, s1: Float, count: Int, panels: [(Float, Float, Float)],
                    _ b: inout MeshBatch, _ g: inout MeshBatch, _ m: HouseMaterials) {
        func box(_ sA: Float, _ yA: Float, _ aA: Float, _ sB: Float, _ yB: Float, _ aB: Float) -> MeshGeometry {
            let p = line.world(sA, yA, aA), q = line.world(sB, yB, aB)
            return HG.box(p.x, p.y, p.z, q.x, q.y, q.z)
        }
        // Head track (a channel under the beam) and the flush sill track.
        let w: Float = 0.07
        b.add(box(s0 + 0.05, panelTop, -w, s1 - 0.05, L.glassHead, w), m.trim)
        b.add(box(s0 + 0.05, -0.002, -w, s1 - 0.05, 0.006, w), m.darkMetal)

        for (pa, pb, off) in panels {
            let a = off * line.out
            let d = frameDepth * 0.5
            let y0 = panelBottom, y1 = panelTop
            // Stiles and rails (welded steel frame, dark trim colour).
            b.add(box(pa, y0, a - d, pa + stile, y1, a + d), m.trim)
            b.add(box(pb - stile, y0, a - d, pb, y1, a + d), m.trim)
            b.add(box(pa + stile, y1 - stile, a - d, pb - stile, y1, a + d), m.trim)
            b.add(box(pa + stile, y0, a - d, pb - stile, y0 + bottomRail, a + d), m.trim)
            // Glazing beads, a hair proud of the frame on both faces.
            for side in [Float(-1), 1] {
                let f = a + side * (d + 0.004)
                b.add(box(pa + stile, y0 + bottomRail, f - 0.004, pa + stile + 0.012, y1 - stile, f + 0.004), m.trim)
                b.add(box(pb - stile - 0.012, y0 + bottomRail, f - 0.004, pb - stile, y1 - stile, f + 0.004), m.trim)
            }
            // Pull handle on the meeting stile (chrome bar), for two-panel bays.
            if count == 2 {
                let sH = off > 0 ? pb - stile * 0.5 : pa + stile * 0.5
                let inside = a - line.out * (d + 0.035)
                let p0 = line.world(sH, 0.95, inside), p1 = line.world(sH, 1.25, inside)
                b.add(Shapes.cylinder(from: p0, to: p1, radius: 0.009, segments: 10), m.chrome)
                for y in [Float(0.97), 1.23] {
                    // Stand-offs from the bar back to the stile's inside face.
                    b.add(Shapes.cylinder(from: line.world(sH, y, inside), to: line.world(sH, y, a - line.out * d),
                                          radius: 0.006, segments: 8), m.chrome)
                }
            }
            // The pane.
            let gy0 = y0 + bottomRail, gy1 = y1 - stile
            let c = line.world((pa + pb) * 0.5, (gy0 + gy1) * 0.5, a)
            let u: SIMD3<Float> = line.alongX ? SIMD3(1, 0, 0) : SIMD3(0, 0, 1)
            g.add(MeshBuilder.quad(center: c, u: u, v: SIMD3(0, 1, 0), halfU: (pb - pa) * 0.5 - stile + 0.006,
                                   halfV: (gy1 - gy0) * 0.5 + 0.006), m.glass)
        }
    }
}
