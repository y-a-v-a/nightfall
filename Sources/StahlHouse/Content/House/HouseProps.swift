import DemoKit
import Foundation
import Nightfall
import simd

/// The small things that make the house look lived in: throw cushions, an open book and
/// an ashtray, a hi-fi console with a turntable and records, a magazine rack, towels by
/// the pool, and bowl planters with agaves and succulents on the terrace.
enum HouseProps {
    typealias M = HouseMaterials
    typealias F = HouseFurniture

    /// Materials only the props use (HouseMaterials stays untouched).
    struct Materials {
        let brass: MaterialID      // pendant fittings, tonearm details
        let succulent: MaterialID  // waxy blue-grey agave and echeveria leaves
        let concrete: MaterialID   // bowl planters (vertex colour carries the tone)
        let vinyl: MaterialID      // records and the turntable mat
        let fire: HouseFire.Materials

        init(scene: Scene) {
            brass = scene.add(Material(name: "props.brass", baseColor: SIMD3(0.78, 0.60, 0.34), metallic: 1, roughness: 0.32))
            var s = Material(name: "props.succulent", baseColor: SIMD3(0.16, 0.20, 0.17), roughness: 0.5)
            s.shadingModel = .foliage
            succulent = scene.add(s)
            concrete = scene.add(Material(name: "props.concrete", baseColor: SIMD3(1, 1, 1), roughness: 0.82))
            vinyl = scene.add(Material(name: "props.vinyl", baseColor: SIMD3(0.02, 0.02, 0.02), roughness: 0.22))
            fire = HouseFire.Materials(scene: scene)
        }
    }

    // MARK: Living room

    /// A soft square throw cushion standing up (front +Z), corners slightly pinched.
    static func throwCushion(size: Float = 0.44, color: SIMD3<Float>) -> MeshGeometry {
        let h = size / 2
        var g = Soft.box(SIMD3(-h, -h, -0.04), SIMD3(h, h, 0.04), radius: 0.04, bulge: SIMD3(0, 0, 0.075), arc: 3, middle: 6)
        // Pinch the corners in so it reads as a stuffed cushion rather than a block.
        for i in g.vertices.indices {
            var p = g.vertices[i].position
            let c = (abs(p.x) / h) * (abs(p.y) / h)
            p.z *= 1 - 0.7 * c * c
            p.x *= 1 - 0.06 * (abs(p.y) / h) * (abs(p.y) / h)   // edges draw in a little between corners
            p.y *= 1 - 0.06 * (abs(p.x) / h) * (abs(p.x) / h)
            g.vertices[i].position = p
        }
        return HG.tint(g, color)
    }

    /// An open book lying face up: two slightly raised page blocks and the cover.
    static func openBook(cover: SIMD3<Float>, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        let w: Float = 0.155, d: Float = 0.23
        b.add(HG.tint(Soft.box(SIMD3(-w - 0.006, 0, -d / 2 - 0.004), SIMD3(w + 0.006, 0.004, d / 2 + 0.004), radius: 0.002, arc: 2), cover), m.paper)
        for s: Float in [-1, 1] {
            var pages = Soft.box(SIMD3(0.004, 0.004, -d / 2), SIMD3(w, 0.016, d / 2), radius: 0.003, arc: 2)
            // Pages rise towards the spine like a real open book.
            pages = pages.transformed(by: simd_float4x4(rotationAbout: SIMD3(0, 0, 1), angle: 0.07))
            if s < 0 { pages = pages.transformed(by: simd_float4x4(scale: SIMD3(-1, 1, 1))) }
            b.add(HG.tint(pages, SIMD3(0.72, 0.69, 0.62)), m.paper)
        }
        return b
    }

    /// A heavy round glass-look ashtray in dark amber lacquer.
    static func ashtray(_ m: HouseMaterials) -> MeshGeometry {
        HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(0.07, 0), SIMD2(0.078, 0.008), SIMD2(0.078, 0.03), SIMD2(0.068, 0.034),
                              SIMD2(0.05, 0.02), SIMD2(0, 0.018)], segments: 32), SIMD3(0.22, 0.10, 0.03))
    }

    /// A walnut magazine rack: two bentwood ends and a slatted cradle holding magazines.
    static func magazineRack(rng: inout ContentRNG, _ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        for x: Float in [-0.21, 0.21] {
            b.add(Soft.tube([SIMD3(x, 0, -0.17), SIMD3(x, 0.40, -0.03), SIMD3(x, 0.40, 0.03), SIMD3(x, 0, 0.17)], radius: 0.012, bend: 0.06, sides: 8), m.wood)
        }
        for (y, z) in [(Float(0.07), Float(0)), (0.16, -0.05), (0.16, 0.05)] {
            b.add(Soft.box(SIMD3(-0.21, y - 0.008, z - 0.012), SIMD3(0.21, y + 0.008, z + 0.012), radius: 0.004, arc: 2), m.wood)
        }
        let colours: [SIMD3<Float>] = [SIMD3(0.55, 0.12, 0.08), SIMD3(0.62, 0.58, 0.48), SIMD3(0.10, 0.22, 0.35), SIMD3(0.70, 0.52, 0.10)]
        for k in 0..<4 {
            let lean = rng.range(-0.28, 0.28)
            var mag = Soft.box(SIMD3(-0.17, 0, -0.004), SIMD3(0.17, 0.27, 0.004), radius: 0.002, arc: 1)
            mag = mag.transformed(by: simd_float4x4(translation: SIMD3(rng.range(-0.02, 0.02), 0.08, Float(k) * 0.012 - 0.018))
                                  * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: lean))
            b.add(HG.tint(mag, colours[k % colours.count]), m.paper)
        }
        return b
    }

    /// A low walnut hi-fi console on hairpin legs with sliding doors, a turntable (record on,
    /// dust cover open) and a few LP sleeves leaning against it. Front towards +Z.
    /// Returns the solid parts and the glass dust cover.
    static func hifiConsole(width: Float, _ m: HouseMaterials, _ p: Materials) -> (MeshBatch, MeshBatch) {
        var b = MeshBatch(), glass = MeshBatch()
        let hw = width / 2, d: Float = 0.42, legH: Float = 0.2, top: Float = 0.56
        // Hairpin legs.
        for x in [-hw + 0.08, hw - 0.08] { for z in [-d / 2 + 0.07, d / 2 - 0.07] {
            b.add(Soft.tube([SIMD3(x - 0.03, legH, z), SIMD3(x, 0.004, z), SIMD3(x + 0.03, legH, z)], radius: 0.006, bend: 0.025, sides: 8), m.darkMetal)
        } }
        // Cabinet with a recessed plinth line, sliding doors and pulls.
        b.add(Soft.box(SIMD3(-hw, legH, -d / 2), SIMD3(hw, top, d / 2), radius: 0.012), m.wood)
        b.add(Soft.box(SIMD3(-hw + 0.01, legH + 0.03, d / 2 - 0.004), SIMD3(-0.003, top - 0.03, d / 2 + 0.006), radius: 0.003, arc: 2), m.wood)
        b.add(Soft.box(SIMD3(0.003, legH + 0.03, d / 2 - 0.004), SIMD3(hw - 0.01, top - 0.03, d / 2 + 0.006), radius: 0.003, arc: 2), m.wood)
        for x in [-0.05, 0.05] as [Float] {
            b.add(Soft.box(SIMD3(x - 0.004, legH + 0.13, d / 2 + 0.006), SIMD3(x + 0.004, legH + 0.22, d / 2 + 0.014), radius: 0.003, arc: 1), p.brass)
        }
        // Turntable on the right half.
        let tx = hw * 0.45
        b.add(Soft.box(SIMD3(tx - 0.22, top, -0.17), SIMD3(tx + 0.22, top + 0.07, 0.17), radius: 0.008), m.wood)
        b.add(Shapes.cylinder(from: SIMD3(tx - 0.04, top + 0.07, 0), to: SIMD3(tx - 0.04, top + 0.085, 0), radius: 0.15, segments: 40), m.chrome)
        b.add(Shapes.cylinder(from: SIMD3(tx - 0.04, top + 0.085, 0), to: SIMD3(tx - 0.04, top + 0.087, 0), radius: 0.152, segments: 48), p.vinyl)
        b.add(HG.tint(Shapes.cylinder(from: SIMD3(tx - 0.04, top + 0.087, 0), to: SIMD3(tx - 0.04, top + 0.088, 0), radius: 0.045, segments: 24),
                      SIMD3(0.55, 0.08, 0.05)), m.lacquer)
        // Tonearm: pivot post, arm, headshell resting at the record's edge.
        let pivot = SIMD3(tx + 0.16, top + 0.07, -0.11)
        b.add(Shapes.cylinder(from: pivot, to: pivot + SIMD3(0, 0.045, 0), radius: 0.014, segments: 14), m.chrome)
        b.add(Soft.tube([pivot + SIMD3(0, 0.04, 0), SIMD3(tx + 0.12, top + 0.105, 0.06), SIMD3(tx + 0.06, top + 0.097, 0.10)], radius: 0.004,
                        bend: 0.04, sides: 8), m.chrome)
        b.add(Soft.box(SIMD3(tx + 0.04, top + 0.088, 0.09), SIMD3(tx + 0.075, top + 0.098, 0.115), radius: 0.002, arc: 1), m.darkMetal)
        // Dust cover, hinged at the back and open.
        let hinge = SIMD3(tx, top + 0.07, -0.17)
        let lid = Soft.box(SIMD3(-0.22, 0, 0), SIMD3(0.22, 0.004, 0.34), radius: 0.0015, arc: 1)
        glass.add(lid.transformed(by: simd_float4x4(translation: hinge) * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: -1.35)), m.glass)
        // Speaker grille cloth on the left half (a woven panel).
        b.add(HG.tint(Soft.box(SIMD3(-hw + 0.03, legH + 0.04, d / 2 + 0.006), SIMD3(-0.03, top - 0.04, d / 2 + 0.01), radius: 0.003, arc: 1),
                      M.oatmeal * 0.7), m.upholstery)
        // LP sleeves leaning against the front.
        let sleeveColours: [SIMD3<Float>] = [SIMD3(0.70, 0.62, 0.40), SIMD3(0.08, 0.20, 0.32), SIMD3(0.58, 0.10, 0.08)]
        for (k, c) in sleeveColours.enumerated() {
            var s = Soft.box(SIMD3(-0.155, 0, -0.002), SIMD3(0.155, 0.31, 0.002), radius: 0.0015, arc: 1)
            s = s.transformed(by: simd_float4x4(translation: SIMD3(-hw + 0.3 + Float(k) * 0.04, 0, d / 2 + 0.07 + Float(k) * 0.012))
                              * simd_float4x4(rotationAbout: SIMD3(1, 0, 0), angle: -0.2))
            b.add(HG.tint(s, c), m.paper)
        }
        return (b, glass)
    }

    // MARK: Terrace and pool

    /// A folded towel: a soft slab (striped by vertex colour bands in two tones).
    static func foldedTowel(color: SIMD3<Float>, stripe: SIMD3<Float>) -> MeshGeometry {
        var g = Soft.box(SIMD3(-0.2, 0, -0.16), SIMD3(0.2, 0.05, 0.16), radius: 0.018, bulge: SIMD3(0, 0.006, 0), arc: 2, middle: 3)
        let packedA = ColorMath.packRGBA8(SIMD4(color, 1)), packedB = ColorMath.packRGBA8(SIMD4(stripe, 1))
        for i in g.vertices.indices {
            let z = g.vertices[i].position.z
            g.vertices[i].color = abs(z) > 0.11 && abs(z) < 0.14 ? packedB : packedA
        }
        return g
    }

    /// A rolled towel lying on its side along X.
    static func rolledTowel(color: SIMD3<Float>) -> MeshGeometry {
        HG.tint(Soft.box(SIMD3(-0.24, 0, -0.065), SIMD3(0.24, 0.13, 0.065), radius: 0.062, arc: 4), color)
    }

    /// A low round side table: white lacquer top on a black pedestal.
    static func roundSideTable(_ m: HouseMaterials) -> MeshBatch {
        var b = MeshBatch()
        b.add(HG.tint(Shapes.lathe([SIMD2(0, 0.40), SIMD2(0.24, 0.40), SIMD2(0.25, 0.41), SIMD2(0.25, 0.43), SIMD2(0.24, 0.44), SIMD2(0, 0.44)],
                                   segments: 40), M.whiteOpal), m.lacquer)
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.17, 0), SIMD2(0.17, 0.012), SIMD2(0.03, 0.03), SIMD2(0.022, 0.40), SIMD2(0, 0.40)], segments: 24), m.darkMetal)
        return b
    }

    /// A low concrete bowl planter on a short foot, with soil, holding an agave (or a clump of
    /// echeverias when `succulents`).
    static func bowlPlanter(radius r: Float, height h: Float, succulents: Bool, rng: inout ContentRNG,
                            _ m: HouseMaterials, _ p: Materials) -> MeshBatch {
        var b = MeshBatch()
        b.add(HG.tint(Shapes.lathe([SIMD2(0, 0), SIMD2(r * 0.35, 0), SIMD2(r * 0.38, h * 0.18), SIMD2(r * 0.7, h * 0.35), SIMD2(r * 0.95, h * 0.75),
                                    SIMD2(r, h), SIMD2(r - 0.03, h), SIMD2(r * 0.9, h * 0.8), SIMD2(0, h * 0.8)], segments: 40),
                      SIMD3(0.36, 0.35, 0.33)), p.concrete)
        b.add(Shapes.lathe([SIMD2(0, h - 0.03), SIMD2(r - 0.035, h - 0.03), SIMD2(r - 0.035, h - 0.035), SIMD2(0, h - 0.035)], segments: 32), m.soil)
        let base = SIMD3<Float>(0, h - 0.04, 0)
        if succulents {
            for k in 0..<7 {
                let a = Float(k) / 7 * 2 * .pi + rng.range(-0.3, 0.3), rr = k == 0 ? 0 : r * rng.range(0.35, 0.7)
                let c = base + SIMD3(cos(a) * rr, 0, sin(a) * rr)
                b.add(Vegetation.rosette(at: c, radius: rng.range(0.07, 0.12), height: rng.range(0.05, 0.08), leaves: 18, rng: &rng), p.succulent)
            }
        } else {
            b.add(Vegetation.rosette(at: base, radius: r * 1.5, height: r * 1.25, leaves: 22, rng: &rng), p.succulent)
        }
        return b
    }
}
