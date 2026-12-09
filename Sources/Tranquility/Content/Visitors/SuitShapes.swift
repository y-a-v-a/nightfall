import DemoKit
import Foundation
import Nightfall
import simd

/// Geometry for soft suit parts: limbs swept along a bent spine with a radius
/// that varies along and around it (bellows at the joints, creases, sag), hard
/// rings, sphere patches and free-form deformation of `Soft` shapes.
enum SuitShapes {
    /// One cross-section of a sweep.
    struct Ring {
        var centre: SIMD3<Float>
        /// Along the spine, and the two axes of the section: `u` is the hinge
        /// direction, `v` = t × u points to the inside of an arm's bend (front of a knee).
        var t: SIMD3<Float>
        var u: SIMD3<Float>
        var v: SIMD3<Float>
        /// Arc length from the start (m).
        var s: Float
    }

    /// Samples a polyline with rounded corners at a fixed arc-length `step`, with
    /// section frames built round `hinge` (perpendicular to every bend in the path).
    static func spine(_ points: [SIMD3<Float>], hinge: SIMD3<Float>, bend: Float, step: Float) -> [Ring] {
        let smooth = Soft.rounded(points, bend: bend, steps: 12)
        var cum: [Float] = [0]
        for i in 1..<smooth.count { cum.append(cum[i - 1] + simd_distance(smooth[i], smooth[i - 1])) }
        let total = cum.last ?? 0
        let n = max(2, Int((total / step).rounded(.up)) + 1)
        var pts: [SIMD3<Float>] = []
        var k = 0
        for i in 0..<n {
            let s = total * Float(i) / Float(n - 1)
            while k < smooth.count - 2 && cum[k + 1] < s { k += 1 }
            let seg = max(cum[k + 1] - cum[k], 1e-6)
            let f = min(max((s - cum[k]) / seg, 0), 1)
            pts.append(smooth[k] + (smooth[k + 1] - smooth[k]) * f)
        }
        var rings: [Ring] = []
        for i in 0..<n {
            let a = pts[max(0, i - 1)], b = pts[min(n - 1, i + 1)]
            let t = simd_normalize(b - a)
            var u = hinge - t * simd_dot(hinge, t)
            if simd_length_squared(u) < 1e-8 { u = Shapes.basis(t).0 }
            u = simd_normalize(u)
            rings.append(Ring(centre: pts[i], t: t, u: u, v: simd_cross(t, u), s: total * Float(i) / Float(n - 1)))
        }
        return rings
    }

    /// A tube through `rings`. `radius(s, a)` gives the radius at arc length s and
    /// angle a (radians from `u` towards `v`). Normals come from the surface itself,
    /// so folds and creases shade. Open ends (they are buried in other parts) unless `caps`.
    static func sweep(_ rings: [Ring], sides: Int, caps: Bool = false, radius: (Float, Float) -> Float) -> MeshGeometry {
        var g = MeshGeometry()
        let row = sides + 1
        var grid: [SIMD3<Float>] = []
        grid.reserveCapacity(rings.count * row)
        var meanR: Float = 0
        for r in rings {
            for k in 0...sides {
                let a = Float(k % sides) / Float(sides) * 2 * .pi
                let rad = radius(r.s, a)
                meanR += rad
                grid.append(r.centre + (r.u * cos(a) + r.v * sin(a)) * rad)
            }
        }
        meanR /= Float(max(grid.count, 1))
        let n = rings.count
        for i in 0..<n {
            for k in 0...sides {
                let p = grid[i * row + k]
                let ka = (k + sides - 1) % sides, kb = (k + 1) % sides
                let du = grid[i * row + kb] - grid[i * row + ka]
                let ds = grid[min(n - 1, i + 1) * row + k] - grid[max(0, i - 1) * row + k]
                var nrm = simd_cross(ds, du)
                // Fall back to the radial direction where the surface degenerates.
                let radial = p - rings[i].centre
                if simd_length_squared(nrm) < 1e-14 { nrm = radial }
                nrm = simd_normalize(nrm)
                if simd_dot(nrm, radial) < 0 { nrm = -nrm }
                let a = Float(k) / Float(sides) * 2 * .pi
                g.vertices.append(Vertex(position: p, normal: nrm, tangent: SIMD4(rings[i].t, 1),
                                         uv0: SIMD2(a * meanR, rings[i].s)))
            }
        }
        for i in 0..<UInt32(n - 1) {
            for k in 0..<UInt32(sides) {
                let a = i * UInt32(row) + k, b = a + 1, c = a + UInt32(row) + 1, d = a + UInt32(row)
                // Outward: (ds × du) points out, so go round a → d → c → b.
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pd = g.vertices[Int(d)].position
                let face = simd_cross(pd - pa, pb - pa)
                if simd_dot(face, g.vertices[Int(a)].normal) >= 0 { g.indices += [a, d, c, a, c, b] } else { g.indices += [a, b, c, a, c, d] }
            }
        }
        if caps {
            for (i, sign) in [(0, Float(-1)), (n - 1, Float(1))] {
                let nn = rings[i].t * sign
                let base = UInt32(g.vertices.count)
                g.vertices.append(Vertex(position: rings[i].centre, normal: nn, tangent: SIMD4(rings[i].u, 1), uv0: .zero))
                for k in 0...sides {
                    let p = grid[i * row + k]
                    let d = p - rings[i].centre
                    g.vertices.append(Vertex(position: p, normal: nn, tangent: SIMD4(rings[i].u, 1),
                                             uv0: SIMD2(simd_dot(d, rings[i].u), simd_dot(d, rings[i].v))))
                }
                for k in 0..<UInt32(sides) {
                    let a = base, b = base + 1 + k, c = base + 2 + k
                    let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pc = g.vertices[Int(c)].position
                    if simd_dot(simd_cross(pb - pa, pc - pa), nn) >= 0 { g.indices += [a, b, c] } else { g.indices += [a, c, b] }
                }
            }
        }
        return g
    }

    /// A stitched seam: a thin cord lying on a sweep's surface along angle `angle`, between arc lengths `from` and `to`.
    static func seam(_ rings: [Ring], angle a: Float, from: Float, to: Float, radius: (Float, Float) -> Float,
                     cord: Float = 0.0025) -> MeshGeometry {
        var pts: [SIMD3<Float>] = []
        for (i, r) in rings.enumerated() where r.s >= from && r.s <= to && (i % 2 == 0) {
            pts.append(r.centre + (r.u * cos(a) + r.v * sin(a)) * (radius(r.s, a) + cord * 0.6))
        }
        guard pts.count >= 2 else { return MeshGeometry() }
        return painted(Soft.tube(pts, radius: cord, sides: 5, caps: false)) { _ in SIMD3(repeating: 0.82) }
    }

    /// A stitched seam round a sweep at arc length `at`.
    static func seamRing(_ rings: [Ring], at s: Float, radius: (Float, Float) -> Float, cord: Float = 0.0025) -> MeshGeometry {
        guard let r = rings.min(by: { abs($0.s - s) < abs($1.s - s) }) else { return MeshGeometry() }
        var pts: [SIMD3<Float>] = []
        for k in 0..<36 {
            let a = Float(k) / 36 * 2 * .pi
            pts.append(r.centre + (r.u * cos(a) + r.v * sin(a)) * (radius(r.s, a) + cord * 0.6))
        }
        pts.append(pts[0])
        return painted(Soft.tube(pts, radius: cord, sides: 5, caps: false)) { _ in SIMD3(repeating: 0.82) }
    }

    /// A straight sweep from `a` to `b` with a radius profile (s in metres from a).
    static func tube(from a: SIMD3<Float>, to b: SIMD3<Float>, sides: Int, step: Float = 0.01, caps: Bool = true,
                     radius: (Float, Float) -> Float) -> MeshGeometry {
        let t = simd_normalize(b - a)
        let rings = spine([a, b], hinge: Shapes.basis(t).0, bend: 0, step: step)
        return sweep(rings, sides: sides, caps: caps, radius: radius)
    }

    /// A torus: a ring of tube radius `tube` round `axis` at `radius`, with
    /// `scale` stretching it into an ellipse (along the two in-plane axes).
    static func ring(centre: SIMD3<Float>, axis: SIMD3<Float>, radius: Float, tube: Float, segments: Int = 32,
                     sides: Int = 8, scale: SIMD2<Float> = SIMD2(1, 1), reference: SIMD3<Float>? = nil,
                     section: SIMD2<Float> = SIMD2(1, 1)) -> MeshGeometry {
        let n = simd_normalize(axis)
        var e1: SIMD3<Float>
        if let r = reference, simd_length_squared(r - n * simd_dot(r, n)) > 1e-8 {
            e1 = simd_normalize(r - n * simd_dot(r, n))
        } else {
            e1 = Shapes.basis(n).0
        }
        let e2 = simd_cross(n, e1)
        var g = MeshGeometry()
        for i in 0...segments {
            let th = Float(i) / Float(segments) * 2 * .pi
            let c = centre + (e1 * cos(th) * scale.x + e2 * sin(th) * scale.y) * radius
            // Outward in-plane direction of the (possibly elliptical) loop.
            let tangent = simd_normalize(-e1 * sin(th) * scale.x + e2 * cos(th) * scale.y)
            let out = simd_normalize(simd_cross(tangent, n))
            for k in 0...sides {
                let ph = Float(k) / Float(sides) * 2 * .pi
                let d = out * cos(ph) * section.x + n * sin(ph) * section.y
                let nn = simd_normalize(out * cos(ph) / section.x + n * sin(ph) / section.y)
                g.vertices.append(Vertex(position: c + d * tube, normal: nn, tangent: SIMD4(tangent, 1),
                                         uv0: SIMD2(th * radius, ph * tube)))
            }
        }
        let row = UInt32(sides + 1)
        for i in 0..<UInt32(segments) {
            for k in 0..<UInt32(sides) {
                let a = i * row + k, b = a + 1, c = a + row + 1, d = a + row
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pd = g.vertices[Int(d)].position
                if simd_dot(simd_cross(pd - pa, pb - pa), g.vertices[Int(a)].normal) >= 0 {
                    g.indices += [a, d, c, a, c, b]
                } else {
                    g.indices += [a, b, c, a, c, d]
                }
            }
        }
        return g
    }

    /// Part of a sphere: the grid of (azimuth, elevation) cells whose centre passes
    /// `keep` (degrees; azimuth from +Z towards +X, elevation from the XZ plane).
    static func spherePatch(centre: SIMD3<Float>, radius: Float, azimuthStep: Float = 2, elevationStep: Float = 2,
                            elevation: ClosedRange<Float>, keep: (Float, Float) -> Bool) -> MeshGeometry {
        var g = MeshGeometry()
        let na = Int(360 / azimuthStep)
        let ne = max(1, Int(((elevation.upperBound - elevation.lowerBound) / elevationStep).rounded()))
        func dir(_ az: Float, _ el: Float) -> SIMD3<Float> {
            let a = az * .pi / 180, e = el * .pi / 180
            return SIMD3(cos(e) * sin(a), sin(e), cos(e) * cos(a))
        }
        var index: [Int: UInt32] = [:]
        func vertex(_ i: Int, _ j: Int) -> UInt32 {
            let key = j * (na + 1) + i
            if let v = index[key] { return v }
            let az = Float(i) / Float(na) * 360 - 180
            let el = elevation.lowerBound + (elevation.upperBound - elevation.lowerBound) * Float(j) / Float(ne)
            let d = dir(az, el)
            let tan = simd_normalize(SIMD3<Float>(cos(az * .pi / 180), 0, -sin(az * .pi / 180)))
            g.vertices.append(Vertex(position: centre + d * radius, normal: d, tangent: SIMD4(tan, 1),
                                     uv0: SIMD2(az * .pi / 180 * radius, el * .pi / 180 * radius)))
            let v = UInt32(g.vertices.count - 1)
            index[key] = v
            return v
        }
        for j in 0..<ne {
            for i in 0..<na {
                let az = (Float(i) + 0.5) / Float(na) * 360 - 180
                let el = elevation.lowerBound + (elevation.upperBound - elevation.lowerBound) * (Float(j) + 0.5) / Float(ne)
                guard keep(az, el) else { continue }
                let a = vertex(i, j), b = vertex(i + 1, j), c = vertex(i + 1, j + 1), d = vertex(i, j + 1)
                // Outward winding: (b - a) × (d - a) points out when azimuth grows towards +X... check against the normal.
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pd = g.vertices[Int(d)].position
                if simd_dot(simd_cross(pb - pa, pd - pa), g.vertices[Int(a)].normal) >= 0 {
                    g.indices += [a, b, c, a, c, d]
                } else {
                    g.indices += [a, d, c, a, c, b]
                }
            }
        }
        return g
    }

    /// Moves every vertex through `f` and turns the normals with the map's
    /// Jacobian (inverse transpose, by central differences), so analytic normals
    /// stay smooth across the seams of the source shape.
    static func deformed(_ g: MeshGeometry, _ f: (SIMD3<Float>) -> SIMD3<Float>) -> MeshGeometry {
        var out = g
        let e: Float = 1e-3
        for i in out.vertices.indices {
            let p = out.vertices[i].position
            let jx = (f(p + SIMD3(e, 0, 0)) - f(p - SIMD3(e, 0, 0))) / (2 * e)
            let jy = (f(p + SIMD3(0, e, 0)) - f(p - SIMD3(0, e, 0))) / (2 * e)
            let jz = (f(p + SIMD3(0, 0, e)) - f(p - SIMD3(0, 0, e))) / (2 * e)
            let j = simd_float3x3(jx, jy, jz)
            out.vertices[i].position = f(p)
            out.vertices[i].normal = simd_normalize(j.inverse.transpose * out.vertices[i].normal)
            let t = simd_normalize(j * out.vertices[i].tangent.xyz)
            out.vertices[i].tangent = SIMD4(t, out.vertices[i].tangent.w)
        }
        return out
    }

    /// Sets each vertex colour from its position (linear RGB).
    static func painted(_ g: MeshGeometry, _ color: (SIMD3<Float>) -> SIMD3<Float>) -> MeshGeometry {
        var out = g
        for i in out.vertices.indices {
            out.vertices[i].color = ColorMath.packRGBA8(SIMD4(color(out.vertices[i].position), 1))
        }
        return out
    }

    // MARK: Profiles

    /// Piecewise-smooth interpolation through (x, value) keys sorted by x.
    static func profile(_ keys: [(Float, Float)], _ x: Float) -> Float {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if x <= first.0 { return first.1 }
        if x >= last.0 { return last.1 }
        for i in 1..<keys.count where x <= keys[i].0 {
            let (x0, y0) = keys[i - 1], (x1, y1) = keys[i]
            let t = (x - x0) / max(x1 - x0, 1e-6)
            return y0 + (y1 - y0) * t * t * (3 - 2 * t)
        }
        return last.1
    }

    static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Bellows (convolute) folds centred on arc length `centre`: `count` ridges of
    /// `pitch`, rounded crests and tight grooves, deeper on the inside of the bend
    /// (angle `inside`, radians) by `bendGain`.
    static func bellows(s: Float, a: Float, centre: Float, count: Int, pitch: Float, depth: Float,
                        inside: Float, bendGain: Float) -> Float {
        let half = Float(count) * pitch * 0.5
        let x = s - centre
        guard abs(x) < half + pitch else { return 0 }
        let window = 1 - smoothstep(half - pitch * 0.5, half + pitch * 0.75, abs(x))
        let side = 1 + bendGain * cos(a - inside)
        // Crest profile: |sin| to a power below 1 gives broad crests and sharp creases.
        let crest = pow(abs(sin(.pi * (x / pitch + 0.5))), 0.6)
        return depth * window * max(0.15, side) * (crest - 0.6)
    }
}
