import DemoKit
import Foundation
import Nightfall
import simd

/// The soil banked against a rock, as a ring of its own (raster only, in the terrain's material):
/// from inside the rock's outline at the ground line, a little up its side, down to just under the
/// ground about two and a half fillet widths out. The outline is the rock's real reach round its
/// base, per azimuth, from its mesh. Each ray has its own seeded contact height and bank
/// width. The terrain carries a lower supporting drift; this ring supplies the fitted contact.
enum RockFillet {
    static func wanted(_ r: RockPlacement) -> Bool {
        r.kind != .glass && r.diameter >= 0.08 && simd_length(r.position) < 150
    }

    static func segments(_ r: RockPlacement) -> Int {
        r.diameter < 0.2 ? 24 : (r.diameter < 0.5 ? 32 : (simd_length(r.position) < 40 ? 48 : 32))
    }

    /// Close banks must meet the rendered rock, whose snapped fracture outline can differ
    /// appreciably from the coarse proxy. Small merged rocks use their rendered subdivision.
    static func subdivisions(_ r: RockPlacement) -> Int {
        if r.name != nil || r.diameter >= 0.5 { return simd_length(r.position) < 40 ? 5 : 3 }
        return RockMeshes.mergedSubdivisions(r.diameter)
    }

    /// Smooth around the seam, unique to this placement, independent of ring resolution.
    static func bankVariation(_ r: RockPlacement, direction d: SIMD2<Float>) -> (height: Float, width: Float) {
        let seed = UInt32(truncatingIfNeeded: r.shape) &* 7_919
            &+ UInt32(truncatingIfNeeded: Int((r.position.x * 100).rounded()))
            &+ UInt32(truncatingIfNeeded: Int((r.position.y * 100).rounded())) &* 104_729
        let broad = Noise.perlin(d.x * 2.3, d.y * 2.3, seed: seed &+ 71)
        let fine = Noise.perlin(d.x * 6.1, d.y * 6.1, seed: seed &+ 73)
        // Banked higher and wider on the side towards the sun, where it shows: the lit side of a
        // rock otherwise met the soil in a clean line and the rock looked set down on it.
        let up = max(0, simd_dot(d, sunward))
        return (1.05 + 0.3 * broad + 0.16 * fine + 0.35 * up, 1 + 0.35 * broad + 0.15 * fine + 0.5 * up)
    }

    /// Horizontal direction towards the sun (its azimuth does not change with the time of day).
    static let sunward: SIMD2<Float> = {
        let s = TranquilityConfig().sunDirection
        return simd_normalize(SIMD2(s.x, s.z))
    }()

    static func ring(_ r: RockPlacement, rock: MeshGeometry, transform m: simd_float4x4, terrain: LunarTerrain,
                     uvScale: Float = 0.5, footprint: (SIMD2<Float>) -> Float = { _ in 0.02 }) -> MeshGeometry? {
        let n = segments(r)
        let c = r.position
        let bed = terrain.bedHeight(x: c.x, z: c.y, footprint: max(0.01, r.radius * 0.3))
        let fh = min(r.filletHeight, 0.4 * (1 - r.burial) * r.size.y)
        guard fh > 0.002 else { return nil }
        // Intersect the actual triangles with the soil contact plane. Sampling only vertices
        // misses broad fracture faces and falls back to an oversized ellipse, exposing a soil
        // apron beside an angular rock. A horizontal slice works even on the coarsest mesh.
        let points = rock.vertices.map { v -> SIMD3<Float> in
            let p = m * SIMD4(v.position, 1)
            return SIMD3(p.x - c.x, p.y, p.z - c.y)
        }
        let directions = (0..<n).map { k -> SIMD2<Float> in
            let a = Float(k) / Float(n) * 2 * .pi
            return SIMD2(cos(a), sin(a))
        }
        let variation = directions.map { bankVariation(r, direction: $0) }
        let contact = variation.map { bed + fh * $0.height }
        func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }
        func slice(_ heights: [Float]) -> [Float] {
            var reach = [Float](repeating: 0, count: n)
            let lo = heights.min()!, hi = heights.max()!
            for t in stride(from: 0, to: rock.indices.count, by: 3) {
                let tri = (0..<3).map { points[Int(rock.indices[t + $0])] }
                let ymin = min(tri[0].y, min(tri[1].y, tri[2].y))
                let ymax = max(tri[0].y, max(tri[1].y, tri[2].y))
                guard ymin <= hi, ymax > lo else { continue }
                for k in 0..<n {
                    let y = heights[k]
                    guard ymin <= y, ymax > y else { continue }
                    var hits: [SIMD2<Float>] = []
                    for j in 0..<3 {
                        let a = tri[j], b = tri[(j + 1) % 3]
                        guard (a.y <= y && b.y > y) || (b.y <= y && a.y > y) else { continue }
                        let p = a + (b - a) * ((y - a.y) / (b.y - a.y))
                        hits.append(SIMD2(p.x, p.z))
                    }
                    guard hits.count == 2 else { continue }
                    let a = hits[0], edge = hits[1] - a, dir = directions[k]
                    let det = cross(dir, edge)
                    guard abs(det) > 1e-8 else { continue }
                    let rad = cross(a, edge) / det, u = cross(a, dir) / det
                    if rad > 0 && u >= -1e-4 && u <= 1.0001 { reach[k] = max(reach[k], rad) }
                }
            }
            return reach
        }
        var reach = slice(contact)
        // A rock fully below the soil (or above this contact plane on uneven terrain)
        // has no outline here. Do not invent a small mound at its centre.
        guard reach.contains(where: { $0 > 0 }) else { return nil }
        // A heavily tilted rock can have no contact in one direction. Keep that sector tucked
        // inside its neighbours instead of inventing a full-size footprint ellipse.
        let measured = reach
        for k in 0..<n where reach[k] == 0 {
            reach[k] = max(0.01, min(measured[(k + n - 1) % n], measured[(k + 1) % n]))
        }
        func ground(_ p: SIMD2<Float>) -> Float {
            terrain.sample(p, footprint: footprint(p)).height
        }
        // Fit the lower rows too: a slab often flares outward below the contact slice.
        // Using only the upper outline can put the entire bank underneath that flare.
        let offsets: [Float] = [0, 0.18, 0.9, 2.5]
        let lifts: [Float] = [1, 0.45, 0.025, 0]
        var positions = [[SIMD3<Float>]]()
        for row in 0..<4 {
            let heights = (0..<n).map { k -> Float in
                let w = r.filletWidth * variation[k].width
                let p = c + directions[k] * (reach[k] + w * offsets[row])
                if row == 0 { return contact[k] }
                if row == 3 { return ground(p) - 0.0005 }
                return ground(p) + max(0, contact[k] - ground(p)) * lifts[row]
            }
            let lower = row == 1 || row == 2 ? slice(heights) : reach
            positions.append((0..<n).map { k in
                let w = r.filletWidth * variation[k].width
                var rad = row == 0 ? 0.97 * reach[k] : max(reach[k], lower[k]) + w * offsets[row]
                if row > 0 {
                    let previous = positions[row - 1][k]
                    rad = max(rad, simd_length(SIMD2(previous.x, previous.z) - c) + 0.08 * w)
                }
                let p = c + directions[k] * rad
                let y = row == 3 ? ground(p) - 0.0005 : heights[k]
                return SIMD3(p.x, y, p.y)
            })
        }
        var g = MeshGeometry()
        g.vertices.reserveCapacity(4 * n)
        for row in 0..<4 {
            for k in 0..<n {
                let p = positions[row][k]
                let q = SIMD2(p.x, p.z)
                let sample = terrain.sample(q, footprint: footprint(q))
                let col = simd_clamp(terrain.albedo(q, fresh: sample.fresh, printInside: sample.printInside) / TerrainMeshGenerator.albedoScale,
                                     SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
                g.vertices.append(Vertex(position: p, normal: SIMD3(0, 1, 0), tangent: SIMD4(1, 0, 0, -1),
                                         uv0: SIMD2(p.x, p.z) * uvScale, color: ColorMath.packRGBA8(SIMD4(col, 1))))
            }
        }
        for ringIndex in 0..<3 {
            for k in 0..<n {
                let a = UInt32(ringIndex * n + k), b = UInt32(ringIndex * n + (k + 1) % n)
                let d = a + UInt32(n), e = b + UInt32(n)
                for t in [(a, b, e), (a, e, d)] {
                    let pa = g.vertices[Int(t.0)].position, pb = g.vertices[Int(t.1)].position, pc = g.vertices[Int(t.2)].position
                    if simd_cross(pb - pa, pc - pa).y >= 0 { g.indices += [t.0, t.1, t.2] } else { g.indices += [t.0, t.2, t.1] }
                }
            }
        }
        // Include circumferential relief and the ground slope in the shading normals.
        var normals = [SIMD3<Float>](repeating: .zero, count: g.vertices.count)
        for t in stride(from: 0, to: g.indices.count, by: 3) {
            let ids = (0..<3).map { Int(g.indices[t + $0]) }
            let normal = simd_cross(g.vertices[ids[1]].position - g.vertices[ids[0]].position,
                                    g.vertices[ids[2]].position - g.vertices[ids[0]].position)
            for i in ids { normals[i] += normal }
        }
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let q = SIMD2(p.x, p.z)
            let e = max(0.02, 0.5 * footprint(q))
            let groundNormal = simd_normalize(SIMD3<Float>(
                ground(q - SIMD2(e, 0)) - ground(q + SIMD2(e, 0)), 2 * e,
                ground(q - SIMD2(0, e)) - ground(q + SIMD2(0, e))))
            // Fade the bank slope into the underlying soil before the buried rim.
            let blend: [Float] = [0, 0, 0.85, 1]
            let bankNormal = simd_normalize(normals[i] + SIMD3(0, 1e-10, 0))
            let normal = simd_normalize(bankNormal * (1 - blend[i / n]) + groundNormal * blend[i / n])
            g.vertices[i].normal = normal
            let tangent = simd_normalize(SIMD3<Float>(1, 0, 0) - normal * normal.x)
            g.vertices[i].tangent = SIMD4(tangent, -1)
        }
        return g
    }
}
