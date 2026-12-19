import DemoKit
import Foundation
import Nightfall
import simd

/// Basalt and breccia blocks: convex polytopes cut by joint and fracture planes,
/// the corners knocked off by small chips, in a unit box [−0.5, 0.5]³.
///
///   - The mesh is an icosphere pushed out to the polytope. Vertices next to a
///     fracture edge are snapped onto the edge (the point nearest them on all the
///     planes round them), so edges are straight and sharp and every facet is flat,
///     instead of a zigzag across a radially sampled surface. Triangles squeezed
///     flat onto an edge by the snap are dropped.
///   - Rounding is a Taubin smoothing of that polytope, scaled to the mesh step so
///     every LOD has the same edge radius: a trace on angular fragments, light wear
///     on the sub-rounded ones (three in ten).
///   - Flake scars (spherical scoops out of the edges), pits (zap pits, vesicles)
///     and a faint waviness are radial, after the snap.
///   - Albedo in vertex colours, with `RockTextures` for the grain below the mesh:
///     dark basalt, no brighter than the soil, dust on the upward faces and round the
///     base, dark freshly broken facets, dark pit floors, breccia clasts.
///   - UVs project each facet onto its own plane (no stretching on a facet; a seam
///     at its edges, where the shading changes anyway).
enum RockMeshes {
    struct Shape {
        var planes: [SIMD4<Float>]     // normal xyz, offset w
        /// Edge radius (unit-sphere units): ~0.01 angular, ~0.04 sub-rounded.
        var rounding: Float
        var angular: Bool
        var pits: [SIMD4<Float>]       // direction xyz, radius w
        /// Conchoidal flake scars: spheres (centre xyz, radius w) scooped out of the edges.
        var scoops: [SIMD4<Float>] = []
        var fresh: [SIMD3<Float>]      // directions of dark fresh faces
        var seed: UInt32
        /// Sharpness of the soft blend of planes that shapes the worn fragments (a p-norm: higher
        /// keeps flatter faces and tighter shoulders).
        var blend: Float = 8
    }

    /// Unit icosphere directions, faces and vertex neighbours for subdivisions 0…5.
    static let spheres: [(positions: [SIMD3<Float>], indices: [UInt32])] = (0...5).map { icosphere($0) }
    static let neighbours: [[[Int]]] = spheres.map { s in
        var n = [Set<Int>](repeating: [], count: s.positions.count)
        for k in stride(from: 0, to: s.indices.count, by: 3) {
            let a = Int(s.indices[k]), b = Int(s.indices[k + 1]), c = Int(s.indices[k + 2])
            n[a].formUnion([b, c]); n[b].formUnion([a, c]); n[c].formUnion([a, b])
        }
        return n.map { $0.sorted() }
    }

    static func icosphere(_ subdivisions: Int) -> ([SIMD3<Float>], [UInt32]) {
        let t: Float = (1 + sqrt(5)) / 2
        var p: [SIMD3<Float>] = [
            SIMD3(-1, t, 0), SIMD3(1, t, 0), SIMD3(-1, -t, 0), SIMD3(1, -t, 0),
            SIMD3(0, -1, t), SIMD3(0, 1, t), SIMD3(0, -1, -t), SIMD3(0, 1, -t),
            SIMD3(t, 0, -1), SIMD3(t, 0, 1), SIMD3(-t, 0, -1), SIMD3(-t, 0, 1),
        ].map { simd_normalize($0) }
        var f: [UInt32] = [0, 11, 5, 0, 5, 1, 0, 1, 7, 0, 7, 10, 0, 10, 11, 1, 5, 9, 5, 11, 4, 11, 10, 2, 10, 7, 6, 7, 1, 8,
                           3, 9, 4, 3, 4, 2, 3, 2, 6, 3, 6, 8, 3, 8, 9, 4, 9, 5, 2, 4, 11, 6, 2, 10, 8, 6, 7, 9, 8, 1]
        for _ in 0..<subdivisions {
            var cache: [UInt64: UInt32] = [:]
            func mid(_ a: UInt32, _ b: UInt32) -> UInt32 {
                let key = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                if let i = cache[key] { return i }
                p.append(simd_normalize((p[Int(a)] + p[Int(b)]) * 0.5))
                let i = UInt32(p.count - 1)
                cache[key] = i
                return i
            }
            var nf: [UInt32] = []
            for k in stride(from: 0, to: f.count, by: 3) {
                let a = f[k], b = f[k + 1], c = f[k + 2]
                let ab = mid(a, b), bc = mid(b, c), ca = mid(c, a)
                nf += [a, ab, ca, b, bc, ab, c, ca, bc, ab, bc, ca]
            }
            f = nf
        }
        return (p, f)
    }

    static func randomDirection(_ rng: inout SplitMix) -> SIMD3<Float> {
        let z = rng.unit() * 2 - 1, a = rng.unit() * 2 * .pi
        let r = sqrt(max(0, 1 - z * z))
        return SIMD3(r * cos(a), z, r * sin(a))
    }

    static func shape(_ index: Int) -> Shape {
        var rng = SplitMix(seed: UInt64(index) &* 0x9E37_79B9 ^ 0x0C0B)
        let angular = index % 10 != 3 && index % 10 != 4 && index % 10 != 7 && index % 10 != 9   // four in ten sub-rounded
        let count = angular ? 2 + Int(rng.unit() * 4) : 3 + Int(rng.unit() * 3)
        var planes: [SIMD4<Float>] = []
        do {
            // Unequally spaced, oblique fracture faces around the fragment, rather than
            // three pairs of box sides. Stagger the roof fractures relative to the flanks;
            // there is no horizontal lid or rectangular shoulder to read as a cut block.
            // Lunar fragments are blocky: steep joint faces round a broad, gently tilted top,
            // its shoulders bevelled. Roofs of three steep planes met in a ridge or an apex and
            // read as pyramids and shards in every view.
            let yaw = rng.unit() * 2 * .pi
            // Every fragment differs: three to six flanks, some tapering, a top anywhere from
            // flat to steeply tilted and from a low slab to a tall block.
            let sides = 3 + (index * 7 + 1) % 4
            for k in 0..<sides {
                let a = yaw + (Float(k) + 0.35 * (rng.unit() - 0.5)) * 2 * .pi / Float(sides)
                let n = simd_normalize(SIMD3<Float>(cos(a), rng.unit() * 0.45 - 0.2, sin(a)))
                planes.append(SIMD4(n, 0.4 + 0.2 * rng.unit()))
            }
            let tilt = 0.6 * rng.unit(), ta = rng.unit() * 2 * .pi
            planes.append(SIMD4(simd_normalize(SIMD3<Float>(tilt * cos(ta), 1, tilt * sin(ta))), 0.32 + 0.2 * rng.unit()))
            for k in 0..<3 {
                let a = yaw + (Float(k) + 0.45) * 2 * .pi / 3
                let n = simd_normalize(SIMD3<Float>(cos(a), 0.9 + 0.5 * rng.unit(), sin(a)))
                planes.append(SIMD4(n, 0.5 + 0.12 * rng.unit()))
            }
        }
        for _ in 0..<count {
            let n = randomDirection(&rng)
            planes.append(SIMD4(n, (angular ? 0.5 : 0.38) + (angular ? 0.3 : 0.4) * rng.unit()))
        }
        // A flatter underside so it sits, and on some a tilted top face so few planes meeting
        // high up do not make a pyramid (basalt blocks break along joints).
        planes.append(SIMD4(0, -1, 0, 0.5 + 0.2 * rng.unit()))
        if angular && rng.unit() < 0.35 {
            let t = simd_normalize(SIMD3<Float>(rng.unit() - 0.5, 1.2, rng.unit() - 0.5))
            planes.append(SIMD4(t, 0.65 + 0.2 * rng.unit()))
        }
        // Chips: small fracture facets knocked off the corners and edges. Each is a plane a few per cent
        // inside the block's support in its direction, so it takes a cap off the corner or edge that
        // sticks out furthest that way: big ones aimed at the corners, small nibbles anywhere.
        if angular {
            let main = Shape(planes: planes, rounding: 0, angular: true, pits: [], fresh: [], seed: 0)
            let hull = spheres[3].positions.map { $0 * hardSurface(main, $0).radius }
            func support(_ n: SIMD3<Float>) -> Float { hull.reduce(-Float.greatestFiniteMagnitude) { max($0, simd_dot($1, n)) } }
            let corners = hull.sorted { simd_length_squared($0) > simd_length_squared($1) }
            var used: [SIMD3<Float>] = []
            let big = 6 + Int(rng.unit() * 6)
            for c in corners where used.count < big {
                guard c.y > -0.2, !used.contains(where: { simd_distance($0, c) < 0.2 }) else { continue }
                used.append(c)
                let jitter = SIMD3<Float>(rng.unit() - 0.5, rng.unit() - 0.5, rng.unit() - 0.5) * 0.9
                let n = simd_normalize(simd_normalize(c) + jitter)
                planes.append(SIMD4(n, support(n) * (0.88 + 0.07 * rng.unit())))
            }
            for _ in 0..<(8 + Int(rng.unit() * 10)) {
                let n = randomDirection(&rng)
                guard n.y > -0.5 else { continue }
                planes.append(SIMD4(n, support(n) * (0.955 + 0.035 * rng.unit())))
            }
        }
        // Flake scars: shallow spherical scoops out of the edges and corners (where impacts and
        // thermal cracking take flakes off), so the edges wander and are nicked instead of ruler
        // straight. The sub-rounded rocks keep a few broad, shallow ones.
        var scoops: [SIMD4<Float>] = []
        do {
            let solid = Shape(planes: planes, rounding: 0, angular: angular, pits: [], fresh: [], seed: 0)
            let dirs = spheres[3].positions, nbrs = neighbours[3]
            let hits = dirs.map { hardSurface(solid, $0) }
            var edges: [Int] = []
            for i in dirs.indices where dirs[i].y > -0.3 && nbrs[i].contains(where: { hits[$0].plane != hits[i].plane }) { edges.append(i) }
            let count = edges.isEmpty ? 0 : (angular ? 10 + Int(rng.unit() * 9) : 2 + Int(rng.unit() * 3))
            for _ in 0..<count {
                let i = edges[min(edges.count - 1, Int(rng.unit() * Float(edges.count)))]
                var n = SIMD3<Float>.zero
                for j in nbrs[i] + [i] { let q = planes[hits[j].plane]; n += SIMD3(q.x, q.y, q.z) }
                n = simd_normalize(n + 0.4 * SIMD3(rng.unit() - 0.5, rng.unit() - 0.5, rng.unit() - 0.5))
                let e = dirs[i] * hits[i].radius
                let r: Float = angular ? 0.05 + 0.15 * rng.unit() : 0.15 + 0.15 * rng.unit()
                let depth: Float = angular ? 0.012 + 0.035 * rng.unit() : 0.008 + 0.014 * rng.unit()
                let c = e + n * (r - depth)
                guard simd_length(c) > r * 1.05 else { continue }
                scoops.append(SIMD4(c, r))
            }
            // Broad, shallow conchoidal hollows in the faces of the angular blocks.
            if angular {
                for _ in 0..<(2 + Int(rng.unit() * 4)) {
                    let i = Int(rng.unit() * Float(dirs.count)) % dirs.count
                    guard dirs[i].y > -0.3 else { continue }
                    let q = planes[hits[i].plane]
                    let n = SIMD3(q.x, q.y, q.z)
                    let r: Float = 0.25 + 0.3 * rng.unit()
                    let c = dirs[i] * hits[i].radius + n * (r - (0.008 + 0.014 * rng.unit()))
                    guard simd_length(c) > r * 1.05 else { continue }
                    scoops.append(SIMD4(c, r))
                }
            }
        }
        // Zap pits on every rock; vesicular rocks get vesicles on top (in `geometry`).
        var pits: [SIMD4<Float>] = []
        for _ in 0..<(7 + Int(rng.unit() * 7)) {
            pits.append(SIMD4(randomDirection(&rng), 0.045 + 0.045 * rng.unit()))
        }
        var fresh: [SIMD3<Float>] = []
        for _ in 0..<(1 + Int(rng.unit() * 2)) {
            let z = rng.unit() * 1.6 - 0.8, a = rng.unit() * 2 * .pi
            let r = sqrt(max(0, 1 - z * z))
            fresh.append(SIMD3(r * cos(a), z, r * sin(a)))
        }
        // Rounded-angular: every fracture edge worn to a few per cent of the size.
        return Shape(planes: planes, rounding: angular ? 0.05 + 0.025 * rng.unit() : 0.06 + 0.02 * rng.unit(),
                     angular: angular, pits: pits, scoops: scoops, fresh: fresh, seed: UInt32(index))
    }

    /// Mesh subdivision of a merged rock under half a metre (rendered once, no LODs but one).
    static func mergedSubdivisions(_ diameter: Float) -> Int {
        diameter < 0.04 ? 0 : (diameter < 0.12 ? 1 : (diameter < 0.3 ? 2 : 3))
    }

    /// The subdivision of a placed merged rock: one step coarser for the rocks of 12 cm and more
    /// that no camera comes near (where the ground mesh is coarser than 25 cm), one step finer
    /// in the close-up foregrounds (ground cells under 2 cm), where a coarse mesh showed as faceted
    /// gravel and its pebbles as flakes. The trade frees about 100 k triangles.
    static func mergedSubdivisions(_ r: RockPlacement) -> Int {
        let sub = mergedSubdivisions(r.diameter)
        let cell = TerrainDetail.fociCell(r.position)
        if r.diameter >= 0.12 && cell > 0.25 { return sub - 1 }
        if cell < 0.02 { return min(3, sub + 1) }
        return sub
    }

    /// The shape a merged rock is drawn with. On a coarse icosphere (≤ 162 vertices) a hard
    /// polytope is sampled into a few sharp facets, a shard or tetrahedron at every distance;
    /// the soft blend of the same fracture planes keeps the block's proportions with worn,
    /// rounded-angular edges instead.
    static func merged(_ s: Shape, subdivisions: Int) -> Shape {
        var m = s
        if subdivisions <= 2 && s.angular { m.angular = false; m.blend = subdivisions == 2 ? 30 : 20 }
        return m
    }

    /// A weathered boulder: lightly worn edges retain fracture shoulders at every LOD, and
    /// no dark fresh facet (a fresh break would have darkened long ago under the dust).
    static func boulder(_ s: Shape) -> Shape {
        var b = s
        b.rounding = 0.035
        b.fresh = []
        return b
    }

    /// Faces whose shading normal points up more steeply than this carry the dust mantle.
    static let mantleSlope: Float = 0.7

    /// A rock's triangles split into its dust mantle (faces turned up, under settled soil, shaded
    /// as the soil is: the regolith model, with its backscatter) and its bare stone (Lambertian: a
    /// face turned to the low sun is much brighter than the soil, a face turned away black).
    /// One material for both made either the stone as flat as the soil (dark flakes with no lit
    /// face) or the dusty tops as dull as stone (dark holes in the down-sun views).
    static func mantle(_ g: MeshGeometry) -> (dusty: MeshGeometry, bare: MeshGeometry) {
        var parts = (MeshGeometry(), MeshGeometry())
        var remap = [[UInt32]](repeating: [UInt32](repeating: .max, count: g.vertices.count), count: 2)
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let ids = [g.indices[t], g.indices[t + 1], g.indices[t + 2]]
            let up = ids.reduce(Float(0)) { $0 + g.vertices[Int($1)].normal.y } / 3
            let k = up > mantleSlope ? 0 : 1
            for i in ids {
                if remap[k][Int(i)] == .max {
                    if k == 0 {
                        remap[k][Int(i)] = UInt32(parts.0.vertices.count)
                        parts.0.vertices.append(g.vertices[Int(i)])
                    } else {
                        remap[k][Int(i)] = UInt32(parts.1.vertices.count)
                        parts.1.vertices.append(g.vertices[Int(i)])
                    }
                }
                if k == 0 { parts.0.indices.append(remap[k][Int(i)]) } else { parts.1.indices.append(remap[k][Int(i)]) }
            }
        }
        return (parts.0, parts.1)
    }

    /// Distance along unit direction d to the polytope, and the plane (facet) it meets there.
    static func hardSurface(_ s: Shape, _ d: SIMD3<Float>) -> (radius: Float, plane: Int) {
        var hard: Float = 1.4
        var plane = 0
        for (i, p) in s.planes.enumerated() {
            let c = simd_dot(d, SIMD3(p.x, p.y, p.z))
            guard c > 0.02 else { continue }
            let t = p.w / c
            if t < hard { hard = t; plane = i }
        }
        return (max(hard, 0.25), plane)
    }

    /// Radial distance to the polytope along unit direction d.
    static func radius(_ s: Shape, _ d: SIMD3<Float>) -> Float { hardSurface(s, d).radius }

    /// Wear in unit-rock coordinates, sampled in space rather than per vertex so shared
    /// edges and different LODs agree. The second closest fracture plane identifies edges;
    /// face interiors only get shallow, mid-frequency relief. Fade below the mesh resolution.
    static func surfaceRelief(_ s: Shape, at p: SIMD3<Float>, step: Float) -> Float {
        let resolved = 1 - TMath.smoothstep(0.06, 0.23, step)
        guard resolved > 0 else { return 0 }
        var first = Float.greatestFiniteMagnitude, second = first
        for plane in s.planes {
            let distance = abs(plane.w - simd_dot(p, SIMD3(plane.x, plane.y, plane.z)))
            if distance < first { second = first; first = distance }
            else if distance < second { second = distance }
        }
        func noise(_ frequency: Float, _ seed: UInt32) -> Float {
            let q = p * frequency
            return (Noise.perlin(q.x + q.z * 0.63, q.y - q.z * 0.77, seed: seed)
                    + Noise.perlin(q.z - q.y * 0.51, q.x + q.y * 0.86, seed: seed &+ 1)) * 0.5
        }
        let chip = TMath.smoothstep(-0.2, 0.35, noise(19, s.seed &+ 107))
        let width: Float = 0.05 + 0.035 * chip
        let edge = 1 - TMath.smoothstep(0, width, second)
        let face = 0.038 * noise(9, s.seed &+ 101) + 0.009 * noise(21, s.seed &+ 103)
        return resolved * (face - edge * (0.007 + 0.009 * chip))
    }

    /// The point nearest `p` on every plane in `ids` (least squares, pulled a little towards `p`
    /// so near-parallel planes stay well posed).
    static func snap(_ p: SIMD3<Float>, planes: [SIMD4<Float>], ids: [Int]) -> SIMD3<Float> {
        let eps: Float = 2e-3
        var a = simd_float3x3(diagonal: SIMD3(repeating: eps))
        var b = p * eps
        for i in ids {
            let n = SIMD3(planes[i].x, planes[i].y, planes[i].z)
            a += simd_float3x3(columns: (n * n.x, n * n.y, n * n.z))
            b += n * planes[i].w
        }
        return a.inverse * b
    }

    /// The rock as unit-box geometry with vertex colours for `kind`. `tone` scales the albedo
    /// (pebbles are coated in soil and sit closer to its colour).
    /// `erosion`: extra smoothing passes, for small rocks worn round by micrometeorites.
    /// `dust`: an extra coat of soil over every face (0-1): the far LODs and the small rocks, which
    /// at a distance read as soil-toned lumps, not pale clean stone.
    /// `lumps`: a low-frequency radial swelling (fraction of the radius), so a coarse mesh keeps an
    /// irregular, partly concave outline instead of the crisp convex polytope (a sugar cube).
    /// `topDust`: a coat of settled dust (`settledDust`, 0-1) on the upward faces, untoned.
    /// `knobs`: knobs and hollows a few centimetres across (fraction of the radius).
    /// `crease`: the angle (degrees) up to which neighbouring faces share a normal. 35° keeps the
    /// fracture edges of the big meshes sharp; the coarse meshes of the small rocks take ~75°, so
    /// their few facets shade as one worn lump instead of a cut gem.
    static func geometry(_ s: Shape, subdivisions: Int, kind: RockKind, colorScale: Float, tone: Float = 1,
                         erosion: Int = 0, dust: Float = 0, lumps: Float = 0, topDust: Float = 0, knobs: Float = 0,
                         crease creaseAngle: Float = 35) -> MeshGeometry {
        let sub = min(subdivisions, spheres.count - 1)
        let sphere = spheres[sub]
        let nbrs = neighbours[sub]
        let dirs = sphere.positions
        let step: Float = 1.05 / Float(1 << sub)                 // mesh edge on the unit sphere
        // 1. Out to the polytope.
        var plane = [Int](repeating: 0, count: dirs.count)
        var pts = [SIMD3<Float>](repeating: .zero, count: dirs.count)
        for (i, d) in dirs.enumerated() {
            let h = hardSurface(s, d)
            plane[i] = h.plane
            if s.angular {
                pts[i] = d * h.radius
            } else {
                // Blend the supporting planes of worn fragments. Snapping these
                // back to a hard polytope made even "rounded" rocks planar slabs.
                var support: Float = 0
                for p in s.planes {
                    let v = max(0, simd_dot(d, SIMD3(p.x, p.y, p.z))) / p.w
                    if s.blend == 8 {
                        let v2 = v * v, v4 = v2 * v2
                        support += v4 * v4
                    } else {
                        support += pow(v, s.blend)
                    }
                }
                pts[i] = d * pow(max(support, 0.001), -1 / s.blend)
            }
        }
        // 2. Snap the vertices round each fracture edge and corner onto it.
        var snapped = pts
        for i in dirs.indices {
            var ids = [plane[i]]
            for j in nbrs[i] where !ids.contains(plane[j]) { ids.append(plane[j]) }
            // Coarse samples cannot support snapping several neighbours onto a
            // common apex: that collapses the fragment into a little pyramid.
            // Preserve its sampled shoulders until there are enough vertices.
            guard s.angular, sub >= 2, ids.count > 1 else { continue }
            var x = snap(pts[i], planes: s.planes, ids: ids)
            guard simd_distance(x, pts[i]) < 2.5 * step * simd_length(pts[i]) else { continue }
            // Never outside the polytope (a corner of more than three planes is a compromise).
            let len = simd_length(x)
            let rh = hardSurface(s, x / len).radius
            if len > rh { x *= rh / len }
            snapped[i] = x
        }
        pts = snapped
        // 3. Round the edges: Taubin smoothing, as many passes as the edge radius takes at this mesh step.
        let passes = (s.rounding / step) * (s.rounding / step) / 0.5 + Float(erosion)
        var whole = Int(passes)
        let part = passes - Float(whole)
        if whole > 40 { whole = 40 }
        for k in 0..<(whole + (part > 0.05 ? 1 : 0)) {
            let scale: Float = k == whole ? part : 1
            for lambda: Float in [0.5, -0.53] {
                var next = pts
                for i in pts.indices {
                    var avg = SIMD3<Float>.zero
                    for j in nbrs[i] { avg += pts[j] }
                    avg /= Float(nbrs[i].count)
                    next[i] = pts[i] + (avg - pts[i]) * lambda * scale
                }
                pts = next
            }
        }
        // 4. Flake scars: a vertex inside a scoop's sphere moves in along its ray to the sphere.
        for i in pts.indices {
            let len = simd_length(pts[i])
            let d = pts[i] / len
            var t = len
            for sc in s.scoops {
                let c = SIMD3(sc.x, sc.y, sc.z)
                guard simd_distance_squared(d * t, c) < sc.w * sc.w else { continue }
                let b = simd_dot(d, c), disc = b * b - (simd_length_squared(c) - sc.w * sc.w)
                if disc > 0 { t = max(min(t, b - disc.squareRoot()), 0.25) }
            }
            pts[i] = d * t
        }
        // 5. Pits and a faint waviness, along the rays.
        var pits = s.pits
        if kind == .vesicular {
            // Gas vesicles all over, more on top (the gas rose in the flow).
            var vr = SplitMix(seed: UInt64(s.seed) &* 977 ^ 0x5E51)
            for _ in 0..<40 {
                var d = randomDirection(&vr)
                d.y = abs(d.y) * 0.8 + d.y * 0.2
                pits.append(SIMD4(simd_normalize(d), 0.035 + 0.035 * vr.unit()))
            }
        }
        var pitAt = [Float](repeating: 0, count: pts.count)
        let wave: Float = s.angular ? 0.009 : 0.012
        for i in pts.indices {
            let d = simd_normalize(pts[i])
            pitAt[i] = pitDepth(pits, d, step: step)
            let q = d * 3.1 + SIMD3(Float(s.seed % 97), 0, 0)
            var nz = Noise.perlin(q.x + q.z * 0.3, q.y + q.z * 0.7, seed: s.seed) * wave
            nz += Noise.perlin(q.x * 2.3 - q.z * 0.8, q.y * 2.3 + q.z * 1.1, seed: s.seed &+ 1) * wave * 0.4
            if lumps > 0 {
                let l = d * 1.35 + SIMD3(Float(s.seed % 89) * 0.37, 0, 0)
                nz += lumps * (Noise.perlin(l.x + l.z * 0.45, l.y - l.z * 0.6, seed: s.seed &+ 41)
                               + 0.5 * Noise.perlin(l.x * 2.1 - l.z * 0.7, l.y * 2.1 + l.z * 0.9, seed: s.seed &+ 42))
            }
            if knobs > 0 {
                // Knobs and hollows a few centimetres across: a worn surface, not a smooth pebble.
                let k = d * 5.2 + SIMD3(0, Float(s.seed % 61) * 0.29, 0)
                nz += knobs * (Noise.perlin(k.x + k.z * 0.6, k.y - k.z * 0.5, seed: s.seed &+ 43)
                               + 0.45 * Noise.perlin(k.x * 2.3 + k.z * 0.4, k.y * 2.3 - k.z * 1.2, seed: s.seed &+ 44))
            }
            let relief = kind == .glass ? 0 : surfaceRelief(s, at: pts[i], step: step)
            pts[i] = d * max(0.2, simd_length(pts[i]) * (1 - pitAt[i]) * (1 + nz) + relief)
        }
        // A small positive smoothing pass gives the chipped shoulders an actual bevel,
        // including the near-coincident vertices left by the fracture snap. Do not inflate
        // them again: that made the smallest chips into sharp little teeth. Interiors keep
        // their relief, since the averaging radius is only one existing mesh edge.
        if sub >= 3 && kind != .glass {
            let passes = min(8, pow(0.05 / step, 2) / 0.25)
            for pass in 0..<Int(ceil(passes)) {
                var worn = pts
                let weight = min(1, passes - Float(pass))
                for i in pts.indices {
                    var average = SIMD3<Float>.zero
                    for j in nbrs[i] { average += pts[j] }
                    average /= Float(nbrs[i].count)
                    let p = pts[i] * 13
                    let wear = (0.25 + 0.06 * Noise.perlin(p.x + p.z, p.y - p.z, seed: s.seed &+ 109)) * weight
                    worn[i] += (average - pts[i]) * wear
                }
                pts = worn
            }
        }
        // 6. Into the unit box.
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let ext = hi - lo, mid = (hi + lo) * 0.5
        pts = pts.map { ($0 - mid) / ext }
        // 7. Faces, without the ones the snap squeezed flat; each belongs to the facet most of its corners lie on.
        let f = sphere.indices
        var faces: [(a: Int, b: Int, c: Int, n: SIMD3<Float>, plane: Int)] = []
        faces.reserveCapacity(f.count / 3)
        var around = [[Int]](repeating: [], count: pts.count)
        let minArea = 1e-4 * step * step
        for t in 0..<(f.count / 3) {
            let a = Int(f[3 * t]), b = Int(f[3 * t + 1]), c = Int(f[3 * t + 2])
            let n = simd_cross(pts[b] - pts[a], pts[c] - pts[a])     // area-weighted
            guard simd_length(n) > minArea else { continue }
            let pl = plane[b] == plane[c] ? plane[b] : plane[a]
            around[a].append(faces.count); around[b].append(faces.count); around[c].append(faces.count)
            faces.append((a, b, c, n, pl))
        }
        // 8. Colour per vertex.
        let colour = colours(s, kind: kind, tone: tone, pts: pts, plane: plane, pitAt: pitAt,
                             faces: faces, around: around, extraDust: dust)
        // 9. Vertices: creased normals (a corner averages only the faces round it within ~35° of its own
        // face, so fracture edges stay sharp and facets flat), uvs in the facet's plane.
        let crease: Float = cos(creaseAngle * Float.pi / 180)
        let aspect = SIMD3<Float>(1, 0.62, 0.78)                  // typical proportions, so the grain is not squashed
        var basis: [Int: (SIMD3<Float>, SIMD3<Float>, SIMD2<Float>)] = [:]
        func uvBasis(_ pl: Int) -> (SIMD3<Float>, SIMD3<Float>, SIMD2<Float>) {
            if let b = basis[pl] { return b }
            let p = s.planes[pl]
            let n = simd_normalize(SIMD3(p.x, p.y, p.z) * ext / aspect)
            let t0 = simd_normalize(simd_cross(n, abs(n.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0)))
            var h = UInt32(truncatingIfNeeded: pl &* 7919) &+ s.seed &* 104_729
            h = (h ^ (h >> 15)) &* 0x2C1B_3C6D
            let off = SIMD2<Float>(Float(h & 0xFFFF), Float(h >> 16)) / 65_536
            // Turned by a random angle per facet, so the texture's grain does not line up across the rock.
            let a = Float((h >> 7) & 0x3FF) / 1024 * 2 * .pi
            let t = t0 * cos(a) + simd_cross(n, t0) * sin(a)
            let b = (t, simd_cross(n, t), off)
            basis[pl] = b
            return b
        }
        let uvScale: Float = 3.5                                   // ~0.2 m texture tile on a 0.7 m rock
        struct Key: Hashable { var v: Int32; var plane: Int32; var n: SIMD3<Int16> }
        var index: [Key: UInt32] = [:]
        var g = MeshGeometry()
        g.vertices.reserveCapacity(pts.count * 5 / 4)
        g.indices.reserveCapacity(faces.count * 3)
        for face in faces {
            let own = simd_normalize(face.n)
            let (bt, bb, off) = uvBasis(face.plane)
            for v in [face.a, face.b, face.c] {
                var n = SIMD3<Float>.zero
                for u in around[v] where simd_dot(simd_normalize(faces[u].n), own) > crease { n += faces[u].n }
                n = simd_normalize(n + own * 1e-6)
                let key = Key(v: Int32(v), plane: Int32(face.plane),
                              n: SIMD3<Int16>(Int16(n.x * 2000), Int16(n.y * 2000), Int16(n.z * 2000)))
                if let id = index[key] { g.indices.append(id); continue }
                let id = UInt32(g.vertices.count)
                index[key] = id
                let p = pts[v]
                let q = p * aspect
                let uv = SIMD2(simd_dot(q, bt), simd_dot(q, bb)) * uvScale + off
                // Dust follows this creased face normal. Averaging across the fracture first
                // puts dust on vertical walls and strips it off upward shoulders at the same vertex.
                var c = colour[v]
                if topDust > 0 && kind != .glass {
                    let seed = s.seed &+ UInt32(kind.rawValue) &* 13
                    let q = p * 2.6 + SIMD3(Float(seed % 37), 0, 0)
                    let drift = Noise.perlin(q.x - q.z * 0.7, q.y + q.z * 0.4, seed: seed &+ 19)
                    let cover = min(1, max(0, TMath.smoothstep(0.45, 0.9, n.y) * topDust * (0.9 + 0.3 * drift)))
                    c += (settledDust - c) * cover
                }
                g.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(1, 0, 0, 1), uv0: uv,
                                         color: ColorMath.packRGBA8(SIMD4(c / colorScale, 1))))
                g.indices.append(id)
            }
        }
        g.generateTangents()
        return g
    }

    /// Linear albedo of the bare stone, a little over half the soil's. It is shaded as Lambertian
    /// stone (see `mantle`), without the soil's backscatter: cross-sun, a face turned to the 14° sun
    /// comes out about twice to three times as bright as the soil round it, a face turned away black, and
    /// down-sun, where the soil's opposition surge is strongest, a little darker than the soil. (At
    /// 0.6 of this under the soil's regolith model, rocks were dark flakes with no lit face.)
    /// Upward faces carry the soil's own dust, shaded as soil.
    static func cleanAlbedo(_ kind: RockKind) -> SIMD3<Float> {
        switch kind {
        case .basalt: return SIMD3(0.054, 0.050, 0.044)
        case .vesicular: return SIMD3(0.051, 0.047, 0.042)
        case .speckled: return SIMD3(0.058, 0.054, 0.047)
        case .breccia: return SIMD3(0.060, 0.055, 0.048)
        case .glass: return SIMD3(0.05, 0.045, 0.04)
        }
    }

    /// Thin dust and settled drifts: the mare soil's colour, a shade lighter than the compacted soil
    /// (loose fines on a rock's top, never trodden).
    static let dustAlbedo = SIMD3<Float>(0.092, 0.083, 0.070)
    static let settledDust = dustAlbedo

    private static func colours(_ s: Shape, kind: RockKind, tone: Float, pts: [SIMD3<Float>], plane: [Int],
                                pitAt: [Float], faces: [(a: Int, b: Int, c: Int, n: SIMD3<Float>, plane: Int)],
                                around: [[Int]], extraDust: Float = 0) -> [SIMD3<Float>] {
        var rng = SplitMix(seed: UInt64(s.seed) &* 31 + UInt64(kind.rawValue))
        let base = cleanAlbedo(kind)
        let tint = (0.9 + 0.2 * rng.unit()) * tone
        // Each facet a little lighter or darker (fracture faces of different age); the facets nearest
        // the `fresh` directions are freshly broken, very dark grey. Whole facets, not a threshold on
        // the vertex normals: that left soil-like blotches.
        var facetTone = [Float](repeating: 1, count: s.planes.count)
        for i in facetTone.indices { facetTone[i] = 0.86 + 0.28 * rng.unit() }
        if kind != .glass {
            for fd in s.fresh {
                var best = 0, bestDot: Float = -2
                for (i, p) in s.planes.enumerated() where simd_dot(SIMD3(p.x, p.y, p.z), fd) > bestDot {
                    bestDot = simd_dot(SIMD3(p.x, p.y, p.z), fd); best = i
                }
                facetTone[best] = 0.74
            }
        }
        let dustCover: Float = 0.3 + 0.3 * rng.unit()             // how dusty this rock is
        let seed = s.seed &+ UInt32(kind.rawValue) &* 13
        var out = [SIMD3<Float>](repeating: .zero, count: pts.count)
        for i in pts.indices {
            var n = SIMD3<Float>.zero
            for t in around[i] { n += faces[t].n }
            n = simd_normalize(n + SIMD3(0, 1e-6, 0))
            let p = pts[i]
            var c = base * tint * facetTone[plane[i]]
            if kind == .breccia {
                // Clasts: angular fragments of other rock, lighter and darker, a few centimetres.
                let q = p * 9 + SIMD3(Float(seed % 31), 0, 0)
                let cl = Noise.perlin(q.x + q.z * 0.4, q.y - q.z * 0.6, seed: seed)
                c *= cl > 0.28 ? 1.3 : (cl < -0.3 ? 0.7 : 1)
            }
            if kind == .glass {
                out[i] = c
                continue
            }
            // Pit floors are dark (vesicle walls, zap-pit glass); their rims lighter.
            c *= 1 - min(0.35, pitAt[i] * 9)
            // Dust: settled on the upward faces, thin and patchy on the steep ones, and banked round the
            // base (the fillet's soil reaches up the sides).
            let q = p * 6 + SIMD3(0, 0, Float(seed % 53))
            let patch = Noise.perlin(q.x + q.z * 0.5, q.y + q.z * 0.8, seed: seed &+ 7)
            var dust = TMath.smoothstep(0.35, 0.95, n.y + 0.35 * patch) * dustCover
            dust += 0.1 * max(0, patch + 0.1)
            dust += 0.55 * (1 - TMath.smoothstep(-0.42, -0.2, p.y + 0.06 * patch))
            dust += extraDust * (0.75 + 0.25 * patch)
            dust = min(max(dust, 0), 0.9 + 0.08 * extraDust)
            c += (dustAlbedo * tone - c) * dust
            out[i] = c
        }
        return out
    }

    /// Fractional depth of the pits at direction d (each pit: direction xyz, angular radius w).
    /// Pits narrower than the mesh step are left to the texture.
    @inline(__always)
    static func pitDepth(_ pits: [SIMD4<Float>], _ d: SIMD3<Float>, step: Float) -> Float {
        var depth: Float = 0
        for p in pits where p.w > 1.2 * step {
            let c = simd_dot(d, SIMD3(p.x, p.y, p.z))
            guard c > 0.9 else { continue }
            let ang = acos(min(1, c))
            if ang < p.w {
                let x = ang / p.w
                // Steep-walled, round-bottomed: a vesicle or a zap pit, about half as deep as wide.
                depth = max(depth, 0.3 * p.w * sqrt(max(0, 1 - x * x * x * x)))
            }
        }
        return depth
    }

    /// Placement of a rock on the terrain: base sunk by its burial fraction under the lowest
    /// ground round it, tilted halfway to the local slope.
    static func transform(_ r: RockPlacement, terrain: LunarTerrain) -> simd_float4x4 {
        let c = cos(r.yaw), s = sin(r.yaw)
        let ax = SIMD2<Float>(c, s) * r.size.x * 0.4, az = SIMD2<Float>(-s, c) * r.size.z * 0.4
        var bed = Float.greatestFiniteMagnitude
        for o in [SIMD2<Float>.zero, ax, -ax, az, -az] {
            bed = min(bed, terrain.bedHeight(x: r.position.x + o.x, z: r.position.y + o.y, footprint: max(0.01, r.radius * 0.3)))
        }
        let centreY = bed - r.burial * r.size.y + 0.5 * r.size.y
        let n = terrain.normal(x: r.position.x, z: r.position.y, step: max(0.05, r.radius), footprint: max(0.05, r.radius))
        let up = simd_normalize(SIMD3<Float>(0, 1, 0) + n) // halfway to the slope
        let tilt = simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: up))
        let yaw = simd_float4x4(simd_quatf(angle: -r.yaw, axis: SIMD3(0, 1, 0)))
        let scale = simd_float4x4(diagonal: SIMD4(r.size.x, r.size.y, r.size.z, 1))
        let t = simd_float4x4(translation: SIMD3(r.position.x, centreY, r.position.y))
        return t * tilt * yaw * scale
    }

    /// World-space bottom and top of a placed rock and the bed (no fillet) under its centre (tests).
    static func restingHeights(_ r: RockPlacement, terrain: LunarTerrain) -> (bottom: Float, top: Float, ground: Float) {
        let m = transform(r, terrain: terrain)
        let centre = m.columns.3.y
        let half = 0.5 * r.size.y
        return (centre - half, centre + half, terrain.bedHeight(x: r.position.x, z: r.position.y, footprint: max(0.01, r.radius * 0.3)))
    }
}
