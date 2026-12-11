import DemoKit
import Foundation
import Nightfall
import simd

/// The ground under the lander, in the build frame: the terrain model seen
/// through `Site.landerToWorld`.
struct LanderGround {
    let toWorld: simd_float4x4
    let heightAt: (Float, Float) -> Float

    init(toWorld: simd_float4x4, heightAt: @escaping (Float, Float) -> Float) {
        self.toWorld = toWorld
        self.heightAt = heightAt
    }

    func world(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let w = toWorld * SIMD4(p, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    /// Build-frame height of the ground at build-frame (x, z).
    func y(_ x: Float, _ z: Float) -> Float {
        var y: Float = 0
        for _ in 0..<4 {
            let w = world(SIMD3(x, y, z))
            y += (heightAt(w.x, w.z) - w.y) / toWorld.columns.1.y
        }
        return y
    }

    /// Build-frame point on the ground at (x, z), lifted by `lift`.
    func point(_ x: Float, _ z: Float, lift: Float = 0) -> SIMD3<Float> { SIMD3(x, y(x, z) + lift, z) }

    /// A world-space horizontal direction expressed as a horizontal build-frame direction.
    func buildDirection(world d: SIMD3<Float>) -> SIMD3<Float> {
        let m = simd_float3x3(SIMD3(toWorld.columns.0.x, toWorld.columns.0.y, toWorld.columns.0.z),
                              SIMD3(toWorld.columns.1.x, toWorld.columns.1.y, toWorld.columns.1.z),
                              SIMD3(toWorld.columns.2.x, toWorld.columns.2.y, toWorld.columns.2.z))
        var b = m.transpose * d
        b.y = 0
        return simd_normalize(b)
    }
}

/// The families of covering material.
enum Cover {
    case amber, gold, silver, black
    /// Dark grey metallic foil (nickel foil, the footpad rims).
    case darkSilver
    /// Matte grey fabric tape over the black blankets' seams (the cloth material, darkened); with
    /// a tint above 1, white beta cloth.
    case tape
    /// Aluminised Mylar thermal blanket with a satin finish (the MESA's covers).
    case mylar
}

/// Shared state while building: the geometry batches, materials, randomness and ground.
struct LanderKit {
    var batch = MeshBatch()
    let m: LanderMaterials
    var rng: ContentRNG
    let ground: LanderGround

    init(materials: LanderMaterials, rng: ContentRNG, ground: LanderGround) {
        m = materials
        self.rng = rng
        self.ground = ground
    }

    mutating func add(_ g: MeshGeometry, _ material: MaterialID) { batch.add(g, material) }

    func material(_ c: Cover) -> MaterialID {
        switch c {
        case .amber: return m.amber
        case .gold: return m.gold
        case .silver, .darkSilver: return m.silver
        case .black: return m.black
        case .tape: return m.cloth
        case .mylar: return m.mylar
        }
    }

    mutating func tint(_ c: Cover) -> SIMD3<Float> {
        switch c {
        case .amber: return LanderMaterials.Tint.amber(&rng)
        case .gold: return LanderMaterials.Tint.gold(&rng)
        case .silver: return LanderMaterials.Tint.silver(&rng)
        case .black: return LanderMaterials.Tint.black(&rng)
        case .darkSilver: return SIMD3(repeating: rng.range(0.26, 0.36))
        case .tape: return SIMD3(repeating: rng.range(0.09, 0.11))
        case .mylar: return SIMD3(repeating: rng.range(0.85, 1.0))
        }
    }

    /// A crinkled sheet over `base` in covering `c`. Returns the geometry (already added).
    @discardableResult
    mutating func sheet(_ c: Cover, size: SIMD2<Float>, style: Blanket.Style, pinned: Blanket.Edges = .all, wrapU: Bool = false,
                        base: @escaping Blanket.Base, extra: ((Float, Float) -> Float)? = nil, tint: SIMD3<Float>? = nil,
                        tintAt: ((SIMD3<Float>) -> SIMD3<Float>)? = nil) -> MeshGeometry {
        let s = Self.filmStyle(c, style)
        let t = tint ?? self.tint(c)
        let g = Blanket.sheet(size: size, style: s, rng: &rng, pinned: pinned, wrapU: wrapU, tint: t, base: base, extra: extra,
                              tintAt: tintAt)
        // Dust shows grey on the black film, and it slid off its slicker surface: less of it.
        let (clean, dusty) = Self.settleDust(g, bias: c == .black ? 0.025 : 0)
        let quilt = c == .black && Blanket.isQuilt(size: size, style: s, pinned: pinned, wrapU: wrapU)
        add(clean, quilt ? m.quilt : material(c))
        if !dusty.indices.isEmpty { add(dusty, m.dusty) }
        return g
    }

    /// How much of a style's crease relief the geometry of a metallised film keeps: the crinkle
    /// is in the foil's normal map (`LanderTextures.foilMaps`); the mesh carries the sheet's
    /// gentle buckles and billows. At full relief (crease slopes up to 0.85) the flat-shaded
    /// facets read as crumpled paper and faceted camouflage, and each threw its own glint.
    /// Broad creases are capped at `filmCreaseWidth`: in shadow a panel mirrors the black sky
    /// above and the bright ground below, so a 20 cm fold tilted a few degrees showed as a
    /// 20 cm dark or light blotch; the film's tone should break up at the crinkle's scale.
    static let filmRelief: Float = 0.07
    static let filmCreaseWidth: Float = 0.1
    /// Per-vertex brightness variation of a film sheet (± fraction): one film colour per sheet.
    static let filmVertexTint: Float = 0.015

    /// Every covering is smooth-shaded. The thick black blanket bends in soft folds (flat facets
    /// showed as wedges in its sheen); the films keep `filmRelief` of their crease relief and a
    /// near-uniform colour, so a sheet reads as one sheet of crinkled film, not as a patchwork.
    static func filmStyle(_ c: Cover, _ style: Blanket.Style) -> Blanket.Style {
        var s = style
        s.smooth = true
        if c == .black {
            if style.uvScale == Blanket.Style.foil.uvScale { s.uvScale = 1 }
        } else {
            s.slope = (style.slope.lowerBound * filmRelief)...(style.slope.upperBound * filmRelief)
            let w = min(style.width.upperBound, filmCreaseWidth)
            s.width = min(style.width.lowerBound, w)...w
            s.facetTint = min(style.facetTint, filmVertexTint)
        }
        return s
    }

    /// Splits a sheet's facets into clean film and facets coated with regolith. Dust settles on
    /// the facets that face up most squarely, so it gathers on the flats between creases: on the
    /// top deck, where the ascent engine's blast threw it. Nowhere else: on the pad tops a
    /// per-facet split of gold film and grey soil read as camouflage blotches. A slow noise lets
    /// it drift in patches. A sheet with no dust keeps its shared (smooth) vertices.
    static func settleDust(_ g: MeshGeometry, bias: Float = 0) -> (clean: MeshGeometry, dusty: MeshGeometry) {
        let deck = LanderLayout.upperDeck - 0.25
        guard g.vertices.contains(where: { $0.position.y > deck }) else { return (g, MeshGeometry()) }
        var clean = MeshGeometry(), dusty = MeshGeometry()
        clean.vertices.reserveCapacity(g.vertices.count)
        clean.indices.reserveCapacity(g.indices.count)
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let vs = (0..<3).map { g.vertices[Int(g.indices[t + $0])] }
            let n = simd_normalize(simd_cross(vs[1].position - vs[0].position, vs[2].position - vs[0].position))
            let up = simd_dot(n, vs[0].normal) < 0 ? -n.y : n.y
            var isDusty = false
            let p = (vs[0].position + vs[1].position + vs[2].position) / 3
            if up > 0.75 && p.y > deck {
                // The films' gentler relief (`filmRelief`) left most deck facets near level.
                let threshold: Float = 0.985 + bias
                let drift = 0.08 * Noise.fbm(p.x * 4, p.z * 4 + p.y * 2, octaves: 2, seed: 979)
                isDusty = up + drift > threshold
            }
            if isDusty {
                let base = UInt32(dusty.vertices.count)
                dusty.vertices += vs
                dusty.indices += [base, base + 1, base + 2]
            } else {
                let base = UInt32(clean.vertices.count)
                clean.vertices += vs
                clean.indices += [base, base + 1, base + 2]
            }
        }
        return (clean, dusty)
    }

    /// A crinkled sheet over a (possibly non-planar) four-cornered patch. The sheet bulges away from `inside`.
    mutating func skin(_ c: Cover, _ p00: SIMD3<Float>, _ p10: SIMD3<Float>, _ p01: SIMD3<Float>, _ p11: SIMD3<Float>,
                       inside: SIMD3<Float>, style: Blanket.Style, pinned: Blanket.Edges = .all,
                       extra: ((Float, Float) -> Float)? = nil, tint: SIMD3<Float>? = nil) {
        let su = max(simd_distance(p00, p10), simd_distance(p01, p11), 0.02)
        let sv = max(simd_distance(p00, p01), simd_distance(p10, p11), 0.02)
        let centre = (p00 + p10 + p01 + p11) * 0.25
        let base: Blanket.Base = { a, b in
            let s = a / su, t = b / sv
            let p = (p00 * (1 - s) + p10 * s) * (1 - t) + (p01 * (1 - s) + p11 * s) * t
            let du = (p10 - p00) * (1 - t) + (p11 - p01) * t
            let dv = (p01 - p00) * (1 - s) + (p11 - p10) * s
            var n = simd_cross(du, dv)
            if simd_length_squared(n) < 1e-10 { n = centre - inside }
            n = simd_normalize(n)
            if simd_dot(n, centre - inside) < 0 { n = -n }
            return (p, n)
        }
        sheet(c, size: SIMD2(su, sv), style: style, pinned: pinned, base: base, extra: extra, tint: tint)
    }

    /// A foil-wrapped tube from `a` to `b`.
    mutating func wrap(_ c: Cover, from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, style: Blanket.Style = .wrap,
                       bulge: Float = 0.006, tint: SIMD3<Float>? = nil) {
        let t = tint ?? self.tint(c)
        var s = Self.filmStyle(c, style)
        if c == .black {
            s.uvScale = 1
            // Thick blanket round a tube: soft bulges, not the foil's sharp creases (on the
            // semi-gloss film those glittered like a string of beads).
            s.slope = (s.slope.lowerBound * 0.4)...(s.slope.upperBound * 0.4)
            s.density *= 0.5
        }
        let g = Blanket.wrap(from: a, to: b, radius: radius, style: s, tint: t, rng: &rng, bulge: bulge)
        add(g, material(c))
    }

    /// A crumpled bag (blanket bunched over a corner or a fitting): an ellipsoid of radii `r` about `centre`.
    mutating func bag(_ c: Cover, centre: SIMD3<Float>, radii r: SIMD3<Float>, axis: SIMD3<Float> = SIMD3(0, 1, 0),
                      style: Blanket.Style = .black) {
        let z = simd_normalize(axis)
        let (x, y) = Shapes.basis(z)
        let len = 2 * r.z
        let circ = 2 * .pi * max(r.x, r.y)
        let base: Blanket.Base = { u, v in
            let th = u / circ * 2 * .pi
            let ph = v / len * .pi
            let s = sin(ph)
            let n0 = x * cos(th) * s + y * sin(th) * s + z * (-cos(ph))
            let p = centre + x * (cos(th) * s * r.x) + y * (sin(th) * s * r.y) + z * (-cos(ph) * r.z)
            // Ellipsoid normal.
            let n = simd_normalize(SIMD3(simd_dot(n0, x) / r.x, simd_dot(n0, y) / r.y, simd_dot(n0, z) / r.z))
            return (p, simd_normalize(x * n.x + y * n.y + z * n.z))
        }
        var s = style
        s.billow = 0
        s.pin = 0.02
        s.cell = min(s.cell, 0.016)
        // Seeded from the place, not the kit's stream: the rest of the stage keeps its sheets.
        let seed = UInt32(truncatingIfNeeded: Int(abs(centre.x * 1009 + centre.y * 7919 + centre.z * 104_729)))
        let pleats = Self.bagPleats(circumference: circ, length: len, depth: 0.22 * min(r.x, r.y), seed: seed)
        sheet(c, size: SIMD2(circ, len), style: s, pinned: [.v0, .v1], wrapU: true, base: base, extra: pleats)
    }

    /// The gathers of a blanket bunched over a corner: 7-11 soft pleats running from where it is
    /// tied (the poles) out over the bulge, deepest round its middle, each a little crooked and of
    /// its own depth, and a crumple over them. Without them a bag was a plain grey ball.
    /// Displacement (m) at sheet (u round, v along), outward; never into the bag.
    static func bagPleats(circumference circ: Float, length len: Float, depth: Float, seed: UInt32) -> (Float, Float) -> Float {
        var rng = ContentRNG(seed: UInt64(seed) | 1)
        let count = 7 + rng.int(5)
        let phase = rng.range(0, 2 * .pi)
        let amps = (0..<count).map { _ in rng.range(0.5, 1.0) }
        return { u, v in
            let th = u / circ * 2 * .pi
            let t = min(max(v / len, 0), 1)
            let belly = sin(.pi * t)
            // Crooked pleats: the angle wanders with the height.
            let a = th * Float(count) / (2 * .pi) + 0.35 * Noise.fbm(t * 2.5, Float(seed % 97), octaves: 2, seed: seed) + phase
            let i = Int(floor(a)), f = a - floor(a)
            let k = amps[((i % count) + count) % count]
            // A rounded ridge between two narrow valleys.
            let ridge = pow(sin(.pi * f), 0.7)
            let crumple = 0.25 * Noise.fbm(th * 2.2, t * 4, octaves: 3, seed: seed &+ 5)
            return depth * belly * max(0, k * ridge + crumple)
        }
    }

    /// Plain geometry helpers.
    mutating func tube(_ path: [SIMD3<Float>], radius: Float, _ material: MaterialID, sides: Int = 10, bend: Float = 0) {
        add(Soft.tube(path, radius: radius, bend: bend, sides: sides), material)
    }

    mutating func rod(_ a: SIMD3<Float>, _ b: SIMD3<Float>, radius: Float, _ material: MaterialID, sides: Int = 10) {
        add(Shapes.cylinder(from: a, to: b, radius: radius, segments: sides), material)
    }

    /// A box with its local axes (unit, orthogonal) and size, centred at `c`.
    mutating func box(centre c: SIMD3<Float>, axes: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>), size: SIMD3<Float>,
                      _ material: MaterialID, chamfer: Float = 0) {
        let g = chamfer > 0 ? Shapes.chamferedBox(size: size, chamfer: chamfer) : MeshBuilder.box(size: size)
        let mtx = simd_float4x4(columns: (SIMD4(axes.0, 0), SIMD4(axes.1, 0), SIMD4(axes.2, 0), SIMD4(c, 1)))
        add(g.transformed(by: mtx), material)
    }
}

/// One face of the octagon: its bottom-left corner (seen from outside), the unit
/// vector along it (left to right seen from outside), outward normal and width.
struct FaceFrame {
    let a: SIMD3<Float>
    let eu: SIMD3<Float>
    let n: SIMD3<Float>
    let width: Float

    init(_ k: Int) {
        // Seen from outside, corner k + 1 is on the left (the corners run clockwise seen from outside).
        let c0 = LanderLayout.octagon[(k + 1) % 8], c1 = LanderLayout.octagon[k]
        a = SIMD3(c0.x, 0, c0.y)
        let b = SIMD3(c1.x, 0, c1.y)
        width = simd_distance(a, b)
        eu = (b - a) / width
        n = LanderLayout.faceNormal(k)
    }

    /// Point at `u` along the face, height `y`, `out` metres in front of it.
    func point(_ u: Float, _ y: Float, out: Float = 0) -> SIMD3<Float> { a + eu * u + SIMD3(0, y, 0) + n * out }

    /// A base surface over u ∈ u0…, y ∈ y0… (sheet coordinates in metres from that corner).
    func base(u0: Float, y0: Float, out: Float = 0) -> Blanket.Base {
        let a = self.a, eu = self.eu, n = self.n
        return { s, t in (a + eu * (u0 + s) + SIMD3(0, y0 + t, 0) + n * out, n) }
    }
}
