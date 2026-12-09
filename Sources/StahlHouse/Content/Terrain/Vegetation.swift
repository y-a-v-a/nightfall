import DemoKit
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
        let agave: MaterialID       // waxy blue-grey succulent leaves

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
            var a = Material(name: "veg.agave", baseColor: SIMD3(0.12, 0.15, 0.13), roughness: 0.55)
            a.shadingModel = .foliage
            agave = scene.add(a)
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

    private static let ico0 = icosphere(subdivisions: 0)
    private static let ico1 = icosphere(subdivisions: 1)
    private static let ico2 = icosphere(subdivisions: 2)

    /// A lumpy foliage blob: icosphere displaced by noise, squashed vertically.
    /// `coarse` uses the bare icosahedron (20 faces) for small clumps.
    static func blob(center: SIMD3<Float>, radius: Float, squash: Float = 0.75, roughness: Float = 0.35,
                     seed: UInt32, detail: Bool = false, coarse: Bool = false, flatBottom: Float = 0.45) -> MeshGeometry {
        let ico = coarse ? ico0 : (detail ? ico2 : ico1)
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
            if detail {
                aleppoPine(at: p, height: height, rng: &rng, into: &batch, materials: materials)
                break
            }
            // Aleppo / stone pine: crooked trunk, broad irregular crown of several flattened masses.
            let trunkH = height * rng.range(0.55, 0.7)
            batch.add(trunk(base: p, height: trunkH, radius: height * 0.025, lean: lean * 2), materials.bark)
            let top = p + SIMD3(lean.x * 2, 0, lean.y * 2) * trunkH + SIMD3(0, trunkH, 0)
            let crown = height * rng.range(0.32, 0.42)
            for _ in 0..<4 {
                let o = SIMD3(rng.range(-1, 1), rng.range(-0.25, 0.45), rng.range(-1, 1)) * crown * SIMD3(0.8, 1, 0.8)
                batch.add(blob(center: top + o, radius: crown * rng.range(0.45, 0.65), squash: 0.5, roughness: 0.45,
                               seed: UInt32(truncatingIfNeeded: rng.next()), detail: false), materials.foliage)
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

    /// A near Aleppo pine, close enough to be seen against the city: a leaning, crooked trunk
    /// that forks into bare limbs; each limb splits into twigs that end in small, flat tufts of
    /// needles (0.3–0.7 m). The many gaps between tufts let the city lights through, so the
    /// crown reads as a tree rather than a mound.
    static func aleppoPine(at p: SIMD3<Float>, height: Float, rng: inout ContentRNG, into batch: inout MeshBatch, materials: Materials) {
        let lean = SIMD3(rng.range(-0.18, 0.18), 0, rng.range(-0.18, 0.18))
        let forkH = height * rng.range(0.5, 0.6)
        let fork = p + SIMD3(0, forkH, 0) + lean * forkH
        let r0 = height * 0.022
        batch.add(Soft.tube([p, p + SIMD3(0, forkH * 0.5, 0) + lean * forkH * 0.35 + SIMD3(0.15, 0, -0.1), fork],
                            radius: r0, bend: forkH * 0.3, sides: 8, caps: false, taper: 0.35), materials.bark)
        var tuftCount = 0
        // A pad of needles: a domed, finely lumped centre with smaller clumps around its rim,
        // so the outline against the city is scalloped rather than one flat polygon. The pad's
        // own randomness comes from a generator seeded by the two values drawn here, so the
        // main sequence (and everything placed after this tree) is unchanged.
        func tuft(_ c: SIMD3<Float>, _ s: Float) {
            let squash = rng.range(0.35, 0.5)
            let seed = rng.next()
            var local = ContentRNG(seed: seed)
            // About as wide as the old flat tuft, so the gaps between pads stay open.
            let dome = s * 0.9
            batch.add(blob(center: c, radius: dome, squash: squash + 0.18, roughness: 0.4,
                           seed: UInt32(truncatingIfNeeded: seed), detail: false, flatBottom: 0.3), materials.foliage)
            // About 150 triangles a pad (80 + 3-4 x 20): every pine within 150 m of the house uses these.
            let rim = 3 + local.int(2)
            let a0 = local.range(0, 2 * .pi)
            for i in 0..<rim {
                let a = a0 + Float(i) / Float(rim) * 2 * .pi + local.range(-0.35, 0.35)
                let r = dome * local.range(0.65, 0.9)
                let q = c + SIMD3(cos(a) * r, dome * local.range(-0.22, 0.05), sin(a) * r)
                batch.add(blob(center: q, radius: dome * local.range(0.32, 0.45), squash: local.range(0.55, 0.8), roughness: 0.5,
                               seed: UInt32(truncatingIfNeeded: local.next()), coarse: true, flatBottom: 0.3), materials.foliage)
            }
            tuftCount += 1
        }
        let limbs = 5 + rng.int(3)
        for k in 0..<limbs {
            let az = Float(k) / Float(limbs) * 2 * .pi + rng.range(-0.35, 0.35)
            let out = SIMD3(cos(az), 0, sin(az))
            let reach = height * rng.range(0.16, 0.3)
            let rise = height * rng.range(0.14, 0.32)
            let elbow = fork + out * reach * 0.5 + SIMD3(0, rise * 0.7, 0)
            let end = fork + out * reach + SIMD3(0, rise, 0)
            batch.add(Soft.tube([fork, elbow, end], radius: r0 * 0.5, bend: reach * 0.3, sides: 6, caps: false, taper: 0.7), materials.bark)
            // Twigs fan out from the outer half of the limb; each ends in a small tuft cluster.
            let twigs = 3 + rng.int(3)
            for _ in 0..<twigs {
                let f = rng.range(0.45, 1.0)
                let s = elbow + (end - elbow) * f
                let taz = az + rng.range(-1.2, 1.2)
                let tlen = height * rng.range(0.05, 0.1)
                let e = s + SIMD3(cos(taz), rng.range(0.15, 0.55), sin(taz)) * tlen
                batch.add(Soft.tube([s, e], radius: r0 * 0.18, sides: 4, caps: false, taper: 0.5), materials.bark)
                let cluster = 2 + rng.int(3)
                for _ in 0..<cluster {
                    tuft(e + SIMD3(rng.range(-1, 1), rng.range(-0.2, 0.35), rng.range(-1, 1)) * height * 0.025, height * rng.range(0.018, 0.035))
                }
            }
        }
        _ = tuftCount
    }

    /// An agave (Agave americana / attenuata) of overall `size` (rosette radius, m).
    static func agave(at p: SIMD3<Float>, size: Float, rng: inout ContentRNG, into batch: inout MeshBatch, materials: Materials) {
        batch.add(rosette(at: p, radius: size, height: size * 0.85, leaves: 20, rng: &rng), materials.agave)
    }

    /// An agave-like rosette: thick, tapering, channelled leaves rising and arching out from
    /// the centre, each with a sharp tip.
    static func rosette(at c: SIMD3<Float>, radius: Float, height: Float, leaves: Int, rng: inout ContentRNG) -> MeshGeometry {
        var g = MeshGeometry()
        let golden: Float = 2.39996
        for k in 0..<leaves {
            let t = Float(k) / Float(leaves)              // 0 = outer, oldest leaves
            let az = Float(k) * golden + rng.range(-0.1, 0.1)
            let elev = 0.25 + 1.0 * t + rng.range(-0.08, 0.08)   // outer leaves splay, inner ones stand up
            let len = (radius * (1 - 0.45 * t)) / max(0.3, cos(elev * 0.85)) * rng.range(0.85, 1.05)
            let width = radius * 0.22 * (1 - 0.4 * t)
            let dir = SIMD3(cos(az), 0, sin(az)), side = SIMD3(-sin(az), 0, cos(az))
            let steps = 5
            let base = UInt32(g.vertices.count)
            for s in 0...steps {
                let u = Float(s) / Float(steps)
                let angle = elev - u * u * 0.55               // arches over towards the tip
                let along = dir * (cos(angle) * len * u) + SIMD3(0, sin(angle) * len * u * (height / max(radius, 1e-3)), 0)
                let w = width * (1 - u) * (0.6 + 0.6 * sin(min(1, u * 2.2) * .pi * 0.5))
                let up = simd_normalize(simd_cross(side, simd_normalize(SIMD3(cos(angle) * dir.x, sin(angle), cos(angle) * dir.z))))
                let up2 = up.y < 0 ? -up : up
                let centre = c + along
                // Three points across: a shallow V channel (the middle sits lower).
                for (j, k2) in [Float(-1), 0, 1].enumerated() {
                    let pos = centre + side * (w * k2) - up2 * (k2 == 0 ? w * 0.25 : 0)
                    let n = simd_normalize(up2 - side * k2 * 0.35)
                    g.vertices.append(Vertex(position: pos, normal: n, tangent: SIMD4(side, 1), uv0: SIMD2(Float(j) * w, u * len)))
                }
                // Back face (the underside of the leaf), so it is solid from below too.
                for (j, k2) in [Float(-1), 0, 1].enumerated() {
                    let pos = centre + side * (w * k2) - up2 * (w * 0.55 + (k2 == 0 ? w * 0.15 : 0))
                    g.vertices.append(Vertex(position: pos, normal: -up2, tangent: SIMD4(side, 1), uv0: SIMD2(Float(j) * w, u * len)))
                }
            }
            for s in 0..<UInt32(steps) {
                let r0 = base + s * 6, r1 = r0 + 6
                // Top: two strips (left, right of the channel), facing up.
                g.indices += [r0, r1, r1 + 1, r0, r1 + 1, r0 + 1, r0 + 1, r1 + 1, r1 + 2, r0 + 1, r1 + 2, r0 + 2]
                // Underside, opposite winding.
                g.indices += [r0 + 3, r1 + 4, r1 + 3, r0 + 3, r0 + 4, r1 + 4, r0 + 4, r1 + 5, r1 + 4, r0 + 4, r0 + 5, r1 + 5]
                // Edges: join top and underside along both rims.
                g.indices += [r0, r0 + 3, r1 + 3, r0, r1 + 3, r1, r0 + 2, r1 + 2, r1 + 5, r0 + 2, r1 + 5, r0 + 5]
            }
        }
        fixWinding(&g)
        return g
    }

    /// Makes each triangle's winding agree with its vertex normals (front faces CCW).
    static func fixWinding(_ g: inout MeshGeometry) {
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let a = Int(g.indices[t]), b = Int(g.indices[t + 1]), c = Int(g.indices[t + 2])
            let n = simd_cross(g.vertices[b].position - g.vertices[a].position, g.vertices[c].position - g.vertices[a].position)
            let vn = g.vertices[a].normal + g.vertices[b].normal + g.vertices[c].normal
            if simd_dot(n, vn) < 0 { g.indices.swapAt(t + 1, t + 2) }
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
