import DemoKit
import Foundation
import Nightfall
import simd

/// Equipment bays and markings: the MESA folded down on quad IV with what
/// stayed on it, the emptied SEQ bay on quad II with its doors open and the
/// pulley tapes, the "UNITED STATES" placard and the S-band antenna cover on
/// quad I, the flag decal beside the ladder.
enum LanderEquipment {
    // MARK: MESA (quad IV)

    static let mesaOpening = (u: Float(0.42)...1.52, y: Float(1.55)...2.98)
    static let mesaDepth: Float = 0.42
    /// The pallet swung down about its lower hinge by this angle from stowed (vertical).
    static let mesaSwing: Float = 135 * .pi / 180
    static let mesaSize = SIMD3<Float>(0.9, 1.35, 0.34)   // width, length (from the hinge), depth

    /// Hinge line centre and the pallet's axes: across (along the face), along its length, and
    /// the normal of its working face.
    static func mesaFrame() -> (hinge: SIMD3<Float>, across: SIMD3<Float>, length: SIMD3<Float>, up: SIMD3<Float>) {
        let f = FaceFrame(LanderLayout.Face.quadIV.rawValue)
        let hinge = f.point((mesaOpening.u.lowerBound + mesaOpening.u.upperBound) / 2, mesaOpening.y.lowerBound, out: 0.06)
        let up = SIMD3<Float>(0, 1, 0)
        let length = up * cos(mesaSwing) + f.n * sin(mesaSwing)
        let work = f.n * -cos(mesaSwing) + up * sin(mesaSwing)
        return (hinge, f.eu, simd_normalize(length), simd_normalize(work))
    }

    static func mesa(_ kit: inout LanderKit, _ f: FaceFrame) {
        let w = f.width
        let (u0, u1) = (mesaOpening.u.lowerBound, mesaOpening.u.upperBound)
        let (y0, y1) = (mesaOpening.y.lowerBound, mesaOpening.y.upperBound)
        let lo = LanderBody.sideBottom, hi = LanderBody.sideTop
        // Copper strips either side of the opening, black band above.
        LanderBody.panel(&kit, f, .amber, u: -0.03...u0, y: lo...hi, style: .foil, looseBottom: 0.04)
        LanderBody.panel(&kit, f, .amber, u: u1...(w + 0.03), y: lo...hi, style: .foil, looseBottom: 0.04)
        LanderBody.panel(&kit, f, .black, u: (u0 - 0.02)...(u1 + 0.02), y: y1...hi, style: .black, pinned: [.u0, .u1, .v1])
        LanderBody.panel(&kit, f, .black, u: (u0 - 0.02)...(u1 + 0.02), y: lo...y0, style: .taut)

        // The empty bay: dark blanketed walls, a couple of structural tubes.
        let d = mesaDepth
        let back = f.point(u0, y0, out: -d)
        kit.sheet(.black, size: SIMD2(u1 - u0, y1 - y0), style: .black, base: { s, t in (back + f.eu * s + SIMD3(0, t, 0), f.n) })
        for (u, sign) in [(u0, Float(1)), (u1, -1)] {
            let p0 = f.point(u, y0, out: -d)
            let n = f.eu * sign
            var st = Blanket.Style.foil
            st.billow = 0.02
            kit.sheet(.silver, size: SIMD2(d, y1 - y0), style: st,
                      base: { s, t in (p0 + f.n * s + SIMD3(0, t, 0), n) }, tint: SIMD3(repeating: 0.55))
        }
        let ceil0 = f.point(u0, y1, out: -d)
        kit.sheet(.black, size: SIMD2(u1 - u0, d), style: .black, base: { s, t in (ceil0 + f.eu * s + f.n * t, SIMD3(0, -1, 0)) })
        let floor0 = f.point(u0, y0, out: -d)
        kit.sheet(.silver, size: SIMD2(u1 - u0, d), style: .taut, base: { s, t in (floor0 + f.eu * s + f.n * t, SIMD3(0, 1, 0)) },
                  tint: SIMD3(repeating: 0.5))
        kit.rod(f.point(u0 + 0.05, y0 + 0.1, out: -d + 0.08), f.point(u1 - 0.05, y1 - 0.15, out: -d + 0.08), radius: 0.02, kit.m.aluminium)
        kit.rod(f.point(u0 + 0.05, y1 - 0.1, out: -0.05), f.point(u1 - 0.05, y1 - 0.1, out: -0.05), radius: 0.018, kit.m.darkMetal)
        // Torn blanket shreds hanging at the top of the opening.
        for _ in 0..<5 {
            shred(&kit, at: f.point(kit.rng.range(u0 + 0.05, u1 - 0.05), y1 - 0.01, out: 0.01), facing: f.n, across: f.eu)
        }

        pallet(&kit, f)
    }

    /// A torn strip of foil hanging from `p`.
    static func shred(_ kit: inout LanderKit, at p: SIMD3<Float>, facing n: SIMD3<Float>, across: SIMD3<Float>,
                      length: ClosedRange<Float> = 0.1...0.32) {
        let w = kit.rng.range(0.04, 0.12), l = kit.rng.range(length.lowerBound, length.upperBound)
        let swing = kit.rng.range(-0.3, 0.3)
        let down = simd_normalize(SIMD3(0, -1, 0) + n * kit.rng.range(0.1, 0.5) + across * swing)
        let c: Cover = kit.rng.chance(0.6) ? .silver : .gold
        var st = Blanket.Style.foil
        st.cell = 0.015
        st.billow = 0.008
        st.width = 0.015...0.05
        st.length = 0.04...0.12
        let a = across * (w / 2)
        kit.skin(c, p - a, p + a, p - a * 0.6 + down * l, p + a * 0.8 + down * l * 0.9, inside: p - n, style: st, pinned: [.v0])
        // The back of the shred (foil is two-sided).
        kit.skin(c, p + a, p - a, p + a * 0.8 + down * l * 0.9 - n * 0.003, p - a * 0.6 + down * l - n * 0.003,
                 inside: p + n, style: .taut, pinned: [.v0])
    }

    /// The MESA pallet, swung down and out: aluminium frame and trays, the things that stayed on
    /// it (TV wide-angle lens, empty tripod and rock-box stowage, S-band cable bag, tools,
    /// packing material), shreds of the pulled-off blankets, and its support cables.
    static func pallet(_ kit: inout LanderKit, _ f: FaceFrame) {
        let (h, ax, ln, up) = mesaFrame()
        let sz = mesaSize
        func P(_ a: Float, _ l: Float, _ d: Float) -> SIMD3<Float> { h + ax * a + ln * l + up * d }
        let axes = (ax, ln, up)
        let alu = kit.m.aluminium
        // Base plate (the old outer face, blanket gone) and the working face's frame.
        kit.box(centre: P(0, sz.y / 2, 0.01), axes: axes, size: SIMD3(sz.x, sz.y, 0.02), alu)
        // Box of thin aluminium: closed sides and ends, compartments open on the working face.
        for a in [-sz.x / 2, sz.x / 2] {
            kit.box(centre: P(a, sz.y / 2, sz.z / 2), axes: axes, size: SIMD3(0.006, sz.y, sz.z), alu)
            for d in [Float(0.012), sz.z] {
                kit.box(centre: P(a, sz.y / 2, d), axes: axes, size: SIMD3(0.03, sz.y, 0.025), alu, chamfer: 0.003)
            }
        }
        for l in [Float(0.004), sz.y - 0.004] {
            kit.box(centre: P(0, l, sz.z / 2), axes: axes, size: SIMD3(sz.x, 0.006, sz.z), alu)
        }
        for l in [sz.y * 0.36, sz.y * 0.68] {
            kit.box(centre: P(0, l, sz.z * 0.4), axes: axes, size: SIMD3(sz.x, 0.008, sz.z * 0.8), alu)
        }
        for l in [Float(0.012), sz.y * 0.36, sz.y * 0.68, sz.y - 0.012] {
            kit.box(centre: P(0, l, sz.z), axes: axes, size: SIMD3(sz.x + 0.03, 0.025, 0.025), alu, chamfer: 0.003)
        }
        // Stiffening ribs on the sides.
        for a in [-sz.x / 2 - 0.004, sz.x / 2 + 0.004] {
            for l in stride(from: Float(0.15), to: sz.y, by: 0.22) {
                kit.box(centre: P(a, l, sz.z / 2), axes: axes, size: SIMD3(0.006, 0.02, sz.z - 0.04), alu)
            }
        }
        // Lip rails on the working face.
        for a in [-sz.x / 2, sz.x / 2] { kit.rod(P(a, 0, sz.z), P(a, sz.y, sz.z), radius: 0.012, alu) }
        // Hinge.
        kit.rod(P(-sz.x / 2 - 0.05, 0, 0), P(sz.x / 2 + 0.05, 0, 0), radius: 0.02, kit.m.darkMetal, sides: 12)

        // Bay 1 (next to the hinge): TV lens case, empty tripod clamps, cable bag.
        kit.box(centre: P(-0.25, 0.2, 0.09), axes: axes, size: SIMD3(0.16, 0.14, 0.14), kit.m.black, chamfer: 0.01)
        kit.rod(P(-0.25, 0.2, 0.16), P(-0.25, 0.2, 0.2), radius: 0.035, kit.m.darkMetal, sides: 16)
        kit.rod(P(-0.25, 0.2, 0.2), P(-0.25, 0.2, 0.205), radius: 0.03, kit.m.labels, sides: 16)
        for l in [Float(0.12), 0.34] {
            kit.add(Soft.tube([P(0.02, l, 0.02), P(0.02, l, 0.12), P(0.14, l, 0.12), P(0.14, l, 0.02)], radius: 0.008, bend: 0.03, sides: 8), alu)
        }
        bag(&kit, centre: P(0.27, 0.25, 0.15), axes: axes, size: SIMD3(0.3, 0.34, 0.26))
        bag(&kit, centre: P(-0.22, 0.36, 0.13), axes: axes, size: SIMD3(0.28, 0.18, 0.2))
        // Bay 2: the empty rock-box cradles, white packing blocks.
        for a in [Float(-0.2), 0.2] {
            kit.box(centre: P(a, 0.68, 0.035), axes: axes, size: SIMD3(0.36, 0.4, 0.03), alu, chamfer: 0.004)
            kit.box(centre: P(a - 0.17, 0.68, 0.08), axes: axes, size: SIMD3(0.015, 0.4, 0.08), alu)
            kit.box(centre: P(a + 0.17, 0.68, 0.08), axes: axes, size: SIMD3(0.015, 0.4, 0.08), alu)
        }
        for k in 0..<7 {
            let a = kit.rng.range(-0.36, 0.36), l = kit.rng.range(0.52, 0.86)
            let hgt = kit.rng.range(0.08, 0.3)
            kit.box(centre: P(a, l, 0.03 + hgt / 2), axes: axes, size: SIMD3(kit.rng.range(0.06, 0.16), kit.rng.range(0.05, 0.14), hgt),
                    k % 3 == 0 ? kit.m.silver : kit.m.cloth, chamfer: 0.012)
        }
        // Stowage straps across the bays.
        for l in [Float(0.24), 0.7, 1.12] {
            kit.box(centre: P(0, l, sz.z - 0.01), axes: axes, size: SIMD3(sz.x, 0.025, 0.004), kit.m.cloth)
        }
        // Bay 3: tools left behind: extension handle, scoop, tongs, hammer, gnomon.
        kit.rod(P(-0.4, 1.05, 0.06), P(0.38, 1.12, 0.07), radius: 0.016, alu, sides: 10)
        kit.rod(P(-0.32, 1.2, 0.06), P(0.05, 1.18, 0.06), radius: 0.012, alu, sides: 8)
        kit.box(centre: P(0.12, 1.18, 0.07), axes: axes, size: SIMD3(0.13, 0.09, 0.05), alu, chamfer: 0.008)
        kit.rod(P(-0.38, 1.27, 0.05), P(0.25, 1.3, 0.05), radius: 0.006, alu, sides: 6)
        kit.rod(P(-0.38, 1.29, 0.05), P(0.25, 1.26, 0.05), radius: 0.006, alu, sides: 6)
        kit.rod(P(0.1, 0.98, 0.05), P(0.42, 1.0, 0.05), radius: 0.012, kit.m.darkMetal, sides: 8)
        kit.box(centre: P(0.42, 1.0, 0.05), axes: axes, size: SIMD3(0.04, 0.12, 0.04), kit.m.darkMetal, chamfer: 0.006)
        for k in 0..<3 {
            let a = Float(k) * 2.1
            kit.rod(P(-0.15, 1.3, 0.04), P(-0.15 + 0.12 * cos(a), 1.3 + 0.12 * sin(a), 0.02), radius: 0.004, alu, sides: 6)
        }
        kit.rod(P(-0.15, 1.3, 0.04), P(-0.15, 1.3, 0.26), radius: 0.005, kit.m.darkMetal, sides: 6)

        // Blanket shreds left on the frame, hanging under it.
        for _ in 0..<7 {
            let l = kit.rng.range(0.1, sz.y - 0.1)
            let a = kit.rng.chance(0.5) ? -sz.x / 2 : sz.x / 2
            shred(&kit, at: P(a * 1.02, l, 0.0), facing: ax * (a > 0 ? 1 : -1), across: ln, length: 0.1...0.25)
        }
        for _ in 0..<3 {
            shred(&kit, at: P(kit.rng.range(-0.4, 0.4), sz.y + 0.01, 0.0), facing: ln, across: ax, length: 0.15...0.35)
        }
        // Support cables to the top corners of the opening.
        for (a, u) in [(-sz.x / 2, mesaOpening.u.lowerBound), (sz.x / 2, mesaOpening.u.upperBound)] {
            let start = P(a, sz.y - 0.02, sz.z)
            let end = f.point(u - (a < 0 ? -0.05 : 0.05), mesaOpening.y.upperBound - 0.05, out: 0.02)
            kit.rod(start, end, radius: 0.0035, kit.m.darkMetal, sides: 6)
        }
        // A little dust on the working face.
        kit.dustPatch(centre: P(0, sz.y * 0.5, sz.z + 0.02), u: ax, v: ln, half: SIMD2(0.42, 0.62), lift: 0.0)
    }

    /// A soft white bag (beta cloth), bulging.
    static func bag(_ kit: inout LanderKit, centre: SIMD3<Float>, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), size: SIMD3<Float>) {
        let g = Soft.box(-size / 2, size / 2, radius: 0.03, bulge: SIMD3(0.01, 0.01, 0.02), arc: 3, middle: 3)
        let m = simd_float4x4(columns: (SIMD4(axes.0, 0), SIMD4(axes.1, 0), SIMD4(axes.2, 0), SIMD4(centre, 1)))
        var t = g.transformed(by: m)
        for i in t.vertices.indices { t.vertices[i].uv0 *= 4 }
        kit.add(t, kit.m.cloth)
    }

    // MARK: SEQ bay (quad II)

    static let seqY: ClosedRange<Float> = 1.55...2.25
    static let seqLeft: ClosedRange<Float> = 0.16...0.94
    static let seqRight: ClosedRange<Float> = 1.0...1.78
    static let seqDepth: Float = 0.6

    static func seqBay(_ kit: inout LanderKit, _ f: FaceFrame) {
        let w = f.width
        let lo = LanderBody.sideBottom, hi = LanderBody.sideTop
        let (y0, y1) = (seqY.lowerBound, seqY.upperBound)
        // Panels round the openings; the black panel above.
        LanderBody.panel(&kit, f, .amber, u: -0.03...seqLeft.lowerBound, y: lo...(y1 + 0.02), style: .foil, looseBottom: 0.04)
        LanderBody.panel(&kit, f, .amber, u: seqRight.upperBound...(w + 0.03), y: lo...(y1 + 0.02), style: .foil, looseBottom: 0.04)
        LanderBody.panel(&kit, f, .gold, u: seqLeft.upperBound...seqRight.lowerBound, y: y0...y1, style: .taut)
        LanderBody.panel(&kit, f, .black, u: -0.03...(w + 0.03), y: y1...hi, style: .black, out: 0.006)
        LanderBody.panel(&kit, f, .gold, u: seqLeft.lowerBound...seqRight.upperBound, y: lo...y0, style: .taut)

        for (k, span) in [seqLeft, seqRight].enumerated() {
            let (u0, u1) = (span.lowerBound, span.upperBound)
            // Gold Kapton frame round the opening.
            let fw: Float = 0.055
            var fs = Blanket.Style.foil
            fs.billow = 0.012
            fs.cell = 0.02
            LanderBody.panel(&kit, f, .gold, u: (u0 - 0.02)...(u1 + 0.02), y: (y1 - 0.005)...(y1 + fw), style: fs, out: 0.012)
            LanderBody.panel(&kit, f, .gold, u: (u0 - 0.02)...(u1 + 0.02), y: (y0 - fw)...(y0 + 0.005), style: fs, out: 0.012)
            LanderBody.panel(&kit, f, .gold, u: (u0 - fw)...(u0 + 0.005), y: y0...y1, style: fs, out: 0.012)
            LanderBody.panel(&kit, f, .gold, u: (u1 - 0.005)...(u1 + fw), y: y0...y1, style: fs, out: 0.012)
            // Interior: aluminium walls, floor rails, brackets.
            let d = seqDepth
            let alu = kit.m.aluminium
            let back0 = f.point(u0, y0, out: -d)
            var bp = Shapes.convexPolygon([back0, back0 + f.eu * (u1 - u0), back0 + f.eu * (u1 - u0) + SIMD3(0, y1 - y0, 0),
                                           back0 + SIMD3(0, y1 - y0, 0)], normal: f.n)
            bp.setColor(SIMD4(SIMD3(repeating: 0.75), 1))
            kit.add(bp, alu)
            for (u, s) in [(u0, Float(1)), (u1, -1)] {
                let p = f.point(u, y0, out: -d)
                kit.add(Shapes.convexPolygon([p, p + f.n * d, p + f.n * d + SIMD3(0, y1 - y0, 0), p + SIMD3(0, y1 - y0, 0)],
                                             normal: f.eu * s), alu)
            }
            let fl = f.point(u0, y0, out: -d)
            kit.add(Shapes.convexPolygon([fl, fl + f.eu * (u1 - u0), fl + f.eu * (u1 - u0) + f.n * d, fl + f.n * d], normal: SIMD3(0, 1, 0)), alu)
            let cl = f.point(u0, y1, out: -d)
            kit.add(Shapes.convexPolygon([cl, cl + f.eu * (u1 - u0), cl + f.eu * (u1 - u0) + f.n * d, cl + f.n * d], normal: SIMD3(0, -1, 0)),
                    kit.m.silver)
            for r in [0.25, 0.75] as [Float] {
                let u = u0 + (u1 - u0) * r
                kit.box(centre: f.point(u, y0 + 0.02, out: -d / 2), axes: (f.eu, SIMD3(0, 1, 0), f.n), size: SIMD3(0.04, 0.04, d - 0.02),
                        alu, chamfer: 0.004)
            }
            kit.box(centre: f.point((u0 + u1) / 2, y1 - 0.06, out: -d + 0.05), axes: (f.eu, SIMD3(0, 1, 0), f.n),
                    size: SIMD3(u1 - u0 - 0.1, 0.05, 0.05), kit.m.darkMetal)
            for _ in 0..<3 {
                kit.box(centre: f.point(kit.rng.range(u0 + 0.1, u1 - 0.1), kit.rng.range(y0 + 0.15, y1 - 0.15), out: -d + 0.03),
                        axes: (f.eu, SIMD3(0, 1, 0), f.n), size: SIMD3(0.08, 0.06, 0.05), kit.m.darkMetal, chamfer: 0.005)
            }
            // Boom: a folding arm out of the top of the bay, a pulley at its tip.
            let boomRoot = f.point(u1 - 0.12, y1 - 0.08, out: -0.1)
            let boomTip = boomRoot + f.n * 0.55 + SIMD3(0, -0.12, 0) + f.eu * (k == 0 ? -0.08 : 0.06)
            kit.rod(boomRoot, boomTip, radius: 0.014, alu)
            kit.rod(boomTip - f.eu * 0.02, boomTip + f.eu * 0.02, radius: 0.03, kit.m.darkMetal, sides: 14)
        }
        // Doors: the left one hinged on its left edge, the upper one over the right bay hinged at the top.
        door(&kit, hinge: f.point(seqLeft.lowerBound - 0.06, y0 - 0.02, out: 0.03), axis: SIMD3(0, 1, 0), height: y1 - y0 + 0.06,
             closedDir: f.eu, n: f.n, width: seqLeft.upperBound - seqLeft.lowerBound + 0.1, angle: 1.95)
        door(&kit, hinge: f.point(seqRight.upperBound + 0.05, y1 + 0.06, out: 0.03), axis: -f.eu, height: seqRight.upperBound - seqRight.lowerBound + 0.1,
             closedDir: SIMD3(0, -1, 0), n: f.n, width: y1 - y0 + 0.08, angle: 1.75)
    }

    /// A bay door: crinkled gold outside, aluminium inside, opened by `angle` about the hinge.
    /// `closedDir` is the direction from the hinge across the door when shut; `axis` runs along the
    /// hinge for `height` metres.
    static func door(_ kit: inout LanderKit, hinge: SIMD3<Float>, axis: SIMD3<Float>, height: Float, closedDir: SIMD3<Float>,
                     n: SIMD3<Float>, width: Float, angle: Float) {
        let dir = simd_normalize(closedDir * cos(angle) + n * sin(angle))
        // Outside normal: was `n` when shut.
        let outN = simd_normalize(-closedDir * sin(angle) + n * cos(angle))
        let p00 = hinge, p10 = hinge + dir * width, p01 = hinge + axis * height, p11 = p10 + axis * height
        var st = Blanket.Style.foil
        st.billow = 0.015
        kit.skin(.gold, p00 + outN * 0.02, p10 + outN * 0.02, p01 + outN * 0.02, p11 + outN * 0.02, inside: (p00 + p11) / 2 - outN, style: st)
        let c = (p00 + p11) / 2
        kit.box(centre: c, axes: (dir, simd_normalize(axis), outN), size: SIMD3(width, height, 0.025), kit.m.aluminium)
        kit.rod(hinge - axis * 0.02, hinge + axis * (height + 0.02), radius: 0.012, kit.m.darkMetal, sides: 10)
    }

    /// The pulley tapes hanging from the booms to the ground, and the one hanging over the −Z
    /// (aft) leg's strut support. Needs the fitted legs for that strut.
    static func seqTapes(_ kit: inout LanderKit, fits: [LanderLayout.LegFit]) {
        let f = FaceFrame(LanderLayout.Face.quadII.rawValue)
        let y1 = seqY.upperBound
        for (k, span) in [seqLeft, seqRight].enumerated() {
            let boomRoot = f.point(span.upperBound - 0.12, y1 - 0.08, out: -0.1)
            let tip = boomRoot + f.n * 0.55 + SIMD3(0, -0.12, 0) + f.eu * (k == 0 ? -0.08 : 0.06)
            // Down to the ground and lying on it for a stretch.
            let landing = tip + f.n * (0.12 + 0.1 * Float(k)) + f.eu * kit.rng.range(-0.1, 0.1)
            let end = landing + f.n * 0.25 + f.eu * kit.rng.range(-0.2, 0.2)
            var pts: [SIMD3<Float>] = []
            for i in 0...14 {
                let t = Float(i) / 14
                var p = tip + (landing - tip) * t
                p.y = tip.y + (kit.ground.y(p.x, p.z) - tip.y) * pow(t, 0.7)
                pts.append(p)
            }
            for i in 1...6 {
                let t = Float(i) / 6
                let p = landing + (end - landing) * t
                pts.append(kit.ground.point(p.x, p.z, lift: 0.003))
            }
            ribbon(&kit, pts, width: 0.016)
        }
        // Over the aft leg's secondary strut on the quad II side.
        if let aft = fits.first(where: { $0.leg == .aft }) {
            let inboard = LanderGear.secondaryInboard(aft, side: 1)
            let collar = aft.collar + aft.leg.tangent * 0.075
            let over = collar + (inboard - collar) * 0.45 + SIMD3(0, 0.045, 0)
            let start = f.point(seqRight.upperBound - 0.05, y1 - 0.1, out: 0.02)
            let side = simd_normalize(simd_cross(inboard - collar, SIMD3(0, 1, 0)))
            var pts: [SIMD3<Float>] = []
            for i in 0...10 {
                let t = Float(i) / 10
                var p = start + (over - start) * t
                p.y -= 0.15 * sin(.pi * t)
                pts.append(p)
            }
            let hang = over + side * 0.04
            for i in 1...8 {
                let p = hang + SIMD3(0, -Float(i) * 0.09, 0) + side * (Float(i) * 0.004)
                pts.append(p)
            }
            ribbon(&kit, pts, width: 0.016)
        }
    }

    /// A thin two-sided strap along a path.
    static func ribbon(_ kit: inout LanderKit, _ pts: [SIMD3<Float>], width: Float) {
        var g = MeshGeometry()
        var length: Float = 0
        for (i, p) in pts.enumerated() {
            let d = simd_normalize(pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)])
            var side = simd_cross(d, SIMD3(0, 1, 0))
            if simd_length_squared(side) < 1e-4 { side = SIMD3(1, 0, 0) }
            side = simd_normalize(side) * (width / 2)
            let n = simd_normalize(simd_cross(side, d))
            if i > 0 { length += simd_distance(p, pts[i - 1]) }
            g.vertices.append(Vertex(position: p - side, normal: n, uv0: SIMD2(0, length * 4)))
            g.vertices.append(Vertex(position: p + side, normal: n, uv0: SIMD2(width * 4, length * 4)))
        }
        for i in 0..<UInt32(pts.count - 1) {
            let a = i * 2
            g.indices += [a, a + 1, a + 3, a, a + 3, a + 2]
        }
        LanderGear.fixWinding(&g)
        var back = g
        for i in back.vertices.indices { back.vertices[i].normal = -back.vertices[i].normal }
        for t in stride(from: 0, to: back.indices.count - 2, by: 3) { back.indices.swapAt(t + 1, t + 2) }
        g.append(back)
        g.generateTangents()
        kit.add(g, kit.m.cloth)
    }

    // MARK: Quad I markings

    /// "UNITED STATES" placard on the black upper panel of quad I.
    static func placard(_ kit: inout LanderKit, _ f: FaceFrame) {
        let size = SIMD2<Float>(0.5, 0.25)
        let c = f.point(f.width / 2, 2.73, out: 0.022)
        let up = SIMD3<Float>(0, 1, 0)
        label(&kit, centre: c, right: f.eu, up: up, size: size, region: LanderTextures.Atlas.placard)
    }

    /// A flat label: front face textured from the atlas, thin black edges and back.
    static func label(_ kit: inout LanderKit, centre c: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, size: SIMD2<Float>,
                      region: (origin: SIMD2<Float>, size: SIMD2<Float>), thickness: Float = 0.004) {
        let n = simd_normalize(simd_cross(right, up))
        var g = MeshGeometry()
        let corners: [(Float, Float)] = [(0, 1), (1, 1), (1, 0), (0, 0)]   // (s, t) with t down
        for (s, t) in corners {
            let p = c + right * ((s - 0.5) * size.x) + up * ((0.5 - t) * size.y) + n * (thickness / 2)
            g.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(right, -1), uv0: LanderTextures.Atlas.uv(region, s, t)))
        }
        g.indices = [0, 1, 2, 0, 2, 3]
        LanderGear.fixWinding(&g)
        kit.add(g, kit.m.labels)
        kit.box(centre: c - n * 0.001, axes: (right, up, n), size: SIMD3(size.x + 0.006, size.y + 0.006, thickness), kit.m.core)
    }

    /// The stowed S-band erectable antenna behind a sheet of 5-mil aluminised Kapton with a small handle.
    static func sBandCover(_ kit: inout LanderKit, _ f: FaceFrame) {
        let u0: Float = 0.48, u1: Float = 1.46, y0: Float = 1.64, y1: Float = 2.2
        var st = Blanket.Style.foil
        st.billow = 0.012
        st.slope = 0.1...0.25
        LanderBody.panel(&kit, f, .silver, u: u0...u1, y: y0...y1, style: st, out: 0.035)
        let h = f.point(u1 - 0.12, (y0 + y1) / 2, out: 0.06)
        kit.add(Soft.tube([h + SIMD3(0, -0.05, 0) - f.n * 0.025, h + SIMD3(0, -0.05, 0), h + SIMD3(0, 0.05, 0),
                           h + SIMD3(0, 0.05, 0) - f.n * 0.025], radius: 0.006, bend: 0.015, sides: 8), kit.m.aluminium)
    }

    /// The flag decal on the forward face, left of the ladder seen from the front.
    static func flagDecal(_ kit: inout LanderKit) {
        let f = FaceFrame(LanderLayout.Face.forward.rawValue)
        let c = f.point(0.3, 1.98, out: 0.05)
        kit.box(centre: c - f.n * 0.006, axes: (f.eu, SIMD3(0, 1, 0), f.n), size: SIMD3(0.34, 0.2, 0.006), kit.m.aluminium)
        label(&kit, centre: c, right: f.eu, up: SIMD3(0, 1, 0), size: SIMD2(0.3, 0.158), region: LanderTextures.Atlas.flag)
    }
}
