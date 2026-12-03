import Foundation
import simd

/// Vertices and indices before they become a `Mesh`. Front faces are
/// counter-clockwise. Texture coordinates are in metres unless noted, so
/// tiling textures and procedural windows have a fixed world scale.
/// Tangents point along +u; `tangent.w` makes cross(normal, tangent) · w point along +v.
public struct MeshGeometry {
    public var vertices: [Vertex] = []
    public var indices: [UInt32] = []

    public init() {}

    public init(vertices: [Vertex], indices: [UInt32]) {
        self.vertices = vertices
        self.indices = indices
    }

    public var bounds: AABB { AABB(points: vertices.map(\.position)) }

    /// Appends `other`, transformed.
    public mutating func append(_ other: MeshGeometry, transform: simd_float4x4 = matrix_identity_float4x4) {
        let g = transform == matrix_identity_float4x4 ? other : other.transformed(by: transform)
        let base = UInt32(vertices.count)
        vertices.append(contentsOf: g.vertices)
        indices.append(contentsOf: g.indices.map { $0 + base })
    }

    /// A copy with positions, normals and tangents transformed. Winding is
    /// flipped for mirroring transforms so front faces stay front faces.
    public func transformed(by m: simd_float4x4) -> MeshGeometry {
        let n = m.normalMatrix.upperLeft3x3
        let a = m.upperLeft3x3
        let mirrored = simd_determinant(a) < 0
        var out = self
        for i in out.vertices.indices {
            var v = out.vertices[i]
            v.position = m.transformPoint(v.position)
            v.normal = simd_normalize(n * v.normal)
            let t = simd_normalize(a * v.tangent.xyz)
            v.tangent = SIMD4(t, mirrored ? -v.tangent.w : v.tangent.w)
            out.vertices[i] = v
        }
        if mirrored {
            for t in stride(from: 0, to: out.indices.count - 2, by: 3) { out.indices.swapAt(t + 1, t + 2) }
        }
        return out
    }

    /// Sets every vertex colour (linear RGBA).
    public mutating func setColor(_ c: SIMD4<Float>) {
        let packed = ColorMath.packRGBA8(c)
        for i in vertices.indices { vertices[i].color = packed }
    }

    /// Recomputes tangents from positions and uvs (per-vertex average,
    /// Gram-Schmidt orthogonalised against the normal).
    public mutating func generateTangents() {
        var tan = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        var bit = [SIMD3<Float>](repeating: .zero, count: vertices.count)
        for t in stride(from: 0, to: indices.count - 2, by: 3) {
            let i0 = Int(indices[t]), i1 = Int(indices[t + 1]), i2 = Int(indices[t + 2])
            let p0 = vertices[i0].position, p1 = vertices[i1].position, p2 = vertices[i2].position
            let w0 = vertices[i0].uv0, w1 = vertices[i1].uv0, w2 = vertices[i2].uv0
            let e1 = p1 - p0, e2 = p2 - p0
            let d1 = w1 - w0, d2 = w2 - w0
            let det = d1.x * d2.y - d2.x * d1.y
            guard abs(det) > 1e-12 else { continue }
            let r = 1 / det
            let sdir = (e1 * d2.y - e2 * d1.y) * r
            let tdir = (e2 * d1.x - e1 * d2.x) * r
            for i in [i0, i1, i2] { tan[i] += sdir; bit[i] += tdir }
        }
        for i in vertices.indices {
            let n = vertices[i].normal
            var t = tan[i] - n * simd_dot(n, tan[i])
            if simd_length_squared(t) < 1e-12 {
                // Degenerate uvs: any vector perpendicular to n.
                t = abs(n.x) < 0.9 ? simd_cross(n, SIMD3(1, 0, 0)) : simd_cross(n, SIMD3(0, 1, 0))
            }
            t = simd_normalize(t)
            let w: Float = simd_dot(simd_cross(n, t), bit[i]) < 0 ? -1 : 1
            vertices[i].tangent = SIMD4(t, w)
        }
    }

    /// Wraps the geometry into a single-submesh mesh.
    public func mesh(name: String, material: MaterialID) -> Mesh {
        Mesh(name: name, geometry: self, material: material)
    }
}

/// Procedural primitives with correct normals, tangents and uvs.
public enum MeshBuilder {
    /// A quad centred at `center` spanning ±halfU along `u` and ±halfV along `v`.
    /// Its normal is cross(u, v). `uvOrigin` offsets the metre-based uvs.
    public static func quad(center: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>, halfU: Float, halfV: Float,
                            uvOrigin: SIMD2<Float> = .zero) -> MeshGeometry {
        let un = simd_normalize(u), vn = simd_normalize(v)
        let n = simd_normalize(simd_cross(un, vn))
        let t = SIMD4(un, 1)
        let corners: [(Float, Float)] = [(-1, -1), (1, -1), (1, 1), (-1, 1)]
        var g = MeshGeometry()
        for (su, sv) in corners {
            let p = center + un * (su * halfU) + vn * (sv * halfV)
            let uv = uvOrigin + SIMD2((su + 1) * halfU, (sv + 1) * halfV)
            g.vertices.append(Vertex(position: p, normal: n, tangent: t, uv0: uv))
        }
        g.indices = [0, 1, 2, 0, 2, 3]
        return g
    }

    /// Axis-aligned box of `size` centred at `center`, flat-shaded faces.
    public static func box(size: SIMD3<Float>, center: SIMD3<Float> = .zero) -> MeshGeometry {
        let h = size * 0.5
        // (normal, u, v) with cross(u, v) = normal.
        let faces: [(SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(1, 0, 0), SIMD3(0, 0, -1), SIMD3(0, 1, 0)),
            (SIMD3(-1, 0, 0), SIMD3(0, 0, 1), SIMD3(0, 1, 0)),
            (SIMD3(0, 1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, -1)),
            (SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1)),
            (SIMD3(0, 0, 1), SIMD3(1, 0, 0), SIMD3(0, 1, 0)),
            (SIMD3(0, 0, -1), SIMD3(-1, 0, 0), SIMD3(0, 1, 0)),
        ]
        var g = MeshGeometry()
        for (n, u, v) in faces {
            let dn = abs(simd_dot(n, h)), du = abs(simd_dot(u, h)), dv = abs(simd_dot(v, h))
            g.append(quad(center: center + n * dn, u: u, v: v, halfU: du, halfV: dv))
        }
        return g
    }

    /// Horizontal plane facing +Y, `size` along X and Z, subdivided into `segments`.
    public static func plane(size: SIMD2<Float>, segments: SIMD2<Int> = SIMD2(1, 1), center: SIMD3<Float> = .zero,
                             uvScale: Float = 1) -> MeshGeometry {
        var g = MeshGeometry()
        let sx = max(1, segments.x), sz = max(1, segments.y)
        for j in 0...sz {
            for i in 0...sx {
                let x = (Float(i) / Float(sx) - 0.5) * size.x
                let z = (Float(j) / Float(sz) - 0.5) * size.y
                let p = center + SIMD3(x, 0, z)
                g.vertices.append(Vertex(position: p, normal: SIMD3(0, 1, 0), tangent: SIMD4(1, 0, 0, 1),
                                         uv0: SIMD2(x + size.x * 0.5, size.y * 0.5 - z) * uvScale))
            }
        }
        let row = UInt32(sx + 1)
        for j in 0..<UInt32(sz) {
            for i in 0..<UInt32(sx) {
                let a = j * row + i, b = a + 1, c = a + row, d = c + 1
                // (a, c, d, b) is counter-clockwise seen from +Y.
                g.indices += [a, c, d, a, d, b]
            }
        }
        return g
    }

    /// Cylinder along +Y from y = 0 to `height`, smooth sides, optional flat caps.
    public static func cylinder(radius: Float, height: Float, segments: Int = 32, capped: Bool = true,
                                center: SIMD3<Float> = .zero) -> MeshGeometry {
        var g = MeshGeometry()
        let n = max(3, segments)
        for i in 0...n {
            let theta = Float(i) / Float(n) * 2 * .pi
            let c = cos(theta), s = sin(theta)
            let normal = SIMD3<Float>(c, 0, -s)
            let tangent = SIMD4<Float>(-s, 0, -c, 1)
            let u = theta * radius
            for y in [Float(0), height] {
                g.vertices.append(Vertex(position: center + SIMD3(radius * c, y, -radius * s), normal: normal,
                                         tangent: tangent, uv0: SIMD2(u, y)))
            }
        }
        for i in 0..<UInt32(n) {
            let b0 = i * 2, t0 = b0 + 1, b1 = b0 + 2, t1 = b0 + 3
            g.indices += [b0, b1, t1, b0, t1, t0]
        }
        if capped {
            for (y, up) in [(height, true), (Float(0), false)] {
                let normal = SIMD3<Float>(0, up ? 1 : -1, 0)
                let base = UInt32(g.vertices.count)
                g.vertices.append(Vertex(position: center + SIMD3(0, y, 0), normal: normal, tangent: SIMD4(1, 0, 0, 1),
                                         uv0: SIMD2(radius, radius)))
                for i in 0...n {
                    let theta = Float(i) / Float(n) * 2 * .pi
                    let x = radius * cos(theta), z = -radius * sin(theta)
                    let uv = up ? SIMD2(x + radius, radius - z) : SIMD2(x + radius, z + radius)
                    g.vertices.append(Vertex(position: center + SIMD3(x, y, z), normal: normal,
                                             tangent: SIMD4(1, 0, 0, 1), uv0: uv))
                }
                for i in 0..<UInt32(n) {
                    let a = base + 1 + i, b = a + 1
                    g.indices += up ? [base, a, b] : [base, b, a]
                }
            }
        }
        return g
    }

    /// UV sphere. uvs: u = longitude × circumference, v = latitude × half circumference (metres).
    public static func sphere(radius: Float, segments: Int = 48, rings: Int = 24, center: SIMD3<Float> = .zero) -> MeshGeometry {
        var g = MeshGeometry()
        let ns = max(3, segments), nr = max(2, rings)
        for j in 0...nr {
            let v = Float(j) / Float(nr)
            let lat = -Float.pi / 2 + .pi * v
            for i in 0...ns {
                let u = Float(i) / Float(ns)
                let lon = 2 * Float.pi * u
                let n = SIMD3<Float>(cos(lat) * cos(lon), sin(lat), -cos(lat) * sin(lon))
                let t = SIMD4<Float>(-sin(lon), 0, -cos(lon), 1)
                g.vertices.append(Vertex(position: center + n * radius, normal: n, tangent: t,
                                         uv0: SIMD2(u * 2 * .pi * radius, v * .pi * radius)))
            }
        }
        let row = UInt32(ns + 1)
        for j in 0..<UInt32(nr) {
            for i in 0..<UInt32(ns) {
                let a = j * row + i, b = a + 1, c = a + row, d = c + 1
                if j != 0 { g.indices += [a, b, d] }
                if j != UInt32(nr) - 1 { g.indices += [a, d, c] }
            }
        }
        return g
    }

    /// Extrudes a simple polygon (in the XY plane, any winding) along Z, from
    /// z = -depth/2 to +depth/2. Side faces are flat-shaded per edge; caps are
    /// ear-clipped, so concave profiles (L, U, I-beams) work.
    public static func extrude(profile input: [SIMD2<Float>], depth: Float, capped: Bool = true) -> MeshGeometry {
        var profile = input
        if profile.count >= 2, profile.first == profile.last { profile.removeLast() }
        guard profile.count >= 3 else { return MeshGeometry() }
        if signedArea(profile) < 0 { profile.reverse() }   // make counter-clockwise
        var g = MeshGeometry()
        let hz = depth * 0.5
        var perimeter: Float = 0
        for i in 0..<profile.count {
            let a = profile[i], b = profile[(i + 1) % profile.count]
            let e = b - a
            let len = simd_length(e)
            guard len > 1e-7 else { continue }
            let u = SIMD3<Float>(e.x / len, e.y / len, 0)
            let n = SIMD3<Float>(e.y / len, -e.x / len, 0)
            let base = UInt32(g.vertices.count)
            let pts: [(SIMD2<Float>, Float, Float)] = [(a, -hz, 0), (b, -hz, len), (b, hz, len), (a, hz, 0)]
            for (p, z, du) in pts {
                g.vertices.append(Vertex(position: SIMD3(p.x, p.y, z), normal: n, tangent: SIMD4(u, 1),
                                         uv0: SIMD2(perimeter + du, z + hz)))
            }
            g.indices += [base, base + 1, base + 2, base, base + 2, base + 3]
            perimeter += len
        }
        if capped {
            let tris = triangulate(profile)
            for front in [true, false] {
                let base = UInt32(g.vertices.count)
                let z = front ? hz : -hz
                let n = SIMD3<Float>(0, 0, front ? 1 : -1)
                let t = SIMD4<Float>(front ? 1 : -1, 0, 0, 1)
                for p in profile {
                    g.vertices.append(Vertex(position: SIMD3(p.x, p.y, z), normal: n, tangent: t,
                                             uv0: SIMD2(front ? p.x : -p.x, p.y)))
                }
                for k in stride(from: 0, to: tris.count, by: 3) {
                    let a = base + tris[k], b = base + tris[k + 1], c = base + tris[k + 2]
                    g.indices += front ? [a, b, c] : [a, c, b]
                }
            }
        }
        return g
    }

    /// Twice the signed area; positive for counter-clockwise polygons.
    static func signedArea(_ p: [SIMD2<Float>]) -> Float {
        var a: Float = 0
        for i in 0..<p.count {
            let q = p[i], r = p[(i + 1) % p.count]
            a += q.x * r.y - r.x * q.y
        }
        return a
    }

    /// Ear clipping for a counter-clockwise simple polygon. Returns indices into `p`.
    static func triangulate(_ p: [SIMD2<Float>]) -> [UInt32] {
        var remaining = Array(0..<p.count)
        var result: [UInt32] = []
        func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
        }
        func inside(_ x: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>) -> Bool {
            cross(a, b, x) >= 0 && cross(b, c, x) >= 0 && cross(c, a, x) >= 0
        }
        var guardCount = 0
        while remaining.count > 3 && guardCount < p.count * p.count {
            guardCount += 1
            var clipped = false
            for k in 0..<remaining.count {
                let ia = remaining[(k + remaining.count - 1) % remaining.count]
                let ib = remaining[k]
                let ic = remaining[(k + 1) % remaining.count]
                let a = p[ia], b = p[ib], c = p[ic]
                if cross(a, b, c) <= 1e-9 { continue }   // reflex or degenerate
                var blocked = false
                for j in remaining where j != ia && j != ib && j != ic {
                    if inside(p[j], a, b, c) { blocked = true; break }
                }
                if blocked { continue }
                result += [UInt32(ia), UInt32(ib), UInt32(ic)]
                remaining.remove(at: k)
                clipped = true
                break
            }
            if !clipped { break }   // not simple; emit what we have
        }
        if remaining.count == 3 { result += remaining.map { UInt32($0) } }
        return result
    }
}
