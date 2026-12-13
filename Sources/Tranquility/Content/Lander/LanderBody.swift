import DemoKit
import Foundation
import Nightfall
import simd

/// The octagonal body: blanketed side faces (face by face as reference 4.6
/// describes them), the black rolls draped over the top edges, the top deck
/// as the ascent stage left it, the base heat shield, the descent engine,
/// the landing radar housing and the RCS plume deflectors.
enum LanderBody {
    static let sideBottom: Float = 1.50
    static let sideTop: Float = 3.12
    /// Where the black upper panels start on the quads that have them.
    static let blackSplit: Float = 2.34

    static func build(_ kit: inout LanderKit) {
        core(&kit)
        for f in LanderLayout.Face.allCases { face(&kit, f) }
        topEdges(&kit)
        LanderDeck.build(&kit)
        heatShield(&kit)
        engine(&kit)
        landingRadar(&kit)
        for k in 0..<4 { plumeDeflector(&kit, quad: k) }
        for leg in LanderLayout.Leg.allCases { outrigger(&kit, leg) }
    }

    // MARK: Core

    /// The structure under the blankets, a dark octagonal prism a little inside the faces, so
    /// no gap between panels ever shows the sky through the stage.
    static func core(_ kit: inout LanderKit) {
        // Half-planes of the faces, the two equipment bays pushed in behind their recesses.
        let inset: Float = 0.015
        var dist: [Float] = (0..<8).map { k in
            simd_length((LanderLayout.octagon[k] + LanderLayout.octagon[(k + 1) % 8]) * 0.5) - inset
        }
        dist[LanderLayout.Face.quadIV.rawValue] -= LanderEquipment.mesaDepth + 0.01
        dist[LanderLayout.Face.quadII.rawValue] -= LanderEquipment.seqDepth + 0.01
        let normals = (0..<8).map { k -> SIMD2<Float> in let n = LanderLayout.faceNormal(k); return SIMD2(n.x, n.z) }
        // Corner between face k-1 and face k.
        let pts: [SIMD2<Float>] = (0..<8).map { k in
            let a = normals[(k + 7) % 8], b = normals[k]
            let da = dist[(k + 7) % 8], db = dist[k]
            let det = a.x * b.y - a.y * b.x
            return SIMD2((da * b.y - db * a.y) / det, (a.x * db - b.x * da) / det)
        }
        var g = MeshGeometry()
        let top = LanderLayout.upperDeck - 0.01
        for k in 0..<8 {
            let a = pts[k], b = pts[(k + 1) % 8]
            let n = LanderLayout.faceNormal(k)
            g.append(Shapes.convexPolygon([SIMD3(a.x, sideBottom, a.y), SIMD3(b.x, sideBottom, b.y),
                                           SIMD3(b.x, top, b.y), SIMD3(a.x, top, a.y)], normal: n))
        }
        g.append(Shapes.convexPolygon(pts.map { SIMD3($0.x, top, $0.y) }, normal: SIMD3(0, 1, 0)))
        g.append(Shapes.convexPolygon(pts.map { SIMD3($0.x, sideBottom, $0.y) }, normal: SIMD3(0, -1, 0)))
        kit.add(g, kit.m.core)
    }

    // MARK: Faces

    /// Distance from (u, y) to the segment a–b, all in face coordinates.
    static func segmentDistance(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let ab = b - a
        let t = min(max(simd_dot(p - a, ab) / simd_length_squared(ab), 0), 1)
        return simd_distance(p, a + ab * t)
    }

    /// Structure showing through a blanket: rounded ridges along segments (face coordinates).
    static func ridges(_ segs: [(SIMD2<Float>, SIMD2<Float>)], height: Float = 0.03, width: Float = 0.07) -> (Float, Float) -> Float {
        { u, y in
            var h: Float = 0
            for (a, b) in segs {
                let d = segmentDistance(SIMD2(u, y), a, b)
                if d < width { h = max(h, height * (1 - CrinkleField.smooth(d / width))) }
            }
            return h
        }
    }

    /// A loose bottom edge that curls outwards over the last `reach` metres.
    static func curl(seed: UInt32, amount: Float, reach: Float = 0.14) -> (Float, Float) -> Float {
        { u, t in
            guard t < reach else { return 0 }
            let k = 1 - t / reach
            let a = amount * (0.4 + 0.9 * max(0, Noise.fbm(u * 3, 0.5, octaves: 2, seed: seed) + 0.4))
            return a * k * k
        }
    }

    /// One blanket panel on a face: u0…u1 along it, y0…y1 high.
    static func panel(_ kit: inout LanderKit, _ f: FaceFrame, _ c: Cover, u: ClosedRange<Float>, y: ClosedRange<Float>,
                      style: Blanket.Style, pinned: Blanket.Edges = .all, structure: ((Float, Float) -> Float)? = nil,
                      looseBottom: Float = 0, tint: SIMD3<Float>? = nil, out: Float = 0) {
        let u0 = u.lowerBound, y0 = y.lowerBound
        let seed = UInt32(truncatingIfNeeded: kit.rng.next())
        var pins = pinned
        if looseBottom > 0 { pins.remove(.v0) }
        let curlF = curl(seed: seed, amount: looseBottom)
        let extra: (Float, Float) -> Float = { s, t in
            var e: Float = 0
            if let st = structure { e += st(u0 + s, y0 + t) }
            if looseBottom > 0 { e += curlF(s, t) }
            return e
        }
        let wideBlack = c == .black && u.upperBound - u0 > 0.8 && y.upperBound - y0 > 0.3
        guard wideBlack else {
            kit.sheet(c, size: SIMD2(u.upperBound - u0, y.upperBound - y0), style: style, pinned: pins,
                      base: f.base(u0: u0, y0: y0, out: out), extra: extra, tint: tint)
            return
        }
        // Black blankets are made of strips. Quilted, each strip pillows on its own and overlaps the
        // one before it by a few centimetres, a blanket's thickness further out, so every seam is a
        // small step; most seams are taped over (a shade greyer, dust caught on the tape's edge).
        let quilted = style.standoff > 0
        let n = u.upperBound - u0 > 1.6 ? 2 : 1
        var seams: [Float] = []
        for i in 1...n { seams.append(u0 + (u.upperBound - u0) * Float(i) / Float(n + 1) + kit.rng.range(-0.08, 0.08)) }
        let bounds = [u0] + seams + [u.upperBound]
        let overlap: Float = quilted ? 0.035 : 0, step: Float = quilted ? 0.008 : 0
        var strips: [ClosedRange<Float>] = []
        if quilted {
            for i in 0...n {
                let a = i == 0 ? bounds[0] : bounds[i] - overlap
                let b = bounds[i + 1]
                strips.append(a...b)
                // The outer ends wrap loosely round the stage's corners: unpinned, they stand out
                // with the pillows and wave, so the panel's outline is not a ruled rectangle.
                var stripPins = pins
                if i == 0 { stripPins.remove(.u0) }
                if i == n { stripPins.remove(.u1) }
                // Odd strips lie on top of both neighbours: the steps face both ways along the stage.
                kit.sheet(c, size: SIMD2(b - a, y.upperBound - y0), style: style, pinned: stripPins,
                          base: f.base(u0: a, y0: y0, out: out + (i % 2 == 0 ? 0 : step)),
                          extra: { s, t in extra(a - u0 + s, t) }, tint: tint)
            }
        } else {
            strips = [u]
            kit.sheet(c, size: SIMD2(u.upperBound - u0, y.upperBound - y0), style: style, pinned: pins,
                      base: f.base(u0: u0, y0: y0, out: out), extra: extra, tint: tint)
        }
        // The tape is matte grey fabric: a seam reads as a line at the hero views' 10-20 m. (It was
        // black film tinted 1.5-1.9, which the vertex colour clamped back to the film's own black.)
        // Every seam is taped (the draw that once left some bare stays, for the stage's other sheets).
        for s in seams {
            if quilted { _ = kit.rng.chance(0.7) }
            tape(&kit, f, from: SIMD2(s - overlap / 2, y0 + 0.02), to: SIMD2(s - overlap / 2, y.upperBound - 0.02), width: 0.04, .tape,
                 out: out + step + 0.012, tint: SIMD3(repeating: kit.rng.range(1.5, 1.9) * 0.045))
        }
        // The panel is buttoned to the structure along its pinned top and bottom edges: a row of
        // small stud fasteners with washers every ~14 cm along each strip (where the quilt's
        // scallops come down).
        for (edge, yy) in [(Blanket.Edges.v0, y0 + 0.02), (Blanket.Edges.v1, y.upperBound - 0.02)] where pins.contains(edge) {
            for (k, r) in strips.enumerated() {
                let length = r.upperBound - r.lowerBound
                let count = max(2, Int((length / style.studs).rounded()))
                let lift = out + (k % 2 == 0 ? 0 : step)
                for i in 0...count {
                    let s = r.lowerBound + 0.05 + (length - 0.1) * Float(i) / Float(count) + kit.rng.range(-0.005, 0.005)
                    // The top row sits just under the drape over the deck edge: low studs without
                    // washers, which poked through the quilted drape as a dotted line.
                    let top = edge == .v1
                    let a = f.point(s, yy, out: lift), b = f.point(s, yy, out: lift + (top ? 0.008 : 0.022))
                    kit.rod(a, b, radius: 0.0085, kit.m.darkMetal, sides: 6)
                    if !top { kit.rod(b, b + f.n * 0.004, radius: 0.0035, kit.m.aluminium, sides: 5) }
                }
            }
        }
    }

    /// Tape over a seam: a narrow, nearly flat strip from (u, y) a to b, `out` in front.
    static func tape(_ kit: inout LanderKit, _ f: FaceFrame, from a: SIMD2<Float>, to b: SIMD2<Float>, width: Float = 0.05,
                     _ c: Cover, out: Float = 0.012, tint: SIMD3<Float>? = nil) {
        let d = simd_normalize(b - a)
        let side = SIMD2(-d.y, d.x) * (width / 2)
        let p00 = f.point(a.x - side.x, a.y - side.y, out: out), p10 = f.point(a.x + side.x, a.y + side.y, out: out)
        let p01 = f.point(b.x - side.x, b.y - side.y, out: out), p11 = f.point(b.x + side.x, b.y + side.y, out: out)
        var s = Blanket.Style.taut
        s.cell = 0.025
        kit.skin(c, p00, p10, p01, p11, inside: f.point((a.x + b.x) / 2, (a.y + b.y) / 2, out: -1), style: s, tint: tint)
    }

    /// The panels of one face. Overhang at the corners hides the joint with the next face.
    static func face(_ kit: inout LanderKit, _ which: LanderLayout.Face) {
        let f = FaceFrame(which.rawValue)
        let w = f.width
        let lo = sideBottom, hi = sideTop
        let oh: Float = 0.03
        switch which {
        case .forward, .north, .aft, .south:
            // Axial faces: copper foil full height in two or three columns, two rows; a diagonal
            // member of the beam-end structure shows through.
            let style: Blanket.Style = which == .forward ? .glossy : .foil
            let split = kit.rng.range(2.15, 2.45)
            let col = kit.rng.range(0.45, 0.6) * w
            let flip = kit.rng.chance(0.5)
            let diag = ridges([(SIMD2(flip ? 0.08 : w - 0.08, lo + 0.08), SIMD2(flip ? w - 0.1 : 0.1, hi - 0.15)),
                               (SIMD2(w * 0.5, lo), SIMD2(w * 0.5, lo + 0.35))], height: 0.035, width: 0.09)
            panel(&kit, f, .amber, u: -oh...col, y: lo...split, style: style, structure: diag, looseBottom: 0.05)
            panel(&kit, f, .amber, u: col...(w + oh), y: lo...split, style: style, structure: diag, looseBottom: 0.04)
            panel(&kit, f, .amber, u: -oh...(w * 0.4), y: split...hi, style: style, structure: diag)
            panel(&kit, f, .amber, u: (w * 0.4)...(w + oh), y: split...hi, style: style, structure: diag)
            tape(&kit, f, from: SIMD2(col, lo + 0.02), to: SIMD2(col, split + 0.03), kit.rng.chance(0.5) ? .amber : .silver)
            tape(&kit, f, from: SIMD2(w * 0.4, split - 0.03), to: SIMD2(w * 0.4, hi - 0.02), .amber)
            tape(&kit, f, from: SIMD2(0.02, split), to: SIMD2(w - 0.02, split), .amber)

        case .quadIII:
            // Copper below, a black panel above.
            let diag = ridges([(SIMD2(0.1, lo + 0.05), SIMD2(w - 0.1, blackSplit - 0.05))], height: 0.03)
            panel(&kit, f, .amber, u: -oh...(w * 0.55), y: lo...(blackSplit + 0.02), style: .foil, structure: diag, looseBottom: 0.05)
            panel(&kit, f, .amber, u: (w * 0.55)...(w + oh), y: lo...(blackSplit + 0.02), style: .foil, structure: diag, looseBottom: 0.04)
            panel(&kit, f, .black, u: -oh...(w + oh), y: blackSplit...hi, style: .black, out: 0.006)
            tape(&kit, f, from: SIMD2(w * 0.55, lo + 0.02), to: SIMD2(w * 0.55, blackSplit), .amber)
            tape(&kit, f, from: SIMD2(0.05, blackSplit + 0.01), to: SIMD2(w - 0.05, blackSplit + 0.01), width: 0.04, .gold, out: 0.02)

        case .quadI:
            // Black upper panel with the "UNITED STATES" placard; copper below and the stowed
            // S-band antenna behind a sheet of aluminised Kapton.
            panel(&kit, f, .amber, u: -oh...(w * 0.5), y: lo...(blackSplit + 0.02), style: .foil, looseBottom: 0.05)
            panel(&kit, f, .amber, u: (w * 0.5)...(w + oh), y: lo...(blackSplit + 0.02), style: .foil, looseBottom: 0.05)
            panel(&kit, f, .black, u: -oh...(w + oh), y: blackSplit...hi, style: .black, out: 0.006)
            tape(&kit, f, from: SIMD2(0.05, blackSplit + 0.01), to: SIMD2(w - 0.05, blackSplit + 0.01), width: 0.04, .gold, out: 0.02)
            LanderEquipment.sBandCover(&kit, f)
            LanderEquipment.placard(&kit, f)

        case .quadII:
            LanderEquipment.seqBay(&kit, f)

        case .quadIV:
            LanderEquipment.mesa(&kit, f)
        }
    }

    // MARK: Top edges

    /// Black blankets draped over the upper edges, wrapped and taped into bundles at the corners.
    static func topEdges(_ kit: inout LanderKit) {
        let top = LanderLayout.upperDeck
        for k in 0..<8 {
            let f = FaceFrame(k)
            // Profile across the edge (outward offset, height): on the deck, round the edge, down the face.
            let thick = kit.rng.range(0.03, 0.045)
            let inboard = kit.rng.range(0.12, 0.2), drop = kit.rng.range(0.12, 0.17)
            var prof: [SIMD2<Float>] = [SIMD2(-inboard, top + thick * 0.8)]
            let rc: Float = 0.05
            for i in 0...6 {
                let a = Float(i) / 6 * .pi / 2
                prof.append(SIMD2(-rc + (rc + thick * 0.5) * sin(a), top - rc + (rc + thick) * cos(a)))
            }
            prof.append(SIMD2(thick * 0.5, top - drop))
            var arc: [Float] = [0]
            for i in 1..<prof.count { arc.append(arc[i - 1] + simd_distance(prof[i], prof[i - 1])) }
            let total = arc.last!
            let profile = prof
            let base: Blanket.Base = { u, v in
                var i = 0
                while i < profile.count - 2 && arc[i + 1] < v { i += 1 }
                let t = min(max((v - arc[i]) / (arc[i + 1] - arc[i]), 0), 1)
                let p = profile[i] + (profile[i + 1] - profile[i]) * t
                let d = simd_normalize(profile[i + 1] - profile[i])
                let n2 = SIMD2(-d.y, d.x)   // turning left of travel: up/out
                let n = simd_normalize(f.n * n2.x + SIMD3(0, n2.y, 0))
                return (f.point(u - 0.04, p.y, out: p.x), n)
            }
            var s = Blanket.Style.black
            s.billow = 0.02
            s.density = 8
            s.slope = 0.02...0.05
            let seed = UInt32(truncatingIfNeeded: kit.rng.next())
            let curlF = curl(seed: seed, amount: 0.03, reach: 0.06)
            kit.sheet(.black, size: SIMD2(f.width + 0.08, total), style: s, pinned: [.u0, .u1, .v0], base: base,
                      extra: { u, v in curlF(u, total - v) })
        }
        for (k, c) in LanderLayout.octagon.enumerated() {
            let n = simd_normalize(c)
            let big = k % 2 == 1 || kit.rng.chance(0.3)
            var r = big ? SIMD3<Float>(0.13, 0.1, 0.09) : SIMD3<Float>(0.085, 0.07, 0.065)
            r *= SIMD3(kit.rng.range(0.8, 1.2), kit.rng.range(0.8, 1.2), kit.rng.range(0.85, 1.25))
            let centre = SIMD3(c.x, top - 0.03, c.y) + SIMD3(n.x, 0, n.y) * 0.01
            let axis = simd_normalize(SIMD3(n.x + kit.rng.range(-0.3, 0.3), 0.7, n.y + kit.rng.range(-0.3, 0.3)))
            kit.bundle(.black, centre: centre, radii: r, axis: axis)
        }
    }

    // MARK: Underside

    /// The base heat shield: amber H-film over nickel foil and glass wool, octagonal, with the
    /// opening for the engine.
    static func heatShield(_ kit: inout LanderKit) {
        let y = sideBottom - 0.01
        let hole: Float = 0.62
        for k in 0..<8 {
            let a = LanderLayout.octagon[k], b = LanderLayout.octagon[(k + 1) % 8]
            let ia = simd_normalize(a) * hole, ib = simd_normalize(b) * hole
            let p00 = SIMD3(ia.x, y, ia.y), p10 = SIMD3(ib.x, y, ib.y)
            let p01 = SIMD3(a.x, y, a.y), p11 = SIMD3(b.x, y, b.y)
            var s = Blanket.Style.foil
            s.billow = 0.03
            // Each sector's wrinkles run their own way: laid radially in all eight, their long
            // parallel streaks, seen edge-on from a low camera, read as wood grain.
            s.uvTwist = .pi / 2
            let c: Cover = kit.rng.chance(0.3) ? .silver : .amber
            let t = c == .amber ? kit.tint(.amber) * 0.8 : SIMD3(repeating: 0.5)
            kit.skin(c, p00, p10, p01, p11, inside: SIMD3(0, y + 1, 0), style: s, tint: t)
        }
    }

    /// The descent engine: the dark nozzle extension, its exit stiffener, the inside of the
    /// bell up to the throat, and the H-film bellows joining it to the heat shield.
    static func engine(_ kit: inout LanderKit) {
        let exitR = LanderLayout.nozzleExitDiameter / 2
        let exitY = LanderLayout.nozzleExitHeight
        // Outer contour (r, y) from the exit up into the stage: a gently curved cone.
        var outer: [SIMD2<Float>] = []
        let topY: Float = 1.56, topR: Float = 0.45
        for i in 0...24 {
            let t = Float(i) / 24
            let y = exitY + (topY - exitY) * t
            // Bell: radius falls faster near the throat end.
            let r = topR + (exitR - topR) * pow(1 - t, 0.82)
            outer.append(SIMD2(r, y))
        }
        var g = Shapes.lathe(outer, segments: 72)
        // uv: u round, v down the bell (one texture repeat over the visible length).
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let ang = atan2(-p.z, p.x)
            g.vertices[i].uv0 = SIMD2(ang / (2 * .pi) + 0.5, (topY - p.y) / (topY - exitY))
        }
        kit.add(g, kit.m.bell)
        // Inside: from the exit lip up to the throat, facing inwards.
        var inner: [SIMD2<Float>] = []
        for i in 0...24 {
            let t = Float(i) / 24
            let y = exitY + 0.005 + (2.25 - exitY) * t
            let r = 0.17 + (exitR - 0.012 - 0.17) * pow(1 - t, 1.25)
            inner.append(SIMD2(r, y))
        }
        inner.append(SIMD2(0, 2.25))
        var gi = Shapes.lathe(inner.reversed(), segments: 72)
        for i in gi.vertices.indices {
            let p = gi.vertices[i].position
            gi.vertices[i].uv0 = SIMD2(atan2(-p.z, p.x) / (2 * .pi) + 0.5, (2.25 - p.y) / 1.8)
            gi.vertices[i].color = ColorMath.packRGBA8(SIMD4(SIMD3(repeating: 0.55), 1))
        }
        // Lathe normals point outward for a profile going up; this one goes down, so they face in.
        kit.add(gi, kit.m.bell)
        // Exit stiffener: a rolled lip.
        let lip = Shapes.lathe([SIMD2(exitR - 0.014, exitY + 0.002), SIMD2(exitR + 0.004, exitY - 0.004), SIMD2(exitR + 0.012, exitY + 0.012),
                                SIMD2(exitR + 0.010, exitY + 0.045), SIMD2(exitR - 0.002, exitY + 0.05)], segments: 72)
        kit.add(lip, kit.m.darkMetal)
        // Bellows: an amber crinkled collar from the bell to the heat shield.
        let base: Blanket.Base = { u, v in
            let th = u / (2 * .pi * 0.5) * 2 * .pi
            let r = 0.455 + 0.17 * (v / 0.2)
            let y = 1.52 - 0.04 * (1 - v / 0.2)
            let n = simd_normalize(SIMD3(cos(th) * 0.3, -1, -sin(th) * 0.3))
            return (SIMD3(r * cos(th), y, -r * sin(th)), n)
        }
        var s = Blanket.Style.foil
        s.billow = 0.02
        s.width = 0.02...0.06
        kit.sheet(.amber, size: SIMD2(2 * .pi * 0.5, 0.2), style: s, pinned: [.v0, .v1], wrapU: true, base: base,
                  tint: kit.tint(.amber) * 0.85)
    }

    /// The landing radar antenna housing behind its heat shield, under the stage near quad II.
    static func landingRadar(_ kit: inout LanderKit) {
        let c = SIMD3<Float>(-1.15, 1.36, -0.95)
        let d = simd_normalize(SIMD3<Float>(-1, 0, -1))
        let side = simd_normalize(simd_cross(SIMD3(0, 1, 0), d))
        kit.box(centre: c, axes: (d, SIMD3(0, 1, 0), side), size: SIMD3(0.5, 0.2, 0.62), kit.m.core)
        // Blanket over it.
        let h = SIMD3<Float>(0.27, 0.11, 0.33)
        let p = { (a: Float, b: Float, e: Float) -> SIMD3<Float> in c + d * (a * h.x) + SIMD3(0, b * h.y, 0) + side * (e * h.z) }
        var s = Blanket.Style.foil
        s.billow = 0.015
        kit.skin(.silver, p(-1, -1, -1), p(1, -1, -1), p(-1, -1, 1), p(1, -1, 1), inside: c + SIMD3(0, 1, 0), style: s,
                 tint: SIMD3(repeating: 0.6))
        kit.skin(.amber, p(1, -1, -1), p(1, 1, -1), p(1, -1, 1), p(1, 1, 1), inside: c, style: s)
        kit.skin(.black, p(-1, -1, -1), p(1, -1, -1), p(-1, 1, -1), p(1, 1, -1), inside: c, style: .black)
        kit.skin(.black, p(-1, -1, 1), p(1, -1, 1), p(-1, 1, 1), p(1, 1, 1), inside: c, style: .black)
    }

    // MARK: Plume deflectors

    /// RCS plume deflector over quad `k` (0: quad IV, then III, II, I): an inclined plate of
    /// wrinkled foil on a truss of three tubes, under where the downward thruster was.
    static func plumeDeflector(_ kit: inout LanderKit, quad k: Int) {
        let faceIndex = [1, 3, 5, 7][k]
        let f = FaceFrame(faceIndex)
        let out = f.n
        let centre = SIMD3<Float>(0, 3.72, 0) + out * 2.08
        // The plate slopes down and outwards (the plume slides off away from the stage).
        let tilt: Float = 0.62
        let down = simd_normalize(out * cos(tilt) - SIMD3(0, sin(tilt), 0))
        let across = f.eu
        let half = SIMD2<Float>(0.3, 0.4)
        let p = { (a: Float, b: Float) -> SIMD3<Float> in centre + across * (a * half.x) + down * (b * half.y) }
        let normal = simd_normalize(simd_cross(across, down))
        let upN = normal.y > 0 ? normal : -normal
        var s = Blanket.Style.foil
        s.billow = 0.02
        s.density = 110
        // A thick pad: crinkled aluminised foil on top, black underneath and round the edges.
        let th: Float = 0.04
        kit.skin(.silver, p(-1, -1), p(1, -1), p(-1, 1), p(1, 1), inside: centre - upN, style: s,
                 tint: SIMD3(repeating: kit.rng.range(0.7, 0.85)))
        let q = { (a: Float, b: Float) -> SIMD3<Float> in p(a, b) - upN * th }
        kit.skin(.black, q(-1, -1), q(1, -1), q(-1, 1), q(1, 1), inside: centre + upN, style: .taut)
        for (a0, b0, a1, b1) in [(Float(-1), Float(-1), Float(1), Float(-1)), (1, -1, 1, 1), (1, 1, -1, 1), (-1, 1, -1, -1)] {
            kit.skin(.black, p(a0, b0), p(a1, b1), q(a0, b0), q(a1, b1), inside: centre - upN * (th / 2), style: .taut)
        }
        // Truss: from the outer corners and the inner edge down to the deck edge.
        let deckY = LanderLayout.upperDeck + 0.02
        let foot0 = f.point(f.width * 0.3, deckY, out: -0.06), foot1 = f.point(f.width * 0.7, deckY, out: -0.06)
        let foot2 = f.point(f.width * 0.5, deckY, out: -0.4)
        kit.rod(q(-0.8, 0.8), foot0, radius: 0.011, kit.m.aluminium)
        kit.rod(q(0.8, 0.8), foot1, radius: 0.011, kit.m.aluminium)
        kit.rod(q(0, -0.8), foot2, radius: 0.011, kit.m.aluminium)
        for foot in [foot0, foot1, foot2] {
            kit.box(centre: foot, axes: (f.eu, SIMD3(0, 1, 0), f.n), size: SIMD3(0.06, 0.03, 0.06), kit.m.darkMetal)
        }
    }

    // MARK: Outriggers

    /// The outrigger truss at a beam end that carries the top of the primary strut: four
    /// members boxed in black blanket, a crumpled cap over the strut fitting.
    static func outrigger(_ kit: inout LanderKit, _ leg: LanderLayout.Leg) {
        let f = FaceFrame(leg.rawValue * 2)
        let top = LanderLayout.strutTop(leg)
        let mid = f.width / 2
        let r = leg.radial, t = f.eu
        let faceU0 = f.point(mid - 0.32, 3.12, out: 0.03), faceU1 = f.point(mid + 0.32, 3.12, out: 0.03)
        let faceL0 = f.point(mid - 0.28, 2.55, out: 0.03), faceL1 = f.point(mid + 0.28, 2.55, out: 0.03)
        let e: Float = 0.09
        let tipU0 = top + SIMD3(0, e, 0) - t * e - r * 0.02, tipU1 = top + SIMD3(0, e, 0) + t * e - r * 0.02
        let tipL0 = top - SIMD3(0, e, 0) - t * e, tipL1 = top - SIMD3(0, e, 0) + t * e
        shroud(&kit, face: (faceU0, faceU1, faceL0, faceL1), tip: (tipU0, tipU1, tipL0, tipL1))
        kit.bundle(.black, centre: top + r * 0.02 + SIMD3(0, 0.02, 0), radii: SIMD3(0.12, 0.12, 0.13), axis: simd_normalize(r + SIMD3(0, 0.3, 0)),
                   cell: 0.006)
    }

    /// One black blanket wrapped round the outrigger's truss from the stage's face out to the strut
    /// fitting: a sleeve of rounded section (wide at the face, narrow at the tip), sagging between
    /// its two taped ends, its top slumped in, its sides bellied out, soft quilting pressed into it
    /// at its standoffs and a few broad folds. (Four flat skins, one per side of the truss, met at
    /// hard edges: from close under it, at earthrise, a box of flat black triangles.)
    static func shroud(_ kit: inout LanderKit, face: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>),
                       tip: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) {
        let faceC = (face.0 + face.1 + face.2 + face.3) * 0.25, tipC = (tip.0 + tip.1 + tip.2 + tip.3) * 0.25
        let length = simd_distance(faceC, tipC)
        let axis = (tipC - faceC) / length
        // Half extents of the section across (a) and up (b), at the face and at the tip.
        let a0 = (face.1 - face.0 + face.3 - face.2) * 0.25, b0 = (face.0 - face.2 + face.1 - face.3) * 0.25
        let a1 = (tip.1 - tip.0 + tip.3 - tip.2) * 0.25 * 1.15, b1 = (tip.0 - tip.2 + tip.1 - tip.3) * 0.25 * 1.15
        let up = SIMD3<Float>(0, 1, 0)
        func section(_ v: Float) -> (c: SIMD3<Float>, a: SIMD3<Float>, b: SIMD3<Float>) {
            let t = min(max(v, 0), 1)
            let bell = sin(.pi * t)
            // Sagging under its own weight between the face and the fitting; fuller in the middle.
            let c = faceC + (tipC - faceC) * t - up * (0.035 * bell)
            let s = 1 + 0.08 * bell
            return (c, (a0 + (a1 - a0) * t) * s, (b0 + (b1 - b0) * t) * s)
        }
        // Mean perimeter (a superellipse of exponent ~3 is close to its rectangle's).
        let extents: Float = simd_length(a0) + simd_length(b0) + simd_length(a1) + simd_length(b1)
        let perimeter: Float = 0.5 * 4 * 0.92 * extents
        func point(_ uf: Float, _ v: Float) -> SIMD3<Float> {
            let (c, a, b) = section(v)
            let th = uf * 2 * .pi
            let e: Float = 2 / 3.2
            let cx = cos(th), sy = sin(th)
            let x: Float = (cx < 0 ? -1 : 1) * pow(abs(cx), e)
            let y: Float = (sy < 0 ? -1 : 1) * pow(abs(sy), e)
            var p = c + a * x + b * y
            // The top slumps in between the face and the tip, the sides belly out a little.
            let bell = sin(.pi * min(max(v, 0), 1))
            let slump: Float = 0.025 * bell * max(y, 0) * (1 - 0.5 * x * x)
            let belly: Float = 0.012 * bell * x * abs(x)
            p -= up * slump
            p += simd_normalize(a) * belly
            return p
        }
        let base: Blanket.Base = { u, v in
            let uf = u / perimeter, vf = v / length
            let p = point(uf, vf)
            let e: Float = 1e-3
            let du = point(uf + e, vf) - point(uf - e, vf), dv = point(uf, vf + e) - point(uf, vf - e)
            var n = simd_normalize(simd_cross(du, dv))
            let (c, _, _) = section(vf)
            let outward = p - c - axis * simd_dot(p - c, axis)
            if simd_dot(n, outward) < 0 { n = -n }
            return (p, n)
        }
        // Quilting: shallow dimples at the standoffs (~12 cm apart, in staggered rows) with the
        // fabric swelling between them; faded out towards the taped ends.
        let pitch: Float = 0.12
        let quilt: (Float, Float) -> Float = { u, v in
            let row = (v / pitch).rounded(.down)
            let su = u / pitch + (Int(row) % 2 == 0 ? 0 : 0.5)
            let du = su - su.rounded(), dv = v / pitch - row - 0.5
            let r2 = (du * du + dv * dv) / 0.09
            let ends: Float = min(v / 0.05, (length - v) / 0.05, 1)
            let dimple: Float = 0.006 - 0.012 * exp(-r2)
            return dimple * max(ends, 0)
        }
        var s = Blanket.Style.black
        s.cell = 0.016
        s.standoff = 0
        s.billow = 0.006
        s.lumps = 0.008
        s.density = 10
        s.slope = 0.04...0.09
        s.pin = 0.04
        kit.sheet(.black, size: SIMD2(perimeter, length), style: s, pinned: [.v0, .v1], wrapU: true, base: base,
                  extra: quilt)
    }
}
