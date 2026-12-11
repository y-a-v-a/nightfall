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
    /// it bears on to a rounded, rolled rim, wrapped in dark grey foil; over it a cover of
    /// crinkled gold film that dips just inside the rim (the dish) and rises as a low cone to the
    /// white ball-joint socket in the middle. Pressed `LanderLayout.padPenetration` into the soil,
    /// so the soil line runs round the bowl's curve, not under a wall. (A flat top on a steep side
    /// 17 cm high read as a drum standing on the ground.)
    static func footpad(_ kit: inout LanderKit, _ fit: LanderLayout.LegFit) {
        let m = padFrame(fit)
        let R = LanderLayout.padDiameter / 2
        // Outer profile (r, y), from the bottom round the bowl, over the rolled lip and down its inside.
        let profile: [SIMD2<Float>] = [SIMD2(0.16, 0), SIMD2(0.26, 0.006), SIMD2(0.34, 0.02), SIMD2(0.395, 0.038),
                                       SIMD2(0.435, 0.058), SIMD2(0.458, 0.078), SIMD2(R - 0.002, 0.095), SIMD2(R + 0.001, 0.104),
                                       SIMD2(R - 0.003, 0.111), SIMD2(R - 0.01, 0.113), SIMD2(R - 0.016, 0.108)]
        var arc: [Float] = [0]
        for i in 1..<profile.count { arc.append(arc[i - 1] + simd_distance(profile[i], profile[i - 1])) }
        let total = arc.last!
        func along(_ v: Float) -> (SIMD2<Float>, SIMD2<Float>) {
            var i = 0
            while i < profile.count - 2 && arc[i + 1] < v { i += 1 }
            let t = (v - arc[i]) / (arc[i + 1] - arc[i])
            let p = profile[i] + (profile[i + 1] - profile[i]) * min(max(t, 0), 1)
            let d = simd_normalize(profile[i + 1] - profile[i])
            return (p, SIMD2(d.y, -d.x))   // outward normal of the profile
        }
        let circ = 2 * .pi * R
        let rimBase: Blanket.Base = { u, v in
            let th = u / circ * 2 * .pi
            let (p, n) = along(v)
            let local = SIMD3(p.x * cos(th), p.y, p.x * sin(th))
            let ln = SIMD3(n.x * cos(th), n.y, n.x * sin(th))
            return (m.transformPoint(local), simd_normalize(m.upperLeft3x3 * ln))
        }
        var s = Blanket.Style.foil
        s.billow = 0.006
        s.cell = 0.016
        s.density = 120
        s.slope = 0.1...0.3
        s.lumps = 0.003
        // Soil pressed against the bowl and splashed up it: greyer near and just above the soil line.
        let bottomY = fit.padBottom.y
        let soilLine = LanderLayout.padPenetration
        let soil: (SIMD3<Float>) -> SIMD3<Float> = { p in
            let k = CrinkleField.smooth((p.y - bottomY - soilLine + 0.01) / 0.06)
            return SIMD3(repeating: 0.5 + 0.5 * k)
        }
        kit.sheet(.darkSilver, size: SIMD2(circ, total), style: s, pinned: [.v0], wrapU: true, base: rimBase, tintAt: soil)
        // Bottom (buried).
        var bottom = Shapes.lathe([SIMD2(0.17, 0.001), SIMD2(0, 0.001)], segments: 24)
        bottom = bottom.transformed(by: m)
        kit.add(bottom, kit.m.darkMetal)

        // The gold cover from under the lip to the socket, in two rings of film, the inner one
        // lapping over the outer. (One sheet, its u measured round the rim, squeezed the crinkle
        // fivefold round the socket into radial streaks: a cymbal rather than film.)
        let rOut = R - 0.012, rIn: Float = 0.1
        let socketY: Float = 0.18
        // The cover's height at radius r: just under the lip at its edge, dipping 1.5 cm into the
        // dish inside the rim, then a low cone up to the socket.
        func coverY(_ r: Float) -> Float {
            let dip: Float = 0.395
            if r >= dip { return 0.09 + 0.012 * CrinkleField.smooth((r - dip) / (rOut - dip)) }
            return 0.09 + (socketY - 0.09) * pow((dip - r) / (dip - rIn), 1.15)
        }
        var ps = Blanket.Style.glossy
        ps.billow = 0.008
        ps.slope = 0.08...0.26
        ps.lumps = 0.004
        ps.cell = 0.02
        ps.width = 0.025...0.07
        ps.density = 160
        ps.pin = 0.04
        let tint = kit.tint(.gold)
        for (r0, r1, lift) in [(rOut, Float(0.27), Float(0)), (Float(0.29), rIn, Float(0.006))] {
            let ringCirc = 2 * .pi * r0
            let topBase: Blanket.Base = { u, v in
                let th = u / ringCirc * 2 * .pi
                let r = r0 - v
                let y = coverY(r) + lift
                let dydr = (coverY(r + 0.005) - coverY(r - 0.005)) / 0.01
                let local = SIMD3(r * cos(th), y, r * sin(th))
                let ln = simd_normalize(SIMD3(-dydr * cos(th), 1, -dydr * sin(th)))
                return (m.transformPoint(local), simd_normalize(m.upperLeft3x3 * ln))
            }
            kit.sheet(.gold, size: SIMD2(ringCirc, r0 - r1), style: ps, pinned: [.v0, .v1], wrapU: true, base: topBase,
                      tint: tint * kit.rng.range(0.94, 1.0))
        }

        // Socket and ball joint.
        let joint = LanderLayout.ballJointHeight
        let socket = Shapes.lathe([SIMD2(0, socketY), SIMD2(0.105, socketY), SIMD2(0.105, socketY + 0.015), SIMD2(0.085, socketY + 0.03),
                                   SIMD2(0.08, joint - 0.02), SIMD2(0.06, joint)],
                                  segments: 28)
        kit.add(socket.transformed(by: m), kit.m.aluminium)
        let ball = MeshBuilder.sphere(radius: 0.06, segments: 20, rings: 10, center: SIMD3(0, joint, 0))
        kit.add(ball.transformed(by: m), kit.m.darkMetal)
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
                var s = Blanket.Style.taut
                s.cell = 0.012
                kit.wrap(bc, from: a + d * (t - 0.022), to: a + d * (t + 0.022), radius: radius + 0.009, style: s, bulge: 0.002)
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
                if i > 0 {
                    var s = Blanket.Style.taut
                    s.cell = 0.012
                    kit.wrap(.gold, from: p0 - d * 0.02, to: p0 + d * 0.02, radius: 0.04, style: s, bulge: 0.002)
                }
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
        // Wrapped rod: grey foil, gold tape bands every few decimetres.
        kit.add(Shapes.tinted(Soft.tube(pts, radius: r, sides: 10), SIMD3(repeating: 0.45)), kit.m.silver)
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
