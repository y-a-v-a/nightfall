import Foundation
import Nightfall
import simd

/// Soft shapes for furniture and props: rounded boxes with smooth normals (and an
/// optional puff for cushions), tubes bent along a path (steel rod frames), and
/// tapered round legs. UVs are in metres; tangents are generated.
package enum Soft {
    /// Rounded box from `lo` to `hi`. `radius` rounds every edge and corner (clamped to half
    /// the smallest side). `bulge` pushes the middle of each face pair outwards by that many
    /// metres (x: the ±X faces, y: the ±Y faces, z: the ±Z faces), falling smoothly to zero
    /// at the edges so the seams stay smooth. `arc` = segments per quarter round.
    package static func box(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, radius: Float, bulge: SIMD3<Float> = .zero, arc: Int = 3,
                    middle: Int = 2) -> MeshGeometry {
        let size = hi - lo
        let r = max(0.0005, min(radius, min(size.x, min(size.y, size.z)) * 0.5 - 0.0001))
        let ilo = lo + r, ihi = hi - r
        // Coordinates along one axis: the arc at each end sampled by equal angles
        // (tan spacing), plus `middle` steps across the flat middle for the bulge.
        func coords(_ a: Float, _ b: Float, _ ia: Float, _ ib: Float) -> [Float] {
            var c: [Float] = []
            for k in 0...arc { c.append(ia - r * tan(Float(arc - k) / Float(arc) * .pi / 4)) }
            if ib - ia > 1e-5 {
                let m = bulge == .zero ? 1 : max(1, middle)
                for k in 1..<m { c.append(ia + (ib - ia) * Float(k) / Float(m)) }
                c.append(ib)
            }
            for k in 1...arc { c.append(ib + r * tan(Float(k) / Float(arc) * .pi / 4)) }
            _ = (a, b)
            return c
        }
        let cx = coords(lo.x, hi.x, ilo.x, ihi.x), cy = coords(lo.y, hi.y, ilo.y, ihi.y), cz = coords(lo.z, hi.z, ilo.z, ihi.z)
        var g = MeshGeometry()
        // Each face: axis `n` (0 x, 1 y, 2 z), sign, and the two in-face axes.
        let faces: [(Int, Float, Int, Int)] = [(0, 1, 1, 2), (0, -1, 2, 1), (1, 1, 2, 0), (1, -1, 0, 2), (2, 1, 0, 1), (2, -1, 1, 0)]
        let lists = [cx, cy, cz]
        for (n, s, a, b) in faces {
            let la = lists[a], lb = lists[b]
            let base = UInt32(g.vertices.count)
            for vb in lb {
                for va in la {
                    var p = SIMD3<Float>.zero
                    p[n] = s > 0 ? hi[n] : lo[n]
                    p[a] = va
                    p[b] = vb
                    let c = simd_clamp(p, ilo, ihi)
                    let dir = simd_normalize(p - c)
                    var q = c + dir * r
                    var normal = dir
                    let bz = bulge[n]
                    if bz != 0 {
                        // Smooth bump over the inner face, zero slope at its border.
                        let ua = ihi[a] > ilo[a] ? (c[a] - ilo[a]) / (ihi[a] - ilo[a]) * 2 - 1 : 0
                        let ub = ihi[b] > ilo[b] ? (c[b] - ilo[b]) / (ihi[b] - ilo[b]) * 2 - 1 : 0
                        let fa = 1 - ua * ua, fb = 1 - ub * ub
                        let h = bz * fa * fa * fb * fb
                        let w = max(0, dir[n] * s)            // only the face itself, fading round the edge
                        q[n] += s * h * w
                        // Slope of the bump turns the normal.
                        let da = ihi[a] > ilo[a] ? bz * 2 * fa * (-2 * ua) * fb * fb * 2 / (ihi[a] - ilo[a]) : 0
                        let db = ihi[b] > ilo[b] ? bz * 2 * fb * (-2 * ub) * fa * fa * 2 / (ihi[b] - ilo[b]) : 0
                        var t = normal
                        t[a] -= da * w * w
                        t[b] -= db * w * w
                        normal = simd_normalize(t)
                    }
                    g.vertices.append(Vertex(position: q, normal: normal, tangent: SIMD4(0, 0, 0, 1), uv0: SIMD2(q[a], q[b])))
                }
            }
            let row = UInt32(la.count)
            for j in 0..<UInt32(lb.count - 1) {
                for i in 0..<UInt32(la.count - 1) {
                    let i0 = base + j * row + i, i1 = i0 + 1, i2 = i0 + row, i3 = i2 + 1
                    appendQuad(&g, i0, i1, i3, i2)
                }
            }
        }
        g.generateTangents()
        return g
    }

    /// Adds a quad (a, b, c, d in order round it) wound so its face agrees with the vertex normals.
    private static func appendQuad(_ g: inout MeshGeometry, _ a: UInt32, _ b: UInt32, _ c: UInt32, _ d: UInt32) {
        let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pc = g.vertices[Int(c)].position
        let pd = g.vertices[Int(d)].position
        let n = simd_cross(pb - pa, pc - pa) + simd_cross(pc - pa, pd - pa)
        let vn = g.vertices[Int(a)].normal + g.vertices[Int(b)].normal + g.vertices[Int(c)].normal + g.vertices[Int(d)].normal
        if simd_dot(n, vn) >= 0 { g.indices += [a, b, c, a, c, d] } else { g.indices += [a, c, b, a, d, c] }
    }

    /// Smooths the corners of a polyline with arcs of radius `bend` (sampled `steps` times).
    package static func rounded(_ pts: [SIMD3<Float>], bend: Float, steps: Int = 5) -> [SIMD3<Float>] {
        guard pts.count > 2, bend > 0 else { return pts }
        var out: [SIMD3<Float>] = [pts[0]]
        for i in 1..<(pts.count - 1) {
            let p = pts[i], a = pts[i - 1], b = pts[i + 1]
            let da = simd_distance(p, a), db = simd_distance(p, b)
            let k = min(bend, da * 0.45, db * 0.45)
            let p0 = p + simd_normalize(a - p) * k, p1 = p + simd_normalize(b - p) * k
            for s in 0...steps {
                let t = Float(s) / Float(steps)
                // Quadratic Bezier through the corner: close to a circular arc for these angles.
                out.append((1 - t) * (1 - t) * p0 + 2 * (1 - t) * t * p + t * t * p1)
            }
        }
        out.append(pts[pts.count - 1])
        return out
    }

    /// A round tube swept along `path` (already smooth, or pass `bend` to round its corners),
    /// with parallel-transported frames so it does not twist. Ends are capped.
    package static func tube(_ path: [SIMD3<Float>], radius: Float, bend: Float = 0, sides: Int = 10, caps: Bool = true,
                     taper: Float = 0) -> MeshGeometry {
        let pts = bend > 0 ? rounded(path, bend: bend) : path
        guard pts.count >= 2 else { return MeshGeometry() }
        var g = MeshGeometry()
        // Tangents at the points.
        var tans: [SIMD3<Float>] = []
        for i in pts.indices {
            let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)]
            tans.append(simd_normalize(b - a))
        }
        var u = Shapes.basis(tans[0]).0
        var length: Float = 0
        let total = zip(pts, pts.dropFirst()).reduce(Float(0)) { $0 + simd_distance($1.0, $1.1) }
        for i in pts.indices {
            if i > 0 {
                length += simd_distance(pts[i], pts[i - 1])
                // Parallel transport: remove the component along the new tangent.
                u = simd_normalize(u - tans[i] * simd_dot(u, tans[i]))
            }
            let v = simd_cross(tans[i], u)
            let rr = radius * (1 - taper * length / max(total, 1e-5))
            for s in 0...sides {
                let a = Float(s) / Float(sides) * 2 * .pi
                let n = u * cos(a) + v * sin(a)
                g.vertices.append(Vertex(position: pts[i] + n * rr, normal: n, tangent: SIMD4(tans[i], 1),
                                         uv0: SIMD2(a * radius, length)))
            }
        }
        let row = UInt32(sides + 1)
        for i in 0..<UInt32(pts.count - 1) {
            for s in 0..<UInt32(sides) {
                appendQuad(&g, i * row + s, i * row + s + 1, (i + 1) * row + s + 1, (i + 1) * row + s)
            }
        }
        if caps {
            for (i, sign) in [(0, Float(-1)), (pts.count - 1, Float(1))] {
                let n = tans[i] * sign
                let base = UInt32(g.vertices.count)
                let rr = radius * (1 - taper * (i == 0 ? 0 : 1))
                let first = i * (sides + 1)
                g.vertices.append(Vertex(position: pts[i], normal: n, tangent: SIMD4(u, 1), uv0: .zero))
                for s in 0...sides {
                    let p = g.vertices[first + s].position
                    g.vertices.append(Vertex(position: p, normal: n, tangent: SIMD4(u, 1), uv0: SIMD2(0, rr)))
                }
                for s in 0..<UInt32(sides) {
                    let a = base, b = base + 1 + s, c = base + 2 + s
                    let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pc = g.vertices[Int(c)].position
                    if simd_dot(simd_cross(pb - pa, pc - pa), n) >= 0 { g.indices += [a, b, c] } else { g.indices += [a, c, b] }
                }
            }
        }
        return g
    }

    /// A closed loop tube (piping round a cushion, a hoop).
    package static func loop(_ path: [SIMD3<Float>], radius: Float, bend: Float, sides: Int = 6) -> MeshGeometry {
        guard path.count >= 3 else { return MeshGeometry() }
        // Round every corner including the closing one by wrapping the path.
        let wrapped = [path[path.count - 1]] + path + [path[0], path[1]]
        var r = rounded(wrapped, bend: bend)
        // Trim the half-segments that came from the wrap so the loop closes on itself.
        r.removeFirst()
        r.removeLast()
        if let f = r.first { r.append(f) }
        return tube(r, radius: radius, sides: sides, caps: false)
    }

    /// Piping along the seam of a rounded box: a loop round its four sides at height `y`.
    package static func piping(_ lo: SIMD3<Float>, _ hi: SIMD3<Float>, y: Float, radius: Float, cornerRadius: Float) -> MeshGeometry {
        let e: Float = radius * 0.4
        let pts = [SIMD3(lo.x - e, y, lo.z - e), SIMD3(hi.x + e, y, lo.z - e), SIMD3(hi.x + e, y, hi.z + e), SIMD3(lo.x - e, y, hi.z + e)]
        return loop(pts, radius: radius, bend: cornerRadius)
    }

    /// A round leg tapering from `r0` at `a` to `r1` at `b`, with a small glide at the foot.
    package static func leg(from a: SIMD3<Float>, to b: SIMD3<Float>, r0: Float, r1: Float, sides: Int = 12) -> MeshGeometry {
        let h = simd_distance(a, b)
        var g = Shapes.lathe([SIMD2(0, 0), SIMD2(r0 * 0.8, 0), SIMD2(r0, 0.006), SIMD2(r1, h), SIMD2(0, h)], segments: sides)
        // Lathe builds along +Y from the origin: aim it from a to b.
        let dir = simd_normalize(b - a)
        let q = simd_quatf(from: SIMD3(0, 1, 0), to: dir)
        g = g.transformed(by: simd_float4x4(translation: a, rotation: q))
        return g
    }
}
