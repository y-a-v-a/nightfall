import DemoKit
import Nightfall
import simd

/// Surfaces swept round the rotunda: ramp floors, parapets, walls.
enum Sweep {
    /// Evenly spaced stations from `a` to `b`, both included, at most `step` apart.
    static func stations(from a: Float, to b: Float, step: Float = 2 * .pi / 180) -> [Float] {
        let n = max(1, Int(((b - a) / step).rounded(.up)))
        return (0...n).map { a + (b - a) * Float($0) / Float(n) }
    }

    /// A strip between two edges: `edge(t)` gives the points a and b at station t.
    /// Shaded smooth along the sweep and flat across it. The front faces the
    /// side `facing` points to (asked at the strip's middle). uvs are metres
    /// along and across, or with `planarUV` world (x, z) times that scale, for floors.
    static func strip(_ ts: [Float], facing: (SIMD3<Float>) -> SIMD3<Float>, planarUV: Float? = nil,
                      _ edge: (Float) -> (SIMD3<Float>, SIMD3<Float>)) -> MeshGeometry {
        guard ts.count >= 2 else { return MeshGeometry() }
        var g = MeshGeometry()
        var along: Float = 0
        var previousMid = SIMD3<Float>.zero
        let eps = (ts[1] - ts[0]) * 0.25
        for (i, t) in ts.enumerated() {
            let (a, b) = edge(t)
            let (a0, b0) = edge(t - eps), (a1, b1) = edge(t + eps)
            let across = b - a
            var na = simd_cross(a1 - a0, across), nb = simd_cross(b1 - b0, across)
            if simd_length_squared(na) < 1e-12 { na = nb }
            if simd_length_squared(nb) < 1e-12 { nb = na }
            na = simd_normalize(na); nb = simd_normalize(nb)
            let mid = (a + b) * 0.5
            if i > 0 { along += simd_length(mid - previousMid) }
            previousMid = mid
            let width = simd_length(across)
            let ta = simd_normalize((a1 - a0) + (b1 - b0))
            let uva: SIMD2<Float>, uvb: SIMD2<Float>, tangent: SIMD4<Float>
            if let s = planarUV {
                uva = SIMD2(a.x, a.z) * s; uvb = SIMD2(b.x, b.z) * s; tangent = SIMD4(1, 0, 0, 1)
            } else {
                uva = SIMD2(along, 0); uvb = SIMD2(along, width); tangent = SIMD4(ta, 1)
            }
            g.vertices.append(Vertex(position: a, normal: na, tangent: tangent, uv0: uva))
            g.vertices.append(Vertex(position: b, normal: nb, tangent: tangent, uv0: uvb))
        }
        let m = ts.count / 2
        let probe = (g.vertices[2 * m].position + g.vertices[2 * m + 1].position) * 0.5
        let flip = simd_dot(g.vertices[2 * m + 1].normal, facing(probe)) < 0
        if flip {
            for i in g.vertices.indices { g.vertices[i].normal = -g.vertices[i].normal }
        }
        for i in 0..<(ts.count - 1) {
            let a0 = UInt32(2 * i), b0 = a0 + 1, a1 = a0 + 2, b1 = a0 + 3
            g.indices += flip ? [a0, b1, a1, a0, b0, b1] : [a0, a1, b1, a0, b1, b0]
        }
        return g
    }

    /// A box lying along the radius at `theta`: from `r0` to `r1`, `thickness` wide, from `y0` to `y1`.
    /// `offset` moves it sideways along the tangent.
    static func radialBox(theta: Float, r0: Float, r1: Float, y0: Float, y1: Float, thickness: Float, offset: Float = 0) -> MeshGeometry {
        let e = Rotunda.radial(theta)
        let side = simd_cross(e, SIMD3(0, 1, 0))
        let centre = e * ((r0 + r1) * 0.5) + SIMD3(0, (y0 + y1) * 0.5, 0) + Rotunda.tangent(theta) * offset
        let m = simd_float4x4(columns: (SIMD4(e, 0), SIMD4(0, 1, 0, 0), SIMD4(side, 0), SIMD4(centre, 1)))
        return Shapes.withWorldUVs(MeshBuilder.box(size: SIMD3(r1 - r0, y1 - y0, thickness)).transformed(by: m))
    }
}
