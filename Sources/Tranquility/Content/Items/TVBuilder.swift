import DemoKit
import Foundation
import Nightfall
import simd

/// The Westinghouse slow-scan TV camera on its tripod 24.5 m north-west of the lander,
/// looking back at it, and the 100-ft cable from the MESA (reference 5.2, 3.2).
enum TVBuilder {
    typealias M = ItemMaterials

    static func build(into cluster: inout ItemCluster, _ m: ItemMaterials, terrain: LunarTerrain, rng: ContentRNG) {
        cluster.add("tv", camera(m, terrain: terrain))
        cluster.add("tv.cable", cableBatch(m, terrain: terrain), weather: 0)
    }

    // MARK: Camera and tripod

    /// Camera local frame: +X along the lens (bearing 140°), +Y up, +Z to the right.
    static func camera(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let p = ItemLayout.tv
        let g = terrain.point(x: p.x, z: p.y)
        let frame = IG.translation(g) * IG.basis(heading: ItemLayout.tvBearing)
        let grey = SIMD3<Float>(0.40, 0.39, 0.37)   // light grey paint under 57 years of dust

        // Tripod: three telescoping legs to feet bedded in the soil, a head, a pan/tilt plate.
        let head = SIMD3<Float>(0, 1.19, 0)
        for k in 0..<3 {
            let a = IG.deg(Float(k) * 120 + 25)
            let foot2 = p + SIMD2(cos(a), sin(a)) * 0.43
            let footW = terrain.point(x: foot2.x, z: foot2.y) - SIMD3(0, 0.015, 0)
            let headW = frame.transformPoint(head)
            let knee = headW + (footW - headW) * 0.5
            b.add(Shapes.cylinder(from: headW, to: knee + (footW - headW) * 0.03, radius: 0.0095, segments: 10), m.aluminium)
            b.add(Shapes.cylinder(from: knee, to: knee + (footW - headW) * 0.03, radius: 0.0115, segments: 10), m.black)   // clamp
            b.add(Shapes.cylinder(from: knee, to: footW + SIMD3(0, 0.012, 0), radius: 0.0072, segments: 10), m.aluminium)
            // Foot: a small cup.
            b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.018, 0), SIMD2(0.02, 0.01), SIMD2(0.008, 0.025), SIMD2(0, 0.025)], segments: 12, center: footW), m.aluminium)
        }
        var local = MeshBatch()
        local.add(Shapes.lathe([SIMD2(0, -0.04), SIMD2(0.03, -0.04), SIMD2(0.035, 0), SIMD2(0.03, 0.03), SIMD2(0, 0.03)], segments: 16, center: head), m.black)
        local.add(Shapes.cylinder(from: head + SIMD3(0, 0.03, 0), to: head + SIMD3(0, 0.07, 0), radius: 0.016, segments: 12), m.aluminium)
        // Pan handle sticking out the back.
        local.add(Shapes.cylinder(from: head + SIMD3(0, 0.05, 0), to: head + SIMD3(-0.2, 0.0, 0.04), radius: 0.006, segments: 8), m.aluminium)
        local.add(Shapes.cylinder(from: head + SIMD3(-0.2, 0.0, 0.04), to: head + SIMD3(-0.25, -0.01, 0.05), radius: 0.009, segments: 8), m.black)

        // Body: 10.6 × 6.5 × 3.4 in, tilted 4° down at the lander. A two-piece aluminium shell
        // painted light grey: the lid seam round the middle, screws along it, an access panel on
        // each side, the name plate and the data plate with their stamped lines.
        var cam = MeshBatch()
        let L: Float = 0.269, Wd: Float = 0.165, Ht: Float = 0.086
        var body = Soft.box(SIMD3(-L / 2, -Ht / 2, -Wd / 2), SIMD3(L / 2, Ht / 2, Wd / 2), radius: 0.01, arc: 3, middle: 4)
        body = IG.tint(body, grey)
        cam.add(body, m.paint)
        // Lid seam: a shallow dark groove all round, just above the middle.
        cam.add(IG.tint(Shapes.box(SIMD3(-L / 2 - 0.0006, 0.008, -Wd / 2 - 0.0006), SIMD3(L / 2 + 0.0006, 0.0105, Wd / 2 + 0.0006)), grey * 0.55), m.paint)
        // Screws along the seam and at the corners of the access panels.
        for sz: Float in [-1, 1] {
            for k in 0..<5 {
                let x = -L / 2 + 0.025 + Float(k) * (L - 0.05) / 4
                cam.add(Shapes.cylinder(from: SIMD3(x, 0.016, sz * Wd / 2), to: SIMD3(x, 0.016, sz * (Wd / 2 + 0.0015)), radius: 0.0022, segments: 6), m.brightMetal)
            }
            // Access panel: a raised plate with four screws.
            let pc = SIMD3<Float>(-0.035, -0.014, sz * (Wd / 2 + 0.0008))
            cam.add(IG.tint(Shapes.chamferedBox(size: SIMD3(0.11, 0.036, 0.0016), chamfer: 0.0006, center: pc), grey * 1.04), m.paint)
            for (dx, dy) in [(Float(-0.05), Float(-0.013)), (0.05, -0.013), (-0.05, 0.013), (0.05, 0.013)] {
                cam.add(Shapes.cylinder(from: pc + SIMD3(dx, dy, 0), to: pc + SIMD3(dx, dy, sz * 0.0016), radius: 0.0018, segments: 6), m.brightMetal)
            }
            // Plates: the name plate (black anodised, its raised lettering as bright lines) on
            // one side, the data plate (aluminium, stamped black lines) on the other.
            let plate = SIMD3<Float>(0.075, -0.004, sz * (Wd / 2 + 0.0007))
            cam.add(Shapes.chamferedBox(size: SIMD3(0.06, 0.03, 0.0014), chamfer: 0.0005, center: plate), sz > 0 ? m.black : m.aluminium)
            for (k, lw) in [Float(0.044), 0.03, 0.036].enumerated() {
                let y = plate.y + 0.008 - Float(k) * 0.008
                cam.add(Shapes.box(SIMD3(plate.x - 0.022, y - 0.0012, plate.z - 0.0002), SIMD3(plate.x - 0.022 + lw, y + 0.0012, plate.z + sz * 0.0011)),
                        sz > 0 ? m.brightMetal : m.black)
            }
        }
        // Top: the lid's four corner screws and a stencilled warning stripe.
        for sx: Float in [-1, 1] { for sz: Float in [-1, 1] {
            let p = SIMD3<Float>(sx * (L / 2 - 0.018), Ht / 2, sz * (Wd / 2 - 0.018))
            cam.add(Shapes.cylinder(from: p, to: p + SIMD3(0, 0.0015, 0), radius: 0.0025, segments: 6), m.brightMetal)
        } }
        // Mounting plate and the shoe on the head.
        cam.add(Shapes.box(SIMD3(-0.05, -Ht / 2 - 0.012, -0.03), SIMD3(0.05, -Ht / 2, 0.03)), m.aluminium)
        // Carry handle along the top, on two bolted feet.
        cam.add(Soft.tube([SIMD3(-0.09, Ht / 2, 0), SIMD3(-0.08, Ht / 2 + 0.05, 0), SIMD3(0.08, Ht / 2 + 0.05, 0), SIMD3(0.09, Ht / 2, 0)],
                          radius: 0.007, bend: 0.025, sides: 8), m.aluminium)
        for sx: Float in [-1, 1] {
            cam.add(Shapes.chamferedBox(size: SIMD3(0.024, 0.006, 0.02), chamfer: 0.0015, center: SIMD3(sx * 0.09, Ht / 2 + 0.003, 0)), m.aluminium)
        }

        // Lens: the day lens, a black barrel with a ribbed focus ring, front element and a hood.
        let lf = SIMD3<Float>(L / 2, 0.0, 0.0)
        let lensProfile: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(0.034, 0), SIMD2(0.034, 0.012), SIMD2(0.03, 0.014), SIMD2(0.03, 0.03),
                                           SIMD2(0.033, 0.031), SIMD2(0.033, 0.048), SIMD2(0.03, 0.05), SIMD2(0.028, 0.075), SIMD2(0, 0.075)]
        let toX = simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(1, 0, 0)))
        cam.add(Shapes.lathe(lensProfile, segments: 24).transformed(by: IG.translation(lf) * toX), m.black)
        // Knurling on the focus ring.
        for k in 0..<18 {
            let a = Float(k) / 18 * 2 * .pi
            let off = SIMD3<Float>(0, cos(a), sin(a)) * 0.0335
            cam.add(Shapes.cylinder(from: lf + SIMD3(0.032, 0, 0) + off, to: lf + SIMD3(0.047, 0, 0) + off, radius: 0.0015, segments: 4), m.black)
        }
        cam.add(Shapes.lathe([SIMD2(0, 0.074), SIMD2(0.024, 0.074), SIMD2(0.022, 0.076), SIMD2(0, 0.078)], segments: 24).transformed(by: IG.translation(lf) * toX), m.lens)
        // Hood: a short flared tube.
        cam.add(Shapes.lathe([SIMD2(0.028, 0.07), SIMD2(0.032, 0.07), SIMD2(0.043, 0.115), SIMD2(0.039, 0.115), SIMD2(0.028, 0.074)], segments: 28)
                .transformed(by: IG.translation(lf) * toX), m.black)
        // Rear: cable connector and its strain relief.
        let rear = SIMD3<Float>(-L / 2, -0.015, 0.03)
        cam.add(Shapes.cylinder(from: rear, to: rear - SIMD3(0.025, 0, 0), radius: 0.014, segments: 12), m.aluminium)
        cam.add(Shapes.cylinder(from: rear - SIMD3(0.025, 0, 0), to: rear - SIMD3(0.05, 0, 0), radius: 0.009, segments: 10), m.black)

        let camAt = IG.translation(SIMD3(0, ItemLayout.tvHeight - 0.01, 0)) * IG.rotation(IG.deg(-4), SIMD3(0, 0, 1))
        local.add(cam, transform: camAt)
        b.add(local, transform: frame)
        return b
    }

    /// World position of the camera's cable plug.
    static func plugPosition(_ terrain: LunarTerrain) -> SIMD3<Float> {
        let p = ItemLayout.tv
        let frame = IG.translation(terrain.point(x: p.x, z: p.y)) * IG.basis(heading: ItemLayout.tvBearing)
        let camAt = IG.translation(SIMD3(0, ItemLayout.tvHeight - 0.01, 0)) * IG.rotation(IG.deg(-4), SIMD3(0, 0, 1))
        return (frame * camAt).transformPoint(SIMD3(-0.269 / 2 - 0.05, -0.015, 0.03))
    }

    // MARK: Cable

    /// The cable's centre line in the world: the drop from the MESA table edge, the route laid
    /// on the soil in 3D (`TVCable`, with its loops and lifted crossings), and the rise to the
    /// camera's plug.
    static func cablePath(_ terrain: LunarTerrain) -> [SIMD3<Float>] { TVCable(terrain: terrain).path }

    /// The full centre line for a laid ground part (drop, ground, rise), near-duplicates dropped.
    static func assemble(ground: [SIMD3<Float>], _ terrain: LunarTerrain) -> [SIMD3<Float>] {
        // MESA end: from the table edge down to the first ground point, arriving along the route.
        let mesa = ItemLayout.mesa
        let top = SIMD3(mesa.x, terrain.height(x: mesa.x, z: mesa.y) + ItemLayout.cableMESAHeight, mesa.y)
        let g0 = ground[0], g1 = ground[min(8, ground.count - 1)]
        let inDir = simd_normalize(SIMD3(g1.x - g0.x, 0, g1.z - g0.z))
        let drop = hang(from: top, startDir: SIMD3(0, -1, 0), to: g0, endDir: inDir, terrain: terrain, steps: 40)
        // Camera end.
        let plug = plugPosition(terrain)
        let gn = ground[ground.count - 1], gm = ground[max(0, ground.count - 9)]
        let outDir = simd_normalize(SIMD3(gn.x - gm.x, 0, gn.z - gm.z))
        // It enters the plug from behind the camera, heading the way the lens looks.
        let intoPlug = simd_normalize(Site.direction(bearing: ItemLayout.tvBearing) + SIMD3(0, -0.35, 0))
        let rise = hang(from: gn, startDir: outDir, to: plug, endDir: intoPlug, terrain: terrain, steps: 50)
        var all = drop
        all.removeLast()
        all += ground
        all += rise.dropFirst()
        // Drop near-duplicates (the tube needs distinct points).
        var out: [SIMD3<Float>] = [all[0]]
        for p in all.dropFirst() where simd_distance(p, out.last!) > 0.002 { out.append(p) }
        return out
    }

    /// A sagging run between two points (cubic Bézier with the given end directions), kept
    /// above the soil.
    static func hang(from a: SIMD3<Float>, startDir: SIMD3<Float>, to b: SIMD3<Float>, endDir: SIMD3<Float>,
                     terrain: LunarTerrain, steps: Int) -> [SIMD3<Float>] {
        let d = simd_distance(a, b)
        let c1 = a + startDir * (d * 0.35), c2 = b - endDir * (d * 0.35)
        var pts: [SIMD3<Float>] = []
        for i in 0...steps {
            let t = Float(i) / Float(steps)
            let u = 1 - t
            var p = u * u * u * a + 3 * u * u * t * c1 + 3 * u * t * t * c2 + t * t * t * b
            let floor = TVCable.restingGround(SIMD2(p.x, p.z), terrain) + ItemLayout.cableRadius - 0.0015
            p.y = max(p.y, floor)
            pts.append(p)
        }
        return pts
    }

    static func cableBatch(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let path = cablePath(terrain)
        let r = ItemLayout.cableRadius
        var tube = IG.scaleUV(Soft.tube(path, radius: r, sides: 8), 1 / ItemTextures.cableUVScale)
        // The jacket was grey-white; it picked up dust wherever it touched the ground. Along its
        // underside and where it lies in the soil it is dust-grey, its sides carry a heavy film
        // (57 years, the crew's boots and the ascent blast: a Lambert jacket even at half cover read
        // as a clean white line on the soil), and stretches that were dragged (the scratch band)
        // are dirtier all round. Where it lies on the soil its top is under a deposit, drawn as soil
        // (ItemWeather's deposits, as on the LEC strap): seen up-sun it darkens with the ground
        // round it instead of shining. The hanging ends at the MESA and the camera stayed cleaner.
        let clean = SIMD3<Float>(0.54, 0.53, 0.515)
        let dust = ItemWeather.dustAlbedo / (SIMD3(0.6, 0.59, 0.57) * 0.9)
        var heavy = [Float](repeating: 0, count: tube.vertices.count)
        var arc: Float = 0
        let ring = 9   // sides + 1 vertices per path point
        for i in path.indices {
            if i > 0 { arc += simd_distance(path[i], path[i - 1]) }
            let hp = path[i].y - r - TVCable.restingGround(SIMD2(path[i].x, path[i].z), terrain)
            let drag = (max(0, Noise.perlin(arc * 1.3, 2.3, seed: 931)) * 0.8 + max(0, Noise.perlin(arc * 4.7, 5.9, seed: 932)) * 0.35)
                * (1 - ItemWeather.smooth(0.04, 0.2, hp))
            for s in 0..<ring {
                let vi = i * ring + s
                let v = tube.vertices[vi]
                let h = v.position.y - TVCable.restingGround(SIMD2(v.position.x, v.position.z), terrain)
                // Underside and soil contact: full dust within a few millimetres of the soil.
                let contact = 1 - ItemWeather.smooth(0.0, 0.009, h)
                let under = max(0, -v.normal.y)
                let mottle = Noise.perlin(v.position.x * 23, v.position.z * 23, seed: 933)
                let lying = 1 - ItemWeather.smooth(0.02, 0.08, hp)
                let film = 0.62 + 0.14 * lying + 0.22 * mottle
                let d = min(0.92, max(film + drag, max(contact * 0.9, under * 0.7 * (1 - ItemWeather.smooth(0.01, 0.06, h)))))
                // The top of a lying stretch: a deposit, broken where the mottle runs thin.
                heavy[vi] = ItemWeather.smooth(0.3, 0.65, v.normal.y) * lying * (0.95 + 0.6 * mottle + drag)
                tube.vertices[vi].color = ColorMath.packRGBA8(SIMD4(simd_mix(clean, simd_min(dust, SIMD3(repeating: 1)), SIMD3(repeating: d)), 1))
            }
        }
        for vi in (path.count * ring)..<tube.vertices.count {
            tube.vertices[vi].color = ColorMath.packRGBA8(SIMD4(simd_mix(clean, simd_min(dust, SIMD3(repeating: 1)), SIMD3(repeating: 0.4)), 1))
        }
        let (jacket, deposit) = ItemWeather.splitDeposits(tube, heavy: heavy)
        b.add(jacket, m.cable)
        b.add(deposit, m.dust)
        // Plug shell at the MESA end.
        let p0 = path[0], p1 = path[min(3, path.count - 1)]
        b.add(Shapes.cylinder(from: p0 + simd_normalize(p0 - p1) * 0.03, to: p0, radius: 0.011, segments: 10), m.black)
        return b
    }

    /// Length of the modelled cable along its 3D centre line (m).
    static func cableLength(_ terrain: LunarTerrain) -> Float { TVCable.length(cablePath(terrain)) }
}

/// The TV cable laid on the finished ground in 3D (reference 5.2: 100 ft from the MESA to
/// the camera, ~8–12 m of slack in loose loops; 3.2: it scraped the ground as it was
/// dragged). The route in plan comes from `ItemLayout.cableShape`; here it is laid on the
/// surface the ground mesh actually draws, bridging hollows narrower than its stiffness
/// allows (a print, a clod pit), with the loops and the coil standing up from that, and the
/// meander amplitude is solved so the whole cable, the two hanging ends included, measures
/// 30.5 m along its 3D centre line.
struct TVCable {
    /// The solved meander amplitude.
    let amplitude: Float
    /// The ground part in plan, and the centre line laid on the soil (world).
    let plan: [SIMD2<Float>]
    let ground: [SIMD3<Float>]
    /// Height of the centre line above where it would rest (loops, coil, crossings):
    /// 0 = lying on the surface.
    let lift: [Float]
    /// The whole centre line: MESA drop, ground, rise to the camera.
    let path: [SIMD3<Float>]

    /// Bending radius the cable's stiffness allows when it spans a hollow (m), and how far
    /// along the cable a high point holds it up.
    static let bendRadius: Float = 0.25
    static let bridgeReach: Float = 0.2

    init(terrain: LunarTerrain) {
        // Secant iteration on the amplitude; the 3D length grows smoothly with it.
        func evaluate(_ a: Float) -> (Float, ItemLayout.CableShape, [SIMD3<Float>], [Float], [SIMD3<Float>]) {
            let shape = ItemLayout.cableShape(amplitude: a)
            let (ground, lift) = Self.lay(shape, terrain)
            let path = TVBuilder.assemble(ground: ground, terrain)
            return (Self.length(path) - ItemLayout.cableLength, shape, ground, lift, path)
        }
        var a0 = ItemLayout.cableGuideAmplitude, a1 = a0 * 0.9
        var e0 = evaluate(a0), e1 = evaluate(a1)
        for _ in 0..<10 where abs(e1.0) > 0.005 {
            let slope = (e1.0 - e0.0) / (a1 - a0)
            guard abs(slope) > 1e-6 else { break }
            let a2 = min(max(a1 - e1.0 / slope, 0), 3)
            a0 = a1; e0 = e1
            a1 = a2; e1 = evaluate(a2)
        }
        let best = abs(e1.0) <= abs(e0.0) ? (a1, e1) : (a0, e0)
        amplitude = best.0
        plan = best.1.1.plan
        ground = best.1.2
        lift = best.1.3
        path = best.1.4
    }

    static func length(_ p: [SIMD3<Float>]) -> Float {
        var l: Float = 0
        for i in 1..<p.count { l += simd_distance(p[i], p[i - 1]) }
        return l
    }

    /// The surface the cable rests on at a plan point: the exact ground, or the drawn mesh
    /// where that stands higher (it is built from heights smoothed over ~5 cm, so it fills
    /// prints and pits a little).
    static func restingGround(_ p: SIMD2<Float>, _ terrain: LunarTerrain) -> Float {
        max(terrain.height(x: p.x, z: p.y), terrain.height(x: p.x, z: p.y, footprint: 0.05) + 0.001)
    }

    /// Lays a route on the ground: the resting surface dilated along the cable by a parabola of
    /// the bending radius (it spans small hollows and drapes over bumps), the loops and coil
    /// on top, crossings lifted clear. Returns the centre line and its lift above the rest.
    static func lay(_ shape: ItemLayout.CableShape, _ terrain: LunarTerrain) -> ([SIMD3<Float>], [Float]) {
        let plan = shape.plan
        let n = plan.count
        var arc = [Float](repeating: 0, count: n)
        for i in 1..<n { arc[i] = arc[i - 1] + simd_distance(plan[i], plan[i - 1]) }
        let g = plan.map { restingGround($0, terrain) }
        var rest = g
        var lo = 0
        for i in 0..<n {
            while arc[i] - arc[lo] > bridgeReach { lo += 1 }
            var best = g[i]
            var j = lo
            while j < n && arc[j] - arc[i] <= bridgeReach {
                let d = arc[j] - arc[i]
                best = max(best, g[j] - d * d / (2 * bendRadius))
                j += 1
            }
            rest[i] = best
        }
        // The cable's centre a radius up, bedded a millimetre or two into the dust.
        let r = ItemLayout.cableRadius
        var y = (0..<n).map { rest[$0] + r - 0.0015 + shape.lift[$0] }
        ItemLayout.resolveCrossings(plan, &y)
        let ground = (0..<n).map { SIMD3(plan[$0].x, y[$0], plan[$0].y) }
        let lift = (0..<n).map { y[$0] - (rest[$0] + r - 0.0015) }
        return (ground, lift)
    }
}
