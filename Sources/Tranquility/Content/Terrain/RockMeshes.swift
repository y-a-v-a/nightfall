import DemoKit
import Foundation
import Nightfall
import simd

/// Basalt rocks: convex shapes chiselled by random planes (angular to
/// sub-rounded by how softly the planes meet), pitted, flattened, in a unit box
/// [−0.5, 0.5]³. Albedo in vertex colours: lighter grey than the soil, dust on
/// the top, a few dark fresh fracture faces.
enum RockMeshes {
    struct Shape {
        var planes: [SIMD4<Float>]     // normal xyz, offset w
        var softness: Float
        var pits: [SIMD4<Float>]       // direction xyz, radius w
        var fresh: [SIMD3<Float>]      // directions of dark fresh faces
        var seed: UInt32
    }

    /// Unit icosphere directions and faces for subdivisions 0…5.
    static let spheres: [(positions: [SIMD3<Float>], indices: [UInt32])] = (0...5).map { icosphere($0) }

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

    static func shape(_ index: Int) -> Shape {
        var rng = SplitMix(seed: UInt64(index) &* 0x9E37_79B9 ^ 0x0C0B)
        let angular = index % 5 != 4            // one in five sub-rounded
        let count = angular ? 5 + Int(rng.unit() * 5) : 7 + Int(rng.unit() * 4)
        var planes: [SIMD4<Float>] = []
        if angular {
            // A joint block first: six faces of a skewed box, each tilted up to ~20°, so the rock
            // is bounded by a few big flat faces; the random planes below cut its corners.
            let yaw = rng.unit() * 2 * .pi
            let axes: [SIMD3<Float>] = [SIMD3(cos(yaw), 0, sin(yaw)), SIMD3(-sin(yaw), 0, cos(yaw)), SIMD3(0, 1, 0)]
            for ax in axes {
                for sgn: Float in [1, -1] {
                    let j = SIMD3<Float>(rng.unit() - 0.5, rng.unit() - 0.5, rng.unit() - 0.5) * 0.7
                    planes.append(SIMD4(simd_normalize(ax * sgn + j), 0.5 + 0.2 * rng.unit()))
                }
            }
        }
        for _ in 0..<count {
            let z = rng.unit() * 2 - 1, a = rng.unit() * 2 * .pi
            let r = sqrt(max(0, 1 - z * z))
            let n = SIMD3<Float>(r * cos(a), z, r * sin(a))
            planes.append(SIMD4(n, 0.38 + 0.45 * rng.unit()))
        }
        // A flatter underside so it sits, and on some a tilted top face so few planes meeting
        // high up do not make a pyramid (basalt blocks break along joints).
        planes.append(SIMD4(0, -1, 0, 0.5 + 0.2 * rng.unit()))
        if angular && rng.unit() < 0.35 {
            let t = simd_normalize(SIMD3<Float>(rng.unit() - 0.5, 1.2, rng.unit() - 0.5))
            planes.append(SIMD4(t, 0.65 + 0.2 * rng.unit()))
        }
        // Chips: small fracture facets knocked off the corners and edges, each a plane a few per
        // cent inside the surface it cuts, so the block is broken, not a smooth soap bar.
        if angular {
            let main = Shape(planes: planes, softness: 0, pits: [], fresh: [], seed: 0)
            for _ in 0..<(10 + Int(rng.unit() * 10)) {
                let z = rng.unit() * 2 - 1, a = rng.unit() * 2 * .pi
                let r = sqrt(max(0, 1 - z * z))
                let n = SIMD3<Float>(r * cos(a), z, r * sin(a))
                let inset = 0.88 + 0.08 * rng.unit()
                guard n.y > -0.6 else { continue }
                planes.append(SIMD4(n, hardRadius(main, n) * inset))
            }
        }
        // Zap pits and vesicles (vesicular rocks get many more, in `geometry`).
        var pits: [SIMD4<Float>] = []
        for _ in 0..<(index % 3 == 1 ? 30 : 12) {
            let z = rng.unit() * 2 - 1, a = rng.unit() * 2 * .pi
            let r = sqrt(max(0, 1 - z * z))
            pits.append(SIMD4(r * cos(a), z, r * sin(a), 0.05 + 0.09 * rng.unit()))
        }
        var fresh: [SIMD3<Float>] = []
        for _ in 0..<(1 + Int(rng.unit() * 2)) {
            let z = rng.unit() * 1.6 - 0.8, a = rng.unit() * 2 * .pi
            let r = sqrt(max(0, 1 - z * z))
            fresh.append(SIMD3(r * cos(a), z, r * sin(a)))
        }
        return Shape(planes: planes, softness: angular ? 0.008 + 0.012 * rng.unit() : 0.1 + 0.05 * rng.unit(),
                     pits: pits, fresh: fresh, seed: UInt32(index))
    }

    /// Distance along unit direction d to the hard intersection of the planes.
    static func hardRadius(_ s: Shape, _ d: SIMD3<Float>) -> Float {
        var hard: Float = 1.4
        for p in s.planes {
            let c = simd_dot(d, SIMD3(p.x, p.y, p.z))
            if c > 0.02 { hard = min(hard, p.w / c) }
        }
        return hard
    }

    /// Radial distance to the chiselled surface along unit direction d.
    static func radius(_ s: Shape, _ d: SIMD3<Float>) -> Float { surface(s, d).radius }

    /// Radial distance along unit direction d, and the plane (facet) the surface lies on there.
    static func surface(_ s: Shape, _ d: SIMD3<Float>) -> (radius: Float, plane: Int) {
        // Soft minimum over the planes' distances along d (log-sum-exp).
        var acc: Float = 0
        let k = s.softness
        var hard = Float.greatestFiniteMagnitude
        var plane = 0
        for (i, p) in s.planes.enumerated() {
            let c = simd_dot(d, SIMD3(p.x, p.y, p.z))
            guard c > 0.02 else { continue }
            let t = p.w / c
            if t < hard { hard = t; plane = i }
            acc += exp(-(t - 0.5) / k)
        }
        var r = acc > 0 ? 0.5 - k * log(acc) : 1
        r = min(max(r, 0.3), min(hard, 1.4))
        // Vesicles and micro-crater pits.
        r *= 1 - pitDepth(s.pits, d)
        // Knobbly, chipped surface at three scales (the mesh carries it; there is no rock normal map),
        // plus a ridged grain that reads as the rough fracture surface of basalt.
        let q = d * 9 + SIMD3(Float(s.seed), 0, 0)
        var nz = Noise.perlin(q.x + q.z * 0.3, q.y + q.z * 0.7, seed: s.seed) * 0.02
        nz += Noise.perlin(q.x * 2.6 - q.z * 0.8, q.y * 2.6 + q.z * 1.1, seed: s.seed &+ 1) * 0.011
        nz += Noise.perlin(q.x * 6.1 + q.z * 1.7, q.y * 6.1 - q.z * 2.3, seed: s.seed &+ 2) * 0.006
        nz -= abs(Noise.perlin(q.x * 3.7 + q.z * 2.9, q.y * 3.7 - q.z * 1.3, seed: s.seed &+ 3)) * 0.018
        nz -= abs(Noise.perlin(q.x * 8.3 - q.z * 3.1, q.y * 8.3 + q.z * 2.2, seed: s.seed &+ 4)) * 0.008
        return (r * (1 + nz), plane)
    }

    /// The rock as unit-box geometry with vertex colours for `kind`. `tone` scales the albedo
    /// (pebbles are coated in soil and sit closer to its colour).
    static func geometry(_ s: Shape, subdivisions: Int, kind: RockKind, colorScale: Float, tone: Float = 1) -> MeshGeometry {
        let sphere = spheres[min(subdivisions, spheres.count - 1)]
        var surf = sphere.positions.map { surface(s, $0) }
        if kind == .vesicular {
            // Gas vesicles all over: many small round pits.
            var vr = SplitMix(seed: UInt64(s.seed) &* 977 ^ 0x5E51)
            var holes: [SIMD4<Float>] = []
            for _ in 0..<45 {
                let z = vr.unit() * 2 - 1, a = vr.unit() * 2 * .pi
                let r = sqrt(max(0, 1 - z * z))
                holes.append(SIMD4(r * cos(a), z, r * sin(a), 0.04 + 0.06 * vr.unit()))
            }
            for (i, d) in sphere.positions.enumerated() { surf[i].radius *= 1 - pitDepth(holes, d) }
        }
        var pts = zip(sphere.positions, surf).map { $0 * $1.radius }
        // Normalise into the unit box.
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in pts { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        let ext = hi - lo, mid = (hi + lo) * 0.5
        pts = pts.map { ($0 - mid) / ext }
        // Normals with creases: a corner averages only the faces round its vertex that lie within
        // ~35° of its own face, so fracture edges stay sharp and facets flat, while the rounded
        // parts stay smooth. Corners with the same normal share a vertex.
        let f = sphere.indices
        let faceCount = f.count / 3
        var faceNormal = [SIMD3<Float>](repeating: .zero, count: faceCount)
        var around = [[Int]](repeating: [], count: pts.count)
        for t in 0..<faceCount {
            let a = Int(f[3 * t]), b = Int(f[3 * t + 1]), c = Int(f[3 * t + 2])
            faceNormal[t] = simd_cross(pts[b] - pts[a], pts[c] - pts[a])     // area-weighted
            around[a].append(t); around[b].append(t); around[c].append(t)
        }
        let crease: Float = cos(35 * Float.pi / 180)
        var g = MeshGeometry()
        var rng = SplitMix(seed: UInt64(s.seed) &* 31 + UInt64(kind.rawValue))
        let base: SIMD3<Float>
        switch kind {
        case .basalt: base = SIMD3(0.112, 0.105, 0.094)
        case .vesicular: base = SIMD3(0.102, 0.096, 0.087)
        case .speckled: base = SIMD3(0.122, 0.116, 0.105)
        case .breccia: base = SIMD3(0.13, 0.123, 0.11)
        case .glass: base = SIMD3(0.05, 0.045, 0.04)
        }
        let tint = (0.9 + 0.2 * rng.unit()) * tone
        // Each facet a little lighter or darker (they are fracture faces of different age);
        // the facets nearest the `fresh` directions are freshly broken, very dark grey. Whole
        // facets, not a threshold on the bumpy vertex normals: that left soil-like blotches.
        var facetTone = [Float](repeating: 1, count: s.planes.count)
        for i in facetTone.indices { facetTone[i] = 0.88 + 0.24 * rng.unit() }
        for fd in s.fresh {
            var best = 0, bestDot: Float = -2
            for (i, p) in s.planes.enumerated() where simd_dot(SIMD3(p.x, p.y, p.z), fd) > bestDot {
                bestDot = simd_dot(SIMD3(p.x, p.y, p.z), fd); best = i
            }
            facetTone[best] = 0.55
        }
        var colour = [UInt32](repeating: 0, count: pts.count)
        for i in pts.indices {
            var n = SIMD3<Float>.zero
            for t in around[i] { n += faceNormal[t] }
            n = simd_normalize(n + SIMD3(0, 1e-6, 0))
            var c = base * tint * facetTone[surf[i].plane]
            // A little dust on the upper faces, towards the soil colour: the rock stays a
            // lighter grey than the soil round it (reference 3.1), so it never reads as ground.
            let dust = TMath.smoothstep(0.6, 0.95, n.y) * 0.2
            c = c + (SIMD3<Float>(0.1, 0.09, 0.076) * tone - c) * dust
            // Speckle per vertex (white minerals, breccia clasts).
            if kind == .speckled || kind == .breccia { c *= 0.92 + 0.2 * rng.unit() }
            colour[i] = ColorMath.packRGBA8(SIMD4(c / colorScale, 1))
        }
        struct Key: Hashable { var v: UInt32; var n: SIMD3<Int16> }
        var index: [Key: UInt32] = [:]
        g.vertices.reserveCapacity(pts.count * 5 / 4)
        g.indices.reserveCapacity(f.count)
        for t in 0..<faceCount {
            let own = simd_normalize(faceNormal[t] + SIMD3(0, 1e-9, 0))
            for k in 0..<3 {
                let v = Int(f[3 * t + k])
                var n = SIMD3<Float>.zero
                for u in around[v] where simd_dot(simd_normalize(faceNormal[u] + SIMD3(0, 1e-9, 0)), own) > crease { n += faceNormal[u] }
                n = simd_normalize(n + own * 1e-6)
                let key = Key(v: UInt32(v), n: SIMD3<Int16>(Int16(n.x * 2000), Int16(n.y * 2000), Int16(n.z * 2000)))
                if let id = index[key] { g.indices.append(id); continue }
                let id = UInt32(g.vertices.count)
                index[key] = id
                let p = pts[v]
                g.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(1, 0, 0, 1), uv0: SIMD2(p.x + p.y, p.z + p.y),
                                         color: colour[v]))
                g.indices.append(id)
            }
        }
        return g
    }

    /// Fractional depth of the pits at direction d (each pit: direction xyz, angular radius w).
    @inline(__always)
    static func pitDepth(_ pits: [SIMD4<Float>], _ d: SIMD3<Float>) -> Float {
        var depth: Float = 0
        for p in pits {
            let c = simd_dot(d, SIMD3(p.x, p.y, p.z))
            guard c > 0.9 else { continue }
            let ang = acos(min(1, c))
            if ang < p.w {
                let x = ang / p.w
                // Steep-walled, round-bottomed: a vesicle or a zap pit, about half as deep as wide.
                depth = max(depth, 0.35 * p.w * sqrt(max(0, 1 - x * x * x * x)))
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
