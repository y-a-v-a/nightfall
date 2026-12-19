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
    /// Quilted white beta-cloth thermal blanket (the MESA's): a thick cloth, soft folds.
    case beta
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
        case .silver: return m.silver
        case .darkSilver: return m.rim
        case .black: return m.black
        case .tape: return m.cloth
        case .mylar: return m.mylar
        case .beta: return m.beta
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
        case .beta: return SIMD3(repeating: rng.range(0.9, 1.0))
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
    /// (0.07 with lumps of 8 mm: in shade the 10-30 cm tilts they left read as blotches beside
    /// the normal map's long wrinkles.)
    static let filmRelief: Float = 0.045
    static let filmCreaseWidth: Float = 0.1
    /// How much of a style's low lumps a film sheet keeps.
    static let filmLumps: Float = 0.4
    /// How far each film panel's wrinkles turn from running up and down it (radians, either way).
    static let filmTwist: Float = 0.3
    /// How much each film panel's crinkle is finer or coarser than the map's (e^±this: 0.67-1.5×).
    /// (At one scale on every panel the stage read as one repeated texture.)
    static let filmScaleJitter: Float = 0.4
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
        } else if c == .beta {
            // Thick quilted cloth: soft folds at a quarter of the style's crease relief, its
            // texture square to the sheet (0.5 m a repeat: `LanderTextures.betaMaps`).
            s.slope = (style.slope.lowerBound * 0.25)...(style.slope.upperBound * 0.25)
            s.facetTint = min(style.facetTint, 0.03)
            s.uvScale = 2
            s.uvTwist = 0
        } else {
            s.slope = (style.slope.lowerBound * filmRelief)...(style.slope.upperBound * filmRelief)
            let w = min(style.width.upperBound, filmCreaseWidth)
            s.width = min(style.width.lowerBound, w)...w
            s.facetTint = min(style.facetTint, filmVertexTint)
            s.lumps = style.lumps * filmLumps
            s.uvScale = 1 / LanderTextures.foilRepeat
            s.uvTwist = max(style.uvTwist, filmTwist)
            s.uvScaleJitter = filmScaleJitter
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
        // Black film round a tube is thin and crinkled (`LanderMaterials.blackWrap`), not blanket;
        // gold and silver film round one is pulled taut in long wrinkles (`goldWrap`, `silverWrap`).
        switch c {
        case .black: add(g, m.blackWrap)
        case .gold: add(g, m.goldWrap)
        case .silver: add(g, m.silverWrap)
        default: add(g, material(c))
        }
    }

    /// A band of tape round a wrapped tube of `radius` from `a` to `b`: smooth, standing `lift`
    /// proud of the tube with its edges pressed down onto the wrap over the last 5 mm, so it reads as
    /// a clean ring of tape that covers the joint under it. (A crinkled open sleeve 9 mm proud
    /// showed its edges and the wrap's creases poking through it: tape peeling off in a spiral.)
    mutating func band(_ c: Cover, from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, lift: Float = 0.007) {
        let length = simd_distance(a, b)
        let edge: Float = 0.005
        let (base, size) = Blanket.tube(from: a, to: b, radius: { v in
            let k = CrinkleField.smooth(min(v, length - v) / edge)
            return radius + 0.0025 + (lift - 0.0025) * k
        })
        var s = Blanket.Style.taut
        s.slope = 0.0001...0.0002
        s.density = 1
        s.billow = 0
        s.lumps = 0.0004
        s.borderLift = 0
        // Round (28 facets about the strut) but coarse along it: the lift is at the two edges.
        s.cell = 0.015
        s.cellU = size.x / 28
        sheet(c, size: size, style: s, pinned: [.v0, .v1], wrapU: true, base: base)
    }

    /// A blanket bundle: black blanket wrapped loosely round whatever sits under it (the RCS
    /// plume and landing-gear deployment fittings and the tank bulges at the stage's corners, a
    /// strut's collar) and taped, about `radii` across about `centre`, its long axis `axis`.
    /// Irregular and angular-soft (`BlanketBundle`): a rounded box pressed flat on a few sides, a few
    /// fold lines across it, a loose tape belt round its girth and a strip over it. (Radial pleats
    /// round an ellipsoid read as gourds and pumpkins.)
    /// `cell`: the mesh's spacing (m); finer where a bundle stands against the sky close to a
    /// camera (the outriggers' under the earthrise), where 1.6 cm showed as a faceted outline.
    mutating func bundle(_ c: Cover, centre: SIMD3<Float>, radii r: SIMD3<Float>, axis: SIMD3<Float> = SIMD3(0, 1, 0),
                         cell: Float = 0.016) {
        // Seeded from the place, not the kit's stream: the rest of the stage keeps its sheets.
        let seed = UInt64(truncatingIfNeeded: Int(abs(centre.x * 1009 + centre.y * 7919 + centre.z * 104_729)))
        let b = BlanketBundle(centre: centre, radii: r, axis: axis, seed: seed)
        // The shape is all in the surface: the sheet adds no creases, billow or pinning of its own.
        var s = Blanket.Style.black
        s.density = 0.01
        s.slope = 0.001...0.002
        s.billow = 0
        s.lumps = 0
        s.borderLift = 0
        s.pin = 0.001
        s.standoff = 0
        s.hem = 0
        s.cell = cell
        s.facetTint = 0.02
        let fs = Self.filmStyle(c, s)
        let t = tint(c)
        var g = Blanket.sheet(size: b.size, style: fs, rng: &rng, pinned: [], wrapU: true, tint: t, base: b.surface(out: 0))
        // Black blanket in the stitched quilt (`LanderTextures.quiltMaps`), a whole number of its tiles
        // round the girth so the stitching meets at the seam: a tailored cover, not a bin bag.
        if c == .black {
            let tile = 2 * LanderTextures.quiltLattice.pitch, rows = 2 * LanderTextures.quiltLattice.step
            let ku = max(1, (b.size.x / tile).rounded()) / b.size.x / fs.uvScale, kv = 1 / rows / fs.uvScale
            for i in g.vertices.indices { g.vertices[i].uv0 *= SIMD2(ku, kv) }
        }
        let (clean, dusty) = Self.settleDust(g, bias: c == .black ? 0.025 : 0)
        add(clean, c == .black ? m.quilt : material(c))
        if !dusty.indices.isEmpty { add(dusty, m.dusty) }
        // The tapes: a belt round the girth and a strip over the top, lying on the blanket. (On
        // their own draws: the stage's later sheets keep theirs.)
        let saved = rng
        defer { rng = saved }
        var ts = Blanket.Style.taut
        ts.density = 0.01
        ts.slope = 0.001...0.002
        ts.billow = 0.002
        ts.lumps = 0.0015
        ts.cell = max(cell, 0.008)
        let belt = b.size.y * b.belt
        let beltBase = b.surface(out: 0.003)
        sheet(.tape, size: SIMD2(b.size.x, b.tapeWidth), style: ts, pinned: [], wrapU: true,
              base: { u, t in beltBase(u, belt - b.tapeWidth / 2 + t) }, tint: SIMD3(repeating: rng.range(0.03, 0.04)))
        let strip = b.size.x * b.strip
        sheet(.tape, size: SIMD2(b.tapeWidth, b.size.y * 0.84), style: ts, pinned: [],
              base: { t, v in beltBase(strip - b.tapeWidth / 2 + t, b.size.y * 0.08 + v) }, tint: SIMD3(repeating: rng.range(0.03, 0.04)))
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
