import DemoKit
import Foundation
import Nightfall
import simd

/// The top deck after lift-off (reference 4.7, 7): the ascent engine blasted
/// the blankets; seen from orbit the deck is "highly reflective". Bright
/// silver and gold foil, scorched dark brown round the blast deflector over
/// the engine compartment, torn and lifted blanket edges, one bay stripped to
/// the aluminium skin with a tank dome showing, the four interstage fittings
/// with their severed bolts and the cut umbilical stubs.
enum LanderDeck {
    static var y: Float { LanderLayout.upperDeck }

    static func build(_ kit: inout LanderKit) {
        let a = LanderLayout.halfAxialFace, b = LanderLayout.beamEnd
        let seed = UInt32(truncatingIfNeeded: kit.rng.next())
        // Scorch: darkest over the engine compartment, streaks thrown outward.
        let scorch: (SIMD3<Float>) -> SIMD3<Float> = { p in
            let r = simd_length(SIMD2(p.x, p.z))
            let ang = atan2(p.z, p.x)
            let streak = Noise.fbm(ang * 3.2, r * 0.8, octaves: 3, seed: seed)
            let blot = Noise.fbm(p.x * 2.5, p.z * 2.5, octaves: 4, seed: seed &+ 1)
            var k = CrinkleField.smooth((r - 0.35 - 0.5 * streak) / 1.1)
            k = min(1, max(0, k + 0.35 * blot))
            return LanderMaterials.Tint.scorched + (SIMD3(1, 1, 1) - LanderMaterials.Tint.scorched) * k
        }
        // Centre: the blast deflector under scorched H-film.
        let centre: [SIMD3<Float>] = [SIMD3(-a, y, -a), SIMD3(a, y, -a), SIMD3(-a, y, a), SIMD3(a, y, a)]
        var s = Blanket.Style.foil
        s.billow = 0.015
        s.slope = 0.1...0.3
        kit.sheet(.amber, size: SIMD2(2 * a, 2 * a), style: s, base: deckPatch(centre[0], centre[1], centre[2], centre[3], size: SIMD2(2 * a, 2 * a)),
                  tint: kit.tint(.amber) * 0.7, tintAt: scorch)

        // Arms (the four tank bays).
        for arm in 0..<4 {
            let rot = rotation(arm)
            let p00 = rot * SIMD3(a, y, -a), p10 = rot * SIMD3(b, y, -a)
            let p01 = rot * SIMD3(a, y, a), p11 = rot * SIMD3(b, y, a)
            let size = SIMD2(b - a, 2 * a)
            let dome: (Float, Float) -> Float = { u, v in
                let d = simd_length(SIMD2(u - size.x * 0.5, v - size.y * 0.5))
                return d < 0.6 ? 0.05 * (1 - d * d / 0.36) : 0
            }
            if arm == 2 {
                strippedBay(&kit, rot: rot, scorch: scorch)
                continue
            }
            let c: Cover = arm % 2 == 0 ? .silver : .gold
            var st = Blanket.Style.foil
            st.billow = 0.02
            // The outer edge is free: torn and lifted.
            let seedArm = UInt32(truncatingIfNeeded: kit.rng.next())
            let lift: (Float, Float) -> Float = { u, v in
                var e = dome(u, v)
                let fromOuter = size.x - u
                if fromOuter < 0.25 {
                    let k = 1 - fromOuter / 0.25
                    e += 0.07 * k * k * max(0, Noise.fbm(v * 2.5, 0.3, octaves: 2, seed: seedArm) + 0.3)
                }
                return e
            }
            kit.sheet(c, size: size, style: st, pinned: [.u0, .v0, .v1], base: deckPatch(p00, p10, p01, p11, size: size),
                      extra: lift, tintAt: scorch)
        }

        // The four quad corners: triangles between the arms.
        for q in 0..<4 {
            let rot = rotation(q)
            let p0 = rot * SIMD3(a, y, a), p1 = rot * SIMD3(b, y, a), p2 = rot * SIMD3(a, y, b)
            let size = SIMD2(b - a, b - a)
            let c: Cover = q == 1 ? .gold : (q == 3 ? .black : .silver)
            var st: Blanket.Style = c == .black ? .black : .foil
            st.billow = 0.015
            kit.sheet(c, size: size, style: st, base: deckPatch(p0, p1, p2, p2, size: size), tintAt: c == .black ? nil : scorch)
        }

        // Blanket flaps torn up by the blast, standing at odd angles.
        for _ in 0..<7 {
            let ang = kit.rng.range(0, 2 * .pi)
            let r = kit.rng.range(0.8, 1.85)
            let p = SIMD3(cos(ang) * r, y + 0.01, sin(ang) * r)
            let out = SIMD3(cos(ang), 0, sin(ang))
            let side = simd_cross(SIMD3(0, 1, 0), out)
            let w = kit.rng.range(0.12, 0.3), l = kit.rng.range(0.12, 0.28)
            let lift = kit.rng.range(0.4, 1.2)
            let up = simd_normalize(out * cos(lift) + SIMD3(0, sin(lift), 0))
            let c: Cover = kit.rng.chance(0.5) ? .silver : (kit.rng.chance(0.5) ? .gold : .amber)
            var st = Blanket.Style.foil
            st.billow = 0.01
            st.cell = 0.02
            let t = kit.tint(c) * scorch(p)
            kit.skin(c, p - side * (w / 2), p + side * (w / 2), p - side * (w / 2) + up * l, p + side * (w / 2) + up * l * 1.1,
                     inside: p - simd_cross(side, up), style: st, pinned: [.v0], tint: t)
        }

        fittings(&kit)
        umbilicals(&kit)

        // A little dust on the deck.
        for _ in 0..<5 {
            let c = SIMD3(kit.rng.range(-1.6, 1.6), y + 0.03, kit.rng.range(-1.6, 1.6))
            guard simd_length(SIMD2(c.x, c.z)) < 1.7 else { continue }
            kit.dustPatch(centre: c, u: SIMD3(1, 0, 0), v: SIMD3(0, 0, -1), half: SIMD2(0.3, 0.3), lift: 0.03)
        }
    }

    /// Rotation by `k` quarter turns about +Y (from +X towards −Z... i.e. arm order +X, −Z, −X, +Z).
    static func rotation(_ k: Int) -> simd_float3x3 {
        let a = Float(k) * .pi / 2
        return simd_float3x3(simd_quatf(angle: a, axis: SIMD3(0, 1, 0)))
    }

    static func matrix4(_ r: simd_float3x3) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(0, 0, 0, 1)))
    }

    /// Bilinear deck patch (normal up).
    static func deckPatch(_ p00: SIMD3<Float>, _ p10: SIMD3<Float>, _ p01: SIMD3<Float>, _ p11: SIMD3<Float>,
                          size: SIMD2<Float>) -> Blanket.Base {
        { a, b in
            let s = a / size.x, t = b / size.y
            return ((p00 * (1 - s) + p10 * s) * (1 - t) + (p01 * (1 - s) + p11 * s) * t, SIMD3(0, 1, 0))
        }
    }

    /// One tank bay with its blanket blown away: aluminium skin, the top of the tank dome through
    /// the access opening, the torn remains of the blanket curled back along the edges.
    static func strippedBay(_ kit: inout LanderKit, rot: simd_float3x3, scorch: @escaping (SIMD3<Float>) -> SIMD3<Float>) {
        let a = LanderLayout.halfAxialFace, b = LanderLayout.beamEnd
        let cx = (a + b) / 2
        // Skin plate with rivet-line ribs.
        var plate = Shapes.box(SIMD3(a, y - 0.02, -a), SIMD3(b, y - 0.004, a))
        plate = plate.transformed(by: matrix4(rot))
        kit.add(plate, kit.m.aluminium)
        for k in 0..<5 {
            let z = -a + 0.05 + Float(k) * (2 * a - 0.1) / 4
            kit.add(Shapes.box(SIMD3(a + 0.02, y - 0.004, z - 0.012), SIMD3(b - 0.02, y + 0.006, z + 0.012))
                .transformed(by: matrix4(rot)), kit.m.aluminium)
        }
        // The tank dome through a round opening.
        let domeC = rot * SIMD3(cx, y - 0.16, 0)
        var dome: [SIMD2<Float>] = []
        for i in 0...10 {
            let t = Float(i) / 10 * 0.5
            dome.append(SIMD2(0.42 * sin(t), 0.42 * cos(t) - 0.42 + 0.2))
        }
        dome = dome.reversed()
        kit.add(Shapes.lathe(dome, segments: 48, center: domeC), kit.m.silver)
        let ring = Shapes.lathe([SIMD2(0.22, y - 0.004), SIMD2(0.24, y + 0.012), SIMD2(0.27, y + 0.012), SIMD2(0.28, y - 0.004)],
                                segments: 48, center: SIMD3(domeC.x, 0, domeC.z))
        kit.add(ring, kit.m.darkMetal)
        // Torn blanket remains along the inner and side edges, curled up.
        for (p0, p1, inward) in [(SIMD3(a, y, -a), SIMD3(a, y, a), SIMD3<Float>(1, 0, 0)),
                                 (SIMD3(a, y, a), SIMD3(b, y, a), SIMD3<Float>(0, 0, -1)),
                                 (SIMD3(a, y, -a), SIMD3(b, y, -a), SIMD3<Float>(0, 0, 1))] {
            let q0 = rot * p0, q1 = rot * p1, inw = rot * inward
            let reach = kit.rng.range(0.12, 0.22)
            let up = simd_normalize(inw * 0.6 + SIMD3(0, 0.8, 0))
            var st = Blanket.Style.foil
            st.cell = 0.02
            st.billow = 0.01
            let c: Cover = kit.rng.chance(0.5) ? .gold : .silver
            kit.skin(c, q0 + SIMD3(0, 0.005, 0), q1 + SIMD3(0, 0.005, 0), q0 + up * reach, q1 + up * reach * 0.8,
                     inside: (q0 + q1) / 2 - inw, style: st, pinned: [.v0], tint: kit.tint(c) * scorch((q0 + q1) / 2))
        }
    }

    /// The four interstage fittings on the beams, each with its severed explosive bolt.
    static func fittings(_ kit: inout LanderKit) {
        let a = LanderLayout.halfAxialFace
        for (x, z) in [(Float(1.22), a), (1.22, -a), (-1.22, a), (-1.22, -a)] {
            let c = SIMD3(x, y + 0.03, z)
            kit.box(centre: c, axes: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), size: SIMD3(0.2, 0.06, 0.13), kit.m.darkMetal,
                    chamfer: 0.008)
            kit.box(centre: c + SIMD3(0, 0.08, 0), axes: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), size: SIMD3(0.09, 0.11, 0.05),
                    kit.m.aluminium, chamfer: 0.006)
            kit.rod(c + SIMD3(0, 0.12, -0.04), c + SIMD3(0, 0.12, 0.04), radius: 0.018, kit.m.darkMetal, sides: 12)
            kit.rod(c + SIMD3(0, 0.12, 0), c + SIMD3(0, 0.19, 0), radius: 0.011, kit.m.aluminium, sides: 10)
        }
    }

    /// Cut umbilical stubs: cable bundles severed by the guillotine at staging.
    static func umbilicals(_ kit: inout LanderKit) {
        for (k, c) in [SIMD3<Float>(0.95, y, 0.25), SIMD3<Float>(0.95, y, -0.3)].enumerated() {
            kit.box(centre: c + SIMD3(0, 0.03, 0), axes: (SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)), size: SIMD3(0.14, 0.06, 0.1),
                    kit.m.darkMetal, chamfer: 0.01)
            for j in 0..<3 {
                let o = SIMD3<Float>(Float(j - 1) * 0.035, 0.06, Float(k) * 0.01)
                let end = c + o + SIMD3(kit.rng.range(-0.04, 0.04), kit.rng.range(0.1, 0.16), kit.rng.range(-0.03, 0.03))
                kit.tube([c + o, c + o + SIMD3(0, 0.05, 0), end], radius: 0.013, kit.m.black, sides: 8, bend: 0.03)
                kit.rod(end, end + simd_normalize(end - c - o) * 0.004, radius: 0.012, kit.m.gold, sides: 8)
            }
        }
    }
}
