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
        /// White cloth and paint: the settled film is `filmAlbedo` (a thin layer of fine dust
        /// over white, lighter than the soil and warmer than the cloth), it covers the upward
        /// faces more fully, the sides carry some, and the faces the ascent blast hit more. false:
        /// one dust tone (`coverage`).
        var film = false
    }

    /// Fine dust as a film over white cloth or paint, at full cover (linear): grey-tan, about 0.17,
    /// between the soil and the cloth, as white things that have lain on the surface come back
    /// (reference 7, Surveyor 3). Redder than the cloth under it and laid in patches, so the dust
    /// reads by its colour and its blotches in the sun, not only as shade; the upward faces come
    /// to ~0.2-0.3 in all, the sides ~0.3-0.36 (the white under it ~0.39).
    static let filmAlbedo = SIMD3<Float>(0.21, 0.172, 0.135)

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
            // The dust is per vertex: big flat faces (a pallet's top, a box side) get vertices every
            // few centimetres first, so their drifts and blotches have somewhere to live.
            if r.film && amount > 0 { g = refined(g, maxEdge: filmVertexSpacing) }
            let target = simd_clamp(r.dust / simd_max(r.base, SIMD3(repeating: 1e-3)), .zero, SIMD3(repeating: 1))
            let filmTarget = simd_clamp(filmAlbedo / simd_max(r.base, SIMD3(repeating: 1e-3)), .zero, SIMD3(repeating: 1))
            for i in g.vertices.indices {
                let v = g.vertices[i]
                let c = unpack(v.color)
                var rgb = SIMD3(c.x, c.y, c.z) * r.clean
                if r.film {
                    let f = filmCoverage(v.position, v.normal, terrain: terrain, seed: seed)
                    // The film never lightens a darker tint (a label, a stripe): dust over it is darker still.
                    let film = simd_min(filmTarget, simd_max(rgb, target))
                    rgb = simd_mix(rgb, film, SIMD3(repeating: min(f.film * amount * r.strength, 0.95)))
                    rgb = simd_mix(rgb, target, SIMD3(repeating: min(f.soil * amount * r.strength, 0.92)))
                } else {
                    let d = coverage(v.position, v.normal, terrain: terrain, seed: seed) * amount * r.strength
                    rgb = simd_mix(rgb, target, SIMD3(repeating: min(d, 0.92)))
                }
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

    /// Dust on white cloth and paint, split in two: `film`, the fine dust settled as a film (thick
    /// on the upward faces, in patches; on the faces turned towards the descent stage, which the
    /// ascent engine's blast sprayed at lift-off, fading with distance from it; a little clinging
    /// to every side), and `soil`, where the thing is bedded in the ground and splashed up its sides.
    static func filmCoverage(_ p: SIMD3<Float>, _ n: SIMD3<Float>, terrain: LunarTerrain, seed: UInt32) -> (film: Float, soil: Float) {
        let h = p.y - terrain.height(x: p.x, z: p.z)
        let s1: Float = 9, s2: Float = 41
        let big = Noise.perlin(p.x * s1 + p.y * 6.1, p.z * s1 - p.y * 4.3, seed: seed)
        let small = Noise.perlin(p.x * s2 - p.y * 23, p.z * s2 + p.y * 17, seed: seed &+ 11)
        let mottle = min(max(0.5 + 0.75 * big + 0.35 * small, 0), 1)
        let patchy = smooth(0.2, 0.8, mottle)       // drifts with near-clean cloth between
        let up = n.y
        var film = smooth(0.05, 0.75, up) * (0.35 + 0.65 * patchy)
        // The blast: from the stage (at the origin) outward, so faces looking back at it.
        let out = SIMD2(p.x, p.z)
        let dist = simd_length(out)
        if dist > 0.5 {
            let facing = -(n.x * out.x + n.z * out.y) / dist
            let reach = 0.65 * (1 - smooth(4, 45, dist))
            film = max(film, smooth(0.0, 0.7, facing) * reach * (0.4 + 0.6 * patchy))
        }
        // Fifty-seven years of dust drifting over everything: a patchy coat on every side that
        // does not face down.
        film = max(film, (0.2 + 0.5 * patchy) * smooth(-0.6, 0.2, up))
        let contact = 1 - smooth(-0.004, 0.03, h)
        let splash = (1 - smooth(0.0, 0.12, h)) * (0.3 + 0.4 * mottle)
        return (film, max(contact * 0.85, splash * 0.5))
    }

    /// Longest triangle edge (m) on white cloth and paint before the dust is laid on.
    static let filmVertexSpacing: Float = 0.06

    /// Splits every edge longer than `maxEdge` at its middle (an edge splits the same way in both
    /// triangles that share it, so no cracks), up to four rounds. Attributes are interpolated.
    static func refined(_ g: MeshGeometry, maxEdge: Float, rounds: Int = 4) -> MeshGeometry {
        var v = g.vertices
        var idx = g.indices
        let limit2 = maxEdge * maxEdge
        for _ in 0..<rounds {
            var mids: [UInt64: UInt32] = [:]
            func split(_ a: UInt32, _ b: UInt32) -> UInt32? {
                let pa = v[Int(a)].position, pb = v[Int(b)].position
                guard simd_distance_squared(pa, pb) > limit2 else { return nil }
                let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                if let m = mids[key] { return m }
                let x = v[Int(a)], y = v[Int(b)]
                var mv = x
                mv.position = (x.position + y.position) * 0.5
                mv.normal = simd_normalize(x.normal + y.normal + SIMD3(repeating: 1e-7))
                let t = SIMD3(x.tangent.x + y.tangent.x, x.tangent.y + y.tangent.y, x.tangent.z + y.tangent.z)
                mv.tangent = SIMD4(simd_normalize(t + SIMD3(repeating: 1e-7)), x.tangent.w)
                mv.uv0 = (x.uv0 + y.uv0) * 0.5
                mv.color = ColorMath.packRGBA8((unpack(x.color) + unpack(y.color)) * 0.5)
                v.append(mv)
                let m = UInt32(v.count - 1)
                mids[key] = m
                return m
            }
            var next: [UInt32] = []
            next.reserveCapacity(idx.count * 2)
            var changed = false
            for t in stride(from: 0, to: idx.count, by: 3) {
                var a = idx[t], b = idx[t + 1], c = idx[t + 2]
                var mab = split(a, b), mbc = split(b, c), mca = split(c, a)
                switch (mab != nil ? 1 : 0) + (mbc != nil ? 1 : 0) + (mca != nil ? 1 : 0) {
                case 0:
                    next += [a, b, c]
                    continue
                case 1:
                    // Rotate so the split edge is a-b.
                    if mbc != nil { (a, b, c) = (b, c, a); (mab, mbc, mca) = (mbc, mca, mab) }
                    else if mca != nil { (a, b, c) = (c, a, b); (mab, mbc, mca) = (mca, mab, mbc) }
                    next += [a, mab!, c, mab!, b, c]
                case 2:
                    // Rotate so the split edges are a-b and b-c.
                    if mab == nil { (a, b, c) = (b, c, a); (mab, mbc, mca) = (mbc, mca, mab) }
                    else if mbc == nil { (a, b, c) = (c, a, b); (mab, mbc, mca) = (mca, mab, mbc) }
                    next += [mab!, b, mbc!, a, mab!, mbc!, a, mbc!, c]
                default:
                    next += [a, mab!, mca!, mab!, b, mbc!, mca!, mbc!, c, mab!, mbc!, mca!]
                }
                changed = true
            }
            idx = next
            if !changed { break }
        }
        return MeshGeometry(vertices: v, indices: idx)
    }

    static func smooth(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    static func unpack(_ c: UInt32) -> SIMD4<Float> {
        SIMD4(Float(c & 0xFF), Float((c >> 8) & 0xFF), Float((c >> 16) & 0xFF), Float((c >> 24) & 0xFF)) / 255
    }
}
