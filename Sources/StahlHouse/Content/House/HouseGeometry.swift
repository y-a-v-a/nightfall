import DemoKit
import Foundation
import Nightfall
import simd

/// Small geometry helpers local to the house.
enum HG {
    /// Axis-aligned box from corner values (world-planar uvs in metres).
    static func box(_ x0: Float, _ y0: Float, _ z0: Float, _ x1: Float, _ y1: Float, _ z1: Float) -> MeshGeometry {
        Shapes.box(SIMD3(min(x0, x1), min(y0, y1), min(z0, z1)), SIMD3(max(x0, x1), max(y0, y1), max(z0, z1)))
    }

    /// Chamfered box from corner values (uvs per face in metres).
    static func cbox(_ x0: Float, _ y0: Float, _ z0: Float, _ x1: Float, _ y1: Float, _ z1: Float, chamfer: Float) -> MeshGeometry {
        let lo = SIMD3(min(x0, x1), min(y0, y1), min(z0, z1)), hi = SIMD3(max(x0, x1), max(y0, y1), max(z0, z1))
        return Shapes.withWorldUVs(Shapes.chamferedBox(size: hi - lo, chamfer: chamfer, center: (lo + hi) * 0.5))
    }

    /// A quad from four corners, wound counter-clockwise as seen from `normal`.
    /// uvs: planar in metres along the first edge and its perpendicular.
    static func quad(_ p: [SIMD3<Float>], normal: SIMD3<Float>, uvScale: Float = 1, uvOrigin: SIMD3<Float> = .zero) -> MeshGeometry {
        var pts = p
        let n = simd_normalize(normal)
        if simd_dot(simd_cross(pts[1] - pts[0], pts[2] - pts[0]), n) < 0 { pts.reverse() }
        let t = simd_normalize(pts[1] - pts[0])
        let b = simd_cross(n, t)
        var g = MeshGeometry()
        for q in pts {
            let d = q - uvOrigin
            g.vertices.append(Vertex(position: q, normal: n, tangent: SIMD4(t, 1),
                                     uv0: SIMD2(simd_dot(d, t), simd_dot(d, b)) * uvScale))
        }
        g.indices = [0, 1, 2, 0, 2, 3]
        return g
    }

    /// Horizontal rectangle at height y facing up (or down), uvs = world xz × scale.
    static func flat(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float, y: Float, up: Bool = true, uvScale: Float = 1) -> MeshGeometry {
        let n = SIMD3<Float>(0, up ? 1 : -1, 0)
        let pts = [SIMD3(x0, y, z0), SIMD3(x1, y, z0), SIMD3(x1, y, z1), SIMD3(x0, y, z1)]
        var g = quad(pts, normal: n)
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            g.vertices[i].uv0 = SIMD2(p.x, p.z) * uvScale
            g.vertices[i].tangent = SIMD4(1, 0, 0, up ? -1 : 1)
        }
        return g
    }

    /// A ribbed steel sheet (the 5-inch T-steel roof deck, or the same profile on
    /// end as wall cladding). `origin` is on the pan plane at the start of the sheet;
    /// `across` runs over the ribs, `along` runs with them; the ribs hang towards
    /// `out` (the visible side) by `depth`. One-sided, facing `out`.
    static func ribbedSheet(origin: SIMD3<Float>, across: SIMD3<Float>, along: SIMD3<Float>, out: SIMD3<Float>,
                            width: Float, length: Float, depth: Float,
                            pitch: Float = HouseLayout.ribPitch, bottom: Float = HouseLayout.ribBottom) -> MeshGeometry {
        // Profile in (s across, h towards `out`), across increasing.
        let topW: Float = 0.11
        let slope = (topW - bottom) * 0.5
        var prof: [SIMD2<Float>] = []
        let n = max(1, Int((width / pitch).rounded()))
        let p = width / Float(n)
        let pan = p - topW
        for i in 0..<n {
            let a = Float(i) * p
            prof.append(SIMD2(a, 0))
            prof.append(SIMD2(a + pan * 0.5, 0))
            prof.append(SIMD2(a + pan * 0.5 + slope, depth))
            prof.append(SIMD2(a + pan * 0.5 + slope + bottom, depth))
            prof.append(SIMD2(a + pan * 0.5 + topW, 0))
        }
        prof.append(SIMD2(width, 0))
        var g = MeshGeometry()
        var perim: Float = 0
        for i in 0..<(prof.count - 1) {
            let a = prof[i], b = prof[i + 1]
            let d = b - a
            let len = simd_length(d)
            guard len > 1e-6 else { continue }
            // 2D normal (towards `out` = +h) for across-increasing profiles: (−dh, ds) rotated so pans face +h.
            let n2 = SIMD2<Float>(-d.y, d.x) / len
            let normal = simd_normalize(across * n2.x + out * n2.y)
            let p0 = origin + across * a.x + out * a.y
            let p1 = origin + across * b.x + out * b.y
            let corners = [p0, p1, p1 + along * length, p0 + along * length]
            var q = quad(corners, normal: normal)
            for k in q.vertices.indices {
                let c = q.vertices[k].position - origin
                let s = perim + (k == 1 || k == 2 ? len : 0)
                q.vertices[k].uv0 = SIMD2(simd_dot(c, along), s)
            }
            g.append(q)
            perim += len
        }
        return g
    }

    /// Wide-flange member (column or beam) between two points.
    static func wideFlange(from a: SIMD3<Float>, to b: SIMD3<Float>, up: SIMD3<Float>,
                           depth: Float, width: Float, flange: Float, web: Float) -> MeshGeometry {
        Shapes.extrude(profile: Shapes.wideFlange(depth: depth, width: width, flange: flange, web: web), from: a, to: b, up: up)
    }

    /// Rounded cushion: a chamfered box with a second, softer chamfer pass faked by a slightly
    /// inset top (reads as a soft upholstered edge under the lamp light).
    static func cushion(_ x0: Float, _ y0: Float, _ z0: Float, _ x1: Float, _ y1: Float, _ z1: Float) -> MeshGeometry {
        let h = abs(y1 - y0)
        return cbox(x0, y0, z0, x1, y1, z1, chamfer: min(0.045, h * 0.4))
    }

    /// Applies a vertex colour.
    static func tint(_ g: MeshGeometry, _ c: SIMD3<Float>) -> MeshGeometry {
        var o = g
        o.setColor(SIMD4(c, 1))
        return o
    }

    /// Rotates geometry about +Y by `yaw` around the point `pivot` (xz).
    static func rotated(_ g: MeshGeometry, yaw: Float, pivot: SIMD3<Float>) -> MeshGeometry {
        let m = simd_float4x4(translation: pivot) * simd_float4x4(rotationAbout: SIMD3(0, 1, 0), angle: yaw) * simd_float4x4(translation: -pivot)
        return g.transformed(by: m)
    }
}
