import DemoKit
import Foundation
import Nightfall
import simd

/// Fireplace, kitchen, the 1960 Van Keppel-Green furnishings, rugs, bedrooms,
/// clutter and the terrace furniture, placed where reference 2.4, 2.7 and 2.8 put them.
enum HouseInterior {
    typealias L = HouseLayout
    typealias M = HouseMaterials
    typealias F = HouseFurniture

    /// Batches the interior writes into.
    struct Batches {
        var solid = MeshBatch()      // opaque furniture and fittings
        var emissive = MeshBatch()   // lamp shades, luminous ceiling panel, embers
        var flames = MeshBatch()     // fire (its own moving instance)
        var glass = MeshBatch()      // drinking glasses, vase
    }

    /// World-free (reference frame) positions of lamps that also get area lights.
    struct LampSpots {
        var livingLamp = SIMD3<Float>.zero
        var masterLamp = SIMD3<Float>.zero
        var childLamp = SIMD3<Float>.zero
        var fire = SIMD3<Float>.zero
    }

    static func build(_ out: inout Batches, _ m: HouseMaterials, _ p: HouseProps.Materials, rng: inout ContentRNG) -> LampSpots {
        var spots = LampSpots()
        spots.fire = fireplace(&out, m, p, rng: &rng)
        kitchen(&out, m, rng: &rng)
        dining(&out, m)
        spots.livingLamp = living(&out, m, p, rng: &rng)
        (spots.masterLamp, spots.childLamp) = bedrooms(&out, m, rng: &rng)
        terrace(&out, m, p, rng: &rng)
        for z in L.globeZ {
            out.solid.add(F.pendantFittings(centre: SIMD3(L.globeX, L.globeCentreY, z), radius: L.globeRadius, ceiling: L.ceiling, m, p))
        }
        return spots
    }

    // MARK: Fireplace

    /// Freestanding, "framed with 4-inch steel angles", "open on four sides above a raised stone
    /// fire-box", gypsum-clad hood hanging from the ceiling to ~1.5 m. Returns the fire's centre.
    static func fireplace(_ out: inout Batches, _ m: HouseMaterials, _ p: HouseProps.Materials, rng: inout ContentRNG) -> SIMD3<Float> {
        let lo = L.fireplaceMin, hi = L.fireplaceMax
        var b = MeshBatch()
        defer { out.solid.add(b) }
        // Raised stone fire-box with a slightly proud cap stone.
        b.add(HG.cbox(lo.x, 0, lo.y, hi.x, L.hearthTop - 0.05, hi.y, chamfer: 0.01), m.stone)
        b.add(HG.cbox(lo.x - 0.02, L.hearthTop - 0.05, lo.y - 0.02, hi.x + 0.02, L.hearthTop, hi.y + 0.02, chamfer: 0.008), m.stone)
        // The fire: embers, charred logs and two soft flame cards (see HouseFire).
        let c = (lo + hi) * 0.5
        let fireCentre = HouseFire.build(c: c, top: L.hearthTop, solid: &b, emissive: &out.emissive, flames: &out.flames, m, p.fire, rng: &rng)
        // 4-inch steel angles at the four corners, from the stone up into the hood.
        let a: Float = 0.1, t: Float = 0.008
        for (sx, sz) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
            let px = sx < 0 ? lo.x : hi.x, pz = sz < 0 ? lo.y : hi.y
            let prof: [SIMD2<Float>] = [SIMD2(0, 0), SIMD2(a, 0), SIMD2(a, t), SIMD2(t, t), SIMD2(t, a), SIMD2(0, a)]
            var g = MeshBuilder.extrude(profile: prof, depth: L.ceiling - L.hearthTop)
            // Profile in XY, extruded along Z: stand it up, then mirror it into the corner.
            g = g.transformed(by: simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: -.pi / 2))
            g = g.transformed(by: simd_float4x4(translation: SIMD3(px, (L.ceiling + L.hearthTop) * 0.5, pz)) * simd_float4x4(scale: SIMD3(-sx, 1, -sz)))
            b.add(g, m.trim)
        }
        // The hood: gypsum outer panels, sooty inside, a steel angle band at its bottom edge.
        let y0 = L.hoodBottom, y1 = L.ceiling
        let e: Float = 0.012
        b.add(HG.box(lo.x - e, y0, lo.y - e, hi.x + e, y1, lo.y + 0.02), m.gypsum)
        b.add(HG.box(lo.x - e, y0, hi.y - 0.02, hi.x + e, y1, hi.y + e), m.gypsum)
        b.add(HG.box(lo.x - e, y0, lo.y, lo.x + 0.02, y1, hi.y), m.gypsum)
        b.add(HG.box(hi.x - 0.02, y0, lo.y, hi.x + e, y1, hi.y), m.gypsum)
        b.add(HG.flat(lo.x + 0.02, lo.y + 0.02, hi.x - 0.02, hi.y - 0.02, y: y1 - 0.4, up: false), m.darkMetal)
        b.add(HG.box(lo.x - e - 0.004, y0 - 0.004, lo.y - e - 0.004, hi.x + e + 0.004, y0 + 0.10, lo.y - e), m.trim)
        b.add(HG.box(lo.x - e - 0.004, y0 - 0.004, hi.y + e, hi.x + e + 0.004, y0 + 0.10, hi.y + e + 0.004), m.trim)
        b.add(HG.box(lo.x - e - 0.004, y0 - 0.004, lo.y - e, lo.x - e, y0 + 0.10, hi.y + e), m.trim)
        b.add(HG.box(hi.x + e, y0 - 0.004, lo.y - e, hi.x + e + 0.004, y0 + 0.10, hi.y + e), m.trim)
        // Planter on its east side, filled with leafy plants.
        b.add(HG.cbox(hi.x + 0.02, 0, lo.y, L.firePlanterMaxX, 0.42, hi.y, chamfer: 0.01), m.stone)
        b.add(HG.flat(hi.x + 0.06, lo.y + 0.04, L.firePlanterMaxX - 0.04, hi.y - 0.04, y: 0.425), m.soil)
        for k in 0..<2 {
            let p = F.plant(height: 0.55 + Float(k) * 0.2, rng: &rng, m, pot: false)
            b.add(p, transform: simd_float4x4(translation: SIMD3(hi.x + 0.3 + Float(k) * 0.45, 0.42, c.y + (k == 0 ? -0.15 : 0.15))))
        }
        return fireCentre
    }

    // MARK: Kitchen

    /// Freestanding island counters with Arcware-style cabinets (mahogany panels in aluminium
    /// frames), stainless sinks, pink 1960 GE appliances, and the hanging luminous ceiling.
    static func kitchen(_ out: inout Batches, _ m: HouseMaterials, rng: inout ContentRNG) {
        let z0: Float = 6.7, z1: Float = 11.3
        // Island run (west) and back run (east).
        counterRun(&out.solid, m, x0: L.kitchenMin.x, x1: L.kitchenMin.x + 0.66, z0: z0, z1: z1, sinkAt: 8.4, bothSides: true)
        counterRun(&out.solid, m, x0: L.kitchenMax.x - 0.66, x1: L.kitchenMax.x, z0: z0 + 1.55, z1: z1, sinkAt: 10.2, bothSides: false)
        // Refrigerator and wall-oven tower in pink enamel at the north end of the back run.
        let bx0 = L.kitchenMax.x - 0.70, bx1 = L.kitchenMax.x
        out.solid.add(HG.tint(HG.cbox(bx0, 0, z0, bx1, 1.72, z0 + 0.78, chamfer: 0.02), M.pinkEnamel), m.lacquer)
        out.solid.add(HG.box(bx0 - 0.004, 1.12, z0 + 0.04, bx0, 1.13, z0 + 0.74), m.chrome)
        out.solid.add(Shapes.cylinder(from: SIMD3(bx0 - 0.03, 0.8, z0 + 0.70), to: SIMD3(bx0 - 0.03, 1.05, z0 + 0.70), radius: 0.01, segments: 8), m.chrome)
        out.solid.add(HG.tint(HG.cbox(bx0, 0, z0 + 0.80, bx1, 2.0, z0 + 1.53, chamfer: 0.015), M.pinkEnamel * 0.97), m.lacquer)
        out.solid.add(HG.box(bx0 - 0.005, 0.95, z0 + 0.86, bx0, 1.45, z0 + 1.47), m.darkMetal)       // oven window
        out.solid.add(HG.box(bx0 - 0.03, 1.48, z0 + 0.9, bx0 - 0.01, 1.50, z0 + 1.43), m.chrome)      // handle
        // Cooktop on the island.
        let cx = L.kitchenMin.x + 0.33
        out.solid.add(HG.box(cx - 0.26, 0.952, 9.6, cx + 0.26, 0.958, 10.4), m.darkMetal)
        for dz in [9.78, 10.2] as [Float] { for dx in [-0.12, 0.12] as [Float] {
            out.solid.add(Shapes.cylinder(from: SIMD3(cx + dx, 0.958, dz), to: SIMD3(cx + dx, 0.962, dz), radius: 0.085, segments: 20), m.chrome)
        } }
        // Small things on the counters.
        out.solid.add(F.bowl(radius: 0.16, height: 0.09, color: M.whiteOpal, m), transform: simd_float4x4(translation: SIMD3(cx, 0.95, 7.3)))
        for k in 0..<5 {
            let p = SIMD3<Float>(cx + rng.range(-0.06, 0.06), 0.99, 7.3 + rng.range(-0.06, 0.06))
            out.solid.add(HG.tint(MeshBuilder.sphere(radius: 0.038, segments: 12, rings: 6, center: p + SIMD3(0, Float(k / 3) * 0.04, 0)),
                                  k % 2 == 0 ? SIMD3(0.55, 0.05, 0.03) : SIMD3(0.7, 0.45, 0.05)), m.lacquer)
        }
        out.solid.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(0.08, 0), SIMD2(0.09, 0.12), SIMD2(0.06, 0.2), SIMD2(0.02, 0.22), SIMD2(0, 0.22)], segments: 20), M.whiteOpal),
                      m.lacquer, transform: simd_float4x4(translation: SIMD3(L.kitchenMax.x - 0.33, 0.95, 10.9)))

        // Hanging luminous ceiling: a plastic diffuser in a light metal frame at 2.30 m, hung on rods
        // below the beams, with the dark ducts it hides showing in the gap above.
        let k0 = L.kitchenMin, k1 = L.kitchenMax, y = L.luminousCeilingY
        out.emissive.add(HG.flat(k0.x, k0.y, k1.x, k1.y, y: y, up: false), m.luminous)
        let edge: Float = 0.05
        out.solid.add(HG.box(k0.x - edge, y - 0.005, k0.y - edge, k1.x + edge, y + 0.10, k0.y), m.steel)
        out.solid.add(HG.box(k0.x - edge, y - 0.005, k1.y, k1.x + edge, y + 0.10, k1.y + edge), m.steel)
        out.solid.add(HG.box(k0.x - edge, y - 0.005, k0.y, k0.x, y + 0.10, k1.y), m.steel)
        out.solid.add(HG.box(k1.x, y - 0.005, k0.y, k1.x + edge, y + 0.10, k1.y), m.steel)
        out.solid.add(HG.flat(k0.x, k0.y, k1.x, k1.y, y: y + 0.09, up: true), m.darkMetal)
        for p in [SIMD2(k0.x + 0.1, k0.y + 0.1), SIMD2(k1.x - 0.1, k0.y + 0.1), SIMD2(k0.x + 0.1, k1.y - 0.1), SIMD2(k1.x - 0.1, k1.y - 0.1)] {
            out.solid.add(F.rod(SIMD3(p.x, y + 0.1, p.y), SIMD3(p.x, L.ceiling, p.y), r: 0.008), m.darkMetal)
        }
        // Ducts and equipment hidden above (only seen through the gap): a long dark duct box.
        out.solid.add(HG.box(2.4, y + 0.10, 6.6, 3.4, 2.44, 11.4), m.darkMetal)
    }

    /// A counter run: toe kick, mahogany cabinet doors in aluminium frames, stainless top with a sink.
    static func counterRun(_ b: inout MeshBatch, _ m: HouseMaterials, x0: Float, x1: Float, z0: Float, z1: Float, sinkAt: Float, bothSides: Bool) {
        let top: Float = 0.91
        b.add(HG.box(x0 + 0.07, 0, z0 + 0.04, x1 - 0.07, 0.10, z1 - 0.04), m.darkMetal)
        b.add(HG.cbox(x0 + 0.01, 0.10, z0, x1 - 0.01, top - 0.04, z1, chamfer: 0.004), m.wood)
        // Aluminium frame strips between door panels on the faces.
        let faces: [Float] = bothSides ? [x0 + 0.01, x1 - 0.01] : [x0 + 0.01]
        var z = z0
        while z <= z1 + 0.001 {
            for fx in faces {
                b.add(HG.box(fx - 0.006, 0.10, z - 0.012, fx + 0.006, top - 0.04, z + 0.012), m.stainless)
            }
            z += 0.575
        }
        for fx in faces {
            b.add(HG.box(fx - 0.006, top - 0.07, z0, fx + 0.006, top - 0.05, z1), m.stainless)   // drawer line
        }
        // Stainless top and an inset sink basin.
        b.add(HG.cbox(x0 - 0.01, top - 0.04, z0 - 0.02, x1 + 0.01, top + 0.002, z1 + 0.02, chamfer: 0.006), m.stainless)
        let sx = (x0 + x1) * 0.5
        b.add(HG.box(sx - 0.2, top - 0.17, sinkAt - 0.3, sx + 0.2, top - 0.165, sinkAt + 0.3), m.stainless)
        for (a, c) in [(SIMD3(sx - 0.2, top - 0.17, sinkAt - 0.3), SIMD3(sx + 0.2, top + 0.003, sinkAt - 0.3)),
                       (SIMD3(sx - 0.2, top - 0.17, sinkAt + 0.3), SIMD3(sx + 0.2, top + 0.003, sinkAt + 0.3))] {
            b.add(HG.box(a.x, a.y, a.z - 0.004, c.x, c.y, c.z + 0.004), m.stainless)
        }
        b.add(Shapes.cylinder(from: SIMD3(sx + 0.24, top, sinkAt), to: SIMD3(sx + 0.24, top + 0.26, sinkAt), radius: 0.012, segments: 10), m.chrome)
        b.add(Shapes.cylinder(from: SIMD3(sx + 0.24, top + 0.26, sinkAt), to: SIMD3(sx + 0.08, top + 0.24, sinkAt), radius: 0.01, segments: 10), m.chrome)
    }

    // MARK: Dining

    static func dining(_ out: inout Batches, _ m: HouseMaterials) {
        // Set a little north-east of the globe so the west chairs stay just outside the left
        // edge of Shulman's frame, which shows only the column and the fireplace hood there.
        let c = SIMD3<Float>(L.globeX + 0.5, 0, 12.4)
        rug(&out.solid, m.flatRug, center: SIMD2(c.x, c.z), size: SIMD2(2.3, 2.4), height: 0.012)
        out.solid.add(F.table(width: 0.95, depth: 1.8, height: 0.73, top: M.whiteOpal, m), transform: F.place(yaw: 0, at: c + SIMD3(0, 0.012, 0)))
        let colours = [M.sage, M.jamaicaBrown]
        // Three chairs on each long side, facing the table.
        var k = 0
        for side: Float in [-1, 1] {
            for dz: Float in [-0.5, 0, 0.5] {
                let yaw: Float = -side * .pi / 2
                let at = c + SIMD3<Float>(side * 0.62, 0.012, dz)
                out.solid.add(F.diningChair(m, color: colours[k % 2]), transform: F.place(yaw: yaw, at: at))
                k += 1
            }
        }
        // A centrepiece bowl.
        out.solid.add(F.bowl(radius: 0.18, height: 0.08, color: M.black, m), transform: simd_float4x4(translation: c + SIMD3(0, 0.742, 0)))
    }

    // MARK: Living room

    static func living(_ out: inout Batches, _ m: HouseMaterials, _ p: HouseProps.Materials, rng: inout ContentRNG) -> SIMD3<Float> {
        // Dark shaggy rug under the low square white-framed coffee table (reference 2.8).
        let table = SIMD3<Float>(2.6, 0.03, 19.0)
        rug(&out.solid, m.shag, center: SIMD2(2.9, 19.0), size: SIMD2(3.3, 2.7), height: 0.03, wholeDesign: false)
        out.solid.add(F.coffeeTable(size: 1.2, height: 0.38, m), transform: F.place(yaw: 0, at: table))
        // Long low sofa with a dark seat along the south glass, facing the fireplace.
        out.solid.add(F.sofa(length: 3.0, m), transform: F.place(yaw: .pi, at: SIMD3(3.55, 0, 20.62)))
        // Throw cushions on the sofa (sofa-local: front +Z, seat top ~0.38 m), leaning on the back.
        let sofaAt = F.place(yaw: .pi, at: SIMD3(3.55, 0, 20.62))
        for (x, yaw, colour) in [(Float(-1.22), Float(0.18), M.rust), (-0.66, -0.25, M.oatmeal), (1.2, -0.12, M.olive)] {
            let tilt = simd_float4x4(translation: SIMD3(x, 0.6, -0.16)) * simd_float4x4(rotationAbout: SIMD3(0, 1, 0), angle: yaw)
                * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: -0.32)
            out.solid.add(HouseProps.throwCushion(color: colour).transformed(by: tilt), m.upholstery, transform: sofaAt)
        }
        // Walnut hi-fi console against the south glass, west of the sofa, its front to the room.
        let consoleAt = F.place(yaw: .pi, at: SIMD3(1.05, 0, 21.11))
        let (console, lid) = HouseProps.hifiConsole(width: 1.6, m, p)
        out.solid.add(console, transform: consoleAt)
        out.glass.add(lid, transform: consoleAt)
        out.solid.add(F.books(count: 2, rng: &rng, m), transform: consoleAt * F.place(yaw: 0.1, at: SIMD3(-0.45, 0.56, 0.02)))
        // Two lounge chairs near the south-west glass corner, turned towards the table.
        out.solid.add(F.loungeChair(m, seat: M.oatmeal), transform: F.place(yaw: .pi / 2 + 0.35, at: SIMD3(1.05, 0, 18.35)))
        out.solid.add(F.loungeChair(m, seat: M.sage), transform: F.place(yaw: .pi / 2 - 0.25, at: SIMD3(1.05, 0, 19.75)))
        // Side table and lamp at the sofa's east end.
        let side = SIMD3<Float>(5.45, 0, 20.62)
        out.solid.add(HG.tint(HG.cbox(side.x - 0.25, 0, side.z - 0.25, side.x + 0.25, 0.48, side.z + 0.25, chamfer: 0.01), M.sage), m.lacquer)
        let (lamp, shadeY) = F.tableLamp(m)
        for mat in lamp.order {
            if mat == m.lampShade { out.emissive.add(lamp.parts[mat]!, mat, transform: simd_float4x4(translation: side + SIMD3(0, 0.48, 0))) }
            else { out.solid.add(lamp.parts[mat]!, mat, transform: simd_float4x4(translation: side + SIMD3(0, 0.48, 0))) }
        }
        // On the coffee table: an open book, a stack of two, a bowl, two glasses and an ashtray.
        let top = table.y + 0.38
        out.solid.add(HouseProps.openBook(cover: SIMD3(0.10, 0.20, 0.30), m), transform: F.place(yaw: 0.35, at: SIMD3(table.x - 0.12, top, table.z + 0.22)))
        out.solid.add(F.books(count: 2, rng: &rng, m), transform: F.place(yaw: -0.15, at: SIMD3(table.x - 0.3, top, table.z - 0.25)))
        out.solid.add(F.bowl(radius: 0.13, height: 0.07, color: M.jamaicaBrown, m), transform: simd_float4x4(translation: SIMD3(table.x + 0.25, top, table.z - 0.2)))
        out.solid.add(HouseProps.ashtray(m), m.lacquer, transform: simd_float4x4(translation: SIMD3(table.x + 0.33, top, table.z + 0.36)))
        out.glass.add(F.stemGlass(m), transform: simd_float4x4(translation: SIMD3(table.x + 0.12, top, table.z + 0.4)))
        out.glass.add(F.tumbler(m), transform: simd_float4x4(translation: SIMD3(table.x + 0.4, top, table.z + 0.12)))
        // A magazine rack between the lounge chairs by the west glass.
        out.solid.add(HouseProps.magazineRack(rng: &rng, m), transform: F.place(yaw: .pi / 2, at: SIMD3(0.42, 0, 19.05)))
        // A floor plant by the west glass, behind the lounge chairs.
        out.solid.add(F.plant(height: 1.1, rng: &rng, m), transform: simd_float4x4(translation: SIMD3(0.45, 0, 17.2)))
        return side + SIMD3(0, 0.48 + shadeY, 0)
    }

    // MARK: Bedrooms

    static func bedrooms(_ out: inout Batches, _ m: HouseMaterials, rng: inout ContentRNG) -> (SIMD3<Float>, SIMD3<Float>) {
        var b = MeshBatch()
        defer { out.solid.add(b) }
        let t = L.wallThickness * 0.5
        // Master bedroom storage along the whole north wall: mahogany doors to 2.13 m, gypsum above.
        b.add(HG.cbox(-6.096 + t, 0.08, t, -t, 2.13, t + 0.62, chamfer: 0.005), m.wood)
        b.add(HG.box(-6.096 + t, 0, t + 0.04, -t, 0.08, t + 0.58), m.darkMetal)
        b.add(HG.box(-6.096 + t, 2.13, t, -t, L.ceiling, t + 0.62), m.gypsum)
        var x = -6.096 + t
        while x < -t {
            b.add(HG.box(x - 0.006, 0.08, t + 0.62, x + 0.006, 2.13, t + 0.632), m.stainless)
            x += 0.6
        }
        // Master bed, head to the storage wall, facing the pool.
        bed(&out, m, center: SIMD2(-3.0, 1.85), width: 1.65, cover: M.rust)
        rug(&out.solid, m.flatRug, center: SIMD2(-3.0, 3.4), size: SIMD2(2.6, 1.7), height: 0.012)
        out.solid.add(HG.tint(HG.cbox(-4.25, 0, 0.82, -3.9, 0.5, 1.3, chamfer: 0.01), M.whiteOpal), m.lacquer)
        let masterLamp = SIMD3<Float>(-4.07, 0.5, 1.06)
        let (lamp, shadeY) = F.tableLamp(m)
        for mat in lamp.order {
            let tr = simd_float4x4(translation: masterLamp)
            if mat == m.lampShade { out.emissive.add(lamp.parts[mat]!, mat, transform: tr) } else { out.solid.add(lamp.parts[mat]!, mat, transform: tr) }
        }
        // Children's room: two single beds, a desk, a rug.
        bed(&out, m, center: SIMD2(-11.35, 1.75), width: 0.95, cover: M.sage)
        bed(&out, m, center: SIMD2(-7.0, 1.75), width: 0.95, cover: SIMD3(0.10, 0.16, 0.30))
        rug(&out.solid, m.flatRug, center: SIMD2(-9.15, 3.6), size: SIMD2(2.2, 1.6), height: 0.012)
        out.solid.add(F.table(width: 1.1, depth: 0.55, height: 0.72, top: M.whiteOpal, m), transform: F.place(yaw: 0, at: SIMD3(-9.15, 0, 0.5)))
        out.solid.add(F.diningChair(m, color: M.jamaicaBrown), transform: F.place(yaw: .pi, at: SIMD3(-9.15, 0, 1.05)))
        let childLamp = SIMD3<Float>(-8.75, 0.72, 0.45)
        for mat in lamp.order {
            let tr = simd_float4x4(translation: childLamp)
            if mat == m.lampShade { out.emissive.add(lamp.parts[mat]!, mat, transform: tr) } else { out.solid.add(lamp.parts[mat]!, mat, transform: tr) }
        }
        out.solid.add(F.books(count: 4, rng: &rng, m), transform: F.place(yaw: 0.1, at: SIMD3(-9.5, 0.72, 0.5)))
        return (masterLamp + SIMD3(0, shadeY, 0), childLamp + SIMD3(0, shadeY, 0))
    }

    static func bed(_ out: inout Batches, _ m: HouseMaterials, center c: SIMD2<Float>, width: Float, cover: SIMD3<Float>) {
        let hw = width / 2, z0 = c.y - 1.0, z1 = c.y + 1.0
        out.solid.add(HG.box(c.x - hw + 0.06, 0, z0 + 0.06, c.x + hw - 0.06, 0.14, z1 - 0.06), m.darkMetal)
        out.solid.add(HG.cbox(c.x - hw, 0.14, z0, c.x + hw, 0.30, z1, chamfer: 0.01), m.wood)
        out.solid.add(HG.tint(HG.cushion(c.x - hw + 0.02, 0.30, z0 + 0.02, c.x + hw - 0.02, 0.48, z1 - 0.02), M.whiteOpal), m.upholstery)
        out.solid.add(HG.tint(HG.cushion(c.x - hw - 0.01, 0.40, z0 + 0.55, c.x + hw + 0.01, 0.52, z1 + 0.01), cover), m.upholstery)
        let pillows = width > 1.2 ? [c.x - hw / 2, c.x + hw / 2] : [c.x]
        for px in pillows {
            out.solid.add(HG.tint(HG.cushion(px - 0.33, 0.48, z0 + 0.06, px + 0.33, 0.6, z0 + 0.46), M.whiteOpal * 0.97), m.upholstery)
        }
    }

    /// A rug as a thin chamfered slab. `wholeDesign`: the texture is one whole rug (uv 0..1
    /// across it, for the banded flat-weave); otherwise uvs are in metres (the shag repeats).
    static func rug(_ b: inout MeshBatch, _ mat: MaterialID, center c: SIMD2<Float>, size s: SIMD2<Float>, height h: Float,
                    wholeDesign: Bool = true) {
        var g = Shapes.chamferedBox(size: SIMD3(s.x, h, s.y), chamfer: h * 0.45, center: SIMD3(c.x, h / 2, c.y))
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            g.vertices[i].uv0 = wholeDesign ? SIMD2((p.x - c.x) / s.x + 0.5, (p.z - c.y) / s.y + 0.5) : SIMD2(p.x, p.z)
        }
        b.add(g, mat)
    }

    // MARK: Terrace furniture

    static func terrace(_ out: inout Batches, _ m: HouseMaterials, _ p: HouseProps.Materials, rng: inout ContentRNG) {
        // Slatted chaise longues on the terrace that juts into the pool, feet towards the view to the
        // south-west. Kept out of the Shulman frame (more than 33° right of its heading).
        let chaise1 = F.place(yaw: -.pi / 4, at: SIMD3(-4.7, 0, 14.0))
        let chaise2 = F.place(yaw: -.pi / 4 + 0.15, at: SIMD3(-3.5, 0, 14.5))
        out.solid.add(F.chaise(m), transform: chaise1)
        out.solid.add(F.chaise(m), transform: chaise2)
        // Towels: a folded striped one at the foot of the first, a rolled one on the second.
        out.solid.add(HouseProps.foldedTowel(color: SIMD3(0.62, 0.60, 0.55), stripe: SIMD3(0.10, 0.22, 0.38)), m.upholstery,
                      transform: chaise1 * F.place(yaw: 0.1, at: SIMD3(0, 0.352, 0.62)))
        out.solid.add(HouseProps.rolledTowel(color: SIMD3(0.55, 0.12, 0.08)), m.upholstery, transform: chaise2 * F.place(yaw: 0.05, at: SIMD3(0, 0.352, 0.05)))
        // A round side table between their heads with a drink and a paperback.
        let sideAt = SIMD3<Float>(-3.4, 0, 13.25)
        out.solid.add(HouseProps.roundSideTable(m), transform: simd_float4x4(translation: sideAt))
        out.glass.add(F.tumbler(m), transform: simd_float4x4(translation: sideAt + SIMD3(0.08, 0.44, -0.05)))
        out.solid.add(F.books(count: 1, rng: &rng, m), transform: F.place(yaw: 0.6, at: sideAt + SIMD3(-0.06, 0.44, 0.07)))
        // Lounge chairs and a low table on the west terrace beyond the pool.
        out.solid.add(F.loungeChair(m, seat: M.whiteOpal), transform: F.place(yaw: .pi * 0.85, at: SIMD3(-16.6, 0, 11.6)))
        out.solid.add(F.loungeChair(m, seat: M.whiteOpal), transform: F.place(yaw: .pi * 1.1, at: SIMD3(-15.2, 0, 11.4)))
        out.solid.add(F.table(width: 0.6, depth: 0.6, height: 0.4, top: M.whiteOpal, m), transform: F.place(yaw: 0, at: SIMD3(-15.9, 0, 12.6)))
        out.glass.add(F.tumbler(m), transform: simd_float4x4(translation: SIMD3(-15.8, 0.4, 12.5)))
        out.solid.add(HouseProps.ashtray(m), m.lacquer, transform: simd_float4x4(translation: SIMD3(-16.0, 0.4, 12.7)))
        // Bowl planters on the south-west terrace: an agave and a dish of echeverias, against the view.
        out.solid.add(HouseProps.bowlPlanter(radius: 0.48, height: 0.42, succulents: false, rng: &rng, m, p),
                      transform: simd_float4x4(translation: SIMD3(-15.4, 0, 16.9)))
        out.solid.add(HouseProps.bowlPlanter(radius: 0.36, height: 0.30, succulents: true, rng: &rng, m, p),
                      transform: simd_float4x4(translation: SIMD3(-14.2, 0, 17.7)))
    }
}
