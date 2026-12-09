import DemoKit
import Foundation
import Nightfall
import simd

/// A field of creases, the shape of hand-crinkled foil. Each fold is a straight
/// crease: a tent (ridge or valley) whose sides are planes, faded out towards
/// the fold's ends. Summed, overlapping folds make the polyhedral facets of
/// crumpled Kapton and Mylar. Coordinates are 2D (metres on a sheet, or
/// texture units); either axis can wrap.
struct CrinkleField {
    struct Fold {
        var c: SIMD2<Float>
        var n: SIMD2<Float>      // across the crease
        var t: SIMD2<Float>      // along the crease
        var amp: Float           // height at the crease (+ ridge, − valley)
        var width: Float         // distance to where the tent's side reaches zero
        var halfLength: Float
    }

    private(set) var folds: [Fold] = []
    private var cell: Float
    private var grid: [SIMD2<Int32>: [Int32]] = [:]
    private let period: SIMD2<Float>?

    /// Folds scattered over `size` (from the origin) at `density` per m²; widths and lengths in
    /// metres; `slope` = crease height / width (facet tilt). `period` wraps both axes (textures).
    /// `sizeSkew` > 0 draws each fold's width and length together, log-uniformly over their
    /// ranges with the unit variate raised to `sizeSkew` (> 1: mostly small folds, a few big
    /// ones), so the facets between creases come in a wide range of sizes; 0 draws them
    /// uniformly and independently.
    init(size: SIMD2<Float>, density: Float, width: ClosedRange<Float>, length: ClosedRange<Float>,
         slope: ClosedRange<Float>, rng: inout ContentRNG, period: SIMD2<Float>? = nil, direction: SIMD2<Float>? = nil,
         directionBias: Float = 0, sizeSkew: Float = 0) {
        self.period = period
        cell = max(width.upperBound, length.upperBound) * 1.05
        let count = max(1, Int(size.x * size.y * density))
        // Margin so folds from outside reach the borders.
        let margin = period == nil ? cell : 0
        for _ in 0..<count {
            let c = SIMD2(rng.range(-margin, size.x + margin), rng.range(-margin, size.y + margin))
            var a = rng.range(0, .pi)
            if let d = direction, rng.chance(directionBias) {
                a = atan2(d.y, d.x) + .pi / 2 + rng.gauss() * 0.25
            }
            let t = SIMD2(cos(a), sin(a))
            var w = rng.range(width.lowerBound, width.upperBound)
            let s = rng.range(slope.lowerBound, slope.upperBound)
            let amp = (rng.chance(0.5) ? 1 : -1) * s
            var len = rng.range(length.lowerBound, length.upperBound)
            if sizeSkew > 0 {
                let k = pow(rng.unit(), sizeSkew)
                let jitter = rng.range(-0.15, 0.15)
                func logLerp(_ r: ClosedRange<Float>, _ x: Float) -> Float {
                    r.lowerBound * pow(r.upperBound / r.lowerBound, min(max(x, 0), 1))
                }
                w = logLerp(width, k)
                len = logLerp(length, k + jitter)
            }
            folds.append(Fold(c: c, n: SIMD2(-t.y, t.x), t: t, amp: amp * w, width: w, halfLength: len * 0.5))
        }
        for (i, f) in folds.enumerated() {
            let r = max(f.width, f.halfLength)
            var copies: [SIMD2<Float>] = [f.c]
            if let p = period {
                for dx in [-p.x, 0, p.x] { for dy in [-p.y, 0, p.y] where dx != 0 || dy != 0 { copies.append(f.c + SIMD2(dx, dy)) } }
            }
            for c in copies {
                let lo = SIMD2<Int32>(Int32(floor((c.x - r) / cell)), Int32(floor((c.y - r) / cell)))
                let hi = SIMD2<Int32>(Int32(floor((c.x + r) / cell)), Int32(floor((c.y + r) / cell)))
                guard hi.x >= lo.x, hi.y >= lo.y else { continue }
                for gx in lo.x...hi.x { for gy in lo.y...hi.y { grid[SIMD2(gx, gy), default: []].append(Int32(i)) } }
            }
        }
    }

    /// Height at `p`.
    func height(_ q: SIMD2<Float>) -> Float {
        var p = q
        if let per = period { p = SIMD2(p.x - per.x * floor(p.x / per.x), p.y - per.y * floor(p.y / per.y)) }
        let key = SIMD2<Int32>(Int32(floor(p.x / cell)), Int32(floor(p.y / cell)))
        guard let list = grid[key] else { return 0 }
        var h: Float = 0
        for i in list {
            let f = folds[Int(i)]
            var d = p - f.c
            if let per = period {
                d.x -= per.x * (d.x / per.x).rounded()
                d.y -= per.y * (d.y / per.y).rounded()
            }
            let across = abs(simd_dot(d, f.n))
            guard across < f.width else { continue }
            let along = abs(simd_dot(d, f.t)) / f.halfLength
            guard along < 1 else { continue }
            // Flat-topped window along the crease keeps the tent's sides planar over most of its length.
            let w = along < 0.55 ? 1 : 1 - Self.smooth((along - 0.55) / 0.45)
            h += f.amp * (1 - across / f.width) * w
        }
        return h
    }

    @inline(__always) static func smooth(_ x: Float) -> Float {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// Builds crinkled blanket geometry: sheets over a parametric base surface,
/// displaced along its normal by creases, billows and lifted edges, and
/// flat-shaded so every facet catches the sun on its own.
enum Blanket {
    /// How a sheet is crinkled.
    struct Style {
        var density: Float = 70
        var width: ClosedRange<Float> = 0.04...0.13
        var length: ClosedRange<Float> = 0.10...0.34
        var slope: ClosedRange<Float> = 0.18...0.42
        /// Pillow height in the middle of the sheet (m) and its low-frequency lumps.
        var billow: Float = 0.025
        var lumps: Float = 0.012
        var lumpScale: Float = 0.35
        /// How far from a border the displacement is pinned down (taped seams).
        var pin: Float = 0.05
        /// Displacement left at a pinned border.
        var borderLift: Float = 0.004
        /// Grid spacing of the mesh.
        var cell: Float = 0.025
        /// Random per-facet brightness variation (± fraction).
        var facetTint: Float = 0.10
        /// uv units per metre (texture repeat = 1 / scale metres).
        var uvScale: Float = 2

        /// Crease direction preference: creases run along this (u, v) direction with probability `creaseBias`.
        var creaseAlong: SIMD2<Float>? = nil
        var creaseBias: Float = 0
        /// Fold size distribution (see `CrinkleField.init`): 0 = uniform.
        var sizeSkew: Float = 0
        /// Shared, averaged vertex normals instead of one flat normal per facet: the thick black
        /// blanket bends in soft folds (its normal map carries the wrinkles), where flat facets
        /// showed as triangular wedges in the highlights. Per-vertex tint variation then.
        var smooth = false

        /// Hand-crinkled Kapton: facets from a few centimetres to a quarter metre between sharp
        /// creases (many small folds, a few long ones), so a panel shows broad mirror patches
        /// where one big facet catches the sun beside clusters of small glints.
        static let foil = Style(density: 56, width: 0.025...0.24, length: 0.08...0.7, slope: 0.3...0.85, billow: 0.03, lumps: 0.008,
                                cell: 0.018, facetTint: 0.05, sizeSkew: 1.7)
        /// Big glossy facets (the forward face, pad tops).
        static let glossy = Style(density: 26, width: 0.04...0.32, length: 0.12...0.9, slope: 0.3...0.75, billow: 0.04,
                                  lumps: 0.01, cell: 0.022, facetTint: 0.05, sizeSkew: 1.4)
        /// Thick black blanket: pillowed between its tapes, buckled in broad soft folds where it
        /// was pressed round the structure (the normal map carries the smaller wrinkles).
        static let black = Style(density: 22, width: 0.1...0.32, length: 0.3...0.9, slope: 0.03...0.08, billow: 0.04,
                                 lumps: 0.012, lumpScale: 0.45, cell: 0.04, facetTint: 0.03, smooth: true)
        /// Tight wraps on struts and rods: creases mostly along the tube, segments bulging.
        static let wrap = Style(density: 60, width: 0.02...0.07, length: 0.08...0.3, slope: 0.08...0.25, billow: 0.008,
                                lumps: 0.002, lumpScale: 0.2, pin: 0.03, borderLift: 0.002, cell: 0.016,
                                creaseAlong: SIMD2(0, 1), creaseBias: 0.6)
        /// Nearly flat (tape, sheet metal under thin film).
        static let taut = Style(density: 25, width: 0.04...0.12, length: 0.1...0.3, slope: 0.03...0.08, billow: 0.003,
                                lumps: 0.002, pin: 0.02, borderLift: 0.002, cell: 0.04, facetTint: 0.04)
    }

    /// A base surface: position and unit normal at (u, v) metres.
    typealias Base = (Float, Float) -> (SIMD3<Float>, SIMD3<Float>)

    /// Which borders are pinned (taped) and which hang loose and curl.
    struct Edges: OptionSet {
        let rawValue: Int
        static let u0 = Edges(rawValue: 1)
        static let u1 = Edges(rawValue: 2)
        static let v0 = Edges(rawValue: 4)
        static let v1 = Edges(rawValue: 8)
        static let all: Edges = [.u0, .u1, .v0, .v1]
    }

    /// A crinkled sheet over `base`, (u, v) ∈ [0, size.x] × [0, size.y] metres.
    /// - `pinned`: borders taped down (displacement fades to `borderLift`); others stay free.
    /// - `wrapU`: u is periodic (tubes): the crease field wraps and no seam is pinned along u.
    /// - `extra`: an additional displacement (structure under the blanket, curled flaps).
    /// - `tint`: vertex colour (linear); facets vary around it.
    static func sheet(size: SIMD2<Float>, style: Style, rng: inout ContentRNG, pinned: Edges = .all, wrapU: Bool = false,
                      tint: SIMD3<Float> = SIMD3(1, 1, 1), base: Base, extra: ((Float, Float) -> Float)? = nil,
                      tintAt: ((SIMD3<Float>) -> SIMD3<Float>)? = nil) -> MeshGeometry {
        // CrinkleField's `direction` is across the crease.
        let across = style.creaseAlong.map { SIMD2($0.y, -$0.x) }
        let field = CrinkleField(size: size, density: style.density, width: style.width, length: style.length, slope: style.slope,
                                 rng: &rng, period: wrapU ? SIMD2(size.x, 1e6) : nil, direction: across, directionBias: style.creaseBias,
                                 sizeSkew: style.sizeSkew)
        let lumpSeed = UInt32(truncatingIfNeeded: rng.next())
        let uvOffset = SIMD2(rng.range(0, 7), rng.range(0, 7))
        let nu = max(1, Int((size.x / style.cell).rounded(.up)))
        let nv = max(1, Int((size.y / style.cell).rounded(.up)))
        let du = size.x / Float(nu), dv = size.y / Float(nv)

        func displacement(_ u: Float, _ v: Float) -> Float {
            // Pinning: distance to the nearest pinned border.
            var dist: Float = .greatestFiniteMagnitude
            if pinned.contains(.u0) && !wrapU { dist = min(dist, u) }
            if pinned.contains(.u1) && !wrapU { dist = min(dist, size.x - u) }
            if pinned.contains(.v0) { dist = min(dist, v) }
            if pinned.contains(.v1) { dist = min(dist, size.y - v) }
            let k = dist == .greatestFiniteMagnitude ? 1 : CrinkleField.smooth(dist / style.pin)
            // Pillow: rises from the pinned borders.
            let pu = wrapU ? 1 : sin(.pi * min(max(u / size.x, 0), 1))
            let pv = sin(.pi * min(max(v / size.y, 0), 1))
            var pillow = style.billow * sqrt(max(0, pu * pv))
            if !pinned.contains(.v0) || !pinned.contains(.v1) { pillow = style.billow * sqrt(max(0, pu)) * (0.6 + 0.4 * pv) }
            let lump: Float
            if wrapU {
                // Periodic round the tube: sample the noise on a circle.
                let th = u / size.x * 2 * .pi, rr = size.x / (2 * .pi) / style.lumpScale
                lump = style.lumps * Noise.fbm(v / style.lumpScale + rr * cos(th), rr * sin(th), octaves: 3, seed: lumpSeed)
            } else {
                lump = style.lumps * Noise.fbm(u / style.lumpScale, v / style.lumpScale, octaves: 3, seed: lumpSeed)
            }
            let crease = field.height(SIMD2(u, v))
            var d = style.borderLift + k * (pillow + lump + crease)
            // Creases never push the sheet into what it covers.
            d = max(d, style.borderLift * 0.5)
            if let e = extra { d += e(u, v) }
            return d
        }

        // Jittered grid positions (borders stay on the borders).
        var grid = [SIMD3<Float>](repeating: .zero, count: (nu + 1) * (nv + 1))
        var uvs = [SIMD2<Float>](repeating: .zero, count: (nu + 1) * (nv + 1))
        var normals = [SIMD3<Float>](repeating: .zero, count: (nu + 1) * (nv + 1))
        for j in 0...nv {
            for i in 0...nu {
                var u = Float(i) * du, v = Float(j) * dv
                let edgeU = !wrapU && (i == 0 || i == nu), edgeV = j == 0 || j == nv
                let seamU = wrapU && (i == 0 || i == nu)
                // Hash the jitter on the (wrapped) grid index so a tube's seam columns agree.
                let ii = wrapU ? i % nu : i
                if !edgeU && !seamU { u += (Hash.unit(ii, j, 1, seed: UInt64(lumpSeed)) - 0.5) * du * 0.35 }
                if !edgeV { v += (Hash.unit(ii, j, 2, seed: UInt64(lumpSeed)) - 0.5) * dv * 0.35 }
                let (p, n) = base(u, v)
                let idx = j * (nu + 1) + i
                grid[idx] = p + n * displacement(u, v)
                uvs[idx] = (SIMD2(u, v) + uvOffset) * style.uvScale
                normals[idx] = n
            }
        }

        if style.smooth {
            return smoothMesh(grid: grid, uvs: uvs, normals: normals, nu: nu, nv: nv, wrapU: wrapU, style: style, tint: tint,
                              seed: UInt64(lumpSeed), tintAt: tintAt)
        }

        var g = MeshGeometry()
        g.vertices.reserveCapacity(nu * nv * 6)
        g.indices.reserveCapacity(nu * nv * 6)
        func emit(_ a: Int, _ b: Int, _ c: Int, _ ci: Int, _ cj: Int, _ half: Int) {
            let pa = grid[a], pb = grid[b], pc = grid[c]
            var fn = simd_cross(pb - pa, pc - pa)
            let len = simd_length(fn)
            guard len > 1e-10 else { return }
            fn /= len
            let ref = normals[a] + normals[b] + normals[c]
            var order = (a, b, c)
            if simd_dot(fn, ref) < 0 { fn = -fn; order = (a, c, b) }
            // Tangent from the uv gradient of this facet.
            let (i0, i1, i2) = order
            let e1 = grid[i1] - grid[i0], e2 = grid[i2] - grid[i0]
            let d1 = uvs[i1] - uvs[i0], d2 = uvs[i2] - uvs[i0]
            let det = d1.x * d2.y - d2.x * d1.y
            var tan = abs(det) > 1e-12 ? (e1 * d2.y - e2 * d1.y) / det : SIMD3<Float>(1, 0, 0)
            tan -= fn * simd_dot(fn, tan)
            if simd_length_squared(tan) < 1e-12 { tan = Shapes.basis(fn).0 }
            tan = simd_normalize(tan)
            let bit = abs(det) > 1e-12 ? (e2 * d1.x - e1 * d2.x) / det : simd_cross(fn, tan)
            let w: Float = simd_dot(simd_cross(fn, tan), bit) < 0 ? -1 : 1
            let k = 1 + (Hash.unit(ci, cj, half, seed: UInt64(lumpSeed) &+ 7) - 0.5) * 2 * style.facetTint
            var t = tint * k
            if let f = tintAt { t *= f((grid[i0] + grid[i1] + grid[i2]) / 3) }
            let col = ColorMath.packRGBA8(SIMD4(simd_clamp(t, SIMD3(repeating: 0), SIMD3(repeating: 1)), 1))
            let base = UInt32(g.vertices.count)
            for i in [i0, i1, i2] {
                g.vertices.append(Vertex(position: grid[i], normal: fn, tangent: SIMD4(tan, w), uv0: uvs[i], color: col))
            }
            g.indices += [base, base + 1, base + 2]
        }
        for j in 0..<nv {
            for i in 0..<nu {
                let a = j * (nu + 1) + i, b = a + 1, c = a + nu + 1, d = c + 1
                // Alternate the diagonal so the facets do not line up.
                if Hash.unit(i, j, 3, seed: UInt64(lumpSeed)) < 0.5 {
                    emit(a, b, d, i, j, 0); emit(a, d, c, i, j, 1)
                } else {
                    emit(a, b, c, i, j, 0); emit(b, d, c, i, j, 1)
                }
            }
        }
        return g
    }

    /// The grid as one indexed mesh with area-weighted vertex normals (oriented with the base
    /// surface) and tangents from the uv gradient; a tube's seam columns share their normals.
    private static func smoothMesh(grid: [SIMD3<Float>], uvs: [SIMD2<Float>], normals: [SIMD3<Float>], nu: Int, nv: Int,
                                   wrapU: Bool, style: Style, tint: SIMD3<Float>, seed: UInt64,
                                   tintAt: ((SIMD3<Float>) -> SIMD3<Float>)?) -> MeshGeometry {
        let count = grid.count
        var vn = [SIMD3<Float>](repeating: .zero, count: count)
        var vt = [SIMD3<Float>](repeating: .zero, count: count)
        var vb = [SIMD3<Float>](repeating: .zero, count: count)
        var tris: [UInt32] = []
        tris.reserveCapacity(nu * nv * 6)
        func face(_ a: Int, _ b: Int, _ c: Int) {
            let pa = grid[a], pb = grid[b], pc = grid[c]
            var fn = simd_cross(pb - pa, pc - pa)                 // area-weighted
            guard simd_length_squared(fn) > 1e-20 else { return }
            var order = (a, b, c)
            if simd_dot(fn, normals[a] + normals[b] + normals[c]) < 0 { fn = -fn; order = (a, c, b) }
            let (i0, i1, i2) = order
            let e1 = grid[i1] - grid[i0], e2 = grid[i2] - grid[i0]
            let d1 = uvs[i1] - uvs[i0], d2 = uvs[i2] - uvs[i0]
            let det = d1.x * d2.y - d2.x * d1.y
            if abs(det) > 1e-12 {
                let t = (e1 * d2.y - e2 * d1.y) / det, bt = (e2 * d1.x - e1 * d2.x) / det
                for i in [i0, i1, i2] { vt[i] += t; vb[i] += bt }
            }
            for i in [i0, i1, i2] { vn[i] += fn }
            tris += [UInt32(i0), UInt32(i1), UInt32(i2)]
        }
        for j in 0..<nv {
            for i in 0..<nu {
                let a = j * (nu + 1) + i, b = a + 1, c = a + nu + 1, d = c + 1
                if Hash.unit(i, j, 3, seed: seed) < 0.5 {
                    face(a, b, d); face(a, d, c)
                } else {
                    face(a, b, c); face(b, d, c)
                }
            }
        }
        if wrapU {
            for j in 0...nv {
                let a = j * (nu + 1), b = a + nu
                let n = vn[a] + vn[b], t = vt[a] + vt[b], bt = vb[a] + vb[b]
                vn[a] = n; vn[b] = n; vt[a] = t; vt[b] = t; vb[a] = bt; vb[b] = bt
            }
        }
        var g = MeshGeometry()
        g.vertices.reserveCapacity(count)
        for i in 0..<count {
            var n = vn[i]
            n = simd_length_squared(n) > 1e-24 ? simd_normalize(n) : normals[i]
            var t = vt[i] - n * simd_dot(n, vt[i])
            if simd_length_squared(t) < 1e-12 { t = Shapes.basis(n).0 }
            t = simd_normalize(t)
            let w: Float = simd_dot(simd_cross(n, t), vb[i]) < 0 ? -1 : 1
            let jj = i / (nu + 1), ii = wrapU ? (i % (nu + 1)) % nu : i % (nu + 1)
            let k = 1 + (Hash.unit(ii, jj, 4, seed: seed &+ 7) - 0.5) * 2 * style.facetTint
            var c = tint * k
            if let f = tintAt { c *= f(grid[i]) }
            let col = ColorMath.packRGBA8(SIMD4(simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1)), 1))
            g.vertices.append(Vertex(position: grid[i], normal: n, tangent: SIMD4(t, w), uv0: uvs[i], color: col))
        }
        g.indices = tris
        return g
    }

    // MARK: Base surfaces

    /// A planar rectangle: origin corner, unit axes along u and v; the normal is cross(u, v).
    static func plane(origin: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>) -> Base {
        let n = simd_normalize(simd_cross(u, v))
        return { a, b in (origin + u * a + v * b, n) }
    }

    /// A bilinear patch through four corners (p00 at u = v = 0, p10 at u = size.x, …),
    /// normal from the corner order. Used for the octagon faces and trapezoids.
    static func quadPatch(_ p00: SIMD3<Float>, _ p10: SIMD3<Float>, _ p01: SIMD3<Float>, _ p11: SIMD3<Float>,
                          size: SIMD2<Float>) -> Base {
        return { a, b in
            let s = a / size.x, t = b / size.y
            let p = (p00 * (1 - s) + p10 * s) * (1 - t) + (p01 * (1 - s) + p11 * s) * t
            let du = (p10 - p00) * (1 - t) + (p11 - p01) * t
            let dv = (p01 - p00) * (1 - s) + (p11 - p10) * s
            return (p, simd_normalize(simd_cross(du, dv)))
        }
    }

    /// A tube along a path segment from `a` to `b`: u = arc length round the tube (0 … 2πr),
    /// v = distance along the axis. `radius(v)` may vary along it.
    static func tube(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: @escaping (Float) -> Float) -> (Base, SIMD2<Float>) {
        let axis = b - a
        let len = simd_length(axis)
        let z = axis / max(len, 1e-6)
        var x = simd_cross(z, SIMD3(0, 1, 0))
        if simd_length_squared(x) < 1e-6 { x = simd_cross(z, SIMD3(1, 0, 0)) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        let r0 = radius(0)
        let circumference = 2 * .pi * r0
        let base: Base = { u, v in
            let th = u / circumference * 2 * .pi
            let n = x * cos(th) + y * sin(th)
            return (a + z * v + n * radius(v), n)
        }
        return (base, SIMD2(circumference, len))
    }

    /// A crinkled foil wrap round a straight tube, with the wrap pinned at both ends.
    static func wrap(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, style: Style = .wrap, tint: SIMD3<Float>,
                     rng: inout ContentRNG, bulge: Float = 0.006, pinnedEnds: Bool = true) -> MeshGeometry {
        let (base, size) = tube(from: a, to: b, radius: { _ in radius })
        var s = style
        s.billow = bulge
        // Keep at least ~10 facets round small tubes.
        s.cell = min(style.cell, size.x / 10)
        return sheet(size: size, style: s, rng: &rng, pinned: pinnedEnds ? [.v0, .v1] : [], wrapU: true, tint: tint, base: base)
    }
}
