import DemoKit
import Foundation
import Nightfall
import simd

/// Fifty-seven years on the surface, laid into the vertex colours once everything is placed
/// in the world: a film of fine dust settled on every upward face (thicker in blotches where
/// boots kicked it or the lift-off blast threw it), a grey-tan tide line where an object sits
/// in the soil and a splash a few centimetres up its sides. On white cloth, paint and bare
/// aluminium the film lies in drifts with cleaner cloth between, and where it is a deposit on
/// an upward face it is drawn as soil (`splitDeposits`). Vertex colour multiplies the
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
        /// Film mode: split big faces down to `filmVertexSpacing` first (not for bare metal, all
        /// rods and frames, where it would add tens of thousands of triangles for little).
        var refine = true
    }

    /// Fine dust as a film over white cloth or paint, at full cover (linear): grey-tan, about 0.14,
    /// darker than the soil's 0.16 in albedo because it is shaded as Lambert (brighter than the
    /// regolith away from the sun's direction), as white things that have lain on the surface come
    /// back (reference 7, Surveyor 3). Warmer than the cloth, though the exposure's white balance
    /// leaves little of that: the dust reads by its drifts, darker than the dulled white (~0.32)
    /// between them. Sides come to ~0.17 on average, upward faces lower (mostly deposits).
    static let filmAlbedo = SIMD3<Float>(0.168, 0.138, 0.108)

    /// Dust in deposits (`splitDeposits`), shaded as regolith: fine dust, a little lighter than the
    /// soil round it (0.16, `TerrainMeshGenerator.albedoScale`).
    static let depositAlbedo = SIMD3<Float>(0.162, 0.153, 0.14)
    /// The deposits' vertex colour round which their mottle varies. A regolith-shaded mesh lying on an
    /// item renders lighter than the terrain beside it (which has its clods' small shadows, its trampled
    /// darker albedo and its occlusion): at 0.96 the deposits were pale caps and islands, lighter than
    /// the ground they came from.
    static let depositShade: Float = 0.72

    /// Fine lunar dust as a film over a surface (linear albedo). The soil is ≈0.16 but shaded
    /// with the regolith model, which is darker than Lambert away from the backscatter peak;
    /// a Lambert film this tone reads as the same dust beside it.
    static let dustAlbedo = SIMD3<Float>(0.115, 0.107, 0.096)

    /// Weathers one placed (world-space) batch. `amount` scales the dust (0 = clean but the
    /// `clean` multipliers still apply), `seed` decorrelates the blotches between objects.
    static func apply(_ b: MeshBatch, _ m: ItemMaterials, terrain: LunarTerrain, amount: Float, seed: UInt32) -> MeshBatch {
        var out = MeshBatch()
        var deposits = MeshGeometry()
        for mat in b.order {
            guard var g = b.parts[mat] else { continue }
            guard let r = m.weather[mat] else { out.add(g, mat); continue }
            // The dust is per vertex: big flat faces (a pallet's top, a box side) get vertices every
            // few centimetres first, so their drifts and blotches have somewhere to live.
            if r.film && r.refine && amount > 0 { g = refined(g, maxEdge: filmVertexSpacing) }
            let target = simd_clamp(r.dust / simd_max(r.base, SIMD3(repeating: 1e-3)), .zero, SIMD3(repeating: 1))
            let filmTarget = simd_clamp(filmAlbedo / simd_max(r.base, SIMD3(repeating: 1e-3)), .zero, SIMD3(repeating: 1))
            let folds = r.film && amount > 0 ? concavity(g) : []
            var heavy = [Float](repeating: 0, count: r.film && amount > 0 ? g.vertices.count : 0)
            for i in g.vertices.indices {
                let v = g.vertices[i]
                let c = unpack(v.color)
                var rgb = SIMD3(c.x, c.y, c.z) * r.clean
                if r.film {
                    let f = filmCoverage(v.position, v.normal, terrain: terrain, seed: seed, fold: folds.isEmpty ? 0 : folds[i])
                    if !heavy.isEmpty && (rgb * r.base).max() > 0.2 {
                        heavy[i] = f.film * smooth(Deposit.upFrom, Deposit.upFull, v.normal.y) * amount * r.strength
                    }
                    // The film never lightens a darker tint (a label, a stripe): dust over it is darker still.
                    let film = simd_min(filmTarget, simd_max(rgb, target))
                    rgb = simd_mix(rgb, film, SIMD3(repeating: min(f.film * amount * r.strength, 0.95)))
                    rgb = simd_mix(rgb, target, SIMD3(repeating: min(f.soil * amount * r.strength, 0.92)))
                    // Towards the edge of a deposit the film thickens into it: the surface greys to
                    // the dust's tone over the last stretch, so a bare patch is not a clean-edged
                    // light island in the soil (a camouflage pattern on the LRRR's base).
                    if !heavy.isEmpty {
                        let edge = smooth(depositThreshold * 0.45, depositThreshold, heavy[i])
                        rgb = simd_mix(rgb, simd_min(rgb, target), SIMD3(repeating: 0.8 * edge))
                    }
                } else {
                    let d = coverage(v.position, v.normal, terrain: terrain, seed: seed) * amount * r.strength
                    rgb = simd_mix(rgb, target, SIMD3(repeating: min(d, 0.92)))
                }
                g.vertices[i].color = ColorMath.packRGBA8(SIMD4(rgb, c.w))
            }
            if !heavy.isEmpty {
                let (film, dust) = splitDeposits(g, heavy: heavy)
                g = film
                let base = UInt32(deposits.vertices.count)
                deposits.vertices += dust.vertices
                deposits.indices += dust.indices.map { $0 + base }
            }
            out.add(g, mat)
        }
        if !deposits.indices.isEmpty { out.add(deposits, m.dust) }
        return out
    }

    /// Coverage above which a triangle of white cloth or paint is under a deposit of dust
    /// rather than a film over the cloth (all three corners).
    static let depositThreshold: Float = 0.8

    /// Which faces hold a deposit: none below normal.y `upFrom`, all the film's cover from
    /// `upFull`. Down to ~55° from level (a crumpled bag's folds tilted up, a box's bevels): seen
    /// up-sun, a Lambert film there under the low sun read as a clean white top beside the dark
    /// soil, where a deposit, shaded as the soil, darkens with it.
    enum Deposit {
        static let upFrom: Float = 0.45, upFull: Float = 0.72
    }

    /// Splits the triangles whose corners are all under a deposit (`heavy` ≥ `depositThreshold`)
    /// into their own geometry, drawn with the regolith material (`ItemMaterials.dust`): a deposit
    /// is soil, and scatters light as the soil does (bright towards the sun, dark looking towards
    /// it), so it matches the ground beside it from every side, where a Lambert film of the same
    /// albedo would read pale against the soil whenever the sun is not behind the camera. The
    /// deposit's vertex colour is a slight mottle around 1 (finer dust lighter).
    ///
    /// The edge of a deposit follows the coverage's contour, not the mesh: a triangle the contour
    /// crosses is cut along it (the crossing points interpolated on its edges, shared with the
    /// neighbour), so a drift's margin is a smooth curve. (Whole triangles in or out drew the
    /// deposits as blocky, stair-stepped patches the size of the mesh's cells on the bags and
    /// the pallets.) The deposit's mottle is smooth noise at two scales, no per-vertex hash.
    static func splitDeposits(_ g: MeshGeometry, heavy: [Float]) -> (film: MeshGeometry, dust: MeshGeometry) {
        var film = MeshGeometry(), dust = MeshGeometry()
        var verts = g.vertices
        var level = heavy.map { $0 - depositThreshold }
        var mapF = [Int32](repeating: -1, count: verts.count), mapD = mapF
        var cuts: [UInt64: Int] = [:]
        func put(_ geo: inout MeshGeometry, _ map: inout [Int32], _ i: Int, deposit: Bool) -> UInt32 {
            if map[i] < 0 {
                var v = verts[i]
                if deposit {
                    let p = v.position
                    let k = depositShade * (0.96 + 0.22 * Noise.perlin(p.x * 23 + p.y * 7, p.z * 23 - p.y * 5, seed: 71)
                        + 0.08 * Noise.perlin(p.x * 90 - p.y * 31, p.z * 90 + p.y * 17, seed: 72))
                    v.color = ColorMath.packRGBA8(SIMD4(SIMD3(repeating: k), 1))
                }
                map[i] = Int32(geo.vertices.count)
                geo.vertices.append(v)
            }
            return UInt32(map[i])
        }
        /// The point on edge a–b where the coverage crosses the threshold (one per edge).
        func cut(_ a: Int, _ b: Int) -> Int {
            let lo = min(a, b), hi = max(a, b)
            let key = UInt64(lo) << 32 | UInt64(hi)
            if let i = cuts[key] { return i }
            let t = min(max(level[lo] / (level[lo] - level[hi]), 0.02), 0.98)
            let x = verts[lo], y = verts[hi]
            var v = x
            v.position = x.position + (y.position - x.position) * t
            v.normal = simd_normalize(x.normal + (y.normal - x.normal) * t + SIMD3(repeating: 1e-7))
            v.uv0 = x.uv0 + (y.uv0 - x.uv0) * t
            v.color = ColorMath.packRGBA8(unpack(x.color) + (unpack(y.color) - unpack(x.color)) * t)
            verts.append(v)
            level.append(0)
            mapF.append(-1)
            mapD.append(-1)
            cuts[key] = verts.count - 1
            return verts.count - 1
        }
        func emit(_ tri: [Int], deposit: Bool) {
            for i in tri {
                if deposit { dust.indices.append(put(&dust, &mapD, i, deposit: true)) }
                else { film.indices.append(put(&film, &mapF, i, deposit: false)) }
            }
        }
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            var ids = (0..<3).map { Int(g.indices[t + $0]) }
            let inside = ids.map { level[$0] >= 0 }
            if inside.allSatisfy({ $0 }) { emit(ids, deposit: true); continue }
            if !inside.contains(true) { emit(ids, deposit: false); continue }
            // Rotate (keeping the winding) so the vertex alone on its side comes first.
            let loneInside = inside.filter { $0 }.count == 1
            let k = inside.firstIndex(of: loneInside)!
            ids = [ids[k], ids[(k + 1) % 3], ids[(k + 2) % 3]]
            let e1 = cut(ids[0], ids[1]), e2 = cut(ids[0], ids[2])
            emit([ids[0], e1, e2], deposit: loneInside)
            emit([e1, ids[1], ids[2]], deposit: !loneInside)
            emit([e1, ids[2], e2], deposit: !loneInside)
        }
        return (film, dust)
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
    /// on the upward faces and in the folds, in patches; on the faces turned towards the descent
    /// stage, which the ascent engine's blast sprayed at lift-off, fading with distance from it; a
    /// patchy coat on every side that does not face down), and `soil`, the soil-coloured skirt
    /// where the thing is bedded in the ground, splashed and crept up its sides and fading upward
    /// over the first ~14 cm. `fold` (0…1) is how deep in a crease or a concave corner the point is.
    static func filmCoverage(_ p: SIMD3<Float>, _ n: SIMD3<Float>, terrain: LunarTerrain, seed: UInt32,
                             fold: Float = 0) -> (film: Float, soil: Float) {
        let h = p.y - terrain.height(x: p.x, z: p.z)
        let s1 = Drift.frequency, s2: Float = 41
        let big = Noise.perlin(p.x * s1 + p.y * 6.1, p.z * s1 - p.y * 4.3, seed: seed)
        let small = Noise.perlin(p.x * s2 - p.y * 23, p.z * s2 + p.y * 17, seed: seed &+ 11)
        let mottle = min(max(0.5 + 0.75 * big + 0.35 * small, 0), 1)
        let up = n.y
        // Where the drifts lie: the mottle above a threshold, which drops (more of the face under
        // dust) the more the face looks up, the more squarely it faced the ascent blast (from the
        // stage at the origin, fading with distance) and the deeper it is in a fold.
        var t = Drift.threshold - Drift.up * smooth(0.05, 0.8, up) - Drift.fold * fold
        let out = SIMD2(p.x, p.z)
        let dist = simd_length(out)
        if dist > 0.5 {
            let facing = -(n.x * out.x + n.z * out.y) / dist
            t -= Drift.blast * smooth(-0.1, 0.7, facing) * (1 - smooth(4, 45, dist))
        }
        // Never one even coat on a side: cleaner cloth shows between the drifts. A top near the
        // stage, where the ascent blast's dust came down over everything, is all but covered
        // (`Drift.topMin`, fading out by ~20 m).
        t = max(t, Drift.thresholdMin - Drift.topMin * smooth(0.55, 0.9, up) * (1 - smooth(Drift.nearFrom, Drift.nearTo, dist)))
        let drift = smooth(t - Drift.edge, t + Drift.edge, mottle)
        // Faces looking down stay nearly clean.
        let film = (Drift.clean + (Drift.full - Drift.clean) * drift) * smooth(-0.7, 0.1, up)
        // The skirt: soil where it is bedded, a splash and creep fading upward.
        let contact = 1 - smooth(-0.004, 0.03, h)
        let skirt = 1 - smooth(0.0, Skirt.height, h)
        let soil = max(contact * 0.9, skirt * (Skirt.base + 0.3 * mottle))
        return (film, soil)
    }

    /// The drifts of the film: `threshold` on the mottle for a side face, lowered by up to `up` on
    /// a face looking up, `blast` on one that faced the ascent stage squarely, `fold` deep in a
    /// crease, never below `thresholdMin`; `edge` is half the width of a drift's edge in mottle
    /// units. Film cover runs from `clean` between the drifts to `full` in them.
    /// `topMin` lowers that floor on faces looking up (normal.y 0.55 → 0.9) within `nearFrom` m
    /// of the stage (fading out by `nearTo`), so a top there is under dust nearly everywhere.
    enum Drift {
        static let threshold: Float = 0.55, up: Float = 0.4, blast: Float = 0.45, fold: Float = 0.35
        static let thresholdMin: Float = 0.32, topMin: Float = 0.3, edge: Float = 0.1
        static let nearFrom: Float = 9, nearTo: Float = 20
        static let clean: Float = 0.3, full: Float = 0.95
        /// Drift scale: the mottle's large noise per metre.
        static let frequency: Float = 12.6
    }

    /// The skirt: soil-coloured cover `base` (+ up to 0.3 with the mottle) at the ground, fading out
    /// over `height` metres.
    enum Skirt {
        static let height: Float = 0.14, base: Float = 0.8
    }

    /// How concave the surface is at each vertex, 0…1: the offset of the mean of its neighbours
    /// along its normal, relative to their mean distance (a crease, a fold, an inside corner > 0).
    static func concavity(_ g: MeshGeometry) -> [Float] {
        let n = g.vertices.count
        var sum = [SIMD3<Float>](repeating: .zero, count: n)
        var cnt = [Float](repeating: 0, count: n)
        var len = [Float](repeating: 0, count: n)
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let ids = (0..<3).map { Int(g.indices[t + $0]) }
            for k in 0..<3 {
                let a = ids[k]
                for b in [ids[(k + 1) % 3], ids[(k + 2) % 3]] {
                    let d = g.vertices[b].position - g.vertices[a].position
                    sum[a] += d; cnt[a] += 1; len[a] += simd_length(d)
                }
            }
        }
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n where cnt[i] > 0 {
            let mean = sum[i] / cnt[i], l = len[i] / cnt[i]
            guard l > 1e-6 else { continue }
            out[i] = smooth(0.03, 0.3, simd_dot(mean, g.vertices[i].normal) / l)
        }
        return out
    }

    /// Longest triangle edge (m) on white cloth and paint before the dust is laid on.
    static let filmVertexSpacing: Float = 0.04

    /// Splits every edge longer than `maxEdge` at its middle (an edge splits the same way in both
    /// triangles that share it, so no cracks), up to four rounds. Attributes are interpolated.
    static func refined(_ g: MeshGeometry, maxEdge: Float, rounds: Int = 5) -> MeshGeometry {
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
