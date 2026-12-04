import Foundation
import Nightfall
import simd

/// Low-poly plants for the hillside: chaparral shrub clumps, Aleppo/stone pines,
/// eucalyptus and Mexican fan palms. At night they read mostly as silhouettes
/// against the city, so the effort goes into lumpy, irregular outlines rather
/// than leaf detail. All solid geometry (no alpha cards), so the ray-tracing
/// scene sees exactly what the rasteriser draws.
enum Vegetation {
    enum Kind: CaseIterable { case pine, eucalyptus, palm, cypress }

    struct Materials {
        let foliage: MaterialID
        let foliageDry: MaterialID
        let bark: MaterialID
        let palmFrond: MaterialID
        let palmTrunk: MaterialID

        init(scene: Scene) {
            var f = Material(name: "veg.foliage", baseColor: SIMD3(0.045, 0.062, 0.035), roughness: 0.8)
            f.shadingModel = .foliage
            foliage = scene.add(f)
            // Grey-green: eucalyptus, sage scrub, dry-season chaparral.
            var d = Material(name: "veg.foliage.dry", baseColor: SIMD3(0.066, 0.074, 0.056), roughness: 0.85)
            d.shadingModel = .foliage
            foliageDry = scene.add(d)
            bark = scene.add(Material(name: "veg.bark", baseColor: SIMD3(0.10, 0.085, 0.07), roughness: 0.9))
            var p = Material(name: "veg.palm.frond", baseColor: SIMD3(0.07, 0.09, 0.045), roughness: 0.7)
            p.shadingModel = .foliage
            p.doubleSided = true
            palmFrond = scene.add(p)
            palmTrunk = scene.add(Material(name: "veg.palm.trunk", baseColor: SIMD3(0.16, 0.13, 0.10), roughness: 0.9))
        }
    }

    // MARK: Primitives

    /// Icosphere with `subdivisions` (0 → 20 faces, 1 → 80, 2 → 320). Smooth normals.
    static func icosphere(subdivisions: Int) -> (positions: [SIMD3<Float>], indices: [UInt32]) {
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

    private static let ico1 = icosphere(subdivisions: 1)
    private static let ico2 = icosphere(subdivisions: 2)

    /// A lumpy foliage blob: icosphere displaced by noise, squashed vertically.
    static func blob(center: SIMD3<Float>, radius: Float, squash: Float = 0.75, roughness: Float = 0.35,
                     seed: UInt32, detail: Bool = false, flatBottom: Float = 0.45) -> MeshGeometry {
        let ico = detail ? ico2 : ico1
        var g = MeshGeometry()
        let freq: Float = 1.6
        for d in ico.positions {
            var k = 1 + roughness * Noise.fbm(d.x * freq + Float(seed % 97), d.y * freq + d.z * 1.3, octaves: 3, seed: seed)
            k = max(0.45, k)
            var q = d * k
            q.y *= squash
            if q.y < -flatBottom * squash { q.y = -flatBottom * squash + (q.y + flatBottom * squash) * 0.25 }
            g.vertices.append(Vertex(position: center + q * radius, normal: d, tangent: SIMD4(1, 0, 0, 1), uv0: SIMD2(d.x, d.z) * radius))
        }
        g.indices = ico.indices
        // Recompute smooth normals from the displaced surface.
        var acc = [SIMD3<Float>](repeating: .zero, count: g.vertices.count)
        for t in stride(from: 0, to: g.indices.count, by: 3) {
            let a = Int(g.indices[t]), b = Int(g.indices[t + 1]), c = Int(g.indices[t + 2])
            let n = simd_cross(g.vertices[b].position - g.vertices[a].position, g.vertices[c].position - g.vertices[a].position)
            acc[a] += n; acc[b] += n; acc[c] += n
        }
        for i in g.vertices.indices where simd_length_squared(acc[i]) > 0 { g.vertices[i].normal = simd_normalize(acc[i]) }
        // Icosphere faces above are clockwise seen from outside in this table; make them CCW.
        if let first = g.indices.first {
            _ = first
            let a = g.vertices[Int(g.indices[0])].position, b = g.vertices[Int(g.indices[1])].position, c = g.vertices[Int(g.indices[2])].position
            let n = simd_cross(b - a, c - a)
            if simd_dot(n, (a + b + c) / 3 - center) < 0 {
                for t in stride(from: 0, to: g.indices.count, by: 3) { g.indices.swapAt(t + 1, t + 2) }
            }
        }
        return g
    }

    /// Tapered, slightly bent trunk from `base` going up `height`.
    static func trunk(base: SIMD3<Float>, height: Float, radius: Float, lean: SIMD2<Float>, segments: Int = 7, rings: Int = 5) -> MeshGeometry {
        var g = MeshGeometry()
        for j in 0...rings {
            let t = Float(j) / Float(rings)
            let r = radius * (1 - 0.6 * t)
            let offset = SIMD3(lean.x, 0, lean.y) * (t * t) * height
            let c = base + SIMD3(0, t * height, 0) + offset
            for s in 0...segments {
                let a = Float(s) / Float(segments) * 2 * .pi
                let n = SIMD3<Float>(cos(a), 0, -sin(a))
                g.vertices.append(Vertex(position: c + n * r, normal: n, tangent: SIMD4(-sin(a), 0, -cos(a), 1),
                                         uv0: SIMD2(a * radius, t * height)))
            }
        }
        let row = UInt32(segments + 1)
        for j in 0..<UInt32(rings) {
            for s in 0..<UInt32(segments) {
                let a = j * row + s, b = a + 1, c = a + row, d = c + 1
                g.indices += [a, b, d, a, d, c]
            }
        }
        return g
    }

    // MARK: Plants

    /// A chaparral shrub clump (scrub oak, ceanothus, sumac): 1–3 overlapping blobs.
    static func shrub(at p: SIMD3<Float>, size: Float, rng: inout ContentRNG, into batch: inout MeshBatch, materials: Materials, detail: Bool) {
        let n = 1 + rng.int(3)
        let mat = rng.chance(0.25) ? materials.foliageDry : materials.foliage
        for _ in 0..<n {
            let off = SIMD3(rng.range(-0.5, 0.5), 0, rng.range(-0.5, 0.5)) * size
            let r = size * rng.range(0.45, 0.7)
            batch.add(blob(center: p + off + SIMD3(0, r * 0.45, 0), radius: r, squash: rng.range(0.55, 0.8),
                           roughness: 0.35, seed: UInt32(truncatingIfNeeded: rng.next()), detail: detail), mat)
        }
    }

    /// A tree of `kind` with its base at `p` and overall `height` (m).
    static func tree(_ kind: Kind, at p: SIMD3<Float>, height: Float, rng: inout ContentRNG, into batch: inout MeshBatch,
                     materials: Materials, detail: Bool) {
        let lean = SIMD2(rng.range(-0.12, 0.12), rng.range(-0.12, 0.12))
        switch kind {
        case .pine:
            // Aleppo / stone pine: crooked trunk, broad irregular crown of several flattened masses.
            let trunkH = height * rng.range(0.55, 0.7)
            batch.add(trunk(base: p, height: trunkH, radius: height * 0.025, lean: lean * 2), materials.bark)
            let top = p + SIMD3(lean.x * 2, 0, lean.y * 2) * trunkH + SIMD3(0, trunkH, 0)
            let crown = height * rng.range(0.32, 0.42)
            let clumps = detail ? 7 : 4
            for _ in 0..<clumps {
                let o = SIMD3(rng.range(-1, 1), rng.range(-0.25, 0.45), rng.range(-1, 1)) * crown * SIMD3(0.8, 1, 0.8)
                batch.add(blob(center: top + o, radius: crown * rng.range(0.45, 0.65), squash: 0.5, roughness: 0.45,
                               seed: UInt32(truncatingIfNeeded: rng.next()), detail: detail), materials.foliage)
            }
        case .eucalyptus:
            let trunkH = height * 0.5
            batch.add(trunk(base: p, height: trunkH * 1.2, radius: height * 0.022, lean: lean), materials.bark)
            let clumps = detail ? 8 : 4
            for i in 0..<clumps {
                let t = Float(i) / Float(clumps)
                let c = p + SIMD3(lean.x, 0, lean.y) * height + SIMD3(rng.range(-1, 1) * height * 0.18,
                                                                       trunkH + t * height * 0.45, rng.range(-1, 1) * height * 0.18)
                batch.add(blob(center: c, radius: height * rng.range(0.12, 0.2), squash: 0.85, roughness: 0.5,
                               seed: UInt32(truncatingIfNeeded: rng.next()), detail: detail), materials.foliageDry)
            }
        case .cypress:
            // Italian cypress: a tall dark column.
            batch.add(trunk(base: p, height: height * 0.15, radius: height * 0.02, lean: .zero), materials.bark)
            var b = blob(center: .zero, radius: 1, squash: 1, roughness: 0.15, seed: UInt32(truncatingIfNeeded: rng.next()), detail: detail)
            b = b.transformed(by: simd_float4x4(translation: p + SIMD3(0, height * 0.55, 0), scale: SIMD3(height * 0.09, height * 0.47, height * 0.09)))
            batch.add(b, materials.foliage)
        case .palm:
            palm(at: p, height: height, rng: &rng, into: &batch, materials: materials, detail: detail)
        }
    }

    /// Mexican fan palm (Washingtonia robusta): very tall thin trunk, small dense crown,
    /// a skirt of dead fronds below it. The classic LA skyline silhouette.
    static func palm(at p: SIMD3<Float>, height: Float, rng: inout ContentRNG, into batch: inout MeshBatch,
                     materials: Materials, detail: Bool) {
        let lean = SIMD2(rng.range(-0.06, 0.06), rng.range(-0.06, 0.06))
        let trunkH = height - 2.2
        batch.add(trunk(base: p, height: trunkH, radius: 0.32, lean: lean, segments: 6, rings: 6), materials.palmTrunk)
        let top = p + SIMD3(lean.x, 0, lean.y) * trunkH + SIMD3(0, trunkH, 0)
        // Skirt of dead fronds: a shaggy cone just below the crown.
        var skirt = Shapes.lathe([SIMD2(0.35, -2.4), SIMD2(0.75, -1.2), SIMD2(0.9, -0.2), SIMD2(0.4, 0.3)], segments: 9)
        skirt = skirt.transformed(by: simd_float4x4(translation: top))
        batch.add(skirt, materials.palmTrunk)
        // Live fronds: drooping fan blades radiating from the crown.
        let fronds = detail ? 22 : 12
        for i in 0..<fronds {
            let az = Float(i) / Float(fronds) * 2 * .pi + rng.range(-0.15, 0.15)
            let elev = rng.range(-0.5, 0.9)
            let len = rng.range(2.2, 3.0)
            let dir = SIMD3<Float>(cos(az), 0, sin(az))
            let side = SIMD3<Float>(-sin(az), 0, cos(az))
            var g = MeshGeometry()
            let steps = 4
            for s in 0...steps {
                let t = Float(s) / Float(steps)
                let angle = elev - t * t * 1.6   // droop
                let along = dir * (cos(angle) * len * t) + SIMD3(0, sin(angle) * len * t, 0)
                // Fan blade: widest two thirds out.
                let w = 0.75 * sin(min(1, t * 1.3) * .pi * 0.9) + 0.05
                let c = top + SIMD3(0, 0.3, 0) + along
                let n = simd_normalize(simd_cross(side, SIMD3(cos(angle) * dir.x, sin(angle), cos(angle) * dir.z)))
                for k in [-1, 1] as [Float] {
                    g.vertices.append(Vertex(position: c + side * (w * k), normal: n.y < 0 ? -n : n,
                                             tangent: SIMD4(side, 1), uv0: SIMD2(k * w, t * len)))
                }
            }
            for s in 0..<UInt32(steps) {
                let a = s * 2, b = a + 1, c = a + 2, d = a + 3
                g.indices += [a, b, d, a, d, c]
            }
            Shapes.fixWindingUp(&g)
            batch.add(g, materials.palmFrond)
        }
        // A dense core so the crown has mass seen from below.
        batch.add(blob(center: top + SIMD3(0, 0.35, 0), radius: 1.0, squash: 0.8, roughness: 0.4,
                       seed: UInt32(truncatingIfNeeded: rng.next()), detail: false), materials.palmFrond)
    }
}
