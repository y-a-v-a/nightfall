import Foundation
import Nightfall
import simd

/// Extra primitives for the content, built on `MeshBuilder`. All produce
/// counter-clockwise front faces, outward normals, tangents along +u and
/// metre-based uvs.
package enum Shapes {
    // MARK: Polygons

    /// A flat convex polygon facing `normal`. Point order does not matter; the
    /// points are sorted around their centroid. uvs are planar, in metres.
    package static func convexPolygon(_ points: [SIMD3<Float>], normal: SIMD3<Float>) -> MeshGeometry {
        guard points.count >= 3 else { return MeshGeometry() }
        let n = simd_normalize(normal)
        let (t, b) = basis(n)
        let c = points.reduce(SIMD3<Float>.zero, +) / Float(points.count)
        let sorted = points.sorted {
            atan2(simd_dot($0 - c, b), simd_dot($0 - c, t)) < atan2(simd_dot($1 - c, b), simd_dot($1 - c, t))
        }
        var g = MeshGeometry()
        for p in sorted {
            g.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(t, 1), uv0: SIMD2(simd_dot(p, t), simd_dot(p, b))))
        }
        for i in 1..<(UInt32(sorted.count) - 1) { g.indices += [0, i, i + 1] }
        return g
    }

    /// An orthonormal tangent/bitangent pair for `n` with cross(t, b) = n.
    /// Horizontal faces get t = +X; vertical faces get a horizontal t.
    package static func basis(_ n: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
        var t: SIMD3<Float>
        if abs(n.y) > 0.999 {
            t = SIMD3(1, 0, 0)
        } else {
            t = simd_normalize(simd_cross(SIMD3(0, 1, 0), n))
        }
        let b = simd_cross(n, t)
        return (t, b)
    }

    // MARK: Boxes

    /// Box from `lo` to `hi` (axis aligned).
    package static func box(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> MeshGeometry {
        withWorldUVs(MeshBuilder.box(size: hi - lo, center: (lo + hi) * 0.5))
    }

    /// Box with every edge chamfered by `chamfer` metres (flat bevels catch
    /// highlights, so hero furniture does not look CG-sharp). Centred at `center`.
    package static func chamferedBox(size: SIMD3<Float>, chamfer: Float, center: SIMD3<Float> = .zero) -> MeshGeometry {
        let h = size * 0.5
        let c = min(chamfer, h.min() * 0.49)
        guard c > 1e-5 else { return MeshBuilder.box(size: size, center: center) }
        let inner = h - c
        var g = MeshGeometry()
        for dx in -1...1 {
            for dy in -1...1 {
                for dz in -1...1 {
                    let d = SIMD3<Int>(dx, dy, dz)
                    let k = abs(dx) + abs(dy) + abs(dz)
                    guard k > 0 else { continue }
                    let s = SIMD3<Float>(Float(dx), Float(dy), Float(dz))
                    var pts: [SIMD3<Float>] = []
                    let free = (0..<3).filter { d[$0] == 0 }
                    let fixed = (0..<3).filter { d[$0] != 0 }
                    // Each vertex: one fixed axis at full extent, other fixed axes at the inner extent;
                    // free axes at ±inner.
                    var freeCombos: [[Float]] = [[]]
                    for _ in free { freeCombos = freeCombos.flatMap { [$0 + [-1], $0 + [1]] } }
                    for full in fixed {
                        for combo in freeCombos {
                            var p = SIMD3<Float>.zero
                            for a in fixed { p[a] = s[a] * (a == full ? h[a] : inner[a]) }
                            for (i, a) in free.enumerated() { p[a] = combo[i] * inner[a] }
                            pts.append(p + center)
                        }
                    }
                    // Faces have one fixed axis and 4 points; edges 2 × 2; corners 3 × 1.
                    let unique = dedupe(pts)
                    if unique.count >= 3 { g.append(convexPolygon(unique, normal: simd_normalize(s))) }
                }
            }
        }
        return g
    }

    private static func dedupe(_ p: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var out: [SIMD3<Float>] = []
        for q in p where !out.contains(where: { simd_distance_squared($0, q) < 1e-12 }) { out.append(q) }
        return out
    }

    /// Box of `size` centred at `center`, rotated `yaw` radians about +Y.
    package static func orientedBox(size: SIMD3<Float>, center: SIMD3<Float>, yaw: Float, chamfer: Float = 0) -> MeshGeometry {
        let g = chamfer > 0 ? chamferedBox(size: size, chamfer: chamfer) : MeshBuilder.box(size: size)
        return g.transformed(by: simd_float4x4(translation: center, rotation: simd_quatf(angle: yaw, axis: SIMD3(0, 1, 0))))
    }

    /// Replaces uvs with world-planar ones (metres) chosen per face from its normal,
    /// so adjacent boxes tile textures continuously.
    package static func withWorldUVs(_ geometry: MeshGeometry) -> MeshGeometry {
        var g = geometry
        for i in g.vertices.indices {
            let v = g.vertices[i]
            let n = v.normal, p = v.position
            let a = abs(n)
            if a.y >= a.x && a.y >= a.z {
                g.vertices[i].uv0 = SIMD2(p.x, n.y > 0 ? -p.z : p.z)
                g.vertices[i].tangent = SIMD4(1, 0, 0, 1)
            } else if a.x >= a.z {
                g.vertices[i].uv0 = SIMD2(n.x > 0 ? -p.z : p.z, p.y)
                g.vertices[i].tangent = SIMD4(0, 0, n.x > 0 ? -1 : 1, 1)
            } else {
                g.vertices[i].uv0 = SIMD2(n.z > 0 ? p.x : -p.x, p.y)
                g.vertices[i].tangent = SIMD4(n.z > 0 ? 1 : -1, 0, 0, 1)
            }
        }
        return g
    }

    // MARK: Extrusions and sweeps

    /// Extrudes a 2D profile (x = local right, y = local up) along the segment
    /// from `a` to `b`. `up` fixes the profile's roll.
    package static func extrude(profile: [SIMD2<Float>], from a: SIMD3<Float>, to b: SIMD3<Float>,
                        up: SIMD3<Float> = SIMD3(0, 1, 0), capped: Bool = true) -> MeshGeometry {
        let axis = b - a
        let len = simd_length(axis)
        guard len > 1e-6 else { return MeshGeometry() }
        let z = axis / len
        var x = simd_cross(up, z)
        if simd_length_squared(x) < 1e-8 { x = simd_cross(SIMD3(1, 0, 0), z) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        let m = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4((a + b) * 0.5, 1)))
        return MeshBuilder.extrude(profile: profile, depth: len, capped: capped).transformed(by: m)
    }

    /// Wide-flange H/I profile centred at the origin: `depth` along y, `width`
    /// (flange) along x, with flange and web thicknesses.
    package static func wideFlange(depth d: Float, width w: Float, flange tf: Float, web tw: Float) -> [SIMD2<Float>] {
        let hd = d / 2, hw = w / 2, ht = tw / 2
        return [
            SIMD2(-hw, -hd), SIMD2(hw, -hd), SIMD2(hw, -hd + tf), SIMD2(ht, -hd + tf),
            SIMD2(ht, hd - tf), SIMD2(hw, hd - tf), SIMD2(hw, hd), SIMD2(-hw, hd),
            SIMD2(-hw, hd - tf), SIMD2(-ht, hd - tf), SIMD2(-ht, -hd + tf), SIMD2(-hw, -hd + tf),
        ]
    }

    /// Rectangle profile with optionally chamfered corners.
    package static func rectProfile(width w: Float, height h: Float, chamfer c: Float = 0) -> [SIMD2<Float>] {
        let hw = w / 2, hh = h / 2
        guard c > 0 else { return [SIMD2(-hw, -hh), SIMD2(hw, -hh), SIMD2(hw, hh), SIMD2(-hw, hh)] }
        return [SIMD2(-hw + c, -hh), SIMD2(hw - c, -hh), SIMD2(hw, -hh + c), SIMD2(hw, hh - c),
                SIMD2(hw - c, hh), SIMD2(-hw + c, hh), SIMD2(-hw, hh - c), SIMD2(-hw, -hh + c)]
    }

    /// Surface of revolution about +Y. `profile` is (radius, y) from bottom to
    /// top; smooth normals from the profile tangent. Radius 0 points close the ends.
    package static func lathe(_ profile: [SIMD2<Float>], segments: Int = 32, center: SIMD3<Float> = .zero) -> MeshGeometry {
        var g = MeshGeometry()
        let n = max(3, segments)
        let count = profile.count
        guard count >= 2 else { return g }
        // Profile normals (2D, pointing outward = +r side of the direction of travel).
        var pn: [SIMD2<Float>] = []
        var vlen: [Float] = [0]
        for i in 0..<count {
            let prev = profile[max(0, i - 1)], next = profile[min(count - 1, i + 1)]
            let t = simd_normalize(next - prev)
            pn.append(SIMD2(t.y, -t.x))
            if i > 0 { vlen.append(vlen[i - 1] + simd_distance(profile[i], profile[i - 1])) }
        }
        for s in 0...n {
            let theta = Float(s) / Float(n) * 2 * .pi
            let c = cos(theta), sn = sin(theta)
            for i in 0..<count {
                let r = profile[i].x, y = profile[i].y
                let normal = simd_normalize(SIMD3<Float>(pn[i].x * c, pn[i].y, -pn[i].x * sn))
                g.vertices.append(Vertex(position: center + SIMD3(r * c, y, -r * sn), normal: normal,
                                         tangent: SIMD4(-sn, 0, -c, 1), uv0: SIMD2(theta * 0.3, vlen[i])))
            }
        }
        let row = UInt32(count)
        for s in 0..<UInt32(n) {
            for i in 0..<(row - 1) {
                let a = s * row + i, b = (s + 1) * row + i
                // Going up the profile (i → i+1) and around (+theta, which is towards -Z from +X: counter-clockwise from above).
                g.indices += [a, b, b + 1, a, b + 1, a + 1]
            }
        }
        return g
    }

    /// Cylinder of `radius` between two points.
    package static func cylinder(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, segments: Int = 16, capped: Bool = true) -> MeshGeometry {
        let axis = b - a
        let len = simd_length(axis)
        guard len > 1e-6 else { return MeshGeometry() }
        let y = axis / len
        var x = simd_cross(y, SIMD3(0, 0, 1))
        if simd_length_squared(x) < 1e-8 { x = simd_cross(y, SIMD3(1, 0, 0)) }
        x = simd_normalize(x)
        let z = simd_cross(x, y)
        let m = simd_float4x4(columns: (SIMD4(x, 0), SIMD4(y, 0), SIMD4(z, 0), SIMD4(a, 1)))
        return MeshBuilder.cylinder(radius: radius, height: len, segments: segments, capped: capped).transformed(by: m)
    }

    /// Flat ribbon (quad strip) along a polyline at a given width, facing up.
    /// Used for roads and paths draped on terrain (`height` supplies Y).
    package static func ribbon(_ path: [SIMD2<Float>], width: Float, height: (SIMD2<Float>) -> Float, lift: Float = 0.05) -> MeshGeometry {
        var g = MeshGeometry()
        guard path.count >= 2 else { return g }
        var dist: Float = 0
        for i in 0..<path.count {
            let p = path[i]
            let d = simd_normalize(path[min(path.count - 1, i + 1)] - path[max(0, i - 1)])
            let side = SIMD2<Float>(-d.y, d.x) * (width * 0.5)
            if i > 0 { dist += simd_distance(path[i], path[i - 1]) }
            for (k, q) in [p - side, p + side].enumerated() {
                let y = height(q) + lift
                g.vertices.append(Vertex(position: SIMD3(q.x, y, q.y), normal: SIMD3(0, 1, 0),
                                         tangent: SIMD4(d.x, 0, d.y, 1), uv0: SIMD2(Float(k) * width, dist)))
            }
        }
        for i in 0..<UInt32(path.count - 1) {
            let a = i * 2, b = a + 1, c = a + 2, d = a + 3
            // Seen from above (+Y): a (left), b (right), d, c. Make CCW from +Y.
            g.indices += [a, c, d, a, d, b]
        }
        fixWindingUp(&g)
        return g
    }

    /// Flips triangles whose geometric normal points down (for draped surfaces).
    package static func fixWindingUp(_ g: inout MeshGeometry) {
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let p0 = g.vertices[Int(g.indices[t])].position
            let p1 = g.vertices[Int(g.indices[t + 1])].position
            let p2 = g.vertices[Int(g.indices[t + 2])].position
            if simd_cross(p1 - p0, p2 - p0).y < 0 { g.indices.swapAt(t + 1, t + 2) }
        }
    }

    /// Sets a vertex colour on every vertex (linear rgb, a = 1).
    package static func tinted(_ g: MeshGeometry, _ rgb: SIMD3<Float>) -> MeshGeometry {
        var out = g
        out.setColor(SIMD4(rgb, 1))
        return out
    }
}
