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
            let pose = L.overshoePose(name)
            let shoe = overshoe(m, rng: &r)
            var t = IG.groundFrame(terrain, it.position, heading: it.heading, align: 1, footprint: 0.15)
            if pose == 1 {
                let roll = r.range(80, 100)
                t = t * IG.translation(SIMD3(0, 0.07, 0)) * IG.rotation(IG.deg(L.overshoeRoll(name) ?? roll), SIMD3(1, 0, 0))
            }
            if pose == 2 { t = t * IG.translation(SIMD3(0, 0.1, 0)) * IG.rotation(.pi, SIMD3(1, 0, 0)) }
            // Rested on the soil (the sole rocks onto the bumps it lies across) and bedded in it, in the
            // dent it pressed as it settled (`SiteFeatures.shoeBeds`: the soil's own surface, dished
            // and pushed up into a low lip round it, so there is no separate rim and no seam), and
            // the soft upper pressed flat where it lies on it.
            let bed: Float = pose == 0 ? 0.01 : 0.012
            let rt = IG.restTransform(shoe.batch, t, sink: bed, terrain)
            var world = MeshBatch()
            world.add(shoe.batch, transform: rt)
            var placed = IG.slumpOnGround(world, band: pose == 0 ? 0.02 : 0.035, terrain)
            let seed = UInt32(name.utf8.reduce(17) { ($0 &* 31 &+ Int($1)) & 0xFFFF })
            placed.add(looseStrap(shoe, rt, terrain: terrain, seed: seed), m.webbing)
            cluster.add(name, placed)
        }
        for name in ["lioh.1", "lioh.2"] {
            let it = L.item(name)
            let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.15) * IG.rotation(.pi / 2, SIMD3(1, 0, 0))
            cluster.add(name, IG.rest(liohCanister(m), t, sink: 0.015, terrain))
        }
        do {
            let it = L.item("lioh.container")
            let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.22)
            let local = bag(size: SIMD3(0.46, 0.24, 0.26), flap: true, handles: true, lumps: 0.008, m, rng: &r)
            cluster.add(it.name, IG.slumpOnGround(IG.rest(local, t, sink: 0.015, terrain), band: 0.03, terrain))
        }
        // Sacks: (length, radius, height, tone, roll). Beta cloth yellows and greys unevenly.
        let sacks: [(String, Float, Float, Float, SIMD3<Float>, Float)] = [
            ("bag.trash.1", 0.54, 0.165, 0.2, SIMD3(0.52, 0.49, 0.43), 6),
            ("bag.trash.2", 0.44, 0.135, 0.15, SIMD3(0.5, 0.48, 0.44), -9),
            ("bag.jettison", 0.48, 0.15, 0.17, SIMD3(0.54, 0.51, 0.45), 4),
        ]
        for (name, length, radius, height, tone, roll) in sacks {
            let it = L.item(name)
            let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.2) * IG.rotation(IG.deg(roll), SIMD3(1, 0, 0))
            // Slumped: the full sack's weight presses its underside onto the bumps and into the hollows.
            let local = sack(length: length, radius: radius, height: height, tone: tone, m, rng: &r)
            cluster.add(name, IG.slumpOnGround(IG.rest(local, t, sink: 0.02, terrain), band: 0.04, terrain))
        }
        for name in ["bag.jettison.trash.1", "bag.jettison.trash.2"] {
            let it = L.item(name)
            let pad = MeshBatch.single(padding(size: it.radius * 1.6, rng: &r), m.fabric)
            cluster.add(name, IG.slumpOnGround(IG.settle(pad, IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.1), sink: 0.006, terrain),
                                               band: 0.015, terrain))
        }
        cluster.add("lec", lec(m, terrain: terrain, rng: &r), weather: 0)
        placeRigid(&cluster, "camera.hasselblad.iva", hasselblad(data: false, m), roll: 90, terrain: terrain)
        placeRigid(&cluster, "camera.hasselblad.data", hasselblad(data: true, m), roll: -90, terrain: terrain)
        placeRigid(&cluster, "camera.alscc", shifted(alscc(m), -0.11), roll: 90, terrain: terrain)
        placeRigid(&cluster, "memorial", memorialPacket(m, rng: &r), roll: 0, terrain: terrain, sink: 0.008)
        cluster.add("sampler.handle", samplerHandle(m, terrain: terrain))
        placeRigid(&cluster, "tool.scoop", scoop(m), roll: 0, terrain: terrain)
        placeRigid(&cluster, "tool.extension", extensionHandle(m), roll: 0, terrain: terrain, sink: 0.005)
        // The tongs lie on their T grip's side, trigger up, and the hammer with its head flat: stood on
        // end (rolled 90°), the grip and the head propped each shaft 6–8 cm off the soil. The thin
        // shafts bed only half a centimetre: deeper, the print rims they rest on cover them.
        placeRigid(&cluster, "tool.tongs", shifted(tongs(m), 0.06), roll: 180, terrain: terrain, sink: 0.005)
        placeRigid(&cluster, "tool.gnomon", gnomon(m, swing: 9), roll: gnomonRoll, terrain: terrain)
        placeRigid(&cluster, "tool.hammer", hammer(m), roll: 0, terrain: terrain, sink: 0.005)
        cluster.add("kapton.cover", kaptonCover(m, terrain: terrain, rng: &r))
    }

    /// Moves a local batch along its +X (to centre long objects on their footprint).
    static func shifted(_ b: MeshBatch, _ dx: Float) -> MeshBatch {
        var out = MeshBatch()
        out.add(b, transform: IG.translation(SIMD3(dx, 0, 0)))
        return out
    }

    /// A rigid object (local +X along its heading) lying on the soil, rolled `roll` degrees
    /// about its long axis, tilted to the slope, then rocked onto its resting points and bedded
    /// `sink` m into the soil (`IG.restTransform`).
    static func placeRigid(_ cluster: inout ItemCluster, _ name: String, _ local: MeshBatch, roll: Float, terrain: LunarTerrain, sink: Float = 0.012) {
        let it = L.item(name)
        let t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: it.radius * 0.6) * IG.rotation(IG.deg(roll), SIMD3(1, 0, 0))
        cluster.add(name, IG.rest(local, t, sink: sink, terrain))
    }

    /// The gnomon lies on two of its three legs' feet and its gimbal ring: rolled so the middle of
    /// the two lower legs points straight down (legs at 0.4 rad + k·120° round the rod, `gnomon`).
    static var gnomonRoll: Float {
        // Leg directions in the local YZ plane are (cos a, sin a); a roll of r about X turns them by r.
        // The bisector of legs 0 and 1 is at 0.4 + 60°; turn it to −Y (270°).
        let bisector: Float = 0.4 * 180 / .pi + 60
        return 270 - bisector
    }

    // MARK: Soft-goods helpers

    /// A beta-cloth cover: rounded box with bulging faces, stuffing lumps, creases, piping
    /// along the seams round both large faces. Local lo…hi; vertex colour = dust tone.
    static func clothBox(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, radius: Float, bulge: SIMD3<Float>, creases: Int, crease: Float,
                         lumps: Float, tone: SIMD3<Float>, creaseWidth: Float = 0.012, middle: Int = 10, rng: inout ContentRNG) -> MeshGeometry {
        var g = Soft.box(lo, hi, radius: radius, bulge: bulge, arc: 3, middle: middle)
        IG.lumpy(&g, seed: UInt32(truncatingIfNeeded: rng.next()), amount: lumps, scale: 9)
        IG.wrinkle(&g, rng: &rng, count: creases, amount: crease, width: creaseWidth, centre: (lo + hi) / 2, extent: (hi - lo) / 2)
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
        // The thermal cover is stretched over a hard aluminium shell: flat taut panels, tight
        // 3 cm edges, shallow creases where the cloth gathers at the seams and corners. Each
        // pack has yellowed a little differently under the sun.
        let tone = onBack ? SIMD3<Float>(0.53, 0.5, 0.44) : SIMD3<Float>(0.5, 0.48, 0.435)
        var body = Soft.box(lo, hi, radius: 0.032, bulge: SIMD3(0.002, 0.002, 0.007), arc: 3, middle: 12)
        IG.lumpy(&body, seed: UInt32(truncatingIfNeeded: rng.next()), amount: 0.0012, scale: 16)
        IG.wrinkle(&body, rng: &rng, count: 14, amount: 0.0016, width: 0.007, centre: (lo + hi) / 2, extent: (hi - lo) / 2)
        b.add(IG.tint(IG.scaleUV(body, ItemTextures.fabricUVScale), tone), m.fabric)
        // Seams: piping round the outer face and the back face, where the side gusset is sewn on.
        for z in [Float(0.014), d - 0.006] {
            b.add(IG.tint(seam(SIMD3(-w / 2, 0, 0), SIMD3(w / 2, 0, h), y: 0, inset: 0.012, radius: 0.0045, corner: 0.03)
                  .transformed(by: IG.translation(SIMD3(0, 0, z)) * IG.rotation(-.pi / 2, SIMD3(1, 0, 0))), tone * 0.86), m.webbing)
        }
        // Outer face: the big access flap over the upper two thirds, closed with snaps and
        // Velcro along its lower edge; a pocket flap low down; the PLSS name plate.
        let face = d + 0.006
        var flap = Soft.box(SIMD3(-0.195, 0.29, face), SIMD3(0.195, 0.625, face + 0.012), radius: 0.006, bulge: SIMD3(0, 0, 0.004), arc: 2, middle: 6)
        IG.wrinkle(&flap, rng: &rng, count: 6, amount: 0.001, width: 0.006, centre: SIMD3(0, 0.46, face), extent: SIMD3(0.19, 0.17, 0.01))
        b.add(IG.tint(IG.scaleUV(flap, ItemTextures.fabricUVScale), tone * 1.03), m.fabric)
        b.add(IG.tint(Shapes.box(SIMD3(-0.18, 0.282, face + 0.004), SIMD3(0.18, 0.3, face + 0.0075)), SIMD3(0.36, 0.35, 0.33)), m.webbing)   // Velcro
        for k in 0..<5 {
            let x = -0.16 + Float(k) * 0.08
            b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.008, 0), SIMD2(0.0085, 0.002), SIMD2(0.006, 0.004), SIMD2(0, 0.0045)], segments: 10)
                  .transformed(by: IG.translation(SIMD3(x, 0.6, face + 0.012)) * IG.rotation(.pi / 2, SIMD3(1, 0, 0))), m.brightMetal)
        }
        var pocket = Soft.box(SIMD3(-0.13, 0.11, face - 0.002), SIMD3(0.13, 0.23, face + 0.01), radius: 0.005, arc: 2)
        IG.wrinkle(&pocket, rng: &rng, count: 5, amount: 0.0015, width: 0.004, centre: SIMD3(0, 0.17, face), extent: SIMD3(0.13, 0.06, 0.01))
        b.add(IG.tint(IG.scaleUV(pocket, ItemTextures.fabricUVScale), tone * 0.95), m.fabric)
        // Name plate: a riveted aluminium tag with three stamped lines (part and serial numbers).
        let plateC = SIMD3<Float>(0.1, 0.255, face + 0.009)
        b.add(Shapes.chamferedBox(size: SIMD3(0.075, 0.032, 0.0025), chamfer: 0.0008, center: plateC), m.aluminium)
        for k in 0..<3 {
            let y = plateC.y + 0.008 - Float(k) * 0.008
            let lw: Float = k == 0 ? 0.05 : 0.036
            b.add(Shapes.box(SIMD3(plateC.x - 0.03, y - 0.0012, plateC.z + 0.0012), SIMD3(plateC.x - 0.03 + lw, y + 0.0012, plateC.z + 0.0018)), m.black)
        }
        for sx: Float in [-1, 1] {
            b.add(Shapes.cylinder(from: plateC + SIMD3(sx * 0.032, 0, 0.001), to: plateC + SIMD3(sx * 0.032, 0, 0.0025), radius: 0.0025, segments: 6), m.brightMetal)
        }
        // OPS mounting on the top: an aluminium plate with two latch receptacles, a guide rail
        // and its bolt heads.
        b.add(Shapes.chamferedBox(size: SIMD3(0.38, 0.014, 0.2), chamfer: 0.003, center: SIMD3(0, h + 0.004, d / 2)), m.aluminium)
        for sx: Float in [-1, 1] {
            b.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.04, 0.05), chamfer: 0.005, center: SIMD3(sx * 0.14, h + 0.03, d / 2 + 0.03)), m.aluminium)
            b.add(Shapes.cylinder(from: SIMD3(sx * 0.14, h + 0.05, d / 2 + 0.03), to: SIMD3(sx * 0.14, h + 0.065, d / 2 + 0.03), radius: 0.012, segments: 10), m.black)
            for sz: Float in [-1, 1] {
                b.add(Shapes.cylinder(from: SIMD3(sx * 0.175, h + 0.011, d / 2 + sz * 0.085), to: SIMD3(sx * 0.175, h + 0.015, d / 2 + sz * 0.085),
                                      radius: 0.0055, segments: 6), m.brightMetal)
            }
        }
        b.add(Shapes.box(SIMD3(-0.17, h + 0.011, d / 2 - 0.07), SIMD3(0.17, h + 0.022, d / 2 - 0.055)), m.aluminium)
        // Antenna stub (the VHF ribbon antenna was on the OPS; its base stays): a short post.
        b.add(Shapes.cylinder(from: SIMD3(0.17, h, d * 0.25), to: SIMD3(0.17, h + 0.05, d * 0.25), radius: 0.007, segments: 8), m.black)
        // Umbilical connector panel on the right side, low: an aluminium plate with the oxygen
        // outlet and inlet (red and blue anodised rings, sun-faded) and the water connector.
        let cb = SIMD3<Float>(w / 2 + 0.006, 0.16, d * 0.45)
        b.add(Shapes.chamferedBox(size: SIMD3(0.012, 0.15, 0.11), chamfer: 0.003, center: cb), m.aluminium)
        for sy: Float in [-1, 1] { for sz: Float in [-1, 1] {
            b.add(Shapes.cylinder(from: cb + SIMD3(0.006, sy * 0.064, sz * 0.045), to: cb + SIMD3(0.009, sy * 0.064, sz * 0.045), radius: 0.004, segments: 6), m.brightMetal)
        } }
        let toSide = simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(1, 0, 0)))
        let ringTones = [SIMD3<Float>(0.32, 0.1, 0.08), SIMD3<Float>(0.1, 0.14, 0.27), SIMD3<Float>(0.4, 0.4, 0.4)]
        for (k, o) in plssConnectors(w: w, d: d).enumerated() {
            let at = IG.translation(SIMD3(cb.x + 0.006, o.y, o.z)) * toSide
            b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.021, 0), SIMD2(0.021, 0.008), SIMD2(0.017, 0.01), SIMD2(0.017, 0.022), SIMD2(0, 0.022)], segments: 14)
                  .transformed(by: at), m.brightMetal)
            b.add(IG.tint(Shapes.cylinder(from: SIMD3(0, 0.009, 0), to: SIMD3(0, 0.017, 0), radius: 0.0215, segments: 14), ringTones[k]).transformed(by: at), m.paint)
            if k == 2 {
                // The water connector's dust cap, still on.
                b.add(Shapes.lathe([SIMD2(0, 0.022), SIMD2(0.018, 0.022), SIMD2(0.018, 0.034), SIMD2(0, 0.036)], segments: 12).transformed(by: at), m.black)
            }
        }
        // Shoulder-harness attach fittings at the top corners of the back face, the lower
        // attach brackets at the bottom corners, scuff guards along the base.
        for sx: Float in [-1, 1] {
            b.add(Shapes.chamferedBox(size: SIMD3(0.05, 0.03, 0.02), chamfer: 0.004, center: SIMD3(sx * 0.16, h - 0.06, -0.006)), m.aluminium)
            b.add(Shapes.chamferedBox(size: SIMD3(0.04, 0.05, 0.018), chamfer: 0.004, center: SIMD3(sx * 0.17, 0.07, -0.005)), m.aluminium)
            b.add(Shapes.cylinder(from: SIMD3(sx * 0.17 - 0.012, 0.07, -0.015), to: SIMD3(sx * 0.17 + 0.012, 0.07, -0.015), radius: 0.005, segments: 8), m.brightMetal)
            b.add(Shapes.chamferedBox(size: SIMD3(0.09, 0.008, d - 0.04), chamfer: 0.002, center: SIMD3(sx * 0.15, -0.002, d / 2)), m.aluminium)
        }
        // Lie it down: on its back (outer face up) or on its side, base towards the heading.
        var t = IG.groundFrame(terrain, it.position, heading: it.heading, footprint: 0.3)
        if onBack {
            t = t * IG.rotation(-.pi / 2, SIMD3(0, 0, 1)) * IG.rotation(.pi / 2, SIMD3(0, 1, 0)) * IG.rotation(IG.deg(-8), SIMD3(1, 0, 0))
        } else {
            t = t * IG.rotation(-.pi / 2, SIMD3(0, 0, 1)) * IG.rotation(IG.deg(-80), SIMD3(0, 1, 0))
        }
        t = t * IG.translation(SIMD3(0, -h / 2, -d / 2))
        let final = IG.restTransform(b, t, sink: 0.026, terrain)
        var world = MeshBatch()
        world.add(b, transform: final)

        // Hoses: oxygen supply and return from the connector block, falling to the soil and
        // curling away, each with its coloured connector (blue in, red out, sun-faded).
        let connectors = plssConnectors(w: w, d: d)
        let hoseOrigins = [connectors[0], connectors[1]].map { SIMD3<Float>(cb.x + 0.03, $0.y, $0.z) }
        let colours = [SIMD3<Float>(0.30, 0.09, 0.07), SIMD3<Float>(0.10, 0.13, 0.24)]
        for (k, o) in hoseOrigins.enumerated() {
            let a = final.transformPoint(o)
            let outDir = simd_normalize(final.transformDirection(SIMD3(1, -0.4, 0.1 * Float(k))))
            let hoseR: Float = 0.012
            let start2 = SIMD2(a.x, a.z) + SIMD2(outDir.x, outDir.z) * 0.14
            let headingOut = atan2(outDir.x, -outDir.z) * 180 / .pi + Float(k) * 25 - 10
            let plan = IG.wander(from: start2, heading: headingOut, length: rng.range(0.2, 0.32), step: 0.025, bend: 6, seed: UInt32(truncatingIfNeeded: rng.next()))
            let ground = IG.onGround(plan, lift: hoseR - 0.004, terrain)
            let drop = TVBuilder.hang(from: a, startDir: outDir, to: ground[0], endDir: simd_normalize(ground[1] - ground[0]), terrain: terrain, steps: 10)
            let path = Array(drop.dropLast()) + ground
            // Convoluted hose under its white cover: ribbed every 9 mm.
            world.add(IG.tint(IG.ribbedTube(path, radius: hoseR, pitch: 0.012, depth: 0.09, sides: 8), SIMD3(0.5, 0.49, 0.46)), m.fabric)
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
        let rcuFinal = IG.restTransform(rcu, rcuT, sink: 0.012, terrain)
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

    /// The umbilical connectors on the PLSS's right side (pack frame): oxygen out, oxygen in, water.
    static func plssConnectors(w: Float, d: Float) -> [SIMD3<Float>] {
        [SIMD3(w / 2, 0.125, d * 0.36), SIMD3(w / 2, 0.195, d * 0.36), SIMD3(w / 2, 0.16, d * 0.6)]
    }

    /// The chest-mounted remote control unit: a box with the O2 gauge, fan, pump and PTT
    /// switches, the camera bracket on its front. Local +X along its length.
    static func remoteControlUnit(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(IG.tint(Soft.box(SIMD3(-0.11, 0, -0.07), SIMD3(0.11, 0.09, 0.07), radius: 0.008, arc: 2), M.paleGrey), m.paint)
        b.add(Shapes.box(SIMD3(-0.09, 0.09, -0.055), SIMD3(0.09, 0.094, 0.055)), m.black)
        // Corner screws on the face plate and the lid seam.
        for sx: Float in [-1, 1] { for sz: Float in [-1, 1] {
            b.add(Shapes.cylinder(from: SIMD3(sx * 0.082, 0.093, sz * 0.047), to: SIMD3(sx * 0.082, 0.097, sz * 0.047), radius: 0.0035, segments: 6), m.brightMetal)
        } }
        b.add(IG.tint(Shapes.box(SIMD3(-0.111, 0.05, -0.071), SIMD3(0.111, 0.053, 0.071)), M.paleGrey * 0.7), m.paint)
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

    /// An overshoe as built in its own frame, before it is thrown down.
    struct Overshoe {
        var batch: MeshBatch
        /// The unbuckled latching strap, local: its centreline over the upper from the inner side
        /// (first) to the outer side (last), with the upper's outward normal at each point. The
        /// placement lays it, and lets whichever end hangs lower fall off the shoe onto the soil.
        var strap: [SIMD3<Float>]
        var strapNormals: [SIMD3<Float>]
    }

    /// A lunar overshoe, empty and thrown down: the silicone sole, grey-blue under the soil it
    /// walked in, with regolith packed between the transverse bars that made the famous print; the
    /// upper of Chromel-R, a fine cloth woven from metal wire, slumped now there is no foot in it:
    /// the shaft sagging and leaning, folded across the instep, pushed in at the toe cap, creased
    /// where it was flexed; seamed with a stitched welt along the sole and across the toe cap; the
    /// open cuff with its rolled Beta-cloth collar and the dark inside; a Beta tongue under one
    /// latching strap still through its buckle (the other is returned loose); a heel pull tab.
    /// Heavily dusted with the soil: caked on the lower upper and the welt, a film over the rest.
    /// Local +X towards the toe, sole at y = 0.
    static func overshoe(_ m: ItemMaterials, rng: inout ContentRNG) -> Overshoe {
        var b = MeshBatch()
        let len: Float = 0.34, hw: Float = 0.068
        let seed = UInt32(truncatingIfNeeded: rng.next())
        // Sole outline (half-width along x): heel round, waist, ball wide, toe round; 0 at the ends.
        func halfWidth(_ x: Float) -> Float {
            let u = min(max((x + len / 2) / len, 0), 1)   // 0 heel … 1 toe
            let base: Float = 0.8 + 0.2 * sin(u * .pi * 0.95 + 0.1)
            let ends = sqrt(max(0, 1 - pow(abs(u * 2 - 1), 5)))
            return hw * base * ends
        }
        // The outline, sampled just inside the heel and toe so no two points coincide, and its
        // outward normals in plan.
        var outline: [SIMD2<Float>] = []
        let n = 40
        func xs(_ i: Int) -> Float { -len / 2 + 0.003 + (len - 0.006) * Float(i) / Float(n) }
        for i in 0...n { outline.append(SIMD2(xs(i), -halfWidth(xs(i)))) }
        for i in stride(from: n - 1, through: 1, by: -1) { outline.append(SIMD2(xs(i), halfWidth(xs(i)))) }
        let count = outline.count
        let normals2: [SIMD2<Float>] = outline.indices.map { i in
            let t = simd_normalize(outline[(i + 1) % count] - outline[(i + count - 1) % count])
            let nn = SIMD2(t.y, -t.x)
            return simd_dot(nn, outline[i]) >= 0 ? nn : -nn
        }
        // Silicone moulded a mid blue, long since greyed under the soil it walked in: a dusty
        // grey-blue where the dust is thin, caked soil on the bottom, the lower rim and in blotches up
        // the sides. (A clean blue read as a pastel plastic band round the shoe.)
        // A greyed, dusty blue: silicone rubber, not a toy's saturated plastic.
        let blue = SIMD3<Float>(0.084, 0.098, 0.134)
        let caked = ItemWeather.dustAlbedo * 0.85 / 0.92
        let soleLo: Float = 0.008, soleHi: Float = 0.034

        // `crowns`: the tread bars, whose crowns were scuffed cleaner on every step.
        func soleTone(_ g: MeshGeometry, crowns: Bool = false) -> MeshGeometry {
            var out = g
            for i in out.vertices.indices {
                let p = out.vertices[i].position, nn = out.vertices[i].normal
                // The soil texture planar in metres: across the bottom from below, round the sides.
                out.vertices[i].uv0 = (abs(nn.y) > 0.7 ? SIMD2(p.x, p.z) : SIMD2(p.x + p.z, p.y)) / ItemTextures.soleUVScale
                let d = 1 - ItemTextures.smooth01((p.y - 0.004) / 0.024)
                let mottle = Noise.perlin(p.x * 70, p.z * 70 + p.y * 50, seed: seed)
                let blotch = Noise.perlin(p.x * 16 + 2.3, p.z * 16 - p.y * 11, seed: seed &+ 9)
                var k = min(0.85, max(0.2, 0.25 + 0.42 * d + 0.5 * blotch + 0.15 * mottle))
                // The crowns were scuffed on every step but carry a film of the dust since: grey-blue, not
                // clean. (The soil packed between them is its own geometry; with the film any heavier the
                // tread read as plain grey.)
                if crowns { k = min(k, 0.3 + 0.35 * ItemTextures.smooth01(p.y / 0.006) + 0.5 * blotch + 0.2 * mottle) }
                out.vertices[i].color = ColorMath.packRGBA8(SIMD4(simd_mix(blue, caked, SIMD3(repeating: max(0, k))), 1))
            }
            return out
        }
        // The sole: rings round the outline (a rounded bottom edge, straight sides, a rolled top
        // edge where the upper is bonded), closed underneath.
        let rings: [(inset: Float, y: Float)] = [(0.011, soleLo), (0.0045, soleLo + 0.0012), (0.0012, soleLo + 0.0045), (0, soleLo + 0.0095),
                                                 (0, soleHi - 0.0065), (0.0008, soleHi - 0.002), (0.0035, soleHi + 0.001)]
        var sole = IG.gridSurface(nu: count, nv: rings.count - 1, uvScale: SIMD2(1.2, 0.03),
                                  outward: { SIMD3($0.x * 0.3, 0, $0.z) }) { u, v in
            let i = Int((u * Float(count)).rounded()) % count
            let r = rings[Int((v * Float(rings.count - 1)).rounded())]
            let p = outline[i] - normals2[i] * r.inset
            return SIMD3(p.x, r.y, p.y)
        }
        sole.append(fan(outline.indices.map { outline[$0] - normals2[$0] * rings[0].inset }, y: soleLo, up: false))
        b.add(soleTone(sole), m.rubber)
        // Tread: 13 bars across inside a smooth margin (the print's ribs), soft-edged silicone worn
        // round at their edges and unevenly down (the ball and heel more than the waist), their crowns
        // scuffed: the soil sits on their flanks and between them.
        let bars = 13
        let pitch = (len - 0.05) / Float(bars)
        for k in 0..<bars {
            let x = -len / 2 + 0.025 + (Float(k) + 0.5) * pitch
            let half = min(halfWidth(x - pitch * 0.25), halfWidth(x + pitch * 0.25)) - 0.014
            guard half > 0.012 else { continue }
            let u = (x + len / 2) / len
            let wear = 0.0012 * (exp(-pow((u - 0.72) / 0.12, 2)) + 0.7 * exp(-pow((u - 0.15) / 0.1, 2))) + 0.0005 * rng.range(0, 1)
            let w = pitch * rng.range(0.25, 0.29)
            // Each rib its own length (the ends worn and torn back a few millimetres) and a little skewed.
            let za = -half + rng.range(0, 0.007), zb = half - rng.range(0, 0.007)
            var bar = Soft.box(SIMD3(x - w, wear, za), SIMD3(x + w, soleLo + 0.002, zb), radius: 0.0036, arc: 3)
            let skew = rng.range(-0.06, 0.06)
            for i in bar.vertices.indices { bar.vertices[i].position.x += skew * bar.vertices[i].position.z }
            IG.lumpy(&bar, seed: seed &+ UInt32(50 + k), amount: 0.0004, scale: 140)
            b.add(soleTone(bar, crowns: true), m.rubber)
        }
        var margin: [SIMD3<Float>] = []
        for i in stride(from: 0, to: count, by: 2) {
            let p = outline[i] - normals2[i] * 0.0075
            margin.append(SIMD3(p.x, 0.0045, p.y))
        }
        b.add(soleTone(IG.ring(margin, radius: 0.0045)), m.rubber)
        // Regolith packed between the bars: a lumpy cake of soil, unevenly: some grooves packed almost
        // to the crowns, some half empty, clods standing proud here and there and spilling over a bar,
        // thicker towards the ball and heel. Shaded as the soil (it is soil), and grey as the soil is:
        // the fine soil pressed into a tread is a little lighter than the ground it came from. (Filled
        // to a third of the grooves, in a dark tone, the tread drew as an ice-cube tray of blue bars
        // over black slots under the low sun.)
        do {
            let x0 = -len / 2 + 0.013, x1 = len / 2 - 0.013
            let inside: (Float, Float) -> Bool = { x, z in abs(z) < halfWidth(x) - 0.0105 }
            let cu = 96, cv = 32
            var cake = IG.gridSurface(nu: cu, nv: cv, uvScale: SIMD2(1, 1),
                                      keep: { iu, iv in
                                          let xa = x0 + (x1 - x0) * Float(iu) / Float(cu), xb = x0 + (x1 - x0) * Float(iu + 1) / Float(cu)
                                          let za = -hw + 2 * hw * Float(iv) / Float(cv), zb = -hw + 2 * hw * Float(iv + 1) / Float(cv)
                                          return inside(xa, za) && inside(xb, za) && inside(xa, zb) && inside(xb, zb)
                                      },
                                      outward: { _ in SIMD3(0, -1, 0) }) { u, v in
                let x = x0 + (x1 - x0) * u, z = -hw + 2 * hw * v
                let uu = (x + len / 2) / len
                // How full the grooves are: patches over a few centimetres, fuller under the ball and heel.
                let fill = ItemTextures.smooth01(0.45 + 0.9 * Noise.perlin(x * 22 + 1, z * 22, seed: seed &+ 34)
                                                 + 0.25 * (exp(-pow((uu - 0.72) / 0.15, 2)) + exp(-pow((uu - 0.15) / 0.12, 2))))
                let lump = Noise.perlin(x * 60 + 3, z * 60, seed: seed &+ 31) + 0.45 * Noise.perlin(x * 210, z * 210 + 5, seed: seed &+ 32)
                let clod = 0.006 * max(0, Noise.perlin(x * 70 + 7, z * 70 - 2, seed: seed &+ 35) - 0.2)
                let surface = 0.0075 - 0.0062 * fill - 0.0012 * lump - clod
                return SIMD3(x, min(soleLo - 0.0003, max(-0.0022, surface)), z)
            }
            for i in cake.vertices.indices {
                let p = cake.vertices[i].position
                cake.vertices[i].uv0 = SIMD2(p.x, p.z)
                let k = 0.88 + 0.12 * Noise.perlin(p.x * 50, p.z * 50 + 7, seed: seed &+ 33)
                cake.vertices[i].color = ColorMath.packRGBA8(SIMD4(SIMD3(repeating: k), 1))
            }
            b.add(cake, m.dust)
        }

        // The upper: sections across the foot from the outer base (v = 0) over the top to the inner
        // base (v = 1), heel (u = 0) to toe (u = 1), closed at both ends where the width is 0.
        let y0 = soleHi - 0.003
        func topHeight(_ x: Float) -> Float {
            let u = (x + len / 2) / len
            return 0.18 - 0.1 * smooth(0.38, 0.97, u)
        }
        let lean: Float = (rng.chance(0.5) ? 1 : -1) * rng.range(0.026, 0.042)
        let sag = rng.range(0.055, 0.08)
        // Creases where the cloth was flexed and where the empty upper folded as it fell: a dozen
        // discrete folds, each a ridge with a shallow valley either side, fading out at its ends; most
        // run across the foot (over the instep and toe), the shaft's slant down its sides. Positions in
        // the cloth's own metres: x along the foot, y round the section from the top's centreline.
        struct Crease { var c: SIMD2<Float>; var dir: SIMD2<Float>; var half: Float; var w: Float; var amp: Float }
        var creases: [Crease] = []
        for k in 0..<22 {
            let onShaft = k < 8
            let cx = onShaft ? rng.range(-0.16, -0.04) : rng.range(-0.05, 0.14)
            let cy = rng.range(-0.12, 0.12)
            let slant: Float = onShaft ? rng.range(0.45, 1.0) * (rng.chance(0.5) ? 1 : -1) : rng.range(-0.4, 0.4)
            let a = slant + .pi / 2
            creases.append(Crease(c: SIMD2(cx, cy), dir: SIMD2(cos(a), sin(a)), half: rng.range(0.03, 0.07),
                                  w: rng.range(0.005, 0.012), amp: rng.range(0.003, 0.0075) * (rng.chance(0.72) ? 1 : -1)))
        }
        func creaseOffset(_ sx: Float, _ sy: Float) -> Float {
            var d: Float = 0
            for c in creases {
                let q = SIMD2(sx, sy) - c.c
                let a = simd_dot(q, c.dir) / c.half
                guard abs(a) < 1 else { continue }
                let bb = (q.y * c.dir.x - q.x * c.dir.y) / c.w
                guard abs(bb) < 3.5 else { continue }
                let fade = 1 - a * a
                d += c.amp * fade * fade * (1 - 0.9 * bb * bb) * exp(-bb * bb)
            }
            return d
        }
        // The toe cap, unfilled, pushed in on one side.
        let dentAt = SIMD2<Float>(rng.range(0.09, 0.12), rng.chance(0.5) ? 0.06 : -0.06)
        let nu = 150, nv = 88
        // The cuff: the opening over the heel half, in grid cells.
        let cutU0 = 10, cutU1 = 50, cutV0 = 25, cutV1 = 63
        func rawUpper(_ u: Float, _ v: Float) -> SIMD3<Float> {
            let x = -len / 2 + len * u
            let w = halfWidth(x) * 0.985
            let h = topHeight(x) - y0
            let th = v * .pi
            let s = sin(th), c = cos(th)
            // A rounded section, fullest a third of the way up, narrowing over the top: soft cloth over
            // no foot, so no straight walls or crisp shoulder.
            let rise = pow(s, 0.78)
            var p = SIMD3<Float>(x, y0 + h * rise, -w * c * (1 + 0.14 * s) * (1 - 0.22 * rise * rise))
            // Empty: the shaft sags and leans over, the cuff falls in.
            let shaft = 1 - smooth(0.28, 0.6, u)
            p.y -= shaft * sag * pow(s, 2.2)
            let t = (p.y - y0) / 0.15
            p.z += shaft * lean * t * t
            p.z *= 1 - 0.24 * shaft * pow(s, 4)
            // The instep sinks between the shaft and the toe cap.
            p.y -= 0.012 * smooth(0.36, 0.5, u) * (1 - smooth(0.62, 0.8, u)) * pow(s, 3)
            let normal = simd_normalize(SIMD3<Float>(0, s, -c))
            let sy = (v - 0.5) * 0.3
            var d = creaseOffset(x, sy) * smooth(0.04, 0.25, s)
            // Long soft folds down the sides where the empty upper sagged outwards.
            let side = (1 - pow(s, 2)) * smooth(0.1, 0.3, u) * (1 - smooth(0.75, 0.95, u))
            d += 0.004 * side * sin(2 * .pi * (p.y - y0) / 0.05 + 1.6 * Noise.perlin(x * 7, c, seed: seed &+ 8))
            // The toe-cap dent and the cloth's general unevenness.
            let dq = SIMD2(x, sy) - dentAt
            d -= 0.009 * exp(-simd_length_squared(dq / SIMD2(0.035, 0.03)))
            d += 0.0032 * Noise.perlin(x * 8 + 4, th * 1.1, seed: seed &+ 4) * s + 0.0006 * Noise.perlin(x * 45, sy * 45, seed: seed &+ 14)
            return p + normal * d
        }
        // The cloth itself is sampled finely enough (2–3 mm cells) to fold softly; what read as hard flat
        // facets on it were the tongue and straps, rigid boards standing off the slumped upper. They are
        // now surfaces lying on the upper (`onUpper`, below).
        func upperPoint(_ u: Float, _ v: Float) -> SIMD3<Float> { rawUpper(u, v) }
        let keepUpper: (Int, Int) -> Bool = { iu, iv in !(iu >= cutU0 && iu < cutU1 && iv >= cutV0 && iv < cutV1) }
        let upper = IG.gridSurface(nu: nu, nv: nv, uvScale: SIMD2(len, 0.3) / ItemTextures.chromelUVScale,
                                   keep: keepUpper, outward: { SIMD3(0, $0.y - y0 * 0.5, $0.z) }, upperPoint)
        var tinted = upper
        // The weave laid on by arc length over the cloth itself: along the foot on each line of the grid,
        // and round each section, both measured from the middle. Each texel then covers the same patch
        // of cloth everywhere, the toe cap and the steep sides included; with a projection (x along the
        // foot, height plus |z| round it) the toe's front, square to x, stretched the weave into streaks,
        // and the tangents left from the grid's own uvs turned the weave's relief the wrong way there.
        let weaveUV = relaxedUVs(tinted.vertices.map(\.position), columns: nu + 1, rows: nv + 1)
        for i in tinted.vertices.indices {
            let p = tinted.vertices[i].position
            tinted.vertices[i].uv0 = weaveUV[i] / ItemTextures.chromelUVScale
            // Soil walked and kicked into the weave: caked on the lower few centimetres, the welt and
            // the toe, its upper edge ragged where it splashed; ground in all over, so the metal shows
            // as a dull silver only on the crowns of the folds and in scuffed patches.
            let u = (p.x + len / 2) / len
            let blotch = Noise.perlin(p.x * 18 + 1, p.z * 18 + p.y * 12, seed: seed &+ 5)
            let fine = Noise.perlin(p.x * 70 + 3, p.z * 70 - p.y * 55, seed: seed &+ 12)
            let line = 0.05 + 0.035 * blotch + 0.03 * smooth(0.72, 1, u)
            let low = 1 - ItemTextures.smooth01((p.y - y0 - line) / 0.04 + 0.5)
            let grime = min(0.93, max(0.12, 0.22 + 0.62 * low + 0.18 * blotch + 0.08 * fine + 0.12 * smooth(0.8, 1, u)))
            tinted.vertices[i].color = ColorMath.packRGBA8(SIMD4(simd_mix(SIMD3(1, 0.99, 0.97), SIMD3(0.27, 0.262, 0.248),
                                                                          SIMD3(repeating: grime)), 1))
        }
        tinted.generateTangents()
        b.add(tinted, m.chromel)
        // Inside: the back of the cloth and the insole, in their own shade.
        b.add(IG.tint(IG.underside(tinted, thickness: 0.0035), SIMD3(0.22, 0.22, 0.21)), m.chromel)
        b.add(IG.tint(fan(outline.indices.map { outline[$0] * SIMD2(0.97, 0.9) - normals2[$0] * 0.004 }, y: y0 + 0.002, up: true),
                      SIMD3(0.12, 0.12, 0.12)), m.rubber)
        func grid(_ iu: Int, _ iv: Int) -> SIMD3<Float> { upperPoint(Float(iu) / Float(nu), Float(iv) / Float(nv)) }
        func surfaceNormal(_ u: Float, _ v: Float) -> SIMD3<Float> {
            let du = upperPoint(min(u + 0.008, 1), v) - upperPoint(max(u - 0.008, 0), v)
            let dv = upperPoint(u, min(v + 0.008, 1)) - upperPoint(u, max(v - 0.008, 0))
            var nn = simd_normalize(simd_cross(du, dv))
            let th = v * .pi
            if simd_dot(nn, SIMD3(0, sin(th), -cos(th))) < 0 { nn = -nn }
            return nn
        }
        // Seams: the welt where the upper is bonded and stitched to the sole, a rolled bead of binding
        // tape all round, and the toe cap's seam across the foot; each with its row of stitches.
        let thread = SIMD3<Float>(0.2, 0.195, 0.185)
        func stitchRow(_ path: [SIMD3<Float>], _ normals: [SIMD3<Float>], lift: Float, spacing: Float = 0.0055) -> MeshGeometry {
            var g = MeshGeometry()
            var acc: Float = 0
            for i in 1..<path.count {
                let a = path[i - 1], bp = path[i]
                let l = simd_distance(a, bp)
                guard l > 1e-5 else { continue }
                var s = spacing - acc
                while s < l {
                    let q = a + (bp - a) * (s / l)
                    let t = (bp - a) / l
                    let nn = simd_normalize(normals[i - 1] + normals[i])
                    g.append(Shapes.cylinder(from: q - t * 0.0016 + nn * lift, to: q + t * 0.0016 + nn * lift, radius: 0.0006, segments: 4))
                    s += spacing
                }
                acc = l - (s - spacing)
            }
            return g
        }
        for side in [Float(0.012), 0.988] {
            var welt: [SIMD3<Float>] = [], weltN: [SIMD3<Float>] = []
            for k in 0...90 {
                let u = 0.02 + 0.96 * Float(k) / 90
                welt.append(upperPoint(u, side)); weltN.append(surfaceNormal(u, side))
            }
            var bead = Soft.tube(zip(welt, weltN).map { $0 + $1 * 0.0008 }, radius: 0.0024, sides: 6, caps: false)
            IG.lumpy(&bead, seed: seed &+ 40, amount: 0.0005, scale: 90)
            b.add(IG.tint(IG.scaleUV(bead, ItemTextures.fabricUVScale), M.dustyWhiteDeep * 0.45), m.fabric)
            var row: [SIMD3<Float>] = [], rowN: [SIMD3<Float>] = []
            let vs = side < 0.5 ? side + 0.03 : side - 0.03
            for k in 0...90 {
                let u = 0.03 + 0.94 * Float(k) / 90
                row.append(upperPoint(u, vs)); rowN.append(surfaceNormal(u, vs))
            }
            b.add(IG.tint(stitchRow(row, rowN, lift: 0.0004), thread), m.webbing)
        }
        do {
            let ut: Float = 0.8
            var row: [SIMD3<Float>] = [], rowN: [SIMD3<Float>] = []
            for k in 0...40 {
                let v = 0.05 + 0.9 * Float(k) / 40
                row.append(upperPoint(ut, v)); rowN.append(surfaceNormal(ut, v))
            }
            b.add(IG.tint(Soft.tube(zip(row, rowN).map { $0 + $1 * 0.0006 }, radius: 0.0012, sides: 5, caps: false), SIMD3(0.5, 0.49, 0.47)), m.chromel)
            b.add(IG.tint(stitchRow(row.map { $0 - SIMD3(0.004, 0, 0) }, rowN, lift: 0.0004), thread), m.webbing)
        }
        // The rolled Beta-cloth collar round the opening.
        var rim: [SIMD3<Float>] = []
        for iu in cutU0..<cutU1 { rim.append(grid(iu, cutV0)) }
        for iv in cutV0..<cutV1 { rim.append(grid(cutU1, iv)) }
        for iu in stride(from: cutU1, to: cutU0, by: -1) { rim.append(grid(iu, cutV1)) }
        for iv in stride(from: cutV1, to: cutV0, by: -1) { rim.append(grid(cutU0, iv)) }
        var collar = Soft.loop(rim, radius: 0.0062, bend: 0.012, sides: 7)
        IG.lumpy(&collar, seed: seed &+ 6, amount: 0.0018, scale: 60)
        b.add(IG.tint(IG.scaleUV(collar, ItemTextures.fabricUVScale), M.dustyWhite * 0.8), m.fabric)
        // A layer sewn onto the upper (the tongue, the webbing): a sheet over the (u, v) rectangle of the
        // upper, `lift` m proud of the cloth in the middle and tucked down to it at its edges, bending
        // with every fold of the upper as soft webbing does. (Straight boards laid along the slumped
        // cloth stood off it in flat planks with hard edges and read as folded card.) uvs in metres.
        func onUpper(_ u0: Float, _ u1: Float, _ v0: Float, _ v1: Float, lift: Float, cu: Int, cv: Int) -> MeshGeometry {
            var length: Float = 0
            for k in 1...cv {
                length += simd_distance(upperPoint((u0 + u1) / 2, v0 + (v1 - v0) * Float(k) / Float(cv)),
                                        upperPoint((u0 + u1) / 2, v0 + (v1 - v0) * Float(k - 1) / Float(cv)))
            }
            return IG.gridSurface(nu: cu, nv: cv, uvScale: SIMD2((u1 - u0) * len, length),
                                  outward: { SIMD3(0, $0.y - y0 * 0.5, $0.z) }) { a, c in
                let u = u0 + (u1 - u0) * a, v = v0 + (v1 - v0) * c
                let ramp = ItemTextures.smooth01(min(a, 1 - a) * Float(cu) / 1.2) * ItemTextures.smooth01(min(c, 1 - c) * Float(cv) / 1.2)
                return upperPoint(u, v) + surfaceNormal(u, v) * lift * (0.25 + 0.75 * ramp)
            }
        }
        // Tongue: a Beta-cloth flap from the front of the opening down over the instep.
        let tongueU0 = Float(cutU1 - 2) / Float(nu)
        var tg = onUpper(tongueU0, tongueU0 + 0.2, 0.39, 0.61, lift: 0.0026, cu: 16, cv: 12)
        IG.lumpy(&tg, seed: seed &+ 7, amount: 0.0008, scale: 40)
        b.add(IG.tint(IG.scaleUV(tg, ItemTextures.fabricUVScale), M.dustyWhite * 0.85), m.fabric)
        // The latching straps over the instep: thick Beta webbing following the upper. The first is
        // still through its wire buckle on the outer side and snapped near its end on the inner side;
        // the second was unbuckled to pull the shoe off and is returned for the placement to lay loose.
        var loose: [SIMD3<Float>] = [], looseN: [SIMD3<Float>] = []
        for (k, u) in [Float(0.47), 0.62].enumerated() {
            var path: [SIMD3<Float>] = [], pathN: [SIMD3<Float>] = []
            for j in 0...18 {
                let v = 0.97 - 0.94 * Float(j) / 18
                let nn = surfaceNormal(u, v)
                path.append(upperPoint(u, v) + nn * 0.0055); pathN.append(nn)
            }
            if k == 1 { loose = path; looseN = pathN; continue }
            let du = 0.013 / len
            var strap = onUpper(u - du, u + du, 0.03, 0.97, lift: 0.0052, cu: 6, cv: 48)
            IG.lumpy(&strap, seed: seed &+ UInt32(20 + k), amount: 0.0004, scale: 50)
            b.add(IG.tint(strap, M.dustyWhiteDeep * 0.8), m.webbing)
            // The buckle: a rounded wire frame standing proud of the strap, its centre bar under it.
            let vb: Float = 0.17
            let nb = surfaceNormal(u, vb)
            let along = simd_normalize(upperPoint(u, vb + 0.02) - upperPoint(u, vb - 0.02))
            let across = simd_normalize(simd_cross(nb, along))
            let c0 = upperPoint(u, vb) + nb * 0.0075
            let frame = [c0 + along * 0.011 + across * 0.0165, c0 - along * 0.011 + across * 0.0165,
                         c0 - along * 0.011 - across * 0.0165, c0 + along * 0.011 - across * 0.0165]
            b.add(Soft.loop(frame, radius: 0.0015, bend: 0.0035, sides: 6), m.aluminium)
            b.add(Shapes.cylinder(from: c0 + along * 0.003 - across * 0.0165 - nb * 0.0015,
                                  to: c0 + along * 0.003 + across * 0.0165 - nb * 0.0015, radius: 0.0013, segments: 6), m.aluminium)
            // The snap: a domed stud near the strap's free end.
            let vs: Float = 0.8
            let ns = surfaceNormal(u, vs)
            let stud = Shapes.lathe([SIMD2(0, 0), SIMD2(0.0068, 0), SIMD2(0.0072, 0.0015), SIMD2(0.0058, 0.0035), SIMD2(0, 0.0042)], segments: 14)
            b.add(stud.transformed(by: IG.translation(upperPoint(u, vs) + ns * 0.0048) * simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: ns))),
                  m.brightMetal)
        }
        // The empty buckle of the loose strap, flat against the upper.
        do {
            let u: Float = 0.62, vb: Float = 0.2
            let nb = surfaceNormal(u, vb)
            let along = simd_normalize(upperPoint(u, vb + 0.02) - upperPoint(u, vb - 0.02))
            let across = simd_normalize(simd_cross(nb, along))
            let c0 = upperPoint(u, vb) + nb * 0.003
            let frame = [c0 + along * 0.011 + across * 0.0165, c0 - along * 0.011 + across * 0.0165,
                         c0 - along * 0.011 - across * 0.0165, c0 + along * 0.011 - across * 0.0165]
            b.add(Soft.loop(frame, radius: 0.0015, bend: 0.0035, sides: 6), m.aluminium)
        }
        // Heel pull tab: a folded webbing loop stitched to the back of the collar.
        let heelTop = grid(3, nv / 2)
        b.add(IG.tint(Soft.box(SIMD3(heelTop.x - 0.006, heelTop.y - 0.04, -0.011), SIMD3(heelTop.x + 0.003, heelTop.y + 0.014, 0.011),
                               radius: 0.003, arc: 2), M.dustyWhiteDeep * 0.8), m.webbing)
        return Overshoe(batch: b, strap: loose, strapNormals: looseN)
    }

    /// Lays an overshoe's loose strap (`Overshoe.strap`, local) on the placed shoe (`transform`):
    /// over the upper from its anchor, and off the shoe at whichever end hangs lower, falling to the
    /// soil and lying on it, curling a little. World space.
    static func looseStrap(_ shoe: Overshoe, _ transform: simd_float4x4, terrain: LunarTerrain, seed: UInt32) -> MeshGeometry {
        func world(_ p: SIMD3<Float>) -> SIMD3<Float> { let q = transform * SIMD4(p, 1); return SIMD3(q.x, q.y, q.z) }
        func dir(_ v: SIMD3<Float>) -> SIMD3<Float> { let q = transform * SIMD4(v, 0); return SIMD3(q.x, q.y, q.z) }
        var path = shoe.strap.map(world)
        var normals = shoe.strapNormals.map(dir)
        func clearance(_ p: SIMD3<Float>) -> Float { p.y - terrain.height(x: p.x, z: p.z) }
        if clearance(path[0]) < clearance(path[path.count - 1]) { path.reverse(); normals.reverse() }
        // Webbing is stiff across its width and lies taut: it bridges the groove above the welt instead of
        // following the upper into it (a jog in the band). String-pulling: each point moves towards the
        // midpoint of its neighbours, outwards or along the surface but never in.
        for _ in 0..<24 {
            var q = path
            for i in 1..<(path.count - 1) {
                let d = (path[i - 1] + path[i + 1]) / 2 - path[i]
                let n = simd_normalize(normals[i])
                q[i] = path[i] + d - n * min(0, simd_dot(d, n))
            }
            path = q
        }
        // Its face follows the upper's normal (with the shoe's up alone, its width flipped where the
        // strap runs down the side of an upright shoe: a jog in the band).
        var g = band(path, normals: normals.map { simd_normalize($0) }, width: 0.026, thickness: Strap.thickness, cup: 0.0006)
        // The free end: where the strap leaves the shoe, out along its last direction and down.
        let end = path[path.count - 1]
        var out = SIMD2(end.x - path[path.count - 3].x, end.z - path[path.count - 3].z)
        let nEnd = normals[normals.count - 1]
        out += SIMD2(nEnd.x, nEnd.z) * 0.6
        if simd_length(out) < 1e-4 { out = SIMD2(1, 0) }
        out = simd_normalize(out)
        if clearance(end) < 0.09 {
            var tail: [SIMD3<Float>] = [end], tailN: [SIMD3<Float>] = [simd_normalize(nEnd)]
            let hangN = simd_normalize(SIMD3(out.x, 0, out.y) + SIMD3(0, 0.3, 0))
            var a = atan2(out.y, out.x)
            var q = SIMD2(end.x, end.z)
            let h0 = clearance(end)
            let curl = 6 + 8 * Noise.perlin(Float(seed % 97) * 0.37, 0.5, seed: seed)
            // The drawn ground under a point: the higher of the exact surface and the mesh's smoothed one.
            func ground(_ p: SIMD2<Float>) -> Float {
                max(terrain.height(x: p.x, z: p.y), terrain.height(x: p.x, z: p.y, footprint: 0.05))
            }
            let hw = Strap.width / 2, ht = Strap.thickness / 2
            // Limp: it hangs nearly straight down off the shoe, twisting a little as it goes, bends over
            // onto the soil and lies on it, curling, in small waves where it buckled. Lying, it rests on
            // the soil under both its edges (tilted across to them) and clears it everywhere under its
            // width: it lies on the ground, not through it.
            let drop = max(0.025, h0 * 0.9)
            var s: Float = 0
            for k in 1...56 {
                let lying = ItemTextures.smooth01(s / drop)
                let step: Float = 0.0032
                s += step
                a += curl * step * lying
                q += SIMD2(cos(a), sin(a)) * step * (0.25 + 0.75 * lying)
                let across = SIMD2(-sin(a), cos(a))
                let gl = ground(q + across * hw), gr = ground(q - across * hw), gc = ground(q)
                let slope = (gl - gr) / (2 * hw)
                let rest = max((gl + gr) / 2, gc) + ht + Strap.clear
                let wave = 0.0016 * max(0, sin(s * 95 + Float(seed % 7))) * lying
                let y = rest + wave + max(0, end.y - rest) * (1 - lying)
                tail.append(SIMD3(q.x, y, q.y))
                // Its face turns from the shoe's side (hanging, facing out, with a quarter twist in the drop)
                // to the ground's (lying).
                let twist = Strap.twist * sin(.pi * min(1, s / drop)) * (1 - lying)
                let hang = simd_normalize(simd_mix(k < 4 ? simd_normalize(nEnd) : hangN, SIMD3(across.x, 0, across.y),
                                                   SIMD3(repeating: twist)))
                let lie = simd_normalize(SIMD3(0, 1, 0) - SIMD3(across.x, 0, across.y) * slope)
                tailN.append(simd_normalize(simd_mix(hang, lie, SIMD3(repeating: lying))))
                if s > drop + 0.12 { break }
            }
            g.append(band(tail, normals: tailN, width: Strap.width, thickness: Strap.thickness, cup: 0.0009))
        }
        // The webbing's dust: soil ground in along the lying tail and in patches, the twill's weave
        // showing through a dull, mottled grey-white (one flat tint read as a paper ribbon).
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let lowness = 1 - ItemTextures.smooth01((p.y - terrain.height(x: p.x, z: p.z)) / 0.03)
            let n = Noise.perlin(p.x * 90 + p.y * 40, p.z * 90, seed: seed &+ 9)
            let k = 0.85 + 0.18 * n - 0.25 * lowness
            g.vertices[i].color = ColorMath.packRGBA8(SIMD4(M.dustyWhiteDeep * 0.72 * k, 1))
        }
        return g
    }

    /// The loose strap's webbing: `width` × `thickness`, `clear` m over the soil where it lies, up to
    /// `twist` (a fraction of a quarter turn) where it hangs off the shoe.
    enum Strap {
        static let width: Float = 0.025, thickness: Float = 0.0032, clear: Float = 0.0006, twist: Float = 0.45
    }

    /// Woven webbing swept along `path`, its broad face along `normals`: a flat band with rounded edges
    /// (a superellipse section, smooth normals), cupped across its width by `cup` m (edges up). uvs in
    /// metres: across the band, along it.
    static func band(_ path: [SIMD3<Float>], normals: [SIMD3<Float>], width: Float, thickness: Float, cup: Float = 0,
                     sides: Int = 16) -> MeshGeometry {
        var g = MeshGeometry()
        guard path.count >= 2 else { return g }
        let hw = width / 2, ht = thickness / 2
        var section: [(SIMD2<Float>, Float)] = []
        var around: Float = 0
        for k in 0...sides {
            let th = Float(k) / Float(sides) * 2 * .pi
            let c = cos(th), s = sin(th)
            var q = SIMD2<Float>((c < 0 ? -1 : 1) * hw * sqrt(abs(c)), (s < 0 ? -1 : 1) * ht * sqrt(abs(s)))
            q.y += cup * (q.x / hw) * (q.x / hw)
            if let last = section.last { around += simd_distance(q, last.0) }
            section.append((q, around))
        }
        var length: Float = 0
        var lastSide = SIMD3<Float>(1, 0, 0)
        for i in path.indices {
            let t = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)])
            if i > 0 { length += simd_distance(path[i], path[i - 1]) }
            var side = simd_cross(normals[min(i, normals.count - 1)], t)
            side = simd_length_squared(side) > 1e-8 ? simd_normalize(side) : lastSide
            if i > 0 && simd_dot(side, lastSide) < 0 { side = -side }
            lastSide = side
            let n = simd_cross(t, side)
            for (q, u) in section {
                g.vertices.append(Vertex(position: path[i] + side * q.x + n * q.y, normal: n, tangent: SIMD4(t, 1), uv0: SIMD2(u, length)))
            }
        }
        let ring = UInt32(sides + 1)
        for i in 0..<UInt32(path.count - 1) {
            for k in 0..<UInt32(sides) {
                let a = i * ring + k, b = a + 1, c = a + ring, d = c + 1
                g.indices += [a, b, d, a, d, c]
            }
        }
        // Make every face point out of the band (the section's turn depends on the frame's handedness).
        var outward = 0
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let p0 = g.vertices[Int(g.indices[t])].position, p1 = g.vertices[Int(g.indices[t + 1])].position
            let p2 = g.vertices[Int(g.indices[t + 2])].position
            let centre = path[Int(g.indices[t]) / Int(ring)]
            outward += simd_dot(simd_cross(p1 - p0, p2 - p0), (p0 + p1 + p2) / 3 - centre) >= 0 ? 1 : -1
        }
        if outward < 0 {
            for t in stride(from: 0, to: g.indices.count - 2, by: 3) { g.indices.swapAt(t + 1, t + 2) }
        }
        IG.recomputeNormals(&g, weld: 1e-6)
        return g
    }

    /// Arc-length uvs (metres) over a grid of points (`columns` × `rows`, row-major): u the distance
    /// along each row from the middle column, v the distance along each column from the middle row.
    static func arcLengthUVs(_ p: [SIMD3<Float>], columns: Int, rows: Int) -> [SIMD2<Float>] {
        var uv = [SIMD2<Float>](repeating: .zero, count: p.count)
        for j in 0..<rows {
            var acc: Float = 0
            for i in 0..<columns {
                if i > 0 { acc += simd_distance(p[j * columns + i], p[j * columns + i - 1]) }
                uv[j * columns + i].x = acc
            }
            let mid = uv[j * columns + columns / 2].x
            for i in 0..<columns { uv[j * columns + i].x -= mid }
        }
        for i in 0..<columns {
            var acc: Float = 0
            for j in 0..<rows {
                if j > 0 { acc += simd_distance(p[j * columns + i], p[(j - 1) * columns + i]) }
                uv[j * columns + i].y = acc
            }
            let mid = uv[(rows / 2) * columns + i].y
            for j in 0..<rows { uv[j * columns + i].y -= mid }
        }
        return uv
    }

    /// Arc-length uvs (`arcLengthUVs`) relaxed towards a map without shear: each grid edge is asked to
    /// map to its own length along a frame of the surface (round the section, and square to that across
    /// it), solved in least squares by over-relaxed Gauss–Seidel from the arc-length start. Measured
    /// along each line of the grid on its own, the uvs sheared where the lines of the grid cross
    /// obliquely (over the toe cap), and the weave stretched one way there.
    static func relaxedUVs(_ p: [SIMD3<Float>], columns: Int, rows: Int, iterations: Int = 240) -> [SIMD2<Float>] {
        var uv = arcLengthUVs(p, columns: columns, rows: rows)
        func at(_ i: Int, _ j: Int) -> Int { j * columns + i }
        // A frame at each vertex: e2 along the section (the grid's columns), e1 square to it in the surface.
        var e1 = [SIMD3<Float>](repeating: .zero, count: p.count), e2 = e1
        for j in 0..<rows {
            for i in 0..<columns {
                let a = p[at(min(i + 1, columns - 1), j)] - p[at(max(i - 1, 0), j)]
                let b = p[at(i, min(j + 1, rows - 1))] - p[at(i, max(j - 1, 0))]
                let n = simd_cross(a, b)
                guard simd_length(n) > 1e-10, simd_length(b) > 1e-6 else { continue }
                let f2 = simd_normalize(b)
                var f1 = simd_normalize(simd_cross(f2, n))
                if simd_dot(f1, a) < 0 { f1 = -f1 }
                e1[at(i, j)] = f1; e2[at(i, j)] = f2
            }
        }
        let omega: Float = 1.85
        let offsets = [(-1, 0), (1, 0), (0, -1), (0, 1)]
        for _ in 0..<iterations {
            for j in 0..<rows {
                for i in 0..<columns {
                    let k = at(i, j)
                    var acc = SIMD2<Float>.zero, w: Float = 0
                    for (di, dj) in offsets {
                        let ii = i + di, jj = j + dj
                        guard ii >= 0, ii < columns, jj >= 0, jj < rows else { continue }
                        let q = at(ii, jj)
                        let f1 = e1[k] + e1[q], f2 = e2[k] + e2[q]
                        guard simd_length_squared(f1) > 0.5, simd_length_squared(f2) > 0.5 else { continue }
                        let d = p[k] - p[q]
                        acc += uv[q] + SIMD2(simd_dot(d, simd_normalize(f1)), simd_dot(d, simd_normalize(f2)))
                        w += 1
                    }
                    guard w > 0 else { continue }
                    uv[k] += omega * (acc / w - uv[k])
                }
            }
        }
        let centre = uv[at(columns / 2, rows / 2)]
        return uv.map { $0 - centre }
    }

    /// A flat fan over a closed plan outline (star-shaped about its mean) at height `y`, facing up or down.
    static func fan(_ outline: [SIMD2<Float>], y: Float, up: Bool) -> MeshGeometry {
        var g = MeshGeometry()
        let c = outline.reduce(SIMD2<Float>.zero, +) / Float(max(1, outline.count))
        let n = SIMD3<Float>(0, up ? 1 : -1, 0)
        g.vertices.append(Vertex(position: SIMD3(c.x, y, c.y), normal: n, uv0: c))
        for p in outline { g.vertices.append(Vertex(position: SIMD3(p.x, y, p.y), normal: n, uv0: p)) }
        let k = UInt32(outline.count)
        for i in 0..<k {
            let a = 1 + i, b = 1 + (i + 1) % k
            let e: SIMD2<Float> = outline[Int(i)] - c
            let f: SIMD2<Float> = outline[Int((i + 1) % k)] - c
            // Counter-clockwise seen from +Y faces up (x right, z towards the viewer).
            let ccwFromAbove = e.x * f.y - e.y * f.x < 0
            g.indices += ccwFromAbove == up ? [0, a, b] : [0, b, a]
        }
        g.generateTangents()
        return g
    }

    static func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: LiOH, bags, padding

    /// A lithium hydroxide cartridge: an aluminium can with flanged ends bolted on, the flow
    /// grille in each end plate, a stencilled band and a webbing handle.
    /// Local: axis along Y, base at y = 0 (laid on its side by the caller).
    static func liohCanister(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        let r: Float = 0.085, h: Float = 0.3
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(r - 0.006, 0), SIMD2(r, 0.004), SIMD2(r, 0.036), SIMD2(r - 0.002, 0.04), SIMD2(r - 0.005, 0.042),
                            SIMD2(r - 0.005, h - 0.042), SIMD2(r - 0.002, h - 0.04), SIMD2(r, h - 0.036), SIMD2(r, h - 0.004), SIMD2(r - 0.006, h),
                            SIMD2(0, h)], segments: 36), m.aluminium)
        // End plates with the flow grille and the bolt circle.
        for y in [Float(-0.001), h + 0.001] {
            let s: Float = y < 0 ? -1 : 1
            b.add(IG.tint(Shapes.cylinder(from: SIMD3(0, y, 0), to: SIMD3(0, y + s * 0.004, 0), radius: r - 0.014, segments: 28), SIMD3(0.12, 0.12, 0.12)), m.paint)
            for k in -2...2 {
                let yy = y + s * 0.005
                b.add(Shapes.box(SIMD3(Float(k) * 0.025 - 0.003, min(y, yy), -0.05), SIMD3(Float(k) * 0.025 + 0.003, max(y, yy), 0.05)), m.aluminium)
            }
            for k in 0..<10 {
                let a = Float(k) / 10 * 2 * .pi
                let p = SIMD3<Float>(cos(a) * (r - 0.008), y, sin(a) * (r - 0.008))
                b.add(Shapes.cylinder(from: p, to: p + SIMD3(0, s * 0.004, 0), radius: 0.0045, segments: 6), m.brightMetal)
            }
        }
        // Handle strap along the side.
        b.add(IG.tint(IG.strap([SIMD3(r, 0.05, 0), SIMD3(r + 0.03, 0.1, 0), SIMD3(r + 0.035, h / 2, 0), SIMD3(r + 0.03, h - 0.1, 0), SIMD3(r, h - 0.05, 0)],
                               width: 0.03, thickness: 0.003, up: SIMD3(1, 0, 0)), M.dustyWhiteDeep), m.webbing)
        // Stencilled label band: pale paint with three black lines of lettering on the far side.
        b.add(IG.tint(Shapes.cylinder(from: SIMD3(0, 0.11, 0), to: SIMD3(0, 0.19, 0), radius: r - 0.0035, segments: 36, capped: false), M.dustyWhite * 1.1), m.paint)
        for (k, lw) in [Float(0.06), 0.045, 0.03].enumerated() {
            let y = 0.172 - Float(k) * 0.017
            b.add(Shapes.box(SIMD3(-r - 0.0005, y - 0.003, -lw / 2), SIMD3(-r + 0.004, y + 0.003, lw / 2)), m.black)
        }
        return b
    }

    /// A crumpled white Beta-cloth sack stuffed with trash, its mouth gathered with a drawstring:
    /// rounded, slumped flat where it lies, the cloth folded in sharp creases over the lumps
    /// of what is inside, pleats radiating from the cinched neck, a short frill beyond it and
    /// the cord's two tails with their toggle lying on the soil.
    /// Local: +X from the closed bottom to the gathered mouth, centred on x/z, base at y = 0.
    static func sack(length: Float, radius: Float, height: Float, tone: SIMD3<Float>, _ m: ItemMaterials, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let nu = 72, nv = 64
        let neckAt: Float = 0.78
        let seed = UInt32(truncatingIfNeeded: rng.next())
        let ky = height / (2 * radius)
        func profile(_ u: Float) -> Float {
            if u < neckAt {
                let t = u / neckAt
                let bottom = sqrt(max(0, 1 - pow(1 - min(t / 0.22, 1), 2)))
                let shoulder = 1 - 0.8 * pow(max(0, (t - 0.55) / 0.45), 1.5)
                return max(bottom * shoulder, 0.02)
            }
            let t = (u - neckAt) / (1 - neckAt)
            return 0.2 + 0.2 * sin(min(t / 0.45, 1) * .pi / 2) - (t > 0.45 ? 0.36 * pow((t - 0.45) / 0.55, 1.5) : 0)
        }
        // Maps (axial x, ring radius, angle) to the slumped bag.
        func place(_ x: Float, _ r: Float, _ v: Float) -> SIMD3<Float> {
            var y = r * sin(v) * ky + height / 2
            // The weight of the contents flattens the bottom onto the soil.
            let k: Float = 0.03
            y = 0.5 * (y + sqrt(y * y + k * k)) - 0.5 * k
            let z = r * cos(v) * (1 + 0.14 * (1 - min(y / height, 1)))
            return SIMD3(x, y, z)
        }
        var g = MeshGeometry()
        for iu in 0...nu {
            let u = Float(iu) / Float(nu)
            let x = (u - 0.5) * length
            for iv in 0...nv {
                let v = Float(iv) / Float(nv) * 2 * .pi
                var r = radius * profile(u)
                // Pleats gathered by the drawstring, radiating either side of the neck.
                let neck = exp(-pow((u - neckAt) / 0.07, 2)) + (u > neckAt ? 0.6 : 0)
                let wob = Noise.perlin(u * 6, Float(iv % nv) * 0.37, seed: seed)
                r *= 1 + 0.28 * neck * sin(v * 9 + 2.5 * wob)
                // Slack cloth: large soft dents between the lumps.
                r *= 1 + 0.08 * Noise.perlin(u * 4.3 + 7, cos(v) * 1.6 + sin(v) * 0.9, seed: seed &+ 3)
                let p = place(x, r, v)
                g.vertices.append(Vertex(position: p, normal: simd_normalize(SIMD3(0, p.y - height / 2, p.z) + SIMD3(0, 0.0001, 0)),
                                         uv0: SIMD2(x, v * radius)))
            }
        }
        let row = UInt32(nv + 1)
        for iu in 0..<UInt32(nu) {
            for iv in 0..<UInt32(nv) {
                let a = iu * row + iv, bq = a + 1, c = a + row, d = c + 1
                // Wound outwards (away from the bag's axis).
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(bq)].position, pc = g.vertices[Int(c)].position
                let out = SIMD3<Float>(0, pa.y - height / 2, pa.z)
                if simd_dot(simd_cross(pb - pa, pc - pa), out) >= 0 { g.indices += [a, bq, d, a, d, c] } else { g.indices += [a, c, d, a, d, bq] }
            }
        }
        IG.recomputeNormals(&g)
        IG.lumpy(&g, seed: seed &+ 5, amount: radius * 0.04, scale: 5)
        // Beta cloth is a heavy, soft weave: a few broad, rounded folds where the slack cloth
        // lies over the contents (several mesh rows across), not the sharp creases of paper.
        IG.wrinkle(&g, rng: &rng, count: 9, amount: radius * 0.07, width: 0.032, centre: SIMD3(-length * 0.1, height / 2, 0),
                   extent: SIMD3(length * 0.4, height / 2, radius))
        IG.wrinkle(&g, rng: &rng, count: 8, amount: radius * 0.035, width: 0.018, centre: SIMD3(-length * 0.1, height / 2, 0),
                   extent: SIMD3(length * 0.4, height / 2, radius))
        g = IG.scaleUV(g, ItemTextures.fabricUVScale)
        b.add(IG.tint(g, tone), m.fabric)
        // The drawstring round the neck, its two tails and the toggle.
        let xn = (neckAt - 0.5) * length
        let rn = radius * profile(neckAt) * 1.02
        var ring: [SIMD3<Float>] = []
        for k in 0..<20 { ring.append(place(xn, rn, Float(k) / 20 * 2 * .pi)) }
        b.add(IG.tint(IG.ring(ring, radius: 0.0035), tone * 0.9), m.webbing)
        let knot = place(xn, rn, -0.3)
        let side: Float = rng.chance(0.5) ? 1 : -1
        for (k, sp) in [Float(0.05), 0.11].enumerated() {
            let tail = [knot, knot + SIMD3(0.02, -0.02, side * 0.03), SIMD3(knot.x + 0.04 + sp * 0.3, 0.0035, knot.z + side * (0.06 + sp * 0.2)),
                        SIMD3(knot.x + 0.02 + sp * 0.5, 0.0035, knot.z + side * (0.1 + sp * 0.35)),
                        SIMD3(knot.x - 0.02 + sp * 0.6, 0.0035, knot.z + side * (0.13 + sp * 0.4))]
            b.add(IG.tint(Soft.tube(Soft.rounded(tail, bend: 0.03), radius: 0.0028, sides: 6), tone * 0.9), m.webbing)
            if k == 0 {
                let c = tail[2]
                b.add(Shapes.chamferedBox(size: SIMD3(0.022, 0.012, 0.014), chamfer: 0.003, center: c + SIMD3(0, 0.003, 0)), m.black)
            }
        }
        return b
    }

    /// A beta-cloth bag stuffed with trash: lumpy, creased, seams, an optional closing flap
    /// and webbing handles. Local: centred on x/z, base at y = 0.
    static func bag(size: SIMD3<Float>, flap: Bool, handles: Bool, lumps: Float, _ m: ItemMaterials, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let lo = SIMD3<Float>(-size.x / 2, 0, -size.z / 2), hi = SIMD3<Float>(size.x / 2, size.y, size.z / 2)
        var body = clothBox(lo, hi, radius: min(size.y, size.z) * 0.3, bulge: SIMD3(0.02, 0.03, 0.02), creases: 10, crease: 0.006,
                            lumps: lumps, tone: M.dustyWhite * rng.range(0.92, 1.05), creaseWidth: 0.028, middle: 18, rng: &rng)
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

    /// The Lunar Equipment Conveyor thrown down at the end of the EVA: a flat woven strap,
    /// 2.5 cm wide and a millimetre and a half thick, lying in loose flat loops that ride over
    /// each other where they cross, an edge curling up here and there, its hook at one end.
    /// It came down dusty from being dragged through the soil and lies in more: the vertex
    /// colour carries a grey-tan film over the weave, heavier at the edges and in drifts.
    static func lec(_ m: ItemMaterials, terrain: LunarTerrain, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let it = L.item("lec")
        // A wandering path that stays within the footprint (curls back towards the centre).
        var plan: [SIMD2<Float>] = []
        var p = it.position + L.bearingVector(it.heading + 180) * 0.5
        var a = IG.deg(it.heading)
        let step: Float = 0.02
        let seed = UInt32(truncatingIfNeeded: rng.next())
        for k in 0..<230 {
            let s = Float(k) * step
            let toCentre = it.position - p
            let wantA = atan2(toCentre.x, -toCentre.y)
            // Thrown down, it fell in loose S-bends that swing both ways, a tighter curl or two, a
            // kink where it doubled back (a steady turn one way laid it in round loops that
            // read as rings drawn on the soil).
            var turn = 3.2 * Noise.perlin(s * 0.55, 3.1, seed: seed) + 1.1 * Noise.perlin(s * 2.1, 7.7, seed: seed) + 0.25
            if simd_length(toCentre) > it.radius * 0.72 {
                var da = wantA - a
                while da > .pi { da -= 2 * .pi }
                while da < -.pi { da += 2 * .pi }
                turn += da * 4
            }
            a += turn * step
            p += SIMD2(sin(a), -cos(a)) * step
            plan.append(p)
        }
        // The strap rolls a little about its length (a curled edge), now and then more.
        let roll = plan.indices.map { i -> Float in
            let s = Float(i) * step
            return 0.12 * Noise.perlin(s * 1.3, 11.3, seed: seed &+ 1) + 0.2 * max(0, Noise.perlin(s * 0.6, 4.4, seed: seed &+ 2) - 0.25)
        }
        // Heights: lying flat, the low edge on the soil; where it crosses an earlier pass it
        // rides over it.
        let width: Float = 0.025, thick: Float = 0.0015
        var lift = roll.map { 0.0012 + abs(sin($0)) * width / 2 }
        for j in plan.indices {
            for i in 0..<max(0, j - 8) where simd_distance(plan[i], plan[j]) < 0.028 {
                lift[j] = max(lift[j], lift[i] + 0.003)
            }
        }
        for _ in 0..<4 {
            var s = lift
            for i in 1..<(lift.count - 1) { s[i] = max(lift[i], (lift[i - 1] + lift[i] + lift[i + 1]) / 3) }
            lift = s
        }
        // It rests on the higher of the exact and the drawn (smoothed) ground, so it neither
        // sinks into the mesh nor hangs over prints.
        let path = zip(plan, lift).map { SIMD3($0.0.x, TVCable.restingGround($0.0, terrain) + $0.1, $0.0.y) }
        var strap = IG.strap(path, width: width, thickness: thick, roll: roll)
        // Dust: a film over the weave, drifts of it, the edges and underside caked.
        // Where its upper face lies under a deposit, the dust is drawn as soil (ItemWeather's
        // deposits): flat on the ground, a Lambert strap of the dust's albedo read as a clean white
        // line against the soil whenever the sun was not behind the camera.
        let target = ItemWeather.dustAlbedo / 0.86
        let clean = SIMD3<Float>(0.5, 0.48, 0.44)
        var heavy = [Float](repeating: 0, count: strap.vertices.count)
        for i in strap.vertices.indices {
            let v = strap.vertices[i]
            let q = v.position
            let drift = Noise.perlin(q.x * 7, q.z * 7, seed: seed &+ 9) + 0.5 * Noise.perlin(q.x * 31, q.z * 31, seed: seed &+ 10)
            var d: Float = 0.66 + 0.3 * drift
            if v.normal.y < 0.5 { d = max(d, 0.85) }     // edges and the underside
            else { heavy[i] = d + 0.45 }                 // the upper face: a deposit all along (gaps read as white dashes up-sun)
            d = min(max(d, 0.15), 0.9)
            strap.vertices[i].color = ColorMath.packRGBA8(SIMD4(simd_mix(clean, target, SIMD3(repeating: d)), 1))
        }
        let (film, deposit) = ItemWeather.splitDeposits(strap, heavy: heavy)
        b.add(film, m.webbing)
        b.add(deposit, m.dust)
        // The hook at the end: a bent bar and a snap gate.
        let e = path[path.count - 1], e0 = path[path.count - 3]
        let d = simd_normalize((e - e0) * SIMD3(1, 0, 1))
        let side = simd_cross(SIMD3(0, 1, 0), d)
        let hook = [e, e + d * 0.05, e + d * 0.09 + side * 0.02, e + d * 0.08 + side * 0.05, e + d * 0.04 + side * 0.045]
        b.add(Soft.tube(hook.map { $0 + SIMD3(0, 0.004, 0) }, radius: 0.0045, bend: 0.015, sides: 8), m.aluminium)
        b.add(Shapes.cylinder(from: e + d * 0.04 + side * 0.045 + SIMD3(0, 0.004, 0), to: e + d * 0.005 + SIMD3(0, 0.004, 0), radius: 0.0025, segments: 6), m.brightMetal)
        // The strap's sewn loop through the hook's eye.
        b.add(IG.tint(Shapes.chamferedBox(size: SIMD3(0.03, 0.004, width + 0.002), chamfer: 0.001, center: .zero), SIMD3(0.42, 0.4, 0.36))
              .transformed(by: IG.translation(e - d * 0.012 + SIMD3(0, 0.002, 0)) * simd_float4x4(simd_quatf(from: SIMD3(1, 0, 0), to: d))), m.webbing)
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
        let (a, e) = IG.restRod(it.position - d * 0.45, it.position + d * 0.45, radius: 0.011, sink: 0.006, terrain)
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
        // The pan's sharpened front edge, its rolled top rims, and the rivets joining sides to floor.
        b.add(Shapes.extrude(profile: [SIMD2(0, 0), SIMD2(0.012, 0), SIMD2(0, t)], from: SIMD3(l, 0, -w / 2), to: SIMD3(l, 0, w / 2), up: SIMD3(0, 1, 0)), m.brightMetal)
        for sz: Float in [-1, 1] {
            b.add(Shapes.cylinder(from: SIMD3(0, h, sz * w / 2), to: SIMD3(l * 0.7, h, sz * w / 2), radius: 0.0025, segments: 6), m.aluminium)
            for k in 0..<5 {
                let x = 0.015 + Float(k) * (l - 0.03) / 4
                b.add(Shapes.cylinder(from: SIMD3(x, 0.006, sz * (w / 2 + t / 2)), to: SIMD3(x, 0.006, sz * (w / 2 + t / 2 + 0.0012)), radius: 0.0022, segments: 6), m.brightMetal)
            }
        }
        // Hinge block on the back with its locking knob (the angle was set by hand).
        b.add(Shapes.chamferedBox(size: SIMD3(0.018, 0.03, 0.05), chamfer: 0.003, center: SIMD3(-0.009, h * 0.6, 0)), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(-0.009, h * 0.6, 0.025), to: SIMD3(-0.009, h * 0.6, 0.04), radius: 0.008, segments: 10), m.black)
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
        b.add(IG.ribbedTube([SIMD3(0.36, r, -0.07), SIMD3(0.36, r, 0.07)], radius: 0.014, pitch: 0.008, depth: 0.08, sides: 10), m.black)   // T grip
        b.add(Shapes.chamferedBox(size: SIMD3(0.03, 0.03, 0.03), chamfer: 0.004, center: SIMD3(0.36, r, 0)), m.aluminium)
        b.add(Shapes.cylinder(from: SIMD3(-0.31, r + 0.012, 0), to: SIMD3(-0.31, r + 0.017, 0), radius: 0.004, segments: 8), m.brightMetal)   // release button
        b.add(Shapes.cylinder(from: SIMD3(-0.4, r, 0), to: SIMD3(-0.36, r, 0), radius: 0.017, segments: 12), m.brightMetal)      // coupling
        b.add(Shapes.cylinder(from: SIMD3(-0.34, r, 0), to: SIMD3(-0.33, r, 0), radius: 0.016, segments: 12), m.black)
        return b
    }

    /// Sample tongs: a long shaft, the scissor jaws, the T handle with its trigger.
    static func tongs(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(Shapes.cylinder(from: SIMD3(-0.28, 0, 0), to: SIMD3(0.26, 0, 0), radius: 0.009, segments: 10), m.aluminium)
        b.add(IG.ribbedTube([SIMD3(0.26, 0, -0.06), SIMD3(0.26, 0, 0.06)], radius: 0.012, pitch: 0.008, depth: 0.08, sides: 10), m.black)
        b.add(Shapes.chamferedBox(size: SIMD3(0.006, 0.05, 0.014), chamfer: 0.0015, center: SIMD3(0.2, -0.04, 0)), m.aluminium)   // trigger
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
    /// `swing` (degrees) turns the weighted rod on its gimbal about the ring's centre, its tip towards
    /// the middle of legs 0 and 1: lying on those two legs, the rod falls on its gimbal until its tip
    /// meets the soil instead of standing out level, 4 cm up, from the ring.
    static func gnomon(_ m: ItemMaterials, swing: Float = 0) -> MeshBatch {
        var b = MeshBatch()
        var rod = MeshBatch()
        // Rod along +X with alternating grey-scale bands.
        let bands: [Float] = [0.08, 0.6, 0.15, 0.45, 0.25, 0.35, 0.8]
        for (k, v) in bands.enumerated() {
            let x0 = -0.05 + Float(k) * 0.04
            rod.add(IG.tint(Shapes.cylinder(from: SIMD3(x0, 0, 0), to: SIMD3(x0 + 0.04, 0, 0), radius: 0.008, segments: 10), SIMD3(repeating: v * 0.6)), m.paint)
        }
        rod.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.03, 0), SIMD2(0.03, 0.04), SIMD2(0, 0.04)], segments: 16)
              .transformed(by: IG.translation(SIMD3(-0.09, 0, 0)) * simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(1, 0, 0)))), m.aluminium)
        let a: Float = 0.4 + .pi / 3
        let down = SIMD3<Float>(0, cos(a), sin(a))
        let pivot = SIMD3<Float>(-0.02, 0, 0)
        b.add(rod, transform: IG.translation(pivot) * IG.rotation(IG.deg(swing), simd_cross(SIMD3(1, 0, 0), down)) * IG.translation(-pivot))
        // Gimbal ring and the three legs.
        var ring: [SIMD3<Float>] = []
        for k in 0..<16 { let a = Float(k) / 16 * 2 * .pi; ring.append(SIMD3(-0.02, cos(a) * 0.04, sin(a) * 0.04)) }
        b.add(Soft.loop(ring, radius: 0.004, bend: 0.01, sides: 6), m.aluminium)
        for k in 0..<3 {
            let a = Float(k) / 3 * 2 * .pi + 0.4
            let d = SIMD3<Float>(0, cos(a), sin(a))
            b.add(Shapes.cylinder(from: SIMD3(-0.02, 0, 0) + d * 0.04, to: SIMD3(-0.24, 0, 0) + d * 0.13, radius: 0.0045, segments: 6), m.aluminium)
            b.add(Shapes.cylinder(from: SIMD3(-0.235, 0, 0) + d * 0.13, to: SIMD3(-0.25, 0, 0) + d * 0.135, radius: 0.012, segments: 10), m.aluminium)   // foot pad
        }
        return b
    }

    /// The geological hammer: a steel head with a striking face and a flat pick, on a handle.
    static func hammer(_ m: ItemMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(Shapes.cylinder(from: SIMD3(-0.2, 0, 0), to: SIMD3(0.17, 0, 0), radius: 0.011, segments: 10), m.aluminium)
        b.add(IG.ribbedTube([SIMD3(-0.2, 0, 0), SIMD3(-0.08, 0, 0)], radius: 0.0135, pitch: 0.007, depth: 0.07, sides: 10), m.black)   // grip
        b.add(Shapes.cylinder(from: SIMD3(-0.205, 0, 0), to: SIMD3(-0.198, 0, 0), radius: 0.016, segments: 12), m.black)   // end cap
        // Head across the handle end (along Z): face one side, pick the other.
        b.add(Shapes.chamferedBox(size: SIMD3(0.035, 0.03, 0.08), chamfer: 0.004, center: SIMD3(0.18, 0, -0.015)), m.brightMetal)
        b.add(Shapes.cylinder(from: SIMD3(0.18, 0, -0.055), to: SIMD3(0.18, 0, -0.075), radius: 0.017, segments: 12), m.brightMetal)
        b.add(Shapes.cylinder(from: SIMD3(0.18, 0, -0.075), to: SIMD3(0.18, 0, -0.077), radius: 0.0155, segments: 12), m.aluminium)   // battered face
        b.add(Shapes.cylinder(from: SIMD3(0.18, 0.016, -0.015), to: SIMD3(0.18, 0.018, -0.015), radius: 0.006, segments: 8), m.aluminium)   // wedge in the eye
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
