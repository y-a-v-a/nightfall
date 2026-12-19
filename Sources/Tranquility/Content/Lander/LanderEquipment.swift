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
        // A few short torn tags of blanket at the top of the opening, dark in the bay's shade. (Five
        // long pale shreds against the black bay read in the ladder view as a row of glyphs.)
        let resume = kit.rng
        kit.rng = resume.fork("mesa.tags")
        for _ in 0..<3 {
            shred(&kit, at: f.point(kit.rng.range(u0 + 0.05, u1 - 0.05), y1 - 0.01, out: 0.01), facing: f.n, across: f.eu,
                  length: 0.04...0.09, tint: SIMD3(repeating: 0.35))
        }
        kit.rng = resume

        pallet(&kit, f)
    }

    /// A torn strip of foil hanging from `p`.
    static func shred(_ kit: inout LanderKit, at p: SIMD3<Float>, facing n: SIMD3<Float>, across: SIMD3<Float>,
                      length: ClosedRange<Float> = 0.1...0.32, tint: SIMD3<Float>? = nil) {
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
        kit.skin(c, p - a, p + a, p - a * 0.6 + down * l, p + a * 0.8 + down * l * 0.9, inside: p - n, style: st, pinned: [.v0],
                 tint: tint)
        // The back of the shred (foil is two-sided).
        kit.skin(c, p + a, p - a, p + a * 0.8 + down * l * 0.9 - n * 0.003, p - a * 0.6 + down * l - n * 0.003,
                 inside: p + n, style: .taut, pinned: [.v0], tint: tint)
    }

    /// The MESA pallet, swung down and out: aluminium frame and compartments wrapped in quilted
    /// white beta-cloth blankets with grey seam tapes and Velcro tabs, the emptied TV and rock-box
    /// bays open with their covers hanging over the sides, the tool bay still covered and
    /// strapped, shreds of the pulled-off blankets, handles; the hinge on two clevis brackets at
    /// the stage's lower edge, the two support cables to the top of the bay, and the release
    /// lanyard up to the porch. (A white box with no hinge seemed to float in front of the leg.)
    /// On its own random stream: the rest of the stage keeps its sheets whatever is drawn here.
    static func pallet(_ kit: inout LanderKit, _ f: FaceFrame) {
        let resume = kit.rng
        kit.rng = resume.fork("mesa.pallet")
        defer { kit.rng = resume }
        let (h, ax, ln, up) = mesaFrame()
        let sz = mesaSize
        func P(_ a: Float, _ l: Float, _ d: Float) -> SIMD3<Float> { h + ax * a + ln * l + up * d }
        let axes = (ax, ln, up)
        let alu = kit.m.satin
        // Base plate (the old outer face) and the working face's frame.
        kit.box(centre: P(0, sz.y / 2, 0.01), axes: axes, size: SIMD3(sz.x, sz.y, 0.02), kit.m.black)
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
        // Lip rails on the working face.
        for a in [-sz.x / 2, sz.x / 2] { kit.rod(P(a, 0, sz.z), P(a, sz.y, sz.z), radius: 0.012, alu) }

        // The blankets: quilted beta cloth over the two sides, the underside and the free end, each
        // a little slack, so it shows soft folds and the quilting's cushions catch the light.
        var bs = Blanket.Style.taut
        bs.billow = 0.02
        bs.lumps = 0.009
        bs.lumpScale = 0.2
        bs.cell = 0.02
        bs.pin = 0.04
        let centre = P(0, sz.y / 2, sz.z / 2)
        let o: Float = 0.012
        for a in [-sz.x / 2 - o, sz.x / 2 + o] {
            kit.skin(.beta, P(a, 0.02, 0.01), P(a, sz.y + 0.005, 0.01), P(a, 0.02, sz.z - 0.015), P(a, sz.y + 0.005, sz.z - 0.015),
                     inside: centre, style: bs)
        }
        kit.skin(.beta, P(-sz.x / 2 - o, 0.03, -o), P(sz.x / 2 + o, 0.03, -o), P(-sz.x / 2 - o, sz.y + 0.005, -o),
                 P(sz.x / 2 + o, sz.y + 0.005, -o), inside: centre, style: bs)
        kit.skin(.beta, P(-sz.x / 2 - o, sz.y + o, -o), P(sz.x / 2 + o, sz.y + o, -o), P(-sz.x / 2 - o, sz.y + o, sz.z - 0.02),
                 P(sz.x / 2 + o, sz.y + o, sz.z - 0.02), inside: centre, style: bs)
        // Seam tapes over the bay dividers, a strip of tape along the working face's edge, a grey
        // Velcro tab at each corner.
        for a in [-sz.x / 2 - 0.02, sz.x / 2 + 0.02] {
            let s: Float = a > 0 ? 1 : -1
            var ts = Blanket.Style.taut
            ts.billow = 0.002
            ts.cell = 0.02
            func strip(_ l0: Float, _ l1: Float, _ d0: Float, _ d1: Float, tint: Float, lift: Float = 0) {
                let x = a + s * lift
                kit.skin(.tape, P(x, l0, d0), P(x, l1, d0), P(x, l0, d1), P(x, l1, d1), inside: P(0, (l0 + l1) / 2, sz.z / 2),
                         style: ts, tint: SIMD3(repeating: tint))
            }
            for l in [sz.y * 0.36, sz.y * 0.68] {
                strip(l - 0.014, l + 0.014, 0.02, sz.z - 0.03, tint: kit.rng.range(0.5, 0.6))
            }
            strip(0.04, sz.y - 0.02, sz.z - 0.05, sz.z - 0.02, tint: kit.rng.range(0.55, 0.65))
            for l in [Float(0.07), sz.y - 0.07] {
                for d in [Float(0.05), sz.z - 0.09] {
                    strip(l - 0.03, l + 0.03, d - 0.022, d + 0.022, tint: 0.2, lift: 0.003)
                }
            }
        }
        hinge(&kit, f, P: P, axes: axes)

        // The working face: three bays. The two nearest the hinge were emptied on the surface and
        // stand open, their covers peeled back over the pallet's sides and hanging (`openBays`); the
        // far one, the tools and bags, is still under its blanket cover tucked in at the frame,
        // what is stowed under it showing as outlines (`mesaStowage`), strapped down.
        let bays: [ClosedRange<Float>] = [0.012...(sz.y * 0.36), (sz.y * 0.36)...(sz.y * 0.68), (sz.y * 0.68)...(sz.y - 0.012)]
        let half = sz.x / 2 - 0.012
        let face = sz.z + 0.004
        openBays(&kit, bays: Array(bays.prefix(2)), P: P, axes: axes)
        let l0 = bays[2].lowerBound + 0.008, l1 = bays[2].upperBound - 0.008
        let items = mesaStowage.filter { $0.l > l0 && $0.l < l1 }
        let height: (Float, Float) -> Float = { a, l in mesaCover(a, l, items: items) }
        var st = bs
        st.billow = 0.008
        st.lumps = 0.003
        let base: Blanket.Base = { s, t in (P(-half + s, l0 + t, face), up) }
        kit.sheet(.beta, size: SIMD2(2 * half, l1 - l0), style: st, base: base, extra: { s, t in height(-half + s, l0 + t) })
        // Two straps across the cover, buckled near one side.
        for fr in [Float(0.3), 0.72] {
            let l = l0 + (l1 - l0) * fr
            strap(&kit, from: P(-half - 0.02, l, face), to: P(half + 0.02, l, face), up: up, along: ax,
                  height: { a in height(a, l) + 0.013 }, buckleAt: kit.rng.range(0.2, 0.35))
        }

        // Blanket shreds left on the frame by the tool bay (the hanging covers have the other two),
        // and at the free end.
        for _ in 0..<4 {
            let l = kit.rng.range(sz.y * 0.72, sz.y - 0.08)
            let a = kit.rng.chance(0.5) ? -sz.x / 2 : sz.x / 2
            shred(&kit, at: P(a * 1.03, l, 0.0), facing: ax * (a > 0 ? 1 : -1), across: ln, length: 0.1...0.22)
        }
        for _ in 0..<2 {
            shred(&kit, at: P(kit.rng.range(-0.35, 0.35), sz.y + 0.02, -0.01), facing: ln, across: ax, length: 0.12...0.28)
        }
        // The two support cables, from the free end's corners up to the top corners of the bay,
        // with a swaged eye at each end and a turnbuckle near the pallet.
        for (a, u) in [(-sz.x / 2, mesaOpening.u.lowerBound), (sz.x / 2, mesaOpening.u.upperBound)] {
            let start = P(a + (a < 0 ? -0.03 : 0.03), sz.y - 0.05, sz.z - 0.02)
            let end = f.point(u - (a < 0 ? -0.06 : 0.06), mesaOpening.y.upperBound - 0.06, out: 0.025)
            let d = simd_normalize(end - start)
            kit.rod(start, end, radius: 0.0045, kit.m.aluminium, sides: 8)
            kit.rod(start + d * 0.12, start + d * 0.24, radius: 0.009, kit.m.darkMetal, sides: 10)
            kit.box(centre: start, axes: axes, size: SIMD3(0.03, 0.05, 0.03), kit.m.darkMetal, chamfer: 0.004)
            kit.box(centre: end, axes: (f.eu, SIMD3(0, 1, 0), f.n), size: SIMD3(0.05, 0.06, 0.03), kit.m.darkMetal, chamfer: 0.004)
        }
        // Handles: the D-ring of the release lanyard at the free end, a grab bar on each side.
        let dl = sz.y + 0.016
        let dr: [SIMD3<Float>] = [P(-0.07, dl, sz.z - 0.03), P(-0.07, dl + 0.06, sz.z - 0.03), P(0.07, dl + 0.06, sz.z - 0.03),
                                  P(0.07, dl, sz.z - 0.03)]
        for i in 0..<3 { kit.rod(dr[i], dr[i + 1], radius: 0.006, kit.m.aluminium, sides: 8) }
        lanyard(&kit, from: P(0, dl + 0.06, sz.z - 0.03))
        for s in [Float(-1), 1] {
            let a = s * (sz.x / 2 + 0.06)
            let g0 = P(s * (sz.x / 2 + 0.02), sz.y * 0.8, sz.z * 0.55), g1 = P(s * (sz.x / 2 + 0.02), sz.y * 0.95, sz.z * 0.55)
            let o0 = P(a, sz.y * 0.8, sz.z * 0.55), o1 = P(a, sz.y * 0.95, sz.z * 0.55)
            kit.rod(g0, o0, radius: 0.007, kit.m.aluminium, sides: 8)
            kit.rod(o0, o1, radius: 0.008, kit.m.aluminium, sides: 8)
            kit.rod(o1, g1, radius: 0.007, kit.m.aluminium, sides: 8)
        }
    }

    /// The MESA's hinge at the bay's lower edge: a pin across the pallet's end through two knuckles
    /// on the pallet and, outboard of them, two clevis brackets bolted to the stage (cheek plates
    /// from the face out to the pin on a mounting flange), with the pin's heads.
    static func hinge(_ kit: inout LanderKit, _ f: FaceFrame, P: (Float, Float, Float) -> SIMD3<Float>,
                      axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) {
        let sz = mesaSize
        let reach = sz.x / 2 + 0.1
        kit.rod(P(-reach, 0, 0), P(reach, 0, 0), radius: 0.018, kit.m.satin, sides: 20)
        // The stage's hinge leaf: a bar along the bay's lower edge from the face out to the pin, the
        // pallet's whole width, so the pallet hangs from the stage along a line, not from two lugs
        // across a gap (in the ladder view's shade it read as a box hanging in the air).
        do {
            let uMid = (mesaOpening.u.lowerBound + mesaOpening.u.upperBound) / 2
            let pin = P(0, 0, 0)
            let pinOut = simd_dot(pin - f.point(uMid, 0, out: 0), f.n)
            kit.box(centre: f.point(uMid, pin.y - 0.004, out: pinOut / 2), axes: (f.eu, SIMD3(0, 1, 0), f.n),
                    size: SIMD3(2 * reach - 0.06, 0.05, pinOut + 0.01), kit.m.satin, chamfer: 0.004)
            kit.box(centre: f.point(uMid, pin.y + 0.035, out: 0.008), axes: (f.eu, SIMD3(0, 1, 0), f.n),
                    size: SIMD3(2 * reach - 0.02, 0.1, 0.016), kit.m.darkMetal, chamfer: 0.003)
        }
        // Hinge leaf along the pallet's end and its knuckles.
        kit.box(centre: P(0, 0.03, 0.006), axes: axes, size: SIMD3(sz.x, 0.06, 0.012), kit.m.darkMetal, chamfer: 0.002)
        for s in [Float(-1), 1] {
            let a = s * (sz.x / 2 - 0.09)
            kit.rod(P(a - 0.06, 0, 0), P(a + 0.06, 0, 0), radius: 0.026, kit.m.satin, sides: 18)
            kit.box(centre: P(a, 0.045, 0.012), axes: axes, size: SIMD3(0.12, 0.09, 0.02), kit.m.satin, chamfer: 0.003)
        }
        // Clevis brackets on the stage, either side of the pallet.
        let pin = P(0, 0, 0)
        let uMid = (mesaOpening.u.lowerBound + mesaOpening.u.upperBound) / 2
        let pinOut = simd_dot(pin - f.point(uMid, 0, out: 0), f.n)
        for s in [Float(-1), 1] {
            let a = s * (sz.x / 2 + 0.05)
            let u = uMid + a
            for c in [Float(-0.022), 0.022] {
                let plate = f.point(u + c, pin.y + 0.02, out: pinOut / 2 + 0.01)
                kit.box(centre: plate, axes: (f.n, SIMD3(0, 1, 0), f.eu), size: SIMD3(pinOut + 0.05, 0.1, 0.008), kit.m.satin, chamfer: 0.002)
            }
            kit.box(centre: f.point(u, pin.y + 0.03, out: 0.006), axes: (f.n, SIMD3(0, 1, 0), f.eu), size: SIMD3(0.012, 0.16, 0.09),
                    kit.m.darkMetal, chamfer: 0.003)
            for bolt in [Float(-0.05), 0.09] {
                kit.rod(f.point(u, pin.y + 0.03 + bolt, out: 0.012), f.point(u, pin.y + 0.03 + bolt, out: 0.022), radius: 0.009,
                        kit.m.aluminium, sides: 6)
            }
            // The pin's heads.
            kit.rod(P(s * (reach - 0.012), 0, 0), P(s * reach, 0, 0), radius: 0.022, kit.m.aluminium, sides: 12)
        }
    }

    /// The MESA release lanyard: a white cord from the pallet's D-ring up to the porch, where the
    /// commander pulled it, hanging in a shallow curve.
    static func lanyard(_ kit: inout LanderKit, from a: SIMD3<Float>) {
        let x0 = LanderLayout.beamEnd + 0.02
        let b = SIMD3(x0 + 0.18, LanderLayout.porchHeight - 0.03, LanderLayout.porchWidth / 2 + 0.02)
        let sag: Float = 0.12
        let pts = (0...28).map { i -> SIMD3<Float> in
            let t = Float(i) / 28
            return a + (b - a) * t - SIMD3(0, sag * 4 * t * (1 - t), 0)
        }
        kit.add(Shapes.tinted(Soft.tube(pts, radius: 0.004, sides: 6), SIMD3(repeating: 1.2)), kit.m.cloth)
    }

    /// The MESA's emptied bays, open on the working face. Near the hinge the TV camera's bay: its
    /// mounting bracket (the camera went to its tripod), the reel the cable was paid out from, a
    /// coil of slack. Then the sample-return-container bay: two cradles side by side, each a
    /// floor plate between guide rails, with the latch blocks and a lift strap that held the rock
    /// box, a wall between them. Each bay's white cover, its straps undone, hangs open over the
    /// pallet's side, and the loose straps hang from the frame.
    static func openBays(_ kit: inout LanderKit, bays: [ClosedRange<Float>], P: (Float, Float, Float) -> SIMD3<Float>,
                         axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) {
        let sz = mesaSize
        let (ax, ln, up) = axes
        let alu = kit.m.satin
        let half = sz.x / 2 - 0.012
        let down = SIMD3<Float>(0, -1, 0)
        for (k, bay) in bays.enumerated() {
            let l0 = bay.lowerBound + 0.008, l1 = bay.upperBound - 0.008, lm = (l0 + l1) / 2, ll = l1 - l0
            // Floor, sunk in the box: bare aluminium with a darker anodised liner.
            let floor: Float = k == 0 ? 0.1 : 0.07
            kit.box(centre: P(0, lm, floor), axes: axes, size: SIMD3(2 * half, ll, 0.006), alu)
            kit.box(centre: P(0, lm, floor + 0.004), axes: axes, size: SIMD3(2 * half - 0.04, ll - 0.04, 0.003), kit.m.darkMetal)
            // The walls of the bay closed to the face (the dividers stop short), lined in black.
            for l in [l0, l1] {
                kit.box(centre: P(0, l, (floor + sz.z) / 2), axes: axes, size: SIMD3(2 * half, 0.004, sz.z - floor), kit.m.black)
            }
            if k == 0 {
                // TV camera bracket: base plate, two cheeks and the dovetail the camera slid onto, a
                // quick-release lever.
                let c = P(-0.22, lm - 0.02, floor)
                kit.box(centre: c + up * 0.012, axes: axes, size: SIMD3(0.18, 0.2, 0.018), kit.m.darkMetal, chamfer: 0.003)
                for s in [Float(-1), 1] {
                    kit.box(centre: c + ax * (s * 0.08) + up * 0.07, axes: axes, size: SIMD3(0.012, 0.16, 0.1), alu, chamfer: 0.002)
                }
                kit.box(centre: c + up * 0.125, axes: axes, size: SIMD3(0.17, 0.05, 0.012), alu, chamfer: 0.002)
                kit.box(centre: c + up * 0.135, axes: axes, size: SIMD3(0.12, 0.03, 0.01), kit.m.darkMetal, chamfer: 0.002)
                kit.rod(c + ax * 0.09 + up * 0.11, c + ax * 0.14 + up * 0.16 + ln * 0.04, radius: 0.006, kit.m.black, sides: 8)
                // The cable reel, axle across the bay, most of its 100 ft paid out.
                let r = P(0.19, lm + 0.01, floor + 0.12)
                for s in [Float(-1), 1] { kit.rod(r + ax * (s * 0.1), r + ax * (s * 0.108), radius: 0.11, alu, sides: 20) }
                kit.rod(r - ax * 0.1, r + ax * 0.1, radius: 0.055, kit.m.black, sides: 16)
                kit.rod(r - ax * 0.13, r + ax * 0.13, radius: 0.012, kit.m.darkMetal, sides: 8)
                for s in [Float(-1), 1] {
                    kit.box(centre: P(0.19 + s * 0.12, lm + 0.01, floor + 0.06), axes: axes, size: SIMD3(0.008, 0.06, 0.12), alu)
                }
            } else {
                // Two rock-box cradles and the wall between them.
                kit.box(centre: P(0, lm, (floor + sz.z) / 2), axes: axes, size: SIMD3(0.006, ll, sz.z - floor), alu)
                for s in [Float(-1), 1] {
                    let ca = s * 0.215
                    for e in [Float(-1), 1] {
                        kit.rod(P(ca + e * 0.16, l0 + 0.03, floor + 0.025), P(ca + e * 0.16, l1 - 0.03, floor + 0.025), radius: 0.008, alu,
                                sides: 8)
                    }
                    // Latch blocks at the inner end, swung open, and the stop at the outer end.
                    for e in [Float(-1), 1] {
                        kit.box(centre: P(ca + e * 0.1, l1 - 0.03, floor + 0.035), axes: axes, size: SIMD3(0.05, 0.03, 0.05), kit.m.darkMetal,
                                chamfer: 0.004)
                    }
                    kit.box(centre: P(ca, l0 + 0.025, floor + 0.03), axes: axes, size: SIMD3(0.24, 0.015, 0.05), alu, chamfer: 0.003)
                    // The lift strap left lying in the cradle.
                    let y = floor + 0.02
                    ribbon(&kit, [P(ca - 0.05, l0 + 0.06, y), P(ca - 0.02, lm, y), P(ca + 0.04, l1 - 0.08, y), P(ca + 0.06, l1 - 0.05, y + 0.03)],
                           width: 0.022)
                }
            }
            // The cover, peeled off over the side and hanging from the frame's edge in folds. The TV
            // bay's on the far side.
            let s: Float = k == 0 ? -1 : 1
            let edge = s * (half + 0.03)
            hangingCover(&kit, from: P(edge, l0 + 0.012, sz.z + 0.006), to: P(edge, l1 - 0.012, sz.z + 0.006), out: ax * s,
                         drop: kit.rng.range(0.72, 0.84))
            // Its two straps, undone, hanging from the frame on the other side with their buckles.
            for fr in [Float(0.3), 0.72] {
                let l = l0 + ll * fr
                let top = P(-edge, l, sz.z + 0.01)
                let len = kit.rng.range(0.14, 0.24)
                let pts = [top, top - ax * (s * 0.025) + down * 0.03, top - ax * (s * 0.03) + down * (len * 0.6) + ln * 0.01,
                           top - ax * (s * 0.028) + down * len + ln * 0.015]
                ribbon(&kit, pts, width: 0.025)
                kit.box(centre: pts[3] + down * 0.012, axes: (ln, ax, down), size: SIMD3(0.035, 0.008, 0.03), kit.m.aluminium, chamfer: 0.002)
            }
        }
    }

    /// A bay cover peeled off the MESA and hanging over the pallet's side from the frame's edge
    /// `e0`…`e1`: it rolls out over the edge (`out`, away from the pallet) and falls straight down
    /// `drop` metres, standing off the side wall, in a few big vertical folds that open towards
    /// its uneven hem (a stiff quilted blanket, not a sheet of foil). Two-sided: quilted beta cloth
    /// out, the aluminised Mylar liner towards the pallet; a grey binding tape round its free edges.
    static func hangingCover(_ kit: inout LanderKit, from e0: SIMD3<Float>, to e1: SIMD3<Float>, out: SIMD3<Float>, drop: Float) {
        let length = simd_distance(e0, e1)
        let along = (e1 - e0) / length
        let y = SIMD3<Float>(0, 1, 0)
        // The roll over the edge: the cloth's direction turns from 20° above `out` to straight down
        // over its first `roll` metres (a table of offsets along `out` and up).
        let roll: Float = 0.11
        let a0: Float = 0.35, a1: Float = -.pi / 2
        let steps = 24
        var table: [SIMD2<Float>] = [.zero]
        for i in 1...steps {
            let a = a0 + (a1 - a0) * (Float(i) - 0.5) / Float(steps)
            table.append(table[i - 1] + SIMD2(cos(a), sin(a)) * (roll / Float(steps)))
        }
        func curve(_ s: Float) -> (offset: SIMD2<Float>, angle: Float) {
            if s >= roll { return (table[steps] + SIMD2(0, -(s - roll)), a1) }
            let x = max(s, 0) / roll * Float(steps)
            let i = min(Int(x), steps - 1)
            return (table[i] + (table[i + 1] - table[i]) * (x - Float(i)), a0 + (a1 - a0) * max(s, 0) / roll)
        }
        let seed = UInt32(truncatingIfNeeded: kit.rng.next())
        let phase = kit.rng.range(0, 2 * .pi), wave = kit.rng.range(0.13, 0.17)
        let swing = kit.rng.range(-0.08, 0.08)
        // The hem: uneven by a few centimetres.
        func reach(_ u: Float) -> Float { drop * (0.93 + 0.07 * Noise.fbm(u / 0.2, 3.7, octaves: 2, seed: seed)) }
        func frame(_ u: Float, _ v: Float) -> (p: SIMD3<Float>, n: SIMD3<Float>, s: Float) {
            let s = v / drop * reach(u)
            let (o, a) = curve(s)
            // Below the roll the cover drifts a little along the edge, as it fell.
            let drift = along * (swing * max(s - roll, 0))
            let p = e0 + along * u + out * o.x + y * o.y + drift
            return (p, simd_normalize(out * -sin(a) + y * cos(a)), s)
        }
        // Folds: a few big ones, from nothing at the frame to ±3.5 cm at the hem.
        let fold: (Float, Float) -> Float = { u, v in
            let s = v / drop * reach(u)
            let k = CrinkleField.smooth((s - roll * 0.5) / 0.3)
            let w = sin(2 * .pi * u / wave + phase + 1.2 * Noise.fbm(u / 0.25, s / 0.3, octaves: 2, seed: seed &+ 1))
            return k * (0.004 + 0.032 * min(s / 0.75, 1)) * w
        }
        var st = Blanket.Style.taut
        st.billow = 0
        st.borderLift = 0
        st.lumps = 0.004
        st.lumpScale = 0.12
        st.cell = 0.018
        st.pin = 0.03
        let size = SIMD2(length, drop)
        // The cloth, out, and the liner 6 mm behind it (its folds followed exactly).
        kit.sheet(.beta, size: size, style: st, pinned: [.v0], base: { u, v in let f = frame(u, v); return (f.p, f.n) }, extra: fold)
        var back = st
        back.lumps = 0
        kit.sheet(.mylar, size: size, style: back, pinned: [.v0], base: { u, v in let f = frame(u, v); return (f.p - f.n * 0.006, -f.n) },
                  extra: { u, v in -fold(u, v) }, tint: SIMD3(repeating: kit.rng.range(0.7, 0.8)))
        // Binding tape round the free edges.
        let n = 30
        func edgePoint(_ u: Float, _ v: Float) -> SIMD3<Float> { let f = frame(u, v); return f.p + f.n * (fold(u, v) - 0.003) }
        let hem = (0...n).map { edgePoint(Float($0) / Float(n) * length, drop) }
        let side0 = (0...n).map { edgePoint(0, Float($0) / Float(n) * drop) }
        let side1 = (0...n).map { edgePoint(length, Float($0) / Float(n) * drop) }
        for path in [hem, side0, side1] {
            kit.add(Shapes.tinted(Soft.tube(path, radius: 0.0045, sides: 6), SIMD3(repeating: 0.75)), kit.m.cloth)
        }
    }

    /// What stays stowed under the MESA's far cover, in pallet coordinates (across, along from the
    /// hinge; metres): the hand-tool carrier, the sample bags and a film magazine box. Each shows
    /// through the cover as a soft raised outline `height` high. (The two bays nearer the hinge,
    /// the TV camera's and the rock boxes', stand open and empty: `openBays`.)
    static let mesaStowage: [(a: Float, l: Float, size: SIMD2<Float>, height: Float)] = [
        (0.0, 1.06, SIMD2(0.72, 0.12), 0.04), (-0.12, 1.24, SIMD2(0.48, 0.09), 0.025), (0.3, 1.22, SIMD2(0.14, 0.13), 0.06),
    ]

    /// Height of a MESA cover over the stowed `items` at pallet point (a, l): each item a rounded
    /// box with ~2.5 cm soft shoulders, the cover drawn tight over the highest.
    static func mesaCover(_ a: Float, _ l: Float, items: [(a: Float, l: Float, size: SIMD2<Float>, height: Float)]) -> Float {
        var h: Float = 0
        let soft: Float = 0.025
        for it in items {
            let sa = CrinkleField.smooth((it.size.x / 2 + soft - abs(a - it.a)) / (2 * soft))
            let sl = CrinkleField.smooth((it.size.y / 2 + soft - abs(l - it.l)) / (2 * soft))
            h = max(h, it.height * sa * sl)
        }
        return h
    }

    /// A webbing strap across a MESA cover from `a` to `b` (on the cover's plane), lying `height`
    /// above it (a function of the distance along `along` from the pallet's centre line), its
    /// ends turned down over the frame, a buckle `buckleAt` of the way along.
    static func strap(_ kit: inout LanderKit, from a: SIMD3<Float>, to b: SIMD3<Float>, up: SIMD3<Float>, along: SIMD3<Float>,
                      height: (Float) -> Float, buckleAt: Float) {
        let width: Float = 0.025
        let side = simd_normalize(simd_cross(up, along)) * (width / 2)
        let mid = (a + b) / 2
        var pts: [SIMD3<Float>] = [a - up * 0.06 - along * 0.004]
        let n = 28
        for i in 0...n {
            let p = a + (b - a) * (Float(i) / Float(n))
            pts.append(p + up * height(simd_dot(p - mid, along)))
        }
        pts.append(b - up * 0.06 + along * 0.004)
        var g = MeshGeometry()
        let col = ColorMath.packRGBA8(SIMD4(SIMD3(repeating: 0.45), 1))
        var length: Float = 0
        for (i, p) in pts.enumerated() {
            let d = simd_normalize(pts[min(i + 1, pts.count - 1)] - pts[max(i - 1, 0)])
            let nrm = simd_normalize(simd_cross(d, side))
            let o = simd_dot(nrm, up) < 0 ? -nrm : nrm
            if i > 0 { length += simd_distance(p, pts[i - 1]) }
            g.vertices.append(Vertex(position: p - side, normal: o, uv0: SIMD2(0, length * 4), color: col))
            g.vertices.append(Vertex(position: p + side, normal: o, uv0: SIMD2(width * 4, length * 4), color: col))
        }
        for i in 0..<UInt32(pts.count - 1) {
            let k = i * 2
            g.indices += [k, k + 1, k + 3, k, k + 3, k + 2]
        }
        LanderGear.fixWinding(&g)
        g.generateTangents()
        kit.add(g, kit.m.cloth)
        let p = a + (b - a) * buckleAt
        let c = p + up * (height(simd_dot(p - mid, along)) + 0.004)
        kit.box(centre: c, axes: (along, simd_normalize(simd_cross(up, along)), up), size: SIMD3(0.035, 0.034, 0.007), kit.m.aluminium,
                chamfer: 0.002)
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

        for span in [seqLeft, seqRight] {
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
        }
        // Doors, closed after the EASEP came out (reference 5.7): the left one hinged on its left
        // edge, the upper one over the right bay hinged at the top; neither quite flush.
        door(&kit, hinge: f.point(seqLeft.lowerBound - 0.06, y0 - 0.02, out: 0.03), axis: SIMD3(0, 1, 0), height: y1 - y0 + 0.06,
             closedDir: f.eu, n: f.n, width: seqLeft.upperBound - seqLeft.lowerBound + 0.1, angle: 0.035)
        door(&kit, hinge: f.point(seqRight.upperBound + 0.05, y1 + 0.06, out: 0.03), axis: -f.eu, height: seqRight.upperBound - seqRight.lowerBound + 0.1,
             closedDir: SIMD3(0, -1, 0), n: f.n, width: y1 - y0 + 0.08, angle: 0.05)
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

    /// The SEQ door pulley tape: out of the bay's upper door and over the −Z (aft) leg's strut
    /// support on the quad II side, its free end hanging limp (reference 5.7, AS11-40-5927).
    static func seqTapes(_ kit: inout LanderKit, fits: [LanderLayout.LegFit]) {
        let f = FaceFrame(LanderLayout.Face.quadII.rawValue)
        let y1 = seqY.upperBound
        guard let aft = fits.first(where: { $0.leg == .aft }) else { return }
        let inboard = LanderGear.secondaryInboard(aft, side: 1)
        let collar = aft.collar + aft.leg.tangent * 0.075
        let over = collar + (inboard - collar) * 0.45 + SIMD3(0, 0.035, 0)
        let start = f.point(seqRight.upperBound - 0.05, y1 + 0.02, out: 0.05)
        let side = simd_normalize(simd_cross(inboard - collar, SIMD3(0, 1, 0)))
        var pts: [SIMD3<Float>] = []
        // A sagging span from the door to the strut.
        for i in 0...12 {
            let t = Float(i) / 12
            var p = start + (over - start) * t
            p.y -= 0.22 * sin(.pi * t)
            pts.append(p)
        }
        // Round the strut and down: the free end hangs about half a metre, kinked where it was
        // folded and curling at the tip.
        let hang = over + side * 0.035
        let axis = simd_normalize(inboard - collar)
        for i in 1...12 {
            let t = Float(i) / 12
            var p = hang + side * (0.015 * t + 0.02 * t * t) + axis * (0.03 * sin(t * 3.2))
            p.y = hang.y - 0.55 * t
            if t > 0.8 { p += axis * (0.06 * (t - 0.8) / 0.2) + side * (0.04 * (t - 0.8) / 0.2) }
            pts.append(p)
        }
        ribbon(&kit, pts, width: 0.012)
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
        // On its mounting studs, clear of the quilted blanket's pillows: they dome up to ~4 cm
        // off the face (`Blanket.Style.black`, billow 2.6 cm, laid 6 mm out, the strips in steps;
        // with 5.2 cm and the placard at 5.5 cm two crowns came through it as black ovals).
        let out: Float = 0.065
        let c = f.point(f.width / 2, 2.73, out: out)
        let up = SIMD3<Float>(0, 1, 0)
        label(&kit, centre: c, right: f.eu, up: up, size: size, region: LanderTextures.Atlas.placard)
        for sx: Float in [-1, 1] { for sy: Float in [-1, 1] {
            let p = c + f.eu * (sx * (size.x / 2 - 0.03)) + up * (sy * (size.y / 2 - 0.03))
            kit.add(Shapes.cylinder(from: p - f.n * (out - 0.004), to: p - f.n * 0.004, radius: 0.005, segments: 8), kit.m.aluminium)
        } }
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
