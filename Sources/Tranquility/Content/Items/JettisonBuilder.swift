import DemoKit
import Foundation
import Nightfall
import simd

/// What the crew threw out of the hatch after the moonwalk and left round the ladder and
/// the MESA (reference 5.6–5.8): two PLSS backpacks with their hoses, straps, OPS mounting
/// and remote control units, two pairs of overshoes, LiOH canisters and their container,
/// trash and jettison bags, the Lunar Equipment Conveyor, the cameras, the close-up camera,
/// the tools, the memorial packet, the contingency sampler handle and the Kapton tape cover.
///
/// Soft goods are white beta cloth gone dusty grey-tan; they are rounded, creased and
/// seamed, and rest on the soil (lowest point bedded 1–2 cm). Armrests are not modelled:
/// the reference finds them neither in the NASA catalogue nor in the post-EVA transcript.
enum JettisonBuilder {
    typealias M = ItemMaterials
    typealias L = ItemLayout

    static func build(into cluster: inout ItemCluster, _ m: ItemMaterials, terrain: LunarTerrain, rng: ContentRNG) {
        var r = rng
        for (k, name) in ["plss.1", "plss.2"].enumerated() {
            plss(into: &cluster, name: name, onBack: k == 0, m, terrain: terrain, rng: &r)
        }
        for name in ["overshoe.1a", "overshoe.1b", "overshoe.2a", "overshoe.2b"] {
            let it = L.item(name)
            // Poses: upright, on its side, sole up.
            let pose: Int = name.hasSuffix("1a") ? 0 : name.hasSuffix("1b") ? 1 : name.hasSuffix("2a") ? 2 : 1
            let local = overshoe(m, rng: &r)
            var t = IG.groundFrame(terrain, it.position, heading: it.heading, align: 1, footprint: 0.15)
            if pose == 1 { t = t * IG.translation(SIMD3(0, 0.07, 0)) * IG.rotation(IG.deg(r.range(80, 100)), SIMD3(1, 0, 0)) }
            if pose == 2 { t = t * IG.translation(SIMD3(0, 0.1, 0)) * IG.rotation(.pi, SIMD3(1, 0, 0)) }
            cluster.add(name, IG.settle(local, t, sink: 0.012, terrain))
        }
        for name in ["lioh.1", "lioh.2"] {
            let it = L.item(name)
            let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.15) * IG.rotation(.pi / 2, SIMD3(1, 0, 0))
            cluster.add(name, IG.settle(liohCanister(m), t, sink: 0.012, terrain))
        }
        do {
            let it = L.item("lioh.container")
            let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.22)
            cluster.add(it.name, IG.settle(bag(size: SIMD3(0.46, 0.24, 0.26), flap: true, handles: true, lumps: 0.008, m, rng: &r), t, sink: 0.015, terrain))
        }
        for (name, size) in [("bag.trash.1", SIMD3<Float>(0.5, 0.26, 0.36)), ("bag.trash.2", SIMD3<Float>(0.42, 0.2, 0.3)),
                             ("bag.jettison", SIMD3<Float>(0.44, 0.22, 0.32))] {
            let it = L.item(name)
            let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.2)
            cluster.add(name, IG.settle(bag(size: size, flap: name == "bag.jettison", handles: name != "bag.trash.2", lumps: 0.02, m, rng: &r),
                                        t, sink: 0.018, terrain))
        }
        for name in ["bag.jettison.trash.1", "bag.jettison.trash.2"] {
            let it = L.item(name)
            let pad = MeshBatch.single(padding(size: it.radius * 1.6, rng: &r), m.fabric)
            cluster.add(name, IG.settle(pad, IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.1), sink: 0.006, terrain))
        }
        cluster.add("lec", lec(m, terrain: terrain, rng: &r))
        placeRigid(&cluster, "camera.hasselblad.iva", hasselblad(data: false, m), roll: 90, terrain: terrain)
        placeRigid(&cluster, "camera.hasselblad.data", hasselblad(data: true, m), roll: -90, terrain: terrain)
        placeRigid(&cluster, "camera.alscc", shifted(alscc(m), -0.11), roll: 90, terrain: terrain)
        placeRigid(&cluster, "memorial", memorialPacket(m, rng: &r), roll: 0, terrain: terrain, sink: 0.008)
        cluster.add("sampler.handle", samplerHandle(m, terrain: terrain))
        placeRigid(&cluster, "tool.scoop", scoop(m), roll: 0, terrain: terrain)
        placeRigid(&cluster, "tool.extension", extensionHandle(m), roll: 0, terrain: terrain)
        placeRigid(&cluster, "tool.tongs", shifted(tongs(m), 0.06), roll: 90, terrain: terrain)
        placeRigid(&cluster, "tool.gnomon", gnomon(m), roll: 90, terrain: terrain)
        placeRigid(&cluster, "tool.hammer", hammer(m), roll: 90, terrain: terrain)
        cluster.add("kapton.cover", kaptonCover(m, terrain: terrain, rng: &r))
    }

    /// Moves a local batch along its +X (to centre long objects on their footprint).
    static func shifted(_ b: MeshBatch, _ dx: Float) -> MeshBatch {
        var out = MeshBatch()
        out.add(b, transform: IG.translation(SIMD3(dx, 0, 0)))
        return out
    }

    /// A rigid object (local +X along its heading) lying on the soil, rolled `roll` degrees
    /// about its long axis, tilted to the slope.
    static func placeRigid(_ cluster: inout ItemCluster, _ name: String, _ local: MeshBatch, roll: Float, terrain: LunarTerrain, sink: Float = 0.01) {
        let it = L.item(name)
        let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: it.radius * 0.6) * IG.rotation(IG.deg(roll), SIMD3(1, 0, 0))
        cluster.add(name, IG.settle(local, t, sink: sink, terrain))
    }

    // MARK: Soft-goods helpers

    /// A beta-cloth cover: rounded box with bulging faces, stuffing lumps, creases, piping
    /// along the seams round both large faces. Local lo…hi; vertex colour = dust tone.
    static func clothBox(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, radius: Float, bulge: SIMD3<Float>, creases: Int, crease: Float,
                         lumps: Float, tone: SIMD3<Float>, rng: inout ContentRNG) -> MeshGeometry {
        var g = Soft.box(lo, hi, radius: radius, bulge: bulge, arc: 3, middle: 10)
        IG.lumpy(&g, seed: UInt32(truncatingIfNeeded: rng.next()), amount: lumps, scale: 9)
        IG.wrinkle(&g, rng: &rng, count: creases, amount: crease, width: 0.012, centre: (lo + hi) / 2, extent: (hi - lo) / 2)
        g = IG.scaleUV(g, ItemTextures.fabricUVScale)
        // Dust: darker towards the bottom where it sits in the soil, a little blotchy.
        let c = (lo + hi) / 2
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let n = Noise.perlin(p.x * 7 + 3, p.z * 7 + p.y * 5, seed: 77)
            let k: Float = 1 + 0.1 * n - 0.08 * max(0, (c.y - p.y) / max(hi.y - lo.y, 0.01))
            g.vertices[i].color = ColorMath.packRGBA8(SIMD4(tone * k, 1))
        }
        return g
    }

    /// Piping round a rectangle in the plane `y` of a box from lo to hi (a seam).
    static func seam(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, y: Float, inset: Float, radius: Float = 0.004, corner: Float) -> MeshGeometry {
        let pts = [SIMD3(lo.x + inset, y, lo.z + inset), SIMD3(hi.x - inset, y, lo.z + inset),
                   SIMD3(hi.x - inset, y, hi.z - inset), SIMD3(lo.x + inset, y, hi.z - inset)]
        return Soft.loop(pts, radius: radius, bend: corner, sides: 5)
    }

    // MARK: PLSS

    /// A Portable Life Support System in its beta-cloth cover: 0.46 wide × 0.66 tall × 0.25
    /// deep, the OPS mounting bracket on top, the umbilical connectors on the side, harness
    /// straps hanging free, hoses and the remote control unit trailing on the soil.
    static func plss(into cluster: inout ItemCluster, name: String, onBack: Bool, _ m: ItemMaterials, terrain: LunarTerrain, rng: inout ContentRNG) {
        let it = L.item(name)
        // Pack frame: x across (0.46), y along its height (0.66), z through (0.25, back plate at z = 0).
        let w: Float = 0.46, h: Float = 0.66, d: Float = 0.25
        var b = MeshBatch()
        let lo = SIMD3<Float>(-w / 2, 0, 0), hi = SIMD3<Float>(w / 2, h, d)
        b.add(clothBox(lo, hi, radius: 0.05, bulge: SIMD3(0.006, 0.004, 0.014), creases: 16, crease: 0.006, lumps: 0.003,
                       tone: M.dustyWhite, rng: &rng), m.fabric)
        // Seams: round the outer face and the back face, and down the middle of the outer face.
        for z in [Float(0.012), d - 0.004] {
            b.add(seam(SIMD3(-w / 2, 0, 0), SIMD3(w / 2, 0, h), y: 0, inset: 0.02, corner: 0.05)
                  .transformed(by: IG.translation(SIMD3(0, 0, z)) * IG.rotation(-.pi / 2, SIMD3(1, 0, 0))), m.webbing)
        }
        b.add(Soft.tube([SIMD3(0, 0.05, d + 0.008), SIMD3(0.004, h * 0.5, d + 0.012), SIMD3(0, h - 0.05, d + 0.008)], radius: 0.0035, sides: 5), m.webbing)
        // Velcro patches and a pocket flap on the outer face (slightly darker, raised).
        for (cx, cy, sx, sy) in [(Float(-0.12), Float(0.52), Float(0.1), Float(0.05)), (0.12, 0.52, 0.1, 0.05), (0, 0.18, 0.26, 0.12)] {
            var p = Soft.box(SIMD3(cx - sx / 2, cy - sy / 2, d + 0.004), SIMD3(cx + sx / 2, cy + sy / 2, d + 0.016), radius: 0.004, arc: 2)
            p = IG.scaleUV(p, ItemTextures.fabricUVScale)
            b.add(IG.tint(p, M.dustyWhiteDeep), m.fabric)
        }
        // OPS mounting on the top: an aluminium plate with two latch receptacles and a guide rail.
        b.add(Shapes.chamferedBox(size: SIMD3(0.38, 0.014, 0.2), chamfer: 0.003, center: SIMD3(0, h + 0.004, d / 2)), m.aluminium)
        for sx: Float in [-1, 1] {
            b.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.04, 0.05), chamfer: 0.005, center: SIMD3(sx * 0.14, h + 0.03, d / 2 + 0.03)), m.aluminium)
            b.add(Shapes.cylinder(from: SIMD3(sx * 0.14, h + 0.05, d / 2 + 0.03), to: SIMD3(sx * 0.14, h + 0.065, d / 2 + 0.03), radius: 0.012, segments: 10), m.black)
        }
        b.add(Shapes.box(SIMD3(-0.17, h + 0.011, d / 2 - 0.07), SIMD3(0.17, h + 0.022, d / 2 - 0.055)), m.aluminium)
        // Antenna stub (the VHF ribbon antenna was on the OPS; its base stays): a short post.
        b.add(Shapes.cylinder(from: SIMD3(0.17, h, d * 0.25), to: SIMD3(0.17, h + 0.05, d * 0.25), radius: 0.007, segments: 8), m.black)
        // Umbilical connector block on the right side, low.
        let cb = SIMD3<Float>(w / 2 + 0.01, 0.16, d * 0.45)
        b.add(Shapes.chamferedBox(size: SIMD3(0.03, 0.12, 0.09), chamfer: 0.006, center: cb), m.aluminium)
        // Shoulder-harness attach fittings at the top corners of the back face.
        for sx: Float in [-1, 1] {
            b.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.03, 0.02), chamfer: 0.004, center: SIMD3(sx * 0.16, h - 0.06, -0.006)), m.aluminium)
        }
        // Lie it down: on its back (outer face up) or on its side, base towards the heading.
        var t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.3)
        if onBack {
            t = t * IG.rotation(-.pi / 2, SIMD3(0, 0, 1)) * IG.rotation(.pi / 2, SIMD3(0, 1, 0)) * IG.rotation(IG.deg(-8), SIMD3(1, 0, 0))
        } else {
            t = t * IG.rotation(-.pi / 2, SIMD3(0, 0, 1)) * IG.rotation(IG.deg(-80), SIMD3(0, 1, 0))
        }
        t = t * IG.translation(SIMD3(0, -h / 2, -d / 2))
        let final = IG.settleTransform(b, t, sink: 0.018, terrain)
        var world = MeshBatch()
        world.add(b, transform: final)

        // Hoses: oxygen supply and return from the connector block, falling to the soil and
        // curling away, each with its coloured connector (blue in, red out, sun-faded).
        let hoseOrigins = [SIMD3<Float>(w / 2 + 0.025, 0.13, d * 0.42), SIMD3<Float>(w / 2 + 0.025, 0.19, d * 0.5)]
        let colours = [SIMD3<Float>(0.10, 0.13, 0.24), SIMD3<Float>(0.30, 0.09, 0.07)]
        for (k, o) in hoseOrigins.enumerated() {
            let a = final.transformPoint(o)
            let outDir = simd_normalize(final.transformDirection(SIMD3(1, -0.4, 0.1 * Float(k))))
            let hoseR: Float = 0.013
            let start2 = SIMD2(a.x, a.z) + SIMD2(outDir.x, outDir.z) * 0.14
            let headingOut = atan2(outDir.x, -outDir.z) * 180 / .pi + Float(k) * 25 - 10
            let plan = IG.wander(from: start2, heading: headingOut, length: rng.range(0.2, 0.32), step: 0.025, bend: 6, seed: UInt32(truncatingIfNeeded: rng.next()))
            let ground = IG.onGround(plan, lift: hoseR - 0.004, terrain)
            let drop = TVBuilder.hang(from: a, startDir: outDir, to: ground[0], endDir: simd_normalize(ground[1] - ground[0]), terrain: terrain, steps: 10)
            let path = Array(drop.dropLast()) + ground
            world.add(IG.tint(Soft.tube(path, radius: hoseR, sides: 10), SIMD3(0.36, 0.355, 0.35)), m.paint)
            // Connector at the free end: a ringed coupling with its dust cap gone.
            let e = path[path.count - 1], e0 = path[path.count - 2]
            let dir = simd_normalize(e - e0)
            let q = simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: dir))
            let conn = Shapes.lathe([SIMD2(0, 0), SIMD2(0.018, 0), SIMD2(0.022, 0.01), SIMD2(0.022, 0.03), SIMD2(0.017, 0.035),
                                     SIMD2(0.017, 0.05), SIMD2(0.012, 0.05), SIMD2(0.012, 0.045), SIMD2(0, 0.045)], segments: 14)
            world.add(conn.transformed(by: IG.translation(e - dir * 0.01) * q), m.brightMetal)
            world.add(IG.tint(Shapes.cylinder(from: SIMD3(0, 0.012, 0), to: SIMD3(0, 0.028, 0), radius: 0.0232, segments: 14), colours[k])
                .transformed(by: IG.translation(e - dir * 0.01) * q), m.paint)
        }
        // Harness straps from the top fittings, lying on the soil.
        for sx: Float in [-1, 1] {
            let a = final.transformPoint(SIMD3(sx * 0.16, h - 0.06, -0.02))
            let away = final.transformDirection(SIMD3(sx * 0.3, 1, -0.5))
            let start2 = SIMD2(a.x, a.z) + simd_normalize(SIMD2(away.x, away.z) + 1e-4) * 0.08
            let hd = atan2(away.x, -away.z) * 180 / .pi
            let plan = IG.wander(from: start2, heading: hd, length: rng.range(0.25, 0.4), step: 0.03, bend: 4, seed: UInt32(truncatingIfNeeded: rng.next()))
            let ground = IG.onGround(plan, lift: 0.002, terrain)
            let drop = TVBuilder.hang(from: a, startDir: simd_normalize(away), to: ground[0], endDir: simd_normalize(ground[1] - ground[0]), terrain: terrain, steps: 8)
            let path = Array(drop.dropLast()) + ground
            world.add(IG.tint(IG.strap(path, width: 0.038, thickness: 0.003), M.dustyWhiteDeep), m.webbing)
            // Buckle at the end.
            let e = path[path.count - 1]
            world.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.006, 0.045), chamfer: 0.002, center: .zero)
                      .transformed(by: IG.translation(e + SIMD3(0, 0.002, 0)) * IG.basis(heading: hd)), m.aluminium)
        }
        cluster.add(name, world)

        // The remote control unit, still on its cable, lying near the pack.
        let rcuPos = L.rcuPosition(it)
        let rcuT = IG.groundFrame(terrain, rcuPos, heading: it.heading + 40, footprint: 0.1) * IG.rotation(IG.deg(onBack ? 0 : 75), SIMD3(1, 0, 0))
        let rcu = remoteControlUnit(m)
        let rcuFinal = IG.settleTransform(rcu, rcuT, sink: 0.01, terrain)
        var rcuWorld = MeshBatch()
        rcuWorld.add(rcu, transform: rcuFinal)
        // Its cable to the PLSS connector block.
        let ca = rcuFinal.transformPoint(SIMD3(-0.11, 0.03, 0))
        let cbW = final.transformPoint(cb + SIMD3(0.02, -0.04, 0))
        let mid2 = (SIMD2(ca.x, ca.z) + SIMD2(cbW.x, cbW.z)) / 2 + L.bearingVector(it.heading + 10) * 0.12
        let midW = SIMD3(mid2.x, terrain.height(x: mid2.x, z: mid2.y) + 0.004, mid2.y)
        var cablePts = TVBuilder.hang(from: cbW, startDir: simd_normalize(final.transformDirection(SIMD3(1, -0.6, 0))), to: midW,
                                      endDir: simd_normalize(midW - cbW) * SIMD3(1, 0, 1) + SIMD3(0, -0.05, 0), terrain: terrain, steps: 14)
        cablePts += TVBuilder.hang(from: midW, startDir: simd_normalize((ca - midW) * SIMD3(1, 0, 1)), to: ca,
                                   endDir: simd_normalize(ca - midW), terrain: terrain, steps: 14).dropFirst()
        rcuWorld.add(Soft.tube(cablePts, radius: 0.006, sides: 6), m.black)
        cluster.add(name + ".rcu", rcuWorld)
    }

    /// The chest-mounted remote control unit: a box with the O2 gauge, fan, pump and PTT
    /// switches, the camera bracket on its front. Local +X along its length.
    static func remoteControlUnit(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(IG.tint(Soft.box(SIMD3(-0.11, 0, -0.07), SIMD3(0.11, 0.09, 0.07), radius: 0.012, arc: 2), M.paleGrey), m.paint)
        b.add(Shapes.box(SIMD3(-0.09, 0.09, -0.055), SIMD3(0.09, 0.094, 0.055)), m.black)
        // Gauge and switches.
        b.add(Shapes.cylinder(from: SIMD3(-0.04, 0.094, 0), to: SIMD3(-0.04, 0.104, 0), radius: 0.024, segments: 16), m.brightMetal)
        b.add(Shapes.cylinder(from: SIMD3(-0.04, 0.104, 0), to: SIMD3(-0.04, 0.106, 0), radius: 0.019, segments: 16), m.lens)
        for (x, z) in [(Float(0.03), Float(-0.03)), (0.03, 0.0), (0.03, 0.03), (0.07, 0.0)] {
            b.add(Shapes.cylinder(from: SIMD3(x, 0.094, z), to: SIMD3(x, 0.11, z), radius: 0.006, segments: 8), m.aluminium)
        }
        // Camera bracket.
        b.add(Shapes.box(SIMD3(-0.03, 0.03, 0.07), SIMD3(0.03, 0.07, 0.085)), m.aluminium)
        return b
    }

    // MARK: Overshoes

    /// A lunar overshoe: white beta-cloth upper over a blue silicone sole with transverse
    /// ribs and a smooth margin. Local +X towards the toe, sole at y = 0.
    static func overshoe(_ m: ItemMaterials, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let len: Float = 0.34, hw: Float = 0.07
        // Sole outline (half-width along x): heel round, waist, ball wide, toe round.
        func halfWidth(_ x: Float) -> Float {
            let u = (x + len / 2) / len   // 0 heel … 1 toe
            let base: Float = 0.78 + 0.22 * sin(u * .pi * 0.95 + 0.1)
            let ends = sqrt(max(0, 1 - pow(abs(u * 2 - 1), 6)))
            return hw * base * ends
        }
        var outline: [SIMD2<Float>] = []
        let n = 28
        // Sampled just inside the heel and toe so no two points coincide.
        func xs(_ i: Int) -> Float { -len / 2 + 0.003 + (len - 0.006) * Float(i) / Float(n) }
        for i in 0...n { outline.append(SIMD2(xs(i), -halfWidth(xs(i)))) }
        for i in stride(from: n, through: 0, by: -1) { outline.append(SIMD2(xs(i), halfWidth(xs(i)))) }
        // Extrude the sole (profile in x, z → MeshBuilder's x, y; then lay it flat).
        let soleT: Float = 0.018
        var sole = MeshBuilder.extrude(profile: outline, depth: soleT)
        sole = sole.transformed(by: IG.translation(SIMD3(0, soleT / 2 + 0.008, 0)) * IG.rotation(.pi / 2, SIMD3(1, 0, 0)))
        let blue = SIMD3<Float>(0.11, 0.14, 0.2)
        b.add(IG.tint(sole, blue), m.rubber)
        // Ribs under the sole: 11 flat-topped bars across, inside the margin.
        for k in 0..<11 {
            let x = -len / 2 + 0.035 + Float(k) * 0.027
            let half = halfWidth(x) - 0.01
            guard half > 0.01 else { continue }
            b.add(IG.tint(Shapes.box(SIMD3(x - 0.007, 0, -half), SIMD3(x + 0.007, 0.009, half)), blue), m.rubber)
        }
        // Margin ring.
        var margin: [SIMD3<Float>] = []
        for i in stride(from: 0, to: outline.count, by: 2) { margin.append(SIMD3(outline[i].x * 0.97, 0.004, outline[i].y * 0.9)) }
        b.add(IG.tint(Soft.loop(margin, radius: 0.004, bend: 0.01, sides: 5), blue), m.rubber)
        // Upper: a rounded body shaped to the outline, low at the toe, high at the heel.
        var up = Soft.box(SIMD3(-len / 2 + 0.005, 0.02, -hw), SIMD3(len / 2 - 0.005, 0.16, hw), radius: 0.05, bulge: SIMD3(0, 0.01, 0.006), arc: 3, middle: 8)
        for i in up.vertices.indices {
            var p = up.vertices[i].position
            let u = (p.x + len / 2) / len
            let top: Float = 0.16 - 0.08 * smooth(0.45, 1.0, u)            // toe box lower
            let t = (p.y - 0.02) / 0.14
            p.y = 0.02 + t * (top - 0.02)
            p.z *= halfWidth(p.x) / hw * (1 - 0.15 * t * t)
            up.vertices[i].position = p
        }
        IG.recomputeNormals(&up)
        IG.wrinkle(&up, rng: &rng, count: 10, amount: 0.004, width: 0.008, centre: SIMD3(0, 0.09, 0), extent: SIMD3(len / 2, 0.07, hw))
        up = IG.scaleUV(up, ItemTextures.fabricUVScale)
        b.add(IG.tint(up, M.dustyWhite), m.fabric)
        // Boot opening (where the suit boot went): a dark recess with a rolled collar.
        let oc = SIMD3<Float>(-0.06, 0.158, 0)
        b.add(Shapes.lathe([SIMD2(0, -0.002), SIMD2(0.052, -0.002), SIMD2(0.052, 0.003), SIMD2(0, 0.003)], segments: 18)
              .transformed(by: IG.translation(oc) * simd_float4x4(scale: SIMD3(1.3, 1, 0.85))), m.black)
        var collar: [SIMD3<Float>] = []
        for k in 0..<14 { let a = Float(k) / 14 * 2 * .pi; collar.append(oc + SIMD3(cos(a) * 0.068, 0.004, sin(a) * 0.046)) }
        b.add(IG.tint(Soft.loop(collar, radius: 0.009, bend: 0.02, sides: 6), M.dustyWhite), m.fabric)
        // Instep strap with its buckle.
        b.add(IG.tint(IG.strap([SIMD3(0.04, 0.03, -0.075), SIMD3(0.045, 0.125, -0.05), SIMD3(0.05, 0.14, 0), SIMD3(0.045, 0.125, 0.05), SIMD3(0.04, 0.03, 0.075)],
                               width: 0.025, thickness: 0.003, up: SIMD3(1, 0, 0)), M.dustyWhiteDeep), m.webbing)
        b.add(Shapes.chamferedBox(size: SIMD3(0.03, 0.006, 0.03), chamfer: 0.002, center: SIMD3(0.048, 0.143, 0.0)), m.aluminium)
        return b
    }

    static func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: LiOH, bags, padding

    /// A lithium hydroxide cartridge: an aluminium can with ribbed ends and a webbing handle.
    /// Local: axis along Y, base at y = 0 (laid on its side by the caller).
    static func liohCanister(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let r: Float = 0.085, h: Float = 0.3
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(r - 0.01, 0), SIMD2(r, 0.01), SIMD2(r, 0.04), SIMD2(r - 0.004, 0.045), SIMD2(r - 0.004, h - 0.045),
                            SIMD2(r, h - 0.04), SIMD2(r, h - 0.01), SIMD2(r - 0.01, h), SIMD2(0, h)], segments: 32, center: SIMD3(0, 0, -0.0)), m.aluminium)
        // End plates with the flow grille.
        for y in [Float(-0.001), h + 0.001] {
            b.add(IG.tint(Shapes.cylinder(from: SIMD3(0, y, 0), to: SIMD3(0, y + (y < 0 ? -0.004 : 0.004), 0), radius: r - 0.012, segments: 28), SIMD3(0.12, 0.12, 0.12)), m.paint)
            for k in -2...2 {
                let yy = y + (y < 0 ? -0.005 : 0.005)
                b.add(Shapes.box(SIMD3(Float(k) * 0.025 - 0.003, min(y, yy), -0.05), SIMD3(Float(k) * 0.025 + 0.003, max(y, yy), 0.05)), m.aluminium)
            }
        }
        // Handle strap along the side.
        b.add(IG.tint(IG.strap([SIMD3(r, 0.05, 0), SIMD3(r + 0.03, 0.1, 0), SIMD3(r + 0.035, h / 2, 0), SIMD3(r + 0.03, h - 0.1, 0), SIMD3(r, h - 0.05, 0)],
                               width: 0.03, thickness: 0.003, up: SIMD3(1, 0, 0)), M.dustyWhiteDeep), m.webbing)
        // Label band.
        b.add(IG.tint(Shapes.cylinder(from: SIMD3(0, 0.12, 0), to: SIMD3(0, 0.18, 0), radius: r - 0.003, segments: 32, capped: false), M.dustyWhite), m.paint)
        return b
    }

    /// A beta-cloth bag stuffed with trash: lumpy, creased, seams, an optional closing flap
    /// and webbing handles. Local: centred on x/z, base at y = 0.
    static func bag(size: SIMD3<Float>, flap: Bool, handles: Bool, lumps: Float, _ m: ItemMaterials, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let lo = SIMD3<Float>(-size.x / 2, 0, -size.z / 2), hi = SIMD3<Float>(size.x / 2, size.y, size.z / 2)
        var body = clothBox(lo, hi, radius: min(size.y, size.z) * 0.3, bulge: SIMD3(0.02, 0.03, 0.02), creases: 22, crease: 0.007,
                            lumps: lumps, tone: M.dustyWhite * rng.range(0.92, 1.05), rng: &rng)
        // Slumped: soft goods sag in the middle and spread at the base.
        for i in body.vertices.indices {
            var p = body.vertices[i].position
            let t = p.y / size.y
            p.x *= 1 + 0.08 * (1 - t)
            p.z *= 1 + 0.1 * (1 - t)
            p.y *= 1 - 0.12 * (1 - abs(p.x) / (size.x / 2)) * t
            body.vertices[i].position = p
        }
        IG.recomputeNormals(&body)
        b.add(body, m.fabric)
        // Side seams.
        b.add(seam(lo, hi, y: size.y * 0.45, inset: -0.012, radius: 0.0035, corner: min(size.y, size.z) * 0.3), m.webbing)
        if flap {
            // Closing flap: from the back of the top, over the front edge, down the front.
            let top = size.y * 0.9 + 0.012, front = size.z / 2 * 1.04 + 0.01
            var path: [SIMD3<Float>] = [SIMD3(0, top - 0.01, -size.z * 0.15), SIMD3(0, top, 0), SIMD3(0, top - 0.004, front - 0.04)]
            for k in 1...5 {
                let a = Float(k) / 5 * .pi / 2
                path.append(SIMD3(0, top - 0.04 + cos(a) * 0.036, front - 0.04 + sin(a) * 0.04))
            }
            path.append(SIMD3(0, size.y * 0.45, front + 0.004))
            var f = IG.strap(path, width: size.x * 0.82, thickness: 0.005)
            IG.lumpy(&f, seed: UInt32(truncatingIfNeeded: rng.next()), amount: 0.003, scale: 18)
            b.add(IG.tint(IG.scaleUV(f, ItemTextures.fabricUVScale), M.dustyWhiteDeep), m.fabric)
            b.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.02, 0.012), chamfer: 0.003, center: SIMD3(0, size.y * 0.5, front + 0.01)), m.aluminium)
        }
        if handles {
            for sx: Float in [-1, 1] {
                let x = sx * size.x * 0.25
                b.add(IG.tint(IG.strap([SIMD3(x - 0.05, size.y * 0.9, -size.z * 0.2), SIMD3(x - 0.03, size.y + 0.05, -size.z * 0.05),
                                        SIMD3(x + 0.03, size.y + 0.05, size.z * 0.02), SIMD3(x + 0.05, size.y * 0.92, size.z * 0.15)],
                                       width: 0.025, thickness: 0.003), M.dustyWhiteDeep), m.webbing)
            }
        }
        return b
    }

    /// A crumpled pad of white padding (the "anonymous pieces of trash" by the jettison bag).
    static func padding(size: Float, rng: inout ContentRNG) -> MeshGeometry {
        let top = IG.crumpledSheet(size: size, aspect: rng.range(0.6, 0.9), folds: 4, relief: size * 0.25, seed: rng.next(), res: 10, faceted: false)
        var g = top
        g.append(IG.underside(top, thickness: 0.004))
        g = IG.scaleUV(g, 0.3 * ItemTextures.fabricUVScale)
        return IG.tint(g, M.dustyWhite)
    }

    // MARK: LEC

    /// The Lunar Equipment Conveyor thrown down at the end of the EVA: a long flat strap
    /// lying in loose overlapping loops, its hook at one end.
    static func lec(_ m: ItemMaterials, terrain: LunarTerrain, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let it = L.item("lec")
        // A wandering loop path that stays within the footprint (curls back towards the centre).
        var plan: [SIMD2<Float>] = []
        var p = it.position + L.bearingVector(it.heading + 180) * 0.5
        var a = IG.deg(it.heading)
        let step: Float = 0.025
        let seed = UInt32(truncatingIfNeeded: rng.next())
        for k in 0..<180 {
            let s = Float(k) * step
            let toCentre = it.position - p
            let wantA = atan2(toCentre.x, -toCentre.y)
            // Thrown down, it fell in loops of every size: tight curls, long lazy arcs, a kink
            // where it doubled back.
            var turn = 3.2 * Noise.perlin(s * 0.55, 3.1, seed: seed) + 1.6 * Noise.perlin(s * 2.1, 7.7, seed: seed) + 0.6
            if simd_length(toCentre) > it.radius * 0.7 {
                var da = wantA - a
                while da > .pi { da -= 2 * .pi }
                while da < -.pi { da += 2 * .pi }
                turn += da * 4
            }
            a += turn * step
            p += SIMD2(sin(a), -cos(a)) * step
            plan.append(p)
        }
        // Heights: lying flat; where it crosses an earlier pass it rides over it.
        var lift = [Float](repeating: 0.002, count: plan.count)
        for j in plan.indices {
            for i in 0..<max(0, j - 6) where simd_distance(plan[i], plan[j]) < 0.03 {
                lift[j] = max(lift[j], lift[i] + 0.0045)
            }
        }
        // Smooth the lifts so the strap bends over crossings.
        for _ in 0..<3 {
            var s = lift
            for i in 1..<(lift.count - 1) { s[i] = max(lift[i], (lift[i - 1] + lift[i] + lift[i + 1]) / 3) }
            lift = s
        }
        // The 2.5 cm strap rests on the higher of the exact and the drawn (smoothed) ground, so
        // it neither sinks into the mesh nor hangs over prints.
        let path = zip(plan, lift).map { SIMD3($0.0.x, TVCable.restingGround($0.0, terrain) + $0.1, $0.0.y) }
        b.add(IG.tint(IG.strap(path, width: 0.025, thickness: 0.0025), M.dustyWhiteDeep * 0.95), m.webbing)
        // The hook at the end: a bent bar and a snap gate.
        let e = path[path.count - 1], e0 = path[path.count - 3]
        let d = simd_normalize((e - e0) * SIMD3(1, 0, 1))
        let side = simd_cross(SIMD3(0, 1, 0), d)
        let hook = [e, e + d * 0.05, e + d * 0.09 + side * 0.02, e + d * 0.08 + side * 0.05, e + d * 0.04 + side * 0.045]
        b.add(Soft.tube(hook.map { $0 + SIMD3(0, 0.004, 0) }, radius: 0.0045, bend: 0.015, sides: 8), m.aluminium)
        return b
    }

    // MARK: Cameras

    /// A Hasselblad 500EL with its magazine removed: body over the motor base, lens, and (the
    /// Data Camera) the réseau plate at the back and the trigger grip. Local +X along the lens.
    static func hasselblad(data: Bool, _ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let body = data ? m.brightMetal : m.black
        b.add(Shapes.chamferedBox(size: SIMD3(0.09, 0.09, 0.1), chamfer: 0.006, center: SIMD3(0, 0.1, 0)), body)
        b.add(Shapes.chamferedBox(size: SIMD3(0.1, 0.05, 0.1), chamfer: 0.008, center: SIMD3(0, 0.03, 0)), body)    // motor
        // Lens: 60 mm Biogon (data) or 80 mm Planar.
        let lensLen: Float = data ? 0.065 : 0.07
        let toX = simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(1, 0, 0)))
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.035, 0), SIMD2(0.035, 0.02), SIMD2(0.038, 0.022), SIMD2(0.038, 0.04), SIMD2(0.034, 0.042),
                            SIMD2(0.033, lensLen), SIMD2(0, lensLen)], segments: 24).transformed(by: IG.translation(SIMD3(0.045, 0.1, 0)) * toX),
              data ? m.brightMetal : m.black)
        b.add(Shapes.lathe([SIMD2(0, lensLen), SIMD2(0.026, lensLen), SIMD2(0.024, lensLen + 0.002), SIMD2(0, lensLen + 0.003)], segments: 20)
              .transformed(by: IG.translation(SIMD3(0.045, 0.1, 0)) * toX), m.lens)
        // Film gate where the magazine was: a dark recess (and the réseau glass on the Data Camera).
        b.add(Shapes.box(SIMD3(-0.047, 0.07, -0.032), SIMD3(-0.044, 0.13, 0.032)), m.black)
        if data {
            b.add(Shapes.box(SIMD3(-0.048, 0.072, -0.03), SIMD3(-0.0465, 0.128, 0.03)), m.lens)
            // Trigger grip below.
            b.add(Shapes.chamferedBox(size: SIMD3(0.04, 0.1, 0.035), chamfer: 0.008, center: SIMD3(0.01, -0.05, 0.03)), m.black)
            b.add(Shapes.cylinder(from: SIMD3(0.03, -0.02, 0.03), to: SIMD3(0.04, -0.02, 0.03), radius: 0.006, segments: 8), m.aluminium)
        }
        return b
    }

    /// The Apollo Lunar Surface Close-up Camera: a box camera with its pyramidal hood on the
    /// bottom (opening 72 × 83 mm) and a long handle it was walked with like a stick.
    /// Local +X along the handle (towards the grip), the hood's opening at −X.
    static func alscc(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        // Body: 0.2 long (along x) × 0.16 × 0.14.
        b.add(IG.tint(Shapes.chamferedBox(size: SIMD3(0.2, 0.15, 0.17), chamfer: 0.012, center: SIMD3(-0.25, 0.08, 0)), M.paleGrey), m.paint)
        b.add(Shapes.box(SIMD3(-0.32, 0.03, 0.0855), SIMD3(-0.18, 0.13, 0.0875)), m.goldAnodised)   // the gold side plate
        // Hood: a frustum from the body to the 72 × 83 mm frame.
        // Hood as four trapezoid plates.
        let x0: Float = -0.35, x1: Float = -0.5
        let a0 = SIMD2<Float>(0.06, 0.07), a1 = SIMD2<Float>(0.042, 0.036)  // half sizes (y, z) at body and frame
        let cy: Float = 0.08
        let corners0 = [SIMD3(x0, cy - a0.x, -a0.y), SIMD3(x0, cy + a0.x, -a0.y), SIMD3(x0, cy + a0.x, a0.y), SIMD3(x0, cy - a0.x, a0.y)]
        let corners1 = [SIMD3(x1, cy - a1.x, -a1.y), SIMD3(x1, cy + a1.x, -a1.y), SIMD3(x1, cy + a1.x, a1.y), SIMD3(x1, cy - a1.x, a1.y)]
        for k in 0..<4 {
            let p = [corners0[k], corners0[(k + 1) % 4], corners1[(k + 1) % 4], corners1[k]]
            let c = (p[0] + p[2]) / 2
            var n = simd_normalize(simd_cross(p[1] - p[0], p[3] - p[0]))
            if simd_dot(n, c - SIMD3(-0.42, cy, 0)) < 0 { n = -n }
            var plate = Shapes.convexPolygon(p.map { $0 + n * 0.001 }, normal: n)
            plate.append(Shapes.convexPolygon(p.map { $0 - n * 0.001 }, normal: -n))
            b.add(plate, m.black)
        }
        // The frame that rested on the soil.
        b.add(Soft.loop(corners1.map { $0 + SIMD3(-0.003, 0, 0) }, radius: 0.004, bend: 0.006, sides: 5), m.aluminium)
        // Handle: a tube from the body's top to a T grip, ~0.9 m.
        b.add(Shapes.cylinder(from: SIMD3(-0.15, 0.08, 0), to: SIMD3(0.72, 0.08, 0), radius: 0.011, segments: 10), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(0.3, 0.08, 0), to: SIMD3(0.34, 0.08, 0), radius: 0.014, segments: 10), m.black)
        b.add(Shapes.cylinder(from: SIMD3(0.72, 0.08, -0.06), to: SIMD3(0.72, 0.08, 0.06), radius: 0.015, segments: 10), m.black)
        // Film cassette bay: empty (Aldrin took the cassette), its door open.
        b.add(Shapes.box(SIMD3(-0.3, 0.155, -0.06), SIMD3(-0.2, 0.158, 0.06)), m.black)
        b.add(IG.tint(Shapes.box(SIMD3(-0.3, 0.158, 0.06), SIMD3(-0.2, 0.161, 0.17)), M.paleGrey), m.paint)
        return b
    }

    // MARK: Small items and tools

    /// The memorial packet: a small white cloth pouch (Apollo 1 patch, Gagarin and Komarov
    /// medals, the gold olive branch, the goodwill disc).
    static func memorialPacket(_ m: ItemMaterials, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        var g = clothBox(SIMD3(-0.075, 0, -0.05), SIMD3(0.075, 0.028, 0.05), radius: 0.012, bulge: SIMD3(0, 0.006, 0), creases: 8,
                         crease: 0.002, lumps: 0.0015, tone: M.dustyWhite * 1.05, rng: &rng)
        // A hard lump where the medals are.
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let d = simd_length(SIMD2(p.x + 0.02, p.z - 0.01))
            if p.y > 0.014 { g.vertices[i].position.y += 0.006 * max(0, 1 - d / 0.03) }
        }
        IG.recomputeNormals(&g)
        b.add(g, m.fabric)
        b.add(seam(SIMD3(-0.075, 0, -0.05), SIMD3(0.075, 0.028, 0.05), y: 0.014, inset: -0.002, radius: 0.0025, corner: 0.012), m.webbing)
        // Drawstring tail.
        b.add(Soft.tube([SIMD3(0.075, 0.014, 0.02), SIMD3(0.1, 0.004, 0.03), SIMD3(0.13, 0.003, 0.015)], radius: 0.0015, bend: 0.02, sides: 4), m.webbing)
        return b
    }

    /// The contingency sampler's handle: two telescoped aluminium sections with the ring at
    /// one end, jettisoned near the ladder.
    static func samplerHandle(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let it = L.item("sampler.handle")
        let d = L.bearingVector(it.heading)
        let (a, e) = IG.restRod(it.position - d * 0.45, it.position + d * 0.45, radius: 0.011, sink: 0.004, terrain)
        let ax = simd_normalize(e - a)
        b.add(Shapes.cylinder(from: a, to: a + ax * 0.5, radius: 0.011, segments: 10), m.aluminium)
        b.add(Shapes.cylinder(from: a + ax * 0.48, to: a + ax * 0.52, radius: 0.0135, segments: 10), m.black)
        b.add(Shapes.cylinder(from: a + ax * 0.5, to: e, radius: 0.0085, segments: 10), m.aluminium)
        // The pull ring at the far end lying flat.
        let side = simd_cross(SIMD3(0, 1, 0), ax)
        var ring: [SIMD3<Float>] = []
        for k in 0..<14 { let t = Float(k) / 14 * 2 * .pi; ring.append(e + ax * 0.035 + (ax * cos(t) + side * sin(t)) * 0.03 + SIMD3(0, -0.004, 0)) }
        b.add(Soft.loop(ring, radius: 0.004, bend: 0.01, sides: 6), m.aluminium)
        // Bracket at the near end (where the bag was).
        b.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.03, 0.035), chamfer: 0.004, center: .zero)
              .transformed(by: IG.translation(a + SIMD3(0, 0.003, 0)) * IG.basis(heading: it.heading)), m.aluminium)
        return b
    }

    /// The large scoop without its handle: a tilted aluminium pan on a short socket.
    static func scoop(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        // Pan: floor, two sides, back; open at the front (+X).
        let w: Float = 0.11, l: Float = 0.16, h: Float = 0.05, t: Float = 0.003
        b.add(Shapes.box(SIMD3(0, 0, -w / 2), SIMD3(l, t, w / 2)), m.aluminium)
        for sz: Float in [-1, 1] {
            let side: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(l, 0), SIMD2(l * 0.7, h), SIMD2(0, h)]
            b.add(Shapes.extrude(profile: side.map { SIMD2(-$0.x, $0.y) }, from: SIMD3(0, 0, sz * w / 2 - t / 2), to: SIMD3(0, 0, sz * w / 2 + t / 2), up: SIMD3(0, 1, 0))
                  .transformed(by: simd_float4x4(scale: SIMD3(-1, 1, 1))), m.aluminium)
        }
        b.add(Shapes.box(SIMD3(-t, 0, -w / 2), SIMD3(0, h, w / 2)), m.aluminium)
        // Socket and short shank rising backwards.
        b.add(Shapes.cylinder(from: SIMD3(-0.005, h * 0.6, 0), to: SIMD3(-0.12, h * 0.6 + 0.04, 0), radius: 0.013, segments: 10), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(-0.12, h * 0.6 + 0.04, 0), to: SIMD3(-0.15, h * 0.6 + 0.05, 0), radius: 0.017, segments: 10), m.black)
        return b
    }

    /// The extension handle: a 30-in aluminium tube with a T grip and the quick-release coupling.
    static func extensionHandle(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let r: Float = 0.0125
        b.add(Shapes.cylinder(from: SIMD3(-0.38, r, 0), to: SIMD3(0.36, r, 0), radius: r, segments: 12), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(0.36, r, -0.07), to: SIMD3(0.36, r, 0.07), radius: 0.014, segments: 10), m.black)       // T grip
        b.add(Shapes.cylinder(from: SIMD3(-0.4, r, 0), to: SIMD3(-0.36, r, 0), radius: 0.017, segments: 12), m.brightMetal)      // coupling
        b.add(Shapes.cylinder(from: SIMD3(-0.34, r, 0), to: SIMD3(-0.33, r, 0), radius: 0.016, segments: 12), m.black)
        return b
    }

    /// Sample tongs: a long shaft, the scissor jaws, the T handle with its trigger.
    static func tongs(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(Shapes.cylinder(from: SIMD3(-0.28, 0, 0), to: SIMD3(0.26, 0, 0), radius: 0.009, segments: 10), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(0.26, 0, -0.06), to: SIMD3(0.26, 0, 0.06), radius: 0.012, segments: 10), m.black)
        b.add(Shapes.chamferedBox(size: SIMD3(0.04, 0.02, 0.025), chamfer: 0.004, center: SIMD3(0.22, -0.015, 0)), m.aluminium)
        // Jaws: three curved fingers.
        for k in -1...1 {
            let z = Float(k) * 0.012
            b.add(Soft.tube([SIMD3(-0.28, 0, z), SIMD3(-0.33, 0, z * 2), SIMD3(-0.37, 0, z * 1.4), SIMD3(-0.385, 0, z * 0.6)], radius: 0.004, bend: 0.02, sides: 6), m.aluminium)
        }
        return b
    }

    /// The gnomon (not used on Apollo 11): a weighted rod with a grey scale, on gimbals in a
    /// three-legged stand, lying on its side.
    static func gnomon(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        // Rod along +X with alternating grey-scale bands.
        let bands: [Float] = [0.08, 0.6, 0.15, 0.45, 0.25, 0.35, 0.8]
        for (k, v) in bands.enumerated() {
            let x0 = -0.05 + Float(k) * 0.04
            b.add(IG.tint(Shapes.cylinder(from: SIMD3(x0, 0, 0), to: SIMD3(x0 + 0.04, 0, 0), radius: 0.008, segments: 10), SIMD3(repeating: v * 0.6)), m.paint)
        }
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.03, 0), SIMD2(0.03, 0.04), SIMD2(0, 0.04)], segments: 16)
              .transformed(by: IG.translation(SIMD3(-0.09, 0, 0)) * simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(1, 0, 0)))), m.aluminium)
        // Gimbal ring and the three legs.
        var ring: [SIMD3<Float>] = []
        for k in 0..<16 { let a = Float(k) / 16 * 2 * .pi; ring.append(SIMD3(-0.02, cos(a) * 0.04, sin(a) * 0.04)) }
        b.add(Soft.loop(ring, radius: 0.004, bend: 0.01, sides: 6), m.aluminium)
        for k in 0..<3 {
            let a = Float(k) / 3 * 2 * .pi + 0.4
            let d = SIMD3<Float>(0, cos(a), sin(a))
            b.add(Shapes.cylinder(from: SIMD3(-0.02, 0, 0) + d * 0.04, to: SIMD3(-0.24, 0, 0) + d * 0.13, radius: 0.0045, segments: 6), m.aluminium)
        }
        return b
    }

    /// The geological hammer: a steel head with a striking face and a flat pick, on a handle.
    static func hammer(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(Shapes.cylinder(from: SIMD3(-0.2, 0, 0), to: SIMD3(0.17, 0, 0), radius: 0.011, segments: 10), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(-0.2, 0, 0), to: SIMD3(-0.08, 0, 0), radius: 0.0135, segments: 10), m.black)   // grip
        // Head across the handle end (along Z): face one side, pick the other.
        b.add(Shapes.chamferedBox(size: SIMD3(0.035, 0.03, 0.08), chamfer: 0.004, center: SIMD3(0.18, 0, -0.015)), m.brightMetal)
        b.add(Shapes.cylinder(from: SIMD3(0.18, 0, -0.055), to: SIMD3(0.18, 0, -0.075), radius: 0.017, segments: 12), m.brightMetal)
        b.add(Shapes.extrude(profile: [SIMD2(-0.016, -0.012), SIMD2(0.016, -0.012), SIMD2(0.004, 0.012), SIMD2(-0.004, 0.012)],
                             from: SIMD3(0.18, 0, 0.025), to: SIMD3(0.18, 0, 0.09), up: SIMD3(1, 0, 0)), m.brightMetal)
        return b
    }

    /// The SEQ-door tape cover: a 5-mil aluminised Kapton sheet with two small handles, lying
    /// beside the −Z strut, silver side up, its amber side showing at a curled corner.
    static func kaptonCover(_ m: ItemMaterials, terrain: LunarTerrain, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let it = L.item("kapton.cover")
        let sheet = IG.crumpledSheet(size: 0.3, aspect: 0.66, folds: 2, relief: 0.03, seed: rng.next(), res: 16)
        let frame = IG.translation(terrain.point(x: it.position.x, z: it.position.y)) * IG.basis(heading: it.heading)
        b.add(IG.drape(sheet, frame, lift: 0.0015, terrain), m.mylar)
        b.add(IG.drape(IG.underside(sheet, thickness: 0.0006), frame, lift: 0.0015, terrain), m.kapton)
        // Two tape-loop handles near one edge.
        for sz: Float in [-0.06, 0.06] {
            let c = SIMD3<Float>(0.13, 0, sz)
            let loop = [c + SIMD3(-0.015, 0.0, -0.012), c + SIMD3(0.01, 0.012, 0), c + SIMD3(-0.015, 0.0, 0.012)]
            b.add(IG.drape(IG.strap(loop, width: 0.012, thickness: 0.0008), frame, lift: 0.004, terrain), m.kapton)
        }
        return b
    }
}

extension MeshBatch {
    /// A batch holding one piece of geometry.
    static func single(_ g: MeshGeometry, _ material: MaterialID) -> MeshBatch {
        var b = MeshBatch()
        b.add(g, material)
        return b
    }
}
