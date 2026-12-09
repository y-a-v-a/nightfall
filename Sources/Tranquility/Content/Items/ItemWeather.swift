import DemoKit
import Foundation
import Nightfall
import simd

/// Fifty-seven years on the surface, laid into the vertex colours once everything is placed
/// in the world: a film of fine dust settled on every upward face (thicker in blotches where
/// boots kicked it or the lift-off blast threw it), a grey-tan tide line where an object sits
/// in the soil and a splash a few centimetres up its sides. Vertex colour multiplies the
/// material's base colour, so for each material the pass knows the albedo it starts from and
/// mixes towards the albedo of the dust; that only darkens bright things, so materials that
/// must also brighten under dust (black anodising) carry a raised base and a "clean"
/// multiplier that brings them back down where there is no dust.
enum ItemWeather {
    /// How a material takes dust.
    struct Response {
        /// Albedo the material shows with vertex colour 1 (base colour × its texture's mean).
        var base: SIMD3<Float>
        /// The final albedo of a fully dust-covered patch.
        var dust: SIMD3<Float>
        /// Multiplier applied to the vertex colour before dust (darkens a raised base back).
        var clean: Float = 1
        /// How readily dust shows: 1 for cloth and paint, less for metal, 0 for glass.
        var strength: Float = 1
    }

    /// Fine lunar dust as a film over a surface (linear albedo). The soil is ≈0.16 but shaded
    /// with the regolith model, which is darker than Lambert away from the backscatter peak;
    /// a Lambert film this tone reads as the same dust beside it.
    static let dustAlbedo = SIMD3<Float>(0.115, 0.107, 0.096)

    /// Weathers one placed (world-space) batch. `amount` scales the dust (0 = clean but the
    /// `clean` multipliers still apply), `seed` decorrelates the blotches between objects.
    static func apply(_ b: MeshBatch, _ m: ItemMaterials, terrain: LunarTerrain, amount: Float, seed: UInt32) -> MeshBatch {
        var out = MeshBatch()
        for mat in b.order {
            guard var g = b.parts[mat] else { continue }
            guard let r = m.weather[mat] else { out.add(g, mat); continue }
            let target = simd_clamp(r.dust / simd_max(r.base, SIMD3(repeating: 1e-3)), .zero, SIMD3(repeating: 1))
            for i in g.vertices.indices {
                let v = g.vertices[i]
                let c = unpack(v.color)
                let d = coverage(v.position, v.normal, terrain: terrain, seed: seed) * amount * r.strength
                let rgb = simd_mix(SIMD3(c.x, c.y, c.z) * r.clean, target, SIMD3(repeating: min(d, 0.92)))
                g.vertices[i].color = ColorMath.packRGBA8(SIMD4(rgb, c.w))
            }
            out.add(g, mat)
        }
        return out
    }

    /// Dust cover in [0, ~1] at a world point with a world normal.
    static func coverage(_ p: SIMD3<Float>, _ n: SIMD3<Float>, terrain: LunarTerrain, seed: UInt32) -> Float {
        let h = p.y - terrain.height(x: p.x, z: p.z)
        // Blotches at two scales: ~10 cm drifts and ~2 cm specks.
        let s1: Float = 9, s2: Float = 41
        let big = Noise.perlin(p.x * s1 + p.y * 6.1, p.z * s1 - p.y * 4.3, seed: seed)
        let small = Noise.perlin(p.x * s2 - p.y * 23, p.z * s2 + p.y * 17, seed: seed &+ 11)
        let mottle = min(max(0.5 + 0.75 * big + 0.35 * small, 0), 1)
        let up = n.y
        // A film on every face that looks up, heavier the flatter it is.
        var d = smooth(0.1, 0.9, up) * (0.4 + 0.55 * mottle)
        // A little clings to the sides too (electrostatic, kicked).
        d += 0.2 * max(0, 1 - abs(up)) * mottle
        // Sitting in the soil: a dust line where it is bedded and a splash up the sides.
        let contact = 1 - smooth(-0.004, 0.03, h)
        let splash = (1 - smooth(0.0, 0.12, h)) * (0.3 + 0.4 * mottle)
        d = max(d, max(contact * 0.85, splash * 0.5))
        return d
    }

    static func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func unpack(_ c: UInt32) -> SIMD4<Float> {
        SIMD4(Float(c & 0xFF), Float((c >> 8) & 0xFF), Float((c >> 16) & 0xFF), Float((c >> 24) & 0xFF)) / 255
    }
}
