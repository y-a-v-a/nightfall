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
        cluster.add("tv.cable", cableBatch(m, terrain: terrain))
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

        // Body: 10.6 × 6.5 × 3.4 in, tilted 4° down at the lander.
        var cam = MeshBatch()
        let L: Float = 0.269, Wd: Float = 0.165, Ht: Float = 0.086
        var body = Soft.box(SIMD3(-L / 2, -Ht / 2, -Wd / 2), SIMD3(L / 2, Ht / 2, Wd / 2), radius: 0.012, arc: 3)
        body = IG.tint(body, grey)
        cam.add(body, m.paint)
        // Mounting plate and the shoe on the head.
        cam.add(Shapes.box(SIMD3(-0.05, -Ht / 2 - 0.012, -0.03), SIMD3(0.05, -Ht / 2, 0.03)), m.aluminium)
        // Carry handle along the top.
        cam.add(Soft.tube([SIMD3(-0.09, Ht / 2, 0), SIMD3(-0.08, Ht / 2 + 0.05, 0), SIMD3(0.08, Ht / 2 + 0.05, 0), SIMD3(0.09, Ht / 2, 0)],
                          radius: 0.007, bend: 0.025, sides: 8), m.aluminium)
        // Side panel seams and a data plate.
        for sz: Float in [-1, 1] {
            cam.add(IG.tint(Shapes.box(SIMD3(-0.09, -0.025, sz * Wd / 2 - 0.0005), SIMD3(0.02, 0.022, sz * Wd / 2 + sz * 0.0015)), SIMD3(0.5, 0.49, 0.47)), m.paint)
            cam.add(Shapes.box(SIMD3(0.05, -0.03, sz * Wd / 2 - 0.0005), SIMD3(0.1, 0.03, sz * Wd / 2 + sz * 0.001)), m.black)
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

    /// The cable's centre line in the world: the drop from the MESA table edge, the route
    /// on the soil from `ItemLayout` (with its loops and lifted crossings), and the rise to
    /// the camera's plug.
    static func cablePath(_ terrain: LunarTerrain) -> [SIMD3<Float>] {
        let r = ItemLayout.cableRadius
        let plan = ItemLayout.cableRoute, lift = ItemLayout.cableLift
        var ground: [SIMD3<Float>] = []
        for (p, l) in zip(plan, lift) {
            ground.append(SIMD3(p.x, terrain.height(x: p.x, z: p.y) + r - 0.0015 + l, p.y))
        }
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
            let floor = terrain.height(x: p.x, z: p.z) + ItemLayout.cableRadius - 0.0015
            p.y = max(p.y, floor)
            pts.append(p)
        }
        return pts
    }

    static func cableBatch(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let path = cablePath(terrain)
        b.add(Soft.tube(path, radius: ItemLayout.cableRadius, sides: 6), m.cable)
        // Plug shell at the MESA end.
        let p0 = path[0], p1 = path[min(3, path.count - 1)]
        b.add(Shapes.cylinder(from: p0 + simd_normalize(p0 - p1) * 0.03, to: p0, radius: 0.011, segments: 10), m.black)
        return b
    }

    /// Length of the modelled cable (m).
    static func cableLength(_ terrain: LunarTerrain) -> Float {
        let p = cablePath(terrain)
        var l: Float = 0
        for i in 1..<p.count { l += simd_distance(p[i], p[i - 1]) }
        return l
    }
}
