import DemoKit
import Foundation
import Nightfall
import simd

/// The four landing-gear assemblies (reference 4.2, 4.3): footpads fitted to
/// the ground, primary struts (foil-wrapped outer cylinder and the telescoping
/// lower section), secondary struts and the deployment truss, the bent contact
/// probes, the ladder with its nine rungs, the plaque, and the porch.
enum LanderGear {
    static func build(_ kit: inout LanderKit, fits: [LanderLayout.LegFit]) {
        for fit in fits {
            footpad(&kit, fit)
            primaryStrut(&kit, fit)
            secondaryStruts(&kit, fit)
            if fit.leg.hasProbe { probe(&kit, fit) }
            if fit.leg == .forward {
                ladder(&kit, fit)
                plaque(&kit, fit)
            }
        }
        porch(&kit)
    }

    // MARK: Footpad

    /// The pad's frame: x outward (radial, in the pad plane), y the pad's up axis, z across.
    static func padFrame(_ fit: LanderLayout.LegFit) -> simd_float4x4 {
        let up = fit.padUp
        var x = fit.leg.radial - up * simd_dot(fit.leg.radial, up)
        x = simd_normalize(x)
        let z = simd_cross(x, up)
        return simd_float4x4(columns: (SIMD4(x, 0), SIMD4(up, 0), SIMD4(z, 0), SIMD4(fit.padBottom, 1)))
    }

    /// Shallow honeycomb dish, 0.94 m across: its underside a bowl curving up from the ~0.3 m
    /// it bears on to a thin rolled aluminium lip (a smooth lathe, 160 facets round: the crumpled
    /// foil rim before read as an inflated rubber tube with a sawtooth edge); over it a cover of
    /// gold film that dips into a shallow bowl inside the rim and rises as a low cone to the white
    /// ball-joint socket in the middle, crumpled at landing (`padCover`) and dusted with the grey
    /// soil it threw up, heaviest at the rim. Pressed `LanderLayout.padPenetration` into the soil, so the soil
    /// line runs round the bowl's curve, not under a wall. (A flat top on a steep side 17 cm high
    /// read as a drum standing on the ground.) On its own random stream.
    static func footpad(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let resume = kit.rng
        kit.rng = resume.fork("pad." + fit.leg.name)
        defer { kit.rng = resume }
        let m = padFrame(fit)
        let R = LanderLayout.padDiameter / 2
        // Outer profile (r, y), from the bottom round the bowl, over the rolled lip and down its inside.
        let profile: [SIMD2<Float>] = [SIMD2(0.16, 0), SIMD2(0.22, 0.003), SIMD2(0.26, 0.006), SIMD2(0.3, 0.012), SIMD2(0.34, 0.02),
                                       SIMD2(0.37, 0.028), SIMD2(0.395, 0.038), SIMD2(0.42, 0.05), SIMD2(0.435, 0.058),
                                       SIMD2(0.448, 0.068), SIMD2(0.458, 0.078), SIMD2(R - 0.004, 0.086), SIMD2(R, 0.091),
                                       SIMD2(R + 0.003, 0.096), SIMD2(R + 0.005, 0.103), SIMD2(R + 0.0045, 0.1095),
                                       SIMD2(R + 0.001, 0.1145), SIMD2(R - 0.004, 0.1165), SIMD2(R - 0.009, 0.116),
                                       SIMD2(R - 0.0135, 0.1125), SIMD2(R - 0.0165, 0.108), SIMD2(R - 0.018, 0.103)]
        var rim = Shapes.lathe(profile, segments: 160)
        // Soil pressed against the bowl and splashed up it: greyer near and just above the soil line.
        let soilLine = LanderLayout.padPenetration
        // Dust lies in patches round the lip (dimmer, slightly warm), thickest on the side the pad slid to.
        let dustSeed = UInt32(fit.leg.rawValue) &* 7919 &+ 4243
        for i in rim.vertices.indices {
            let q = rim.vertices[i].position
            let y = q.y
            let k = CrinkleField.smooth((y - soilLine + 0.01) / 0.06)
            let angle = atan2(q.z, q.x)
            let patch = Noise.fbm(cos(angle) * 6 + 11, sin(angle) * 6 + y * 30, octaves: 3, seed: dustSeed)
            let dust = min(max(0.45 + 0.9 * patch, 0), 1)
            let c = SIMD3<Float>(repeating: 0.55 + 0.45 * k) * (1 - 0.35 * dust) * SIMD3(1, 0.985, 0.96)
            rim.vertices[i].color = ColorMath.packRGBA8(SIMD4(c, 1))
        }
        kit.add(rim.transformed(by: m), kit.m.rim)
        // Bottom (buried).
        var bottom = Shapes.lathe([SIMD2(0.17, 0.001), SIMD2(0, 0.001)], segments: 24)
        bottom = bottom.transformed(by: m)
        kit.add(bottom, kit.m.darkMetal)

        padCover(&kit, frame: m, rOut: R - 0.012, rIn: 0.1)

        // Socket and ball joint.
        let socketY: Float = 0.18
        let joint = LanderLayout.ballJointHeight
        let socket = Shapes.lathe([SIMD2(0, socketY), SIMD2(0.105, socketY), SIMD2(0.105, socketY + 0.015), SIMD2(0.085, socketY + 0.03),
                                   SIMD2(0.08, joint - 0.02), SIMD2(0.06, joint)],
                                  segments: 28)
        kit.add(socket.transformed(by: m), kit.m.aluminium)
        let ball = MeshBuilder.sphere(radius: 0.06, segments: 20, rings: 10, center: SIMD3(0, joint, 0))
        kit.add(ball.transformed(by: m), kit.m.darkMetal)
    }

    /// The pad cover's height (pad frame, m) at radius r: a shallow bowl inside the rim, lowest
    /// (7 cm) at 0.34 m and curving up to just under the lip at its edge `rOut`, and inside it a
    /// low cone curving up to the socket at 0.1 m. Smooth through the bottom (no crease, no ring).
    static func padCoverY(_ r: Float, rOut: Float) -> Float {
        let low: Float = 0.34, rIn: Float = 0.1, socketY: Float = 0.18, bottom: Float = 0.07, edge: Float = 0.102
        if r >= low {
            let t = (r - low) / (rOut - low)
            return bottom + (edge - bottom) * t * t
        }
        return bottom + (socketY - bottom) * pow((low - r) / (low - rIn), 1.3)
    }

    /// The gold film over the pad, one polar grid from the socket to under the lip (1.2 cm rings,
    /// 160 segments), carrying the crumple's broad folds (`LanderTextures.padMeshHeight`, up to
    /// 6 mm, faded out at the lip and the socket) and the soil heaped against the rim on the side
    /// the pad slid to (`LanderTextures.padHeap`, up to 1.6 cm). The maps carry the rest: the fine
    /// crumple, the gold and the soil blended over it (`LanderTextures.padMaps`). They are laid in
    /// pad coordinates turned so their heavy side (`padDustSide`) points down-range, world +z,
    /// where the terrain's skid mound rises against the outside of the lip (`SiteFeatures`), so the
    /// soil runs over the rim there. (Two rings of film lapped under tape, with the soil an
    /// alpha-tested layer over them, showed concentric lines and hard painted islands.)
    static func padCover(_ kit: inout LanderKit, frame m: simd_float4x4, rOut: Float, rIn: Float) {
        let south4 = Site.landerToWorld.inverse * SIMD4<Float>(0, 0, 1, 0)
        let south = SIMD3(south4.x, south4.y, south4.z)
        let ax = SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z), az = SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z)
        let downRange = atan2(simd_dot(south, az), simd_dot(south, ax))
        let turn = LanderTextures.padDustSide - downRange + kit.rng.range(-0.15, 0.15)
        let rot = simd_float2x2(SIMD2(cos(turn), sin(turn)), SIMD2(-sin(turn), cos(turn)))
        let span = LanderTextures.padSpan
        let white = ColorMath.packRGBA8(SIMD4<Float>(1, 1, 1, 1))
        // The smooth surface: the dish and the heap (the heap kept under the lip's top).
        func surface(_ p: SIMD2<Float>) -> Float {
            let r = simd_length(p)
            let y = padCoverY(r, rOut: rOut)
            return y + max(min(0.016 * LanderTextures.padHeap(rot * p), 0.111 - y), 0)
        }
        let segs = 160, rows = Int(((rOut - rIn) / 0.012).rounded(.up))
        var g = MeshGeometry()
        for j in 0...rows {
            let r = rIn + (rOut - rIn) * Float(j) / Float(rows)
            // The folds fade out where the film tucks under the lip and rises to the socket.
            let fade = CrinkleField.smooth((rOut - r) / 0.03) * CrinkleField.smooth((r - rIn) / 0.1)
            for i in 0...segs {
                let th = Float(i) / Float(segs) * 2 * .pi
                let p = SIMD2(r * cos(th), r * sin(th))
                let q = rot * p
                let h = min(max(LanderTextures.padMeshHeight(q), -0.006), 0.006) * fade
                let e: Float = 0.004
                let gx = (surface(p + SIMD2(e, 0)) - surface(p - SIMD2(e, 0))) / (2 * e)
                let gz = (surface(p + SIMD2(0, e)) - surface(p - SIMD2(0, e))) / (2 * e)
                let local = SIMD3(p.x, surface(p) + h, p.y)
                let ln = simd_normalize(SIMD3(-gx, 1, -gz))
                g.vertices.append(Vertex(position: m.transformPoint(local), normal: simd_normalize(m.upperLeft3x3 * ln),
                                         uv0: q / span + 0.5, color: white))
            }
        }
        let row = UInt32(segs + 1)
        for j in 0..<UInt32(rows) {
            for i in 0..<UInt32(segs) {
                let a = j * row + i, b = a + 1, c = a + row, d = c + 1
                g.indices += [a, c, d, a, d, b]
            }
        }
        fixWinding(&g)
        g.generateTangents()
        kit.add(g, kit.m.padFilm)
    }

    // MARK: Primary strut

    /// Outer cylinder from the outrigger down to the collar, wrapped in segments of foil with
    /// tape bands; the lower (piston) section from the collar to the ball joint.
    static func primaryStrut(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let top = fit.strutTop, collar = fit.collar, joint = fit.ballJoint
        let ru = LanderLayout.upperStrutDiameter / 2 - 0.006, rl = LanderLayout.lowerStrutDiameter / 2 - 0.006
        let isLadder = fit.leg == .forward
        // Upper: segments of 0.3–0.5 m. One film per strut (reference 4.6: gold-yellow Kapton with
        // silver bands; the ladder strut behind the plaque aluminised), the segments differing
        // only by sheet: a mix of films per segment read as camouflage.
        segmented(&kit, from: top, to: collar, radius: ru, covers: isLadder ? [.silver] : [.gold],
                  bands: isLadder ? [.gold] : [.silver])
        // Collar fitting where the secondary struts meet.
        let a = fit.strutAxis
        kit.rod(collar - a * 0.07, collar + a * 0.06, radius: ru + 0.022, kit.m.darkMetal, sides: 16)
        if !isLadder { kit.bundle(.black, centre: collar + a * 0.12, radii: SIMD3(0.1, 0.1, 0.11), axis: a) }
        // Lower section.
        let lowerTop = collar - a * 0.07, lowerBottom = joint + a * 0.06
        segmented(&kit, from: lowerTop, to: lowerBottom, radius: rl, covers: isLadder ? [.silver] : [.gold],
                  bands: isLadder ? [.gold] : [.silver])
        // Piston end above the ball.
        kit.rod(joint, joint + a * 0.08, radius: 0.04, kit.m.aluminium, sides: 14)
    }

    /// A foil-wrapped tube split into segments (sheets of `covers`, each its own shade), with tape
    /// bands at the joints.
    static func segmented(_ kit: inout LanderKit, from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, covers: [Cover], bands: [Cover]) {
        let len = simd_distance(a, b)
        let d = (b - a) / len
        var t: Float = 0
        var k = 0
        while t < len - 1e-3 {
            var seg = kit.rng.range(0.28, 0.5)
            if len - (t + seg) < 0.15 { seg = len - t }
            let c = covers[(k + kit.rng.int(2)) % covers.count]
            kit.wrap(c, from: a + d * t, to: a + d * (t + seg), radius: radius, bulge: kit.rng.range(0.003, 0.008))
            if t > 0 {
                let bc = bands[kit.rng.int(bands.count)]
                kit.band(bc, from: a + d * (t - 0.022), to: a + d * (t + 0.022), radius: radius)
            }
            t += seg
            k += 1
        }
    }

    // MARK: Secondary struts and deployment truss

    static func secondaryInboard(_ fit: LanderLayout.LegFit, side: Float) -> SIMD3<Float> {
        let s = LanderLayout.secondaryInboard
        return fit.leg.radial * s.x + SIMD3(0, s.y, 0) + fit.leg.tangent * (s.z * side)
    }

    static func secondaryStruts(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let collar = fit.collar
        let t = fit.leg.tangent
        for side: Float in [-1, 1] {
            let start = collar + t * (side * 0.075)
            let end = secondaryInboard(fit, side: side)
            let d = simd_normalize(end - start)
            // Clevis at the collar, ball end.
            kit.add(MeshBuilder.sphere(radius: 0.032, segments: 14, rings: 7, center: start), kit.m.aluminium)
            kit.rod(start, start + d * 0.1, radius: 0.026, kit.m.aluminium, sides: 12)
            let a = start + d * 0.1, b = end - d * 0.08
            let len = simd_distance(a, b)
            // Black wrap with gold tape bands (reference 4.6: dark, near black).
            // (The draw that once made some of them silver stays, so the rest of the stage keeps its sheets.)
            _ = kit.rng.chance(0.3)
            let c: Cover = .black
            let n = 3
            for i in 0..<n {
                let p0 = a + (b - a) * (Float(i) / Float(n)), p1 = a + (b - a) * (Float(i + 1) / Float(n))
                kit.wrap(c, from: p0, to: p1, radius: 0.033, bulge: 0.006)
                if i > 0 { kit.band(.gold, from: p0 - d * 0.02, to: p0 + d * 0.02, radius: 0.033, lift: 0.01) }
            }
            _ = len
            kit.rod(b, end, radius: 0.024, kit.m.darkMetal, sides: 12)
            // Fitting on the deployment truss.
            kit.box(centre: end, axes: (fit.leg.radial, SIMD3(0, 1, 0), t), size: SIMD3(0.1, 0.09, 0.09), kit.m.darkMetal, chamfer: 0.01)
            // Deployment truss: up to the lower deck and in to the body.
            let deck = fit.leg.radial * 1.98 + t * (side * 0.62) + SIMD3(0, LanderBody.sideBottom, 0)
            let inner = fit.leg.radial * 1.55 + t * (side * 0.3) + SIMD3(0, LanderBody.sideBottom, 0)
            kit.wrap(.silver, from: end + SIMD3(0, 0.04, 0), to: deck, radius: 0.022, bulge: 0.003, tint: SIMD3(repeating: 0.7))
            kit.rod(end, inner, radius: 0.018, kit.m.aluminium)
        }
        // Cross member between the two fittings.
        let e0 = secondaryInboard(fit, side: -1), e1 = secondaryInboard(fit, side: 1)
        kit.wrap(.black, from: e0 + t * 0.05, to: e1 - t * 0.05, radius: 0.024, bulge: 0.004)
    }

    // MARK: Probes

    /// The lunar-surface sensing probe: bent back at the pad and lying almost flat on the ground,
    /// trailing north (the pads slid south while the tips dug in).
    static func probe(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let north = kit.ground.buildDirection(world: Site.direction(bearing: 350 + kit.rng.range(-12, 12)))
        let m = padFrame(fit)
        // Root on the pad's rim on the side the probe trails to, a little above the bottom.
        let localDir = simd_normalize(SIMD3(simd_dot(north, SIMD3(m.columns.0.x, m.columns.0.y, m.columns.0.z)), 0,
                                            simd_dot(north, SIMD3(m.columns.2.x, m.columns.2.y, m.columns.2.z))))
        let root = m.transformPoint(localDir * 0.44 + SIMD3(0, 0.07, 0))
        let r: Float = 0.0125
        var pts: [SIMD3<Float>] = [root]
        // Down the kink to the ground, then flat along it with a gentle wander.
        let side = simd_cross(SIMD3(0, 1, 0), north)
        var p = SIMD2(root.x, root.z) + SIMD2(north.x, north.z) * 0.14
        pts.append(kit.ground.point(p.x, p.y, lift: r - 0.002))
        var length: Float = 0.2
        var heading = north
        while length < 1.7 {
            let step: Float = 0.12
            heading = simd_normalize(heading + side * kit.rng.range(-0.06, 0.06))
            p += SIMD2(heading.x, heading.z) * step
            length += step
            // The tip end dug a little into the soil.
            let sink: Float = length > 1.55 ? (length - 1.55) * 0.12 : 0.002
            pts.append(kit.ground.point(p.x, p.y, lift: r - sink))
        }
        // The rod: dull aluminium dusted grey (the rims' material; as grey foil, metal and glossy, a
        // probe lying in the sun was an over-bright white rod on the ground), gold tape bands every
        // few decimetres.
        kit.add(Shapes.tinted(Soft.tube(pts, radius: r, sides: 10), SIMD3(repeating: 0.62)), kit.m.rim)
        for i in 0..<(pts.count - 1) {
            let a = pts[i], b = pts[i + 1]
            if i % 2 == 1 {
                let d = simd_normalize(b - a)
                var s = Blanket.Style.taut
                s.cell = 0.01
                kit.wrap(.gold, from: b - d * 0.03, to: b + d * 0.03, radius: r + 0.003, style: s, bulge: 0.002)
            }
        }
        // Head of the probe at the tip, half buried.
        let tip = pts[pts.count - 1]
        kit.rod(tip - heading * 0.02, tip + heading * 0.05, radius: 0.022, kit.m.darkMetal, sides: 12)
        // Bracket on the pad.
        kit.box(centre: root, axes: (north, SIMD3(0, 1, 0), side), size: SIMD3(0.06, 0.05, 0.05), kit.m.darkMetal, chamfer: 0.006)
    }

    // MARK: Ladder

    static func ladder(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let f = LanderLayout.ladderFrame(fit)
        let rungs = LanderLayout.rungCentres(fit)
        let tFirst = simd_dot(rungs[0] - f.origin, f.along)
        let tBottom = tFirst - 0.2
        let tTop = (2.64 - f.origin.y) / f.along.y
        let half = LanderLayout.railSpacing / 2
        // Rails: aluminium channels opening towards each other.
        for side: Float in [-1, 1] {
            let c = f.across * (side * half)
            let s = side
            let profile: [SIMD2<Float>] = [SIMD2(-0.011, -0.025), SIMD2(0.011, -0.025), SIMD2(0.011, -0.021), SIMD2(-0.007, -0.021),
                                           SIMD2(-0.007, 0.021), SIMD2(0.011, 0.021), SIMD2(0.011, 0.025), SIMD2(-0.011, 0.025)]
                .map { SIMD2($0.x * -s, $0.y) }
            let a = f.origin + c + f.along * tBottom, b = f.origin + c + f.along * tTop
            kit.add(Shapes.extrude(profile: profile, from: a, to: b, up: f.out), kit.m.aluminium)
        }
        // Rungs with sleeves at each end.
        for p in rungs {
            let a = p - f.across * (half - 0.011), b = p + f.across * (half - 0.011)
            kit.rod(a, b, radius: 0.0125, kit.m.aluminium, sides: 12)
            kit.rod(a, a + f.across * 0.035, radius: 0.016, kit.m.aluminium, sides: 12)
            kit.rod(b, b - f.across * 0.035, radius: 0.016, kit.m.aluminium, sides: 12)
        }
        // Brackets back to the strut.
        for t in [tBottom + 0.12, (tBottom + tTop) / 2 + 0.11, tTop - 0.1] {
            for side: Float in [-1, 1] {
                let railP = f.origin + f.across * (side * (half - 0.005)) + f.along * t - f.out * 0.02
                let strutP = fit.ballJoint + f.along * t + f.across * (side * 0.05) + f.out * 0.05
                kit.rod(railP, strutP, radius: 0.009, kit.m.darkMetal, sides: 8)
            }
            let strutC = fit.ballJoint + f.along * t
            kit.rod(strutC + f.across * 0.085, strutC - f.across * 0.085, radius: 0.012, kit.m.darkMetal, sides: 8)
        }
        // Links from the rail tops to the porch.
        for side: Float in [-1, 1] {
            let railTop = f.origin + f.across * (side * half) + f.along * tTop
            let porchP = SIMD3(railTop.x - 0.05, LanderLayout.porchHeight - 0.05, railTop.z)
            kit.rod(railTop, porchP, radius: 0.011, kit.m.aluminium, sides: 8)
        }
        // Empty flag stowage bracket under the left-hand rail (seen from the front: the +Z side).
        let left = f.across * -half
        for t in [tFirst + 0.25, tFirst + 0.95] {
            let p = f.origin + left + f.along * t - f.across * 0.04
            kit.box(centre: p, axes: (f.across, f.along, f.out), size: SIMD3(0.05, 0.035, 0.06), kit.m.darkMetal, chamfer: 0.004)
            kit.add(Soft.tube([p - f.out * 0.03, p - f.out * 0.03 - f.across * 0.05, p + f.out * 0.03 - f.across * 0.05,
                               p + f.out * 0.03], radius: 0.005, bend: 0.012, sides: 6), kit.m.aluminium)
        }
    }

    // MARK: Plaque

    /// The stainless plaque on the ladder strut between the third and fourth rungs, rolled to the
    /// strut's curve and held by four straps.
    static func plaque(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let f = LanderLayout.ladderFrame(fit)
        let rungs = LanderLayout.rungCentres(fit)
        let tMid = (simd_dot(rungs[2] - f.origin, f.along) + simd_dot(rungs[3] - f.origin, f.along)) / 2
        let axisP = fit.ballJoint + f.along * tMid
        let R = LanderLayout.upperStrutDiameter / 2 + 0.012
        let right = simd_normalize(simd_cross(f.along, f.out))   // the viewer's right, seen from the front
        let phi = LanderLayout.plaqueWidth / 2 / R
        let hh = LanderLayout.plaqueHeight / 2
        let nu = 24, nv = 6
        var g = MeshGeometry()
        for j in 0...nv {
            let t = Float(j) / Float(nv)
            for i in 0...nu {
                let s = Float(i) / Float(nu)
                let a = -phi + 2 * phi * s
                let radial = f.out * cos(a) + right * sin(a)
                let p = axisP + radial * R + f.along * (hh - 2 * hh * t)
                let tangent = -f.out * sin(a) + right * cos(a)
                g.vertices.append(Vertex(position: p, normal: radial, tangent: SIMD4(tangent, -1),
                                         uv0: LanderTextures.Atlas.uv(LanderTextures.Atlas.plaque, s, t)))
            }
        }
        for j in 0..<UInt32(nv) {
            for i in 0..<UInt32(nu) {
                let a = j * UInt32(nu + 1) + i, b = a + 1, c = a + UInt32(nu + 1), d = c + 1
                g.indices += [a, c, d, a, d, b]
            }
        }
        fixWinding(&g)
        kit.add(g, kit.m.labels)
        // Edge (1.6 mm) and a backing so the plate has thickness.
        var edge: [SIMD3<Float>] = []
        for i in 0...nu {
            let a = -phi + 2 * phi * Float(i) / Float(nu)
            edge.append(axisP + (f.out * cos(a) + right * sin(a)) * (R - 0.0008) + f.along * hh)
        }
        kit.add(Soft.tube(edge, radius: 0.0009, sides: 4, caps: false), kit.m.aluminium)
        kit.add(Soft.tube(edge.map { $0 - f.along * (2 * hh) }, radius: 0.0009, sides: 4, caps: false), kit.m.aluminium)
        // Four straps: thin stainless bands from the plaque's corners round the strut.
        for (tv, sideSign) in [(hh - 0.02, Float(-1)), (hh - 0.02, 1), (-hh + 0.02, -1), (-hh + 0.02, 1)] {
            var pts: [SIMD3<Float>] = []
            for k in 0...8 {
                let a = sideSign * (phi - 0.15 + Float(k) / 8 * 1.1)
                pts.append(axisP + (f.out * cos(a) + right * sin(a)) * (R + 0.0015) + f.along * tv)
            }
            for k in 0..<(pts.count - 1) {
                kit.box(centre: (pts[k] + pts[k + 1]) / 2,
                        axes: (simd_normalize(pts[k + 1] - pts[k]), f.along, simd_normalize(simd_cross(simd_normalize(pts[k + 1] - pts[k]), f.along))),
                        size: SIMD3(simd_distance(pts[k], pts[k + 1]) + 0.001, 0.016, 0.0015), kit.m.aluminium)
            }
        }
    }

    /// Makes every triangle face along its vertex normals.
    static func fixWinding(_ g: inout MeshGeometry) {
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let a = g.vertices[Int(g.indices[t])], b = g.vertices[Int(g.indices[t + 1])], c = g.vertices[Int(g.indices[t + 2])]
            let n = simd_cross(b.position - a.position, c.position - a.position)
            if simd_dot(n, a.normal + b.normal + c.normal) < 0 { g.indices.swapAt(t + 1, t + 2) }
        }
    }

    // MARK: Porch

    /// The porch over the forward outrigger: corrugated aluminium deck, edge channels, the
    /// handrails, supports, and the small item left on it.
    static func porch(_ kit: inout LanderKit) {
        let x0 = LanderLayout.beamEnd + 0.02, x1 = x0 + LanderLayout.porchDepth
        let hw = LanderLayout.porchWidth / 2
        let y = LanderLayout.porchHeight
        let I = (SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 1, 0), SIMD3<Float>(0, 0, 1))
        kit.add(Shapes.box(SIMD3(x0, y - 0.02, -hw), SIMD3(x1, y - 0.006, hw)), kit.m.aluminium)
        // Corrugations across the porch.
        var x = x0 + 0.03
        while x < x1 - 0.02 {
            kit.add(Shapes.box(SIMD3(x - 0.007, y - 0.006, -hw + 0.03), SIMD3(x + 0.007, y + 0.004, hw - 0.03)), kit.m.aluminium)
            x += 0.038
        }
        // Edge channels and the front lip.
        for z in [-hw, hw] {
            kit.box(centre: SIMD3((x0 + x1) / 2, y - 0.02, z), axes: I, size: SIMD3(x1 - x0, 0.06, 0.03), kit.m.aluminium, chamfer: 0.003)
        }
        kit.box(centre: SIMD3(x1, y - 0.015, 0), axes: I, size: SIMD3(0.03, 0.05, 2 * hw + 0.03), kit.m.aluminium, chamfer: 0.003)
        // Supports to the outrigger and the face.
        let top = LanderLayout.strutTop(.forward)
        for z in [-hw + 0.04, hw - 0.04] {
            kit.rod(SIMD3(x1 - 0.04, y - 0.045, z), top + SIMD3(0.05, 0.05, z * 0.25), radius: 0.016, kit.m.aluminium)
            kit.rod(SIMD3(x0 + 0.35, y - 0.045, z), SIMD3(x0 + 0.02, y - 0.42, z * 0.8), radius: 0.016, kit.m.aluminium)
        }
        // Handrails: a loop on each side.
        for z in [-hw - 0.02, hw + 0.02] {
            let path = [SIMD3(x0 + 0.75, y + 0.01, z), SIMD3(x0 + 0.68, y + 0.52, z), SIMD3(x0 + 0.2, y + 0.56, z * 1.05),
                        SIMD3(x0 + 0.06, y + 0.01, z)]
            kit.tube(path, radius: 0.0135, kit.m.aluminium, sides: 10, bend: 0.12)
        }
        // A small part of a storage container left on the porch.
        let c = SIMD3(x0 + 0.5, y + 0.045, -0.2)
        let yaw = simd_quatf(angle: 0.6, axis: SIMD3(0, 1, 0))
        kit.box(centre: c, axes: (yaw.act(SIMD3(1, 0, 0)), SIMD3(0, 1, 0), yaw.act(SIMD3(0, 0, 1))), size: SIMD3(0.17, 0.08, 0.11),
                kit.m.cloth, chamfer: 0.012)
    }
}
