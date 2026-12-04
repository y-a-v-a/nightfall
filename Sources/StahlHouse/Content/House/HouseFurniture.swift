import Foundation
import Nightfall
import simd

/// Furniture pieces in local coordinates: origin on the floor at the piece's
/// centre, the front (where a sitter faces) towards +Z. Van Keppel-Green style:
/// thin black steel frames, chamfered upholstered slabs, lacquer colours.
enum HouseFurniture {
    typealias M = HouseMaterials

    static func place(yaw: Float, at p: SIMD3<Float>) -> simd_float4x4 {
        simd_float4x4(translation: p, rotation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0)))
    }

    /// Thin steel rod between two points.
    static func rod(_ a: SIMD3<Float>, _ b: SIMD3<Float>, r: Float = 0.011) -> MeshGeometry {
        Shapes.cylinder(from: a, to: b, radius: r, segments: 10)
    }

    /// Long low sofa: black steel frame, dark charcoal seat and back cushions, low back.
    static func sofa(length: Float, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let hl = length / 2, d: Float = 0.82
        // Frame: a rectangular steel tube base on slim legs.
        b.add(HG.box(-hl, 0.16, -d / 2, hl, 0.20, d / 2), m.darkMetal)
        for x in [-hl + 0.06, hl - 0.06] { for z in [-d / 2 + 0.06, d / 2 - 0.06] {
            b.add(HG.box(x - 0.015, 0, z - 0.015, x + 0.015, 0.17, z + 0.015), m.darkMetal)
        } }
        // Seat cushions (three).
        let n = 3
        let w = (length - 0.04) / Float(n)
        for i in 0..<n {
            let x0 = -hl + 0.02 + Float(i) * w
            b.add(HG.tint(HG.cushion(x0 + 0.005, 0.20, -d / 2 + 0.16, x0 + w - 0.005, 0.40, d / 2 - 0.01), M.charcoal), m.upholstery)
            // Back cushions, slightly reclined.
            var back = HG.cushion(x0 + 0.005, 0, -0.09, x0 + w - 0.005, 0.30, 0.09)
            back = back.transformed(by: simd_float4x4(translation: SIMD3(0, 0.40, -d / 2 + 0.10)) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: -0.18))
            b.add(HG.tint(back, M.charcoal * 1.15), m.upholstery)
        }
        // Back rail behind the cushions.
        b.add(HG.tint(HG.cbox(-hl, 0.20, -d / 2, hl, 0.46, -d / 2 + 0.06, chamfer: 0.01), M.black), m.lacquer)
        return b
    }

    /// Lounge chair: bent steel rod sides, sling seat and reclined back cushions.
    static func loungeChair(_ m: HouseMaterials, seat: SIMD3<Float> = M.oatmeal) -> MeshBatch {
        var b = MeshBatch()
        let hw: Float = 0.36
        for s in [-hw, hw] {
            // Side frame: front leg, seat rail, back rail, back leg.
            let pts: [SIMD3<Float>] = [SIMD3(s, 0, 0.36), SIMD3(s, 0.36, 0.33), SIMD3(s, 0.30, -0.30), SIMD3(s, 0.78, -0.48)]
            for k in 0..<(pts.count - 1) { b.add(rod(pts[k], pts[k + 1], r: 0.012), m.darkMetal) }
            b.add(rod(SIMD3(s, 0.30, -0.30), SIMD3(s, 0, -0.36), r: 0.012), m.darkMetal)
            // Arm.
            b.add(rod(SIMD3(s, 0.36, 0.33), SIMD3(s, 0.56, 0.20), r: 0.011), m.darkMetal)
            b.add(rod(SIMD3(s, 0.56, 0.20), SIMD3(s, 0.56, -0.30), r: 0.011), m.darkMetal)
            b.add(HG.cbox(s - 0.03, 0.555, -0.30, s + 0.03, 0.585, 0.22, chamfer: 0.008), m.wood)
        }
        b.add(rod(SIMD3(-hw, 0.33, 0.33), SIMD3(hw, 0.33, 0.33)), m.darkMetal)
        b.add(rod(SIMD3(-hw, 0.30, -0.30), SIMD3(hw, 0.30, -0.30)), m.darkMetal)
        // Seat cushion, sloping back a little.
        var seatG = HG.cushion(-hw + 0.03, 0, -0.33, hw - 0.03, 0.10, 0.32)
        seatG = seatG.transformed(by: simd_float4x4(translation: SIMD3(0, 0.31, 0)) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: 0.08))
        b.add(HG.tint(seatG, seat), m.upholstery)
        var back = HG.cushion(-hw + 0.03, 0, -0.05, hw - 0.03, 0.55, 0.05)
        back = back.transformed(by: simd_float4x4(translation: SIMD3(0, 0.36, -0.34)) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: -0.38))
        b.add(HG.tint(back, seat), m.upholstery)
        return b
    }

    /// Dining chair: black steel frame, upholstered seat and back pad.
    static func diningChair(_ m: HouseMaterials, color: SIMD3<Float>) -> MeshBatch {
        var b = MeshBatch()
        let hw: Float = 0.22
        for x in [-hw, hw] {
            b.add(rod(SIMD3(x, 0, 0.21), SIMD3(x, 0.44, 0.2)), m.darkMetal)
            b.add(rod(SIMD3(x, 0, -0.21), SIMD3(x, 0.84, -0.25)), m.darkMetal)
            b.add(rod(SIMD3(x, 0.42, 0.2), SIMD3(x, 0.42, -0.22)), m.darkMetal)
        }
        b.add(HG.tint(HG.cushion(-hw - 0.01, 0.42, -0.22, hw + 0.01, 0.48, 0.23), color), m.upholstery)
        b.add(HG.tint(HG.cushion(-hw, 0.60, -0.27, hw, 0.82, -0.23), color), m.upholstery)
        return b
    }

    /// Low square coffee table with a white lacquer frame and top.
    static func coffeeTable(size: Float, height: Float, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let h = size / 2, leg: Float = 0.045
        b.add(HG.tint(HG.cbox(-h, height - 0.035, -h, h, height, h, chamfer: 0.008), M.whiteOpal), m.lacquer)
        b.add(HG.tint(HG.cbox(-h + 0.02, height - 0.09, -h + 0.02, h - 0.02, height - 0.035, h - 0.02, chamfer: 0.006), M.whiteOpal * 0.96), m.lacquer)
        for x in [-h + leg / 2 + 0.02, h - leg / 2 - 0.02] { for z in [-h + leg / 2 + 0.02, h - leg / 2 - 0.02] {
            b.add(HG.tint(HG.cbox(x - leg / 2, 0, z - leg / 2, x + leg / 2, height - 0.035, z + leg / 2, chamfer: 0.004), M.whiteOpal), m.lacquer)
        } }
        // Lower shelf in walnut.
        b.add(HG.cbox(-h + 0.06, 0.08, -h + 0.06, h - 0.06, 0.105, h - 0.06, chamfer: 0.004), m.wood)
        return b
    }

    /// Rectangular table: lacquer top on black steel legs.
    static func table(width: Float, depth: Float, height: Float, top: SIMD3<Float>, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let hw = width / 2, hd = depth / 2
        b.add(HG.tint(HG.cbox(-hw, height - 0.035, -hd, hw, height, hd, chamfer: 0.008), top), m.lacquer)
        for x in [-hw + 0.08, hw - 0.08] {
            b.add(HG.box(x - 0.015, 0, -hd + 0.08, x + 0.015, height - 0.035, -hd + 0.11), m.darkMetal)
            b.add(HG.box(x - 0.015, 0, hd - 0.11, x + 0.015, height - 0.035, hd - 0.08), m.darkMetal)
            b.add(HG.box(x - 0.015, height - 0.08, -hd + 0.08, x + 0.015, height - 0.035, hd - 0.08), m.darkMetal)
        }
        return b
    }

    /// Slatted outdoor chaise longue on a tubular frame, back raised, wheels at the head.
    static func chaise(_ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let hw: Float = 0.32, seatY: Float = 0.33
        // Frame rails and legs.
        for x in [-hw, hw] {
            b.add(HG.cbox(x - 0.02, seatY - 0.06, -0.95, x + 0.02, seatY, 0.95, chamfer: 0.006), m.lacquer)
            b.add(HG.box(x - 0.018, 0, 0.82, x + 0.018, seatY - 0.06, 0.86), m.lacquer)
            // Wheel at the head end, just outside the rail.
            let side: Float = x > 0 ? 1 : -1
            b.add(Shapes.cylinder(from: SIMD3(x + side * 0.02, 0.09, -0.86), to: SIMD3(x + side * 0.06, 0.09, -0.86), radius: 0.09, segments: 20), m.darkMetal)
        }
        // Foot slats (flat).
        var z: Float = -0.10
        while z < 0.92 {
            b.add(HG.cbox(-hw + 0.02, seatY, z, hw - 0.02, seatY + 0.022, z + 0.07, chamfer: 0.005), m.wood)
            z += 0.095
        }
        // Back slats, raised ~40°.
        let pivot = SIMD3<Float>(0, seatY, -0.12)
        let rot = simd_float4x4(translation: pivot) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: 0.7) * simd_float4x4(translation: -pivot)
        var zb: Float = -0.92
        while zb < -0.15 {
            b.add(HG.cbox(-hw + 0.02, seatY, zb, hw - 0.02, seatY + 0.022, zb + 0.07, chamfer: 0.005), m.wood, transform: rot)
            zb += 0.095
        }
        for x in [-hw + 0.03, hw - 0.03] {
            b.add(HG.box(x - 0.012, seatY - 0.03, -0.92, x + 0.012, seatY, -0.12), m.lacquer, transform: rot)
        }
        // Prop under the back.
        b.add(rod(SIMD3(-hw + 0.05, seatY, -0.62), SIMD3(-hw + 0.05, seatY + 0.33, -0.50), r: 0.01), m.darkMetal)
        b.add(rod(SIMD3(hw - 0.05, seatY, -0.62), SIMD3(hw - 0.05, seatY + 0.33, -0.50), r: 0.01), m.darkMetal)
        // A folded towel.
        b.add(HG.tint(HG.cushion(-0.22, seatY + 0.022, 0.45, 0.22, seatY + 0.06, 0.75), M.whiteOpal), m.upholstery)
        return b
    }

    /// Table lamp: turned base, brass stem, drum shade (emissive). Returns the shade centre height.
    static func tableLamp(_ m: HouseMaterials) -> (MeshBatch, Float) {
        var b = MeshBatch()
        b.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(0.09, 0), SIMD2(0.1, 0.02), SIMD2(0.08, 0.12), SIMD2(0.03, 0.30), SIMD2(0, 0.31)], segments: 24), M.black), m.lacquer)
        b.add(Shapes.cylinder(from: SIMD3(0, 0.30, 0), to: SIMD3(0, 0.40, 0), radius: 0.008, segments: 8), m.chrome)
        // Drum shade: an open cylinder (both sides visible) — emitted luminance on the outside.
        b.add(MeshBuilder.cylinder(radius: 0.15, height: 0.24, segments: 32, capped: false, center: SIMD3(0, 0.36, 0)), m.lampShade)
        return (b, 0.48)
    }

    /// A stack of books (vertex-coloured paper).
    static func books(count: Int, rng: inout ContentRNG, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        var y: Float = 0
        let colours: [SIMD3<Float>] = [M.rust, M.olive, M.black, M.oatmeal, SIMD3(0.12, 0.16, 0.30), SIMD3(0.45, 0.08, 0.06)]
        for _ in 0..<count {
            let w = rng.range(0.20, 0.30), d = rng.range(0.26, 0.34), t = rng.range(0.022, 0.045)
            var g = HG.cbox(-w / 2, y, -d / 2, w / 2, y + t, d / 2, chamfer: 0.003)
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

    /// Leafy house plant: a pot, stems and broad leaves (flattened spheres).
    static func plant(height: Float, rng: inout ContentRNG, _ m: HouseMaterials, pot: Bool = true) -> MeshBatch {
        var b = MeshBatch()
        if pot {
            b.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(0.14, 0), SIMD2(0.17, 0.30), SIMD2(0.16, 0.30), SIMD2(0, 0.28)], segments: 20), M.whiteOpal), m.lacquer)
        }
        let base: Float = pot ? 0.28 : 0
        // Philodendron-like: many arching stems, each ending in a drooping, pointed leaf ~15–25 cm long.
        for _ in 0..<16 {
            let a = rng.range(0, 2 * .pi), lean = rng.range(0.2, 0.95)
            let len = height * rng.range(0.45, 1.0)
            let tip = SIMD3(cos(a) * sin(lean) * len, base + cos(lean) * len, sin(a) * sin(lean) * len)
            b.add(rod(SIMD3(0, base, 0), tip, r: 0.004), m.planting)
            var leaf = MeshBuilder.sphere(radius: 1, segments: 10, rings: 6)
            let s = rng.range(0.055, 0.10)
            // Long axis outwards along the stem's heading, tipped down at the end.
            let rot = simd_quatf(angle: -a, axis: SIMD3(0, 1, 0)) * simd_quatf(angle: -0.5 - lean * 0.4, axis: SIMD3(0, 0, 1))
            let centre = tip + SIMD3(cos(a), -0.4, sin(a)) * (s * 0.9)
            leaf = leaf.transformed(by: simd_float4x4(translation: centre, rotation: rot, scale: SIMD3(s * 1.8, s * 0.12, s)))
            b.add(HG.tint(leaf, SIMD3(1, 1, 1) * rng.range(0.75, 1.25)), m.planting)
        }
        return b
    }
}
