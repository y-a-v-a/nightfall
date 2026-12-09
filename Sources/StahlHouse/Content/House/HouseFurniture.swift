import DemoKit
import Foundation
import Nightfall
import simd

/// Furniture pieces in local coordinates: origin on the floor at the piece's
/// centre, the front (where a sitter faces) towards +Z. Van Keppel-Green style:
/// thin black steel rod frames bent with real radii, soft piped cushions with a
/// slight crown, rounded lacquer and walnut slabs.
enum HouseFurniture {
    typealias M = HouseMaterials

    static func place(yaw: Float, at p: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(translation: p, rotation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
    }

    /// Thin steel rod between two points.
    static func rod(_ a: SIMD3<Float>, _ b: SIMD3<Float>, r: Float = 0.011) -> MeshGeometry {
        Shapes.cylinder(from: a, to: b, radius: r, segments: 10)
    }

    /// Bent steel rod through `pts` with rounded bends.
    static func bent(_ pts: [SIMD3<Float>], r: Float = 0.011, bend: Float = 0.045) -> MeshGeometry {
        Soft.tube(pts, radius: r, bend: bend, sides: 10)
    }

    /// An upholstered cushion lying flat (thickness along Y) with welted seams round its top
    /// and bottom edges. Returns the cushion and its piping (same colour, a shade darker).
    static func pipedCushion(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, radius r: Float, crown: Float,
                             color: SIMD3<Float>, piping: Bool = true) -> MeshGeometry {
        var g = HG.tint(Soft.box(lo, hi, radius: r, bulge: SIMD3(crown * 0.15, crown, crown * 0.25), arc: 3, middle: 4), color)
        if piping {
            let k = r * 0.29, pr = min(0.0055, r * 0.16)
            for y in [hi.y - k, lo.y + k] {
                g.append(HG.tint(Soft.piping(lo + SIMD3(k, 0, k), hi - SIMD3(k, 0, k), y: y, radius: pr, cornerRadius: r * 0.8), color * 0.85))
            }
        }
        return g
    }

    /// Stands a flat-lying cushion (built with thickness along Y, length along Z, centred on
    /// the origin) up as a back cushion reclined by `recline` radians, centred at `at`.
    static func standUp(_ g: MeshGeometry, recline: Float, at: SIMD3<Float>) -> MeshGeometry {
        g.transformed(by: simd_float4x4(translation: at) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: .pi / 2 - recline))
    }

    /// Long low sofa: black steel frame on tapered legs, an upholstered deck, three piped seat
    /// cushions and three reclined back cushions, a black lacquer back rail, thin rod arms.
    static func sofa(length: Float, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let hl = length / 2, d: Float = 0.84
        // Frame rails and tapered legs.
        b.add(Soft.box(SIMD3(-hl, 0.15, -d / 2), SIMD3(hl, 0.19, -d / 2 + 0.03), radius: 0.006), m.darkMetal)
        b.add(Soft.box(SIMD3(-hl, 0.15, d / 2 - 0.03), SIMD3(hl, 0.19, d / 2), radius: 0.006), m.darkMetal)
        for x in [-hl, hl - 0.03] { b.add(Soft.box(SIMD3(x, 0.15, -d / 2), SIMD3(x + 0.03, 0.19, d / 2), radius: 0.006), m.darkMetal) }
        for x in [-hl + 0.07, 0, hl - 0.07] { for z in [-d / 2 + 0.06, d / 2 - 0.06] {
            b.add(Soft.leg(from: SIMD3(x, 0, z), to: SIMD3(x, 0.155, z), r0: 0.011, r1: 0.017), m.darkMetal)
        } }
        // Upholstered deck.
        b.add(HG.tint(Soft.box(SIMD3(-hl + 0.01, 0.19, -d / 2 + 0.02), SIMD3(hl - 0.01, 0.22, d / 2 - 0.01), radius: 0.012), M.charcoal * 0.8), m.upholstery)
        let n = 3
        let w = (length - 0.03) / Float(n)
        for i in 0..<n {
            let x0 = -hl + 0.015 + Float(i) * w
            // Seat cushion.
            b.add(pipedCushion(SIMD3(x0 + 0.006, 0.22, -d / 2 + 0.17), SIMD3(x0 + w - 0.006, 0.37, d / 2 - 0.005),
                               radius: 0.045, crown: 0.016, color: M.charcoal), m.upholstery)
            // Back cushion, built lying down then stood up.
            let back = pipedCushion(SIMD3(-w / 2 + 0.008, -0.075, -0.17), SIMD3(w / 2 - 0.008, 0.075, 0.17),
                                    radius: 0.05, crown: 0.018, color: M.charcoal * 1.12)
            b.add(standUp(back, recline: 0.22, at: SIMD3(x0 + w / 2, 0.56, -d / 2 + 0.12)), m.upholstery)
        }
        // Black lacquer back rail.
        b.add(HG.tint(Soft.box(SIMD3(-hl, 0.19, -d / 2), SIMD3(hl, 0.47, -d / 2 + 0.05), radius: 0.012), M.black), m.lacquer)
        // Rod arms at both ends.
        for s: Float in [-1, 1] {
            let x = s * (hl + 0.012)
            b.add(bent([SIMD3(x, 0.19, -d / 2 + 0.04), SIMD3(x, 0.50, -d / 2 + 0.06), SIMD3(x, 0.50, d / 2 - 0.12),
                        SIMD3(x, 0.19, d / 2 - 0.05)], r: 0.011, bend: 0.06), m.darkMetal)
        }
        return b
    }

    /// Lounge chair: continuous bent-rod side frames, walnut arm caps, a crowned piped seat
    /// cushion and a reclined back cushion.
    static func loungeChair(_ m: HouseMaterials, seat: SIMD3<Float> = M.oatmeal) -> MeshBatch {
        var b = MeshBatch()
        let hw: Float = 0.36
        for s in [-hw, hw] {
            // Front leg up to the seat rail, along it and up the back.
            b.add(bent([SIMD3(s, 0, 0.37), SIMD3(s, 0.33, 0.33), SIMD3(s, 0.30, -0.30), SIMD3(s, 0.82, -0.50)], r: 0.012, bend: 0.06), m.darkMetal)
            b.add(bent([SIMD3(s, 0.30, -0.30), SIMD3(s, 0.10, -0.34), SIMD3(s, 0, -0.37)], r: 0.012, bend: 0.05), m.darkMetal)
            // Arm: rises from the seat rail and runs back.
            b.add(bent([SIMD3(s, 0.33, 0.30), SIMD3(s, 0.555, 0.20), SIMD3(s, 0.555, -0.32), SIMD3(s, 0.45, -0.38)], r: 0.011, bend: 0.05), m.darkMetal)
            b.add(Soft.box(SIMD3(s - 0.032, 0.565, -0.30), SIMD3(s + 0.032, 0.59, 0.22), radius: 0.011), m.wood)
        }
        b.add(rod(SIMD3(-hw, 0.33, 0.33), SIMD3(hw, 0.33, 0.33)), m.darkMetal)
        b.add(rod(SIMD3(-hw, 0.30, -0.30), SIMD3(hw, 0.30, -0.30)), m.darkMetal)
        b.add(rod(SIMD3(-hw, 0.08, -0.35), SIMD3(hw, 0.08, -0.35), r: 0.009), m.darkMetal)
        // Seat cushion, sloping back a little.
        var seatG = pipedCushion(SIMD3(-hw + 0.025, -0.055, -0.33), SIMD3(hw - 0.025, 0.055, 0.33), radius: 0.04, crown: 0.02, color: seat)
        seatG = seatG.transformed(by: simd_float4x4(translation: SIMD3(0, 0.37, 0.005)) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: 0.08))
        b.add(seatG, m.upholstery)
        let back = pipedCushion(SIMD3(-hw + 0.03, -0.05, -0.28), SIMD3(hw - 0.03, 0.05, 0.28), radius: 0.04, crown: 0.018, color: seat)
        b.add(standUp(back, recline: 0.38, at: SIMD3(0, 0.62, -0.42)), m.upholstery)
        return b
    }

    /// Dining chair: back legs bent up into the back posts, front legs, side rails and
    /// stretchers in black rod; a crowned piped seat and a curved back pad.
    static func diningChair(_ m: HouseMaterials, color: SIMD3<Float>) -> MeshBatch {
        var b = MeshBatch()
        let hw: Float = 0.215
        for x in [-hw, hw] {
            b.add(bent([SIMD3(x, 0, -0.22), SIMD3(x, 0.43, -0.215), SIMD3(x, 0.86, -0.27)], r: 0.0105, bend: 0.08), m.darkMetal)
            b.add(bent([SIMD3(x, 0, 0.22), SIMD3(x, 0.41, 0.205), SIMD3(x, 0.415, -0.20)], r: 0.0105, bend: 0.035), m.darkMetal)
        }
        b.add(rod(SIMD3(-hw, 0.14, 0.215), SIMD3(hw, 0.14, 0.215), r: 0.008), m.darkMetal)
        b.add(rod(SIMD3(-hw, 0.14, -0.22), SIMD3(hw, 0.14, -0.22), r: 0.008), m.darkMetal)
        b.add(rod(SIMD3(-hw, 0.405, 0.205), SIMD3(hw, 0.405, 0.205), r: 0.009), m.darkMetal)
        b.add(pipedCushion(SIMD3(-hw - 0.012, 0.415, -0.215), SIMD3(hw + 0.012, 0.475, 0.235), radius: 0.024, crown: 0.012, color: color), m.upholstery)
        // Back pad: thin, curved round the sitter (bend the flat cushion about Y), slightly reclined.
        var pad = pipedCushion(SIMD3(-hw - 0.005, -0.02, -0.11), SIMD3(hw + 0.005, 0.02, 0.11), radius: 0.017, crown: 0.006, color: color)
        for i in pad.vertices.indices {
            var p = pad.vertices[i].position
            p.y += 0.9 * p.x * p.x            // curve: the ends come forward (+Y lying = +Z standing)
            pad.vertices[i].position = p
        }
        b.add(standUp(pad, recline: 0.14, at: SIMD3(0, 0.73, -0.262)), m.upholstery)
        return b
    }

    /// Low square coffee table: white lacquer top on an apron, square legs, walnut shelf.
    static func coffeeTable(size: Float, height: Float, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let h = size / 2, leg: Float = 0.045
        b.add(HG.tint(Soft.box(SIMD3(-h, height - 0.032, -h), SIMD3(h, height, h), radius: 0.008), M.whiteOpal), m.lacquer)
        b.add(HG.tint(Soft.box(SIMD3(-h + 0.025, height - 0.085, -h + 0.025), SIMD3(h - 0.025, height - 0.03, h - 0.025), radius: 0.006),
                      M.whiteOpal * 0.94), m.lacquer)
        for x in [-h + leg / 2 + 0.02, h - leg / 2 - 0.02] { for z in [-h + leg / 2 + 0.02, h - leg / 2 - 0.02] {
            b.add(HG.tint(Soft.box(SIMD3(x - leg / 2, 0, z - leg / 2), SIMD3(x + leg / 2, height - 0.03, z + leg / 2), radius: 0.006),
                          M.whiteOpal), m.lacquer)
        } }
        b.add(Soft.box(SIMD3(-h + 0.065, 0.08, -h + 0.065), SIMD3(h - 0.065, 0.102, h - 0.065), radius: 0.005), m.wood)
        return b
    }

    /// Rectangular table: rounded lacquer top on black steel flat-bar legs with stretchers.
    static func table(width: Float, depth: Float, height: Float, top: SIMD3<Float>, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let hw = width / 2, hd = depth / 2
        b.add(HG.tint(Soft.box(SIMD3(-hw, height - 0.032, -hd), SIMD3(hw, height, hd), radius: 0.01), top), m.lacquer)
        for x in [-hw + 0.08, hw - 0.08] {
            for z in [-hd + 0.09, hd - 0.09] {
                b.add(Soft.box(SIMD3(x - 0.014, 0, z - 0.02), SIMD3(x + 0.014, height - 0.032, z + 0.02), radius: 0.004), m.darkMetal)
            }
            b.add(Soft.box(SIMD3(x - 0.012, height - 0.075, -hd + 0.09), SIMD3(x + 0.012, height - 0.032, hd - 0.09), radius: 0.004), m.darkMetal)
        }
        b.add(Soft.box(SIMD3(-hw + 0.08, 0.12, -0.012), SIMD3(hw - 0.08, 0.145, 0.012), radius: 0.004), m.darkMetal)
        return b
    }

    /// Slatted outdoor chaise longue on a tubular frame, back raised, wheels at the head.
    static func chaise(_ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let hw: Float = 0.32, seatY: Float = 0.33
        for x in [-hw, hw] {
            b.add(Soft.box(SIMD3(x - 0.02, seatY - 0.06, -0.95), SIMD3(x + 0.02, seatY, 0.95), radius: 0.008), m.lacquer)
            b.add(Soft.box(SIMD3(x - 0.018, 0, 0.82), SIMD3(x + 0.018, seatY - 0.05, 0.86), radius: 0.006), m.lacquer)
            let side: Float = x > 0 ? 1 : -1
            b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.09, 0), SIMD2(0.092, 0.01), SIMD2(0.092, 0.03), SIMD2(0.09, 0.04), SIMD2(0, 0.04)], segments: 20)
                    .transformed(by: simd_float4x4(translation: SIMD3(x + side * 0.02, 0.09, -0.86),
                                                   rotation: simd_quatf(angle: -side * .pi / 2, axis: SIMD3(0, 0, 1)))), m.darkMetal)
        }
        var z: Float = -0.10
        while z < 0.92 {
            b.add(Soft.box(SIMD3(-hw + 0.02, seatY, z), SIMD3(hw - 0.02, seatY + 0.022, z + 0.07), radius: 0.006), m.wood)
            z += 0.095
        }
        let pivot = SIMD3<Float>(0, seatY, -0.12)
        let rot = simd_float4x4(translation: pivot) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: 0.7) * simd_float4x4(translation: -pivot)
        var zb: Float = -0.92
        while zb < -0.15 {
            b.add(Soft.box(SIMD3(-hw + 0.02, seatY, zb), SIMD3(hw - 0.02, seatY + 0.022, zb + 0.07), radius: 0.006), m.wood, transform: rot)
            zb += 0.095
        }
        for x in [-hw + 0.03, hw - 0.03] {
            b.add(Soft.box(SIMD3(x - 0.012, seatY - 0.03, -0.92), SIMD3(x + 0.012, seatY, -0.12), radius: 0.005), m.lacquer, transform: rot)
        }
        b.add(rod(SIMD3(-hw + 0.05, seatY, -0.62), SIMD3(-hw + 0.05, seatY + 0.33, -0.50), r: 0.01), m.darkMetal)
        b.add(rod(SIMD3(hw - 0.05, seatY, -0.62), SIMD3(hw - 0.05, seatY + 0.33, -0.50), r: 0.01), m.darkMetal)
        return b
    }

    /// Table lamp: turned base, brass stem, drum shade (emissive). Returns the shade centre height.
    static func tableLamp(_ m: HouseMaterials) -> (MeshBatch, Float) {
        var b = MeshBatch()
        b.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(0.09, 0), SIMD2(0.1, 0.012), SIMD2(0.1, 0.022), SIMD2(0.085, 0.10), SIMD2(0.05, 0.22),
                                    SIMD2(0.028, 0.30), SIMD2(0, 0.31)], segments: 28), M.black), m.lacquer)
        b.add(Shapes.cylinder(from: SIMD3(0, 0.30, 0), to: SIMD3(0, 0.40, 0), radius: 0.008, segments: 8), m.chrome)
        // Drum shade: an open cylinder (both sides visible) — emitted luminance on the outside.
        b.add(MeshBuilder.cylinder(radius: 0.15, height: 0.24, segments: 40, capped: false, center: SIMD3(0, 0.36, 0)), m.lampShade)
        return (b, 0.48)
    }

    /// Ceiling canopy, brass stem and fitter of a globe pendant whose sphere (radius `r`) is
    /// centred at `c`, hung from a ceiling at `ceiling`.
    static func pendantFittings(centre c: SIMD3<Float>, radius r: Float, ceiling: Float, _ m: HouseMaterials,
                                _ p: HouseProps.Materials) -> MeshBatch {
        var b = MeshBatch()
        let top = c.y + r
        // Fitter: a spun brass neck gripping the top of the globe.
        b.add(Shapes.lathe([SIMD2(0, top - 0.035), SIMD2(0.052, top - 0.03), SIMD2(0.058, top - 0.018), SIMD2(0.05, top + 0.005),
                            SIMD2(0.03, top + 0.03), SIMD2(0.016, top + 0.045), SIMD2(0, top + 0.045)], segments: 28,
                           center: SIMD3(c.x, 0, c.z)), p.brass)
        // Stem.
        b.add(Shapes.cylinder(from: SIMD3(c.x, top + 0.04, c.z), to: SIMD3(c.x, ceiling - 0.02, c.z), radius: 0.0055, segments: 10), p.brass)
        // Canopy: a shallow white dome against the ceiling with a brass finial ring.
        b.add(HG.tint(Shapes.lathe([SIMD2(0, ceiling - 0.036), SIMD2(0.03, ceiling - 0.035), SIMD2(0.055, ceiling - 0.026),
                                    SIMD2(0.068, ceiling - 0.008), SIMD2(0.07, ceiling), SIMD2(0, ceiling)], segments: 32,
                                   center: SIMD3(c.x, 0, c.z)), M.whiteOpal), m.lacquer)
        b.add(Shapes.lathe([SIMD2(0, ceiling - 0.046), SIMD2(0.012, ceiling - 0.045), SIMD2(0.012, ceiling - 0.034), SIMD2(0, ceiling - 0.034)],
                           segments: 16, center: SIMD3(c.x, 0, c.z)), p.brass)
        return b
    }

    /// A stack of books (vertex-coloured paper).
    static func books(count: Int, rng: inout ContentRNG, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        var y: Float = 0
        let colours: [SIMD3<Float>] = [M.rust, M.olive, M.black, M.oatmeal, SIMD3(0.12, 0.16, 0.30), SIMD3(0.45, 0.08, 0.06)]
        for _ in 0..<count {
            let w = rng.range(0.20, 0.30), d = rng.range(0.26, 0.34), t = rng.range(0.022, 0.045)
            var g = Soft.box(SIMD3(-w / 2, y, -d / 2), SIMD3(w / 2, y + t, d / 2), radius: 0.003, arc: 2)
            g = HG.rotated(g, yaw: rng.range(-0.25, 0.25), pivot: .zero)
            b.add(HG.tint(g, rng.pick(colours)), m.paper)
            y += t
        }
        return b
    }

    /// Cocktail glass / tumbler (lathe, glass).
    static func tumbler(_ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(Shapes.lathe([SIMD2(0, 0.002), SIMD2(0.032, 0.002), SIMD2(0.036, 0.095), SIMD2(0.033, 0.095), SIMD2(0.029, 0.01), SIMD2(0, 0.01)], segments: 20), m.glass)
        return b
    }

    static func stemGlass(_ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(Shapes.lathe([SIMD2(0, 0.001), SIMD2(0.035, 0.001), SIMD2(0.006, 0.01), SIMD2(0.005, 0.09), SIMD2(0.05, 0.13),
                            SIMD2(0.055, 0.135), SIMD2(0.048, 0.132), SIMD2(0.004, 0.096), SIMD2(0, 0.096)], segments: 20), m.glass)
        return b
    }

    /// Bowl (lathe, lacquer colour).
    static func bowl(radius r: Float, height h: Float, color: SIMD3<Float>, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(r * 0.45, 0), SIMD2(r * 0.85, h * 0.45), SIMD2(r, h), SIMD2(r * 0.93, h),
                                    SIMD2(r * 0.78, h * 0.5), SIMD2(r * 0.4, h * 0.12), SIMD2(0, h * 0.1)], segments: 28), color), m.lacquer)
        return b
    }

    /// Leafy house plant (philodendron): a pot, arching stems and pointed heart-shaped leaves
    /// with a folded midrib, drooping at the tips. Leaves are two-sided solid blades.
    static func plant(height: Float, rng: inout ContentRNG, _ m: HouseMaterials, pot: Bool = true) -> MeshBatch {
        var b = MeshBatch()
        if pot {
            b.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(0.12, 0), SIMD2(0.125, 0.01), SIMD2(0.165, 0.28), SIMD2(0.172, 0.30),
                                        SIMD2(0.158, 0.30), SIMD2(0.15, 0.27), SIMD2(0, 0.27)], segments: 32), M.whiteOpal), m.lacquer)
            b.add(Shapes.lathe([SIMD2(0, 0.265), SIMD2(0.15, 0.265), SIMD2(0.15, 0.27), SIMD2(0, 0.27)], segments: 24), m.soil)
        }
        let base: Float = pot ? 0.27 : 0
        let count = 13
        for k in 0..<count {
            let a = Float(k) * 2.39996 + rng.range(-0.2, 0.2)
            let lean = rng.range(0.25, 1.05)
            let len = height * rng.range(0.5, 1.0)
            let dir = SIMD3(cos(a), 0, sin(a))
            // Stem: rises, then arches out along `dir`.
            let mid = SIMD3(0, base, 0) + dir * (sin(lean) * len * 0.35) + SIMD3(0, cos(lean) * len * 0.75, 0)
            let tip = SIMD3(0, base, 0) + dir * (sin(lean) * len * 0.8) + SIMD3(0, cos(lean) * len * 0.85, 0)
            b.add(Soft.tube([SIMD3(0, base, 0), mid, tip], radius: 0.0045, bend: len * 0.25, sides: 5, caps: false), m.planting)
            let size = rng.range(0.13, 0.22) * (0.7 + 0.3 * len / height)
            b.add(HG.tint(leaf(at: tip, heading: a, length: size, droop: 0.5 + lean * 0.6), SIMD3(1, 1, 1) * rng.range(0.8, 1.2)), m.planting)
        }
        return b
    }

    /// One pointed heart-shaped leaf starting at `p`, pointing along `heading` (radians about
    /// Y), drooping by `droop` radians over its length. Two-sided, with a folded midrib.
    static func leaf(at p: SIMD3<Float>, heading: Float, length L: Float, droop: Float) -> MeshGeometry {
        var g = MeshGeometry()
        let dir = SIMD3(cos(heading), 0, sin(heading)), side = SIMD3(-sin(heading), 0, cos(heading))
        let steps = 7
        var pos = p
        for face in 0..<2 {
            pos = p
            let base = UInt32(g.vertices.count)
            for s in 0...steps {
                let u = Float(s) / Float(steps)
                let angle = 0.25 - droop * u              // starts slightly up, curls down
                let fwd = dir * cos(angle) + SIMD3(0, sin(angle), 0)
                if s > 0 { pos += fwd * (L / Float(steps)) }
                // Heart outline: wide near the base (lobes), pointed tip.
                let w = L * 0.42 * pow(sin(.pi * min(1, (u + 0.08) / 1.08)), 0.8) * (1 - 0.35 * u)
                let up = simd_normalize(simd_cross(fwd, side))
                let upOut = up.y < 0 ? -up : up
                let fold = w * 0.18                       // the midrib sits lower than the edges
                let lift: Float = face == 0 ? 0 : -0.0015
                for (j, k) in [Float(-1), 0, 1].enumerated() {
                    let q = pos + side * (w * k) + upOut * ((k == 0 ? -fold : 0) + lift)
                    let n = simd_normalize(upOut - side * k * 0.3) * (face == 0 ? 1 : -1)
                    g.vertices.append(Vertex(position: q, normal: n, tangent: SIMD4(side, 1), uv0: SIMD2(Float(j) * w, u * L)))
                }
            }
            for s in 0..<UInt32(steps) {
                let r0 = base + s * 3, r1 = r0 + 3
                g.indices += [r0, r1, r1 + 1, r0, r1 + 1, r0 + 1, r0 + 1, r1 + 1, r1 + 2, r0 + 1, r1 + 2, r0 + 2]
            }
        }
        Vegetation.fixWinding(&g)
        return g
    }
}
