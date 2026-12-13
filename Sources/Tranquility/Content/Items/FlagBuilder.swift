import DemoKit
import Foundation
import Nightfall
import simd

/// The flag, fallen, and the solar wind staff, still standing (reference 5.1, 5.3, 7).
///
/// The flag's state today, the most defensible reading of the reference:
///   - Aldrin "looked up long enough to see the flag fall over" at lift-off, and LROC
///     images show no flag shadow (the Apollo 12, 16 and 17 flags do cast one), so it lies
///     on the ground. A standing stub of the lower section would need the telescoping
///     joint to have parted; nothing says so, so the whole staff lies as one piece.
///   - It stood 2.35 m long with ~18 cm in loose soil. The blast pushed it away from the
///     lander, so it pivoted on its point and levered it out: the staff lies with its steel
///     point at the lip of its hole and its top 2.35 m to the north-west (bearing 310°).
///     The red ring painted 18 in from the bottom, buried in 1969, is now in the open.
///   - The crossbar was hinged at the staff top. As the staff fell, the bar (which pointed
///     ESE, back towards the lander) swung up and flopped over to one side; it lies on the
///     soil at right angles to the staff, on its south-west side, still only partly extended
///     (1.18 m). The cloth lies between bar and staff, its top hem still on the bar.
///   - The nylon is bleached pale after 57 years of unfiltered UV (expert opinion, nobody has
///     looked): the dyes faded a long way but evenly, the stripes and the starred canton still
///     plain (`ItemTextures.flagAlbedo`). Its hems held: whatever fraying there is, is finer than
///     anything a picture of the site resolves. The 1.52 m cloth gathered on the short bar keeps
///     its ripples near the hem; the bottom fly corner folded back on landing.
enum FlagBuilder {
    typealias M = ItemMaterials

    static func build(into cluster: inout ItemCluster, _ m: ItemMaterials, terrain: LunarTerrain, rng: ContentRNG) {
        var r = rng
        cluster.add("flag", flag(m, terrain: terrain, rng: &r))
        cluster.add("swc", solarWindStaff(m, terrain: terrain))
    }

    // MARK: Flag

    static func flag(_ m: ItemMaterials, terrain: LunarTerrain, rng: inout ContentRNG) -> MeshBatch {
        var b = MeshBatch()
        let P = ItemLayout.bearingVector(ItemLayout.flagFallBearing)
        let C = ItemLayout.bearingVector(ItemLayout.flagCrossbarBearing)
        let L = ItemLayout.flagStaffLength
        let bottom2 = ItemLayout.flagBase + P * 0.04
        let top2 = bottom2 + P * L
        let staffR: Float = 0.0127
        let (bottom, top) = IG.restRod(bottom2, top2, radius: staffR, sink: 0.004, terrain)
        let axis = simd_normalize(top - bottom)
        func at(_ s: Float) -> SIMD3<Float> { bottom + axis * s }

        // Staff: hardened steel point, lower tube with the red ring, joint collar, upper tube,
        // the crossbar hinge fitting.
        b.add(Shapes.lathe([SIMD2(0, 0), SIMD2(0.004, 0.012), SIMD2(0.0105, 0.1), SIMD2(0, 0.1)], segments: 12)
              .transformed(by: IG.translation(bottom) * simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: axis))), m.brightMetal)
        b.add(Shapes.cylinder(from: at(0.1), to: at(0.447), radius: staffR, segments: 14, capped: false), m.goldAnodised)
        b.add(IG.tint(Shapes.cylinder(from: at(0.447), to: at(0.467), radius: staffR + 0.0004, segments: 14, capped: false),
                      SIMD3(0.36, 0.11, 0.08)), m.paint)   // the red ring, sun-faded
        b.add(Shapes.cylinder(from: at(0.467), to: at(1.20), radius: staffR, segments: 14, capped: false), m.goldAnodised)
        b.add(Shapes.cylinder(from: at(1.19), to: at(1.24), radius: staffR + 0.0022, segments: 14), m.aluminium)
        b.add(Shapes.cylinder(from: at(1.24), to: at(L - 0.035), radius: staffR - 0.0015, segments: 14, capped: false), m.goldAnodised)
        // Hinge fitting at the top: a block with the crossbar's pivot.
        let hingeC = at(L - 0.02)
        b.add(Shapes.chamferedBox(size: SIMD3(0.045, 0.03, 0.034), chamfer: 0.004)
              .transformed(by: IG.translation(hingeC + SIMD3(0, 0.003, 0)) * IG.basis(heading: ItemLayout.flagFallBearing)), m.aluminium)

        // Crossbar on the soil, south-west of the top, two telescoping tubes and an end cap.
        let barStart2 = SIMD2(hingeC.x, hingeC.z) + C * 0.02
        let barEnd2 = barStart2 + C * ItemLayout.flagCrossbarLength
        let barR: Float = 0.0095
        let (bs, be) = IG.restRod(barStart2, barEnd2, radius: barR, sink: 0.003, terrain)
        let bAxis = simd_normalize(be - bs)
        let barLen = simd_distance(bs, be)
        b.add(Shapes.cylinder(from: bs, to: bs + bAxis * (barLen * 0.62), radius: barR, segments: 12, capped: false), m.goldAnodised)
        b.add(Shapes.cylinder(from: bs + bAxis * (barLen * 0.6), to: bs + bAxis * (barLen * 0.63), radius: barR + 0.0015, segments: 12), m.aluminium)
        b.add(Shapes.cylinder(from: bs + bAxis * (barLen * 0.62), to: be, radius: barR - 0.0018, segments: 12), m.goldAnodised)
        // The pivot link joining bar and staff.
        b.add(Shapes.cylinder(from: hingeC + SIMD3(0, 0.004, 0), to: bs + SIMD3(0, 0.002, 0), radius: 0.006, segments: 8), m.aluminium)

        // Cloth.
        let bar = Bar(start: bs, end: be, radius: barR, joint: 0.62, step: 0.0018)
        let c = cloth(top2: SIMD2(hingeC.x, hingeC.z), P: P, C: C, bar: bar, terrain: terrain, rng: &rng)
        b.add(c.cloth, m.flagCloth)
        if !c.soil.indices.isEmpty { b.add(c.soil, m.dust) }
        return b
    }

    /// One fold of the cloth as it lies, in the cloth's own metres (s along the fly, t down the
    /// hoist): a ridge where the nylon doubled over (or, `amp` < 0, a crease pressed in), along a
    /// gently bent line through `centre` in direction `dir`, `half` long either side of it (a hem fold
    /// starts at `centre` and runs `2 × half` from it, dying away), `width` across its crest. One
    /// flank is steeper than the other (`lean`): the fold has fallen over to that side.
    struct Fold {
        var centre: SIMD2<Float>
        var dir: SIMD2<Float>
        var half: Float
        var width: Float
        var amp: Float
        var bend: Float
        var lean: Float
        var fromStart: Bool
        var phase: Float

        /// Height (m) the fold adds at cloth point p.
        func height(_ p: SIMD2<Float>) -> Float {
            let q = p - centre
            var a = simd_dot(q, dir)
            if fromStart { a -= half }
            guard abs(a) < half else { return 0 }
            let b = (q.y * dir.x - q.x * dir.y) - bend * a * a
            guard abs(b) < 4 * width else { return 0 }
            let x = a / half
            // Along: a hem fold is strongest at the hem and dies out; the others taper at both ends.
            var env = fromStart ? pow(1 - (x + 1) / 2, 0.8) * min(1, (x + 1) * 12) : (1 - x * x) * (1 - x * x)
            // The crest rises and falls along its length (a fold is never one even tube).
            env *= 0.62 + 0.38 * sin(phase + a * 23) * sin(phase * 1.7 + a * 9.5)
            let bb = b / width * (b > 0 ? 1 - lean : 1 + lean)
            return amp * env * Self.profile(bb)
        }

        /// The fold's cross-section at `x` widths from its crest, 1 there: thin nylon bent over
        /// on itself, so a narrow crest (a few millimetres round) on flanks that flatten out into
        /// broad, soft valleys. (A Gaussian, round on top and steep at the sides, drew every fold
        /// as a low blob.)
        static func profile(_ x: Float) -> Float {
            let r: Float = 0.06
            return exp(-1.7 * (sqrt(x * x + r * r) - r))
        }
    }

    /// The folds of the lying cloth (`Fold`), for cloth `W` × `H` m: the gathered hem's ripples, each
    /// its own length, slant and height, some forking; long drape folds slanting across the cloth
    /// where it slid as it fell, a few of them fallen over to one side; pinches, where a handful of
    /// short creases run out from one point; and a scatter of small crumples of every direction. Every
    /// fold is narrow and sharp-crested (`Fold.profile`): thin nylon, not a padded sheet. Seeded.
    static func folds(W: Float, H: Float, rng: inout ContentRNG) -> [Fold] {
        var out: [Fold] = []
        func unit(_ a: Float) -> SIMD2<Float> { SIMD2(cos(a), sin(a)) }
        // Hem folds: the 1.52 m hem was held on 1.18 m of bar, so the slack stands up in ripples from it,
        // irregularly spaced, leaning down-cloth at their own angles (cloth angle .pi / 2 runs straight down).
        var s = rng.range(0.04, 0.1)
        while s < W - 0.06 {
            let a = .pi / 2 + rng.range(-0.5, 0.5)
            let f = Fold(centre: SIMD2(s, rng.range(0.0, 0.03)), dir: unit(a), half: rng.range(0.2, 0.45),
                         width: rng.range(0.011, 0.02), amp: rng.range(0.01, 0.018), bend: rng.range(-0.8, 0.8),
                         lean: rng.range(-0.55, 0.55), fromStart: true, phase: rng.range(0, 6.28))
            out.append(f)
            // Some fork: a second, shorter ridge splitting off a few centimetres down.
            if rng.chance(0.35) {
                var g = f
                g.centre += f.dir * rng.range(0.04, 0.1)
                g.dir = unit(a + rng.range(0.25, 0.5) * (rng.chance(0.5) ? 1 : -1))
                g.half = f.half * rng.range(0.4, 0.7)
                g.amp = f.amp * rng.range(0.4, 0.7)
                g.width = f.width * 0.8
                g.phase = rng.range(0, 6.28)
                out.append(g)
            }
            s += rng.range(0.07, 0.2)
        }
        // Long drape folds: narrow ridges slanting across the stripes, gently bowed; the last two have
        // fallen over to one side (one flank long and low, the other a steep step).
        for k in 0..<6 {
            let a = (rng.chance(0.5) ? 1 : -1) * rng.range(0.35, 1.0) + (k % 2 == 1 ? .pi / 2 : 0)
            let over = k >= 4
            out.append(Fold(centre: SIMD2(rng.range(0.25, W - 0.25), rng.range(0.22, H - 0.18)), dir: unit(a),
                            half: rng.range(0.3, 0.55), width: rng.range(0.013, 0.022) * (over ? 1.4 : 1),
                            amp: rng.range(0.009, 0.015), bend: rng.range(-0.5, 0.5),
                            lean: over ? (rng.chance(0.5) ? 1 : -1) * rng.range(0.7, 0.82) : rng.range(-0.4, 0.4),
                            fromStart: false, phase: rng.range(0, 6.28)))
        }
        // Pinches: three to five short creases running out from one point, where the cloth was caught.
        for _ in 0..<3 {
            let c = SIMD2(rng.range(0.2, W - 0.2), rng.range(0.15, H - 0.12))
            let a0 = rng.range(0, 2 * .pi)
            let n = 3 + rng.int(3)
            for k in 0..<n {
                let a = a0 + Float(k) * 2 * .pi / Float(n) + rng.range(-0.35, 0.35)
                out.append(Fold(centre: c, dir: unit(a), half: rng.range(0.03, 0.06), width: rng.range(0.004, 0.007),
                                amp: rng.range(0.003, 0.006), bend: rng.range(-3, 3), lean: rng.range(-0.5, 0.5),
                                fromStart: true, phase: rng.range(0, 6.28)))
            }
        }
        // Crumples: short sharp creases where the cloth caught as it settled, mostly ridges.
        for _ in 0..<46 {
            out.append(Fold(centre: SIMD2(rng.range(0.03, W - 0.03), rng.range(0.06, H - 0.03)), dir: unit(rng.range(0, .pi)),
                            half: rng.range(0.025, 0.11), width: rng.range(0.004, 0.008),
                            amp: rng.range(0.002, 0.005) * (rng.chance(0.8) ? 1 : -0.6), bend: rng.range(-4, 4),
                            lean: rng.range(-0.6, 0.6), fromStart: false, phase: rng.range(0, 6.28)))
        }
        return out
    }

    /// The cloth lying on the soil: cloth coordinates s (hoist → fly, 1.52 m) and t (top hem →
    /// bottom, 0.91 m), mapped onto the ground between the crossbar (along C) and the upper
    /// staff (back along −P), with irregular folds of every scale (`folds`), slow drapes, and the
    /// bottom fly corner folded back over itself, lying on the cloth under it.
    static func cloth(top2: SIMD2<Float>, P: SIMD2<Float>, C: SIMD2<Float>, bar: Bar, terrain: LunarTerrain,
                      rng: inout ContentRNG) -> Cloth {
        let W: Float = 1.52, H: Float = 0.91
        // ~6 mm cells: the narrow folds' crests (`Fold.profile`) need three or four cells across.
        let ns = clothColumns, nt = clothRows
        let seed = UInt32(truncatingIfNeeded: rng.next())
        // Fold line for the fly-bottom corner, in cloth coordinates: at 45° to the hem, so the stripes
        // on the turned-back flap (its back, the design mirrored) run square across those under it,
        // as a folded corner of a striped cloth does. (At 38° they lay at 76°, and with no visible turn
        // of the cloth at the crease the flap read as a texture-mapping error.) The crease is bowed a
        // little and wanders: a soft cloth folded on soft ground, not a plank's edge.
        let f0 = SIMD2<Float>(W - 0.38, H), f1 = SIMD2<Float>(W, H - 0.38)
        let fd = simd_normalize(f1 - f0)
        let fn = SIMD2<Float>(fd.y, -fd.x)
        let cornerSide: Float = simd_dot(SIMD2(W, H) - f0, fn) > 0 ? 1 : -1
        let foldLength = simd_distance(f0, f1)
        let allFolds = folds(W: W, H: H, rng: &rng)
        // The flap's own few creases, and its sag onto the cloth: in the flap's cloth coordinates.
        var flapFolds: [Fold] = []
        for _ in 0..<7 {
            let c = SIMD2(W, H) - SIMD2(rng.range(0.03, 0.2), rng.range(0.03, 0.2))
            flapFolds.append(Fold(centre: c, dir: SIMD2(cos(rng.range(0, .pi)), sin(rng.range(0, .pi))), half: rng.range(0.04, 0.12),
                                  width: rng.range(0.006, 0.014), amp: rng.range(0.0015, 0.004), bend: rng.range(-3, 3),
                                  lean: rng.range(-0.5, 0.5), fromStart: false, phase: rng.range(0, 6.28)))
        }

        /// Signed distance of a cloth point from the crease, positive on the corner's side.
        func creaseSide(_ p: SIMD2<Float>) -> Float {
            let a = min(max(simd_dot(p - f0, fd) / foldLength, 0), 1)
            let bow = 0.016 * 4 * a * (1 - a) + 0.005 * Noise.perlin(a * 5, 0.3, seed: seed &+ 21)
            return simd_dot(p - f0, fn) * cornerSide - bow
        }
        /// The unfolded cloth's relief above its rest (m), before it sinks into the soil.
        func relief(_ s: Float, _ t: Float) -> Float {
            let p = SIMD2(s, t)
            var r: Float = 0
            for f in allFolds { r += f.height(p) }
            // Slow drapes over the uneven soil and a little unevenness everywhere.
            r += 0.003 * max(0, Noise.perlin(s * 4, t * 4, seed: seed &+ 3) + 0.2)
            // The cloth lies on the soil: a pressed-in crease cannot go below it (a soft floor). (The top
            // hem's sleeve round the bar is shaped in world space, `wrapBar`.)
            return 0.5 * (r + sqrt(r * r + 0.0015 * 0.0015))
        }

        var g = MeshGeometry()
        // Vertices of the folded-back flap: their triangles are mirror images, wound the other way.
        var flap: [Bool] = []
        // Per vertex, for the colours once the cloth lies on the ground: the design's colour, the soil
        // drifted over the hems, the signed distance from the crease, the distance from the nearest free
        // edge (fly or bottom hem), the relief of the folds (for the dust in their valleys), how far a
        // flap vertex stands above the cloth it lies on, and the dust film's patches.
        var designs: [SIMD3<Float>] = [], drifts: [Float] = [], sides: [Float] = [], edges: [Float] = []
        var reliefs: [Float] = [], flapLift: [Float] = [], patches: [Float] = []
        // The top hem starts on the far side of the bar: the sleeve goes over it (`wrapBar`).
        let sleeve = bar.radius + 0.003
        for j in 0...nt {
            for i in 0...ns {
                var s = Float(i) / Float(ns) * W
                var t = Float(j) / Float(nt) * H
                var lifted: Float = 0
                // Corner folded back: mirror across the fold line.
                var side = creaseSide(SIMD2(s, t))
                // Vertices within a grid step of the crease sit on it, so the folded edge is a
                // smooth line instead of a saw-tooth of the grid's cells.
                let snap = 1.05 * max(W / Float(ns), H / Float(nt))
                if abs(side) < snap {
                    let q = SIMD2(s, t) - fn * cornerSide * side
                    s = q.x; t = q.y
                    side = 0
                }
                // Where the cloth's own hems are, before the flap is turned back.
                let flyD = W - s, bottomD = H - t
                let edge = min(flyD, bottomD)
                // Position along the free edges (fly hem from the top, then the bottom hem from the
                // fly corner back to the hoist), for the drift and the curl to vary along them.
                let alongEdge = flyD < bottomD ? t : H + (W - s)
                // The cloth under the crease rises into the turn of the fold, so the folded edge is a
                // soft rounded lip with its own highlight and shadow, not a printed line or a bevel; it
                // swells and sinks a little along its length.
                let lip = 1 + 0.35 * Noise.perlin(alongEdge * 7 + 2, 0.5, seed: seed &+ 24)
                let turn: Float = 0.0036 * lip * exp(-pow(side / 0.02, 2))
                lifted = turn
                flap.append(side > 0)
                // The texture follows the cloth point, the snapped one on the crease included (with
                // the grid's uv there the stripes jogged a cell sideways all along the fold).
                let uv = SIMD2(s / W, t / H)
                // The hems: the edge turned under and stitched, a double thickness (a fraction of a
                // millimetre proud) over the last 1.5 cm of the fly and 1 cm of the bottom.
                let hem = Hem.lift * max(1 - ItemWeather.smooth(Hem.fly - 0.002, Hem.fly, flyD),
                                         1 - ItemWeather.smooth(Hem.bottom - 0.002, Hem.bottom, bottomD))
                // Soil drifted over the hems: along a stretch of the edge here and there (a low noise along
                // it), a band up to `Dust.driftWidth` wide; elsewhere the hem lies clean on the soil.
                let reach = Dust.driftWidth * ItemWeather.smooth(0.05, 0.45, Noise.perlin(alongEdge * 2.6 + 7, 1.5, seed: seed &+ 31)
                                                                   + 0.3 * Noise.perlin(alongEdge * 6.5, 3.5, seed: seed &+ 32))
                let drift = side > 0 || reach < 0.004 ? 0 : 1 - ItemWeather.smooth(0.2 * reach, 1.2 * reach, edge)
                // Where no soil holds it the free edge has curled up off the ground in places, a few
                // millimetres, so it stands clear and casts a thin shadow (lying flat everywhere the cloth
                // read as a decal printed on the soil).
                let curlN = Noise.perlin(alongEdge * 3.1 + 1.3, 4.5, seed: seed &+ 33)
                let curl = side > 0 ? 0 : Hem.curl * ItemWeather.smooth(0.1, 0.55, curlN) * (1 - ItemWeather.smooth(0.002, 0.02, reach))
                    * pow(1 - ItemWeather.smooth(0.0, Hem.curlWidth, edge), 2)
                var own: Float = 0
                if side > 0 {
                    // The flap's own creases, and its free edges (the fly and bottom hems) curling up a
                    // little, as a hem does.
                    for f in flapFolds { own += f.height(SIMD2(s, t)) }
                    let free = min(W - s, H - t)
                    own += 0.0035 * (1 - ItemWeather.smooth(0, 0.035, free)) * (0.5 + 0.5 * Noise.perlin(s * 20, t * 20, seed: seed &+ 22))
                    let q = SIMD2(s, t) - fn * cornerSide * (2 * side)
                    s = q.x; t = q.y
                    // It lies on the cloth it covers, a double thickness above it, following its folds.
                    lifted = turn + 0.0022 + own
                }
                let tn = t / H
                // Gathering: the hem is held 1.18/1.52 of the cloth's width; lower down it spreads.
                let k = 0.776 + (0.95 - 0.776) * pow(tn, 0.7)
                // The slow drapes wander the cloth over the ground, less so at the top hem, which is on the bar.
                let held = ItemWeather.smooth(0.0, 0.12, t)
                var along = s * k
                var down = t * 0.985 - sleeve + held * 0.008 * Noise.perlin(s * 3, t * 3, seed: seed)
                along += 0.03 * Noise.perlin(s * 1.3 + 3, t * 1.3, seed: seed &+ 1)
                down += held * 0.02 * Noise.perlin(s * 1.1, t * 1.1 + 5, seed: seed &+ 2)
                let r0 = relief(s, t)
                var h = r0 + hem + curl
                // The hoist edge sits just clear of the staff.
                let hoistGap: Float = 0.016
                let p2 = top2 + C * (along + hoistGap) - P * down
                h += lifted
                // The low folds have settled into the loose soil over the years: in the deepest valleys the
                // cloth lies a few millimetres lower (never under the ground: where the soil covers the
                // hems it is drawn as soil, below); the crests, the flap and the cloth it covers stay clear.
                let low = 1 - ItemWeather.smooth(0.002, 0.009, h)
                let mirror = SIMD2(s, t) - fn * cornerSide * (2 * side)
                let covered = side <= 0 && mirror.x <= W && mirror.y <= H
                let clearOfFlap = side >= 0 || covered ? 0 : ItemWeather.smooth(0.03, 0.08, abs(side))
                let lumpy = max(0, Noise.perlin(s * 5 + 2, t * 5, seed: seed &+ 11) + 0.3)
                h -= Settle.sunk * low * Settle.valley * clearOfFlap * (0.4 + 0.6 * lumpy)
                let d = ItemTextures.flagDesign(x: uv.x * W, y: uv.y * H, texel: 0.01)
                designs.append(simd_mix(simd_mix(ItemTextures.flagWhite, ItemTextures.flagRed, SIMD3(repeating: d.red)),
                                        ItemTextures.flagBlue, SIMD3(repeating: d.blue)))
                // The dust film's patches: broad and soft-edged (no fine noise in them, which drew the dust
                // as ragged smears).
                patches.append(ItemWeather.smooth(-0.35, 0.5, Noise.perlin(s * 4.5 + 4, t * 4.5 - 1, seed: seed &+ 12)
                                                    + 0.4 * Noise.perlin(s * 10, t * 10 + 3, seed: seed &+ 13)))
                drifts.append(drift)
                sides.append(side)
                edges.append(side > 0 ? 1 : edge)
                reliefs.append(side > 0 ? 0.01 : r0)
                flapLift.append(side > 0 ? lifted : 0)
                g.vertices.append(Vertex(position: SIMD3(p2.x, h, p2.y), normal: SIMD3(0, 1, 0), uv0: uv))
            }
        }
        let row = UInt32(ns + 1)
        for j in 0..<UInt32(nt) {
            for i in 0..<UInt32(ns) {
                let a = j * row + i, bb = a + 1, c = a + row, d = c + 1
                // The flap's cells (any corner mirrored; the others lie on the crease) are turned
                // back so every face points up: with them wound downwards the vertices on the
                // crease averaged up and down faces to a normal near zero and shaded black, a comb
                // of dark teeth along the folded edge.
                if flap[Int(a)] || flap[Int(bb)] || flap[Int(c)] || flap[Int(d)] {
                    g.indices += [a, d, c, a, bb, d]
                } else {
                    g.indices += [a, c, d, a, d, bb]
                }
            }
        }
        // Dust, in the albedo: fine soil settled in the valleys beside the folds (the cloth low, a crest
        // within a couple of centimetres), along the free edges the cloth lies on, a thin film in broad
        // patches, and on the folded-back flap's crease and raised edges.
        var dusts = [Float](repeating: 0, count: g.vertices.count)
        for j in 0...nt {
            for i in 0...ns {
                let k = j * (ns + 1) + i
                var crest = reliefs[k]
                for dj in -3...3 where j + dj >= 0 && j + dj <= nt {
                    for di in -3...3 where i + di >= 0 && i + di <= ns {
                        crest = max(crest, reliefs[(j + dj) * (ns + 1) + i + di])
                    }
                }
                let valley = ItemWeather.smooth(0.002, 0.009, crest - reliefs[k]) * (1 - ItemWeather.smooth(0.002, 0.01, reliefs[k]))
                let patchy = patches[k]
                var dust = Dust.valley * valley * (0.55 + 0.45 * patchy)
                dust = max(dust, Dust.edge * (1 - ItemWeather.smooth(0.0, Dust.edgeWidth, edges[k])) * (0.6 + 0.4 * patchy))
                if sides[k] == 0 { dust = max(dust, Dust.edge * 0.5) }
                if sides[k] > 0 { dust = max(dust, Dust.flap * (0.5 + 0.5 * ItemWeather.smooth(0.08, 0.25, sides[k]))) }
                dusts[k] = min(1, dust + Dust.film * patchy)
            }
        }
        // Drape on the terrain (heights above are relative to the soil). The ground mesh is drawn
        // from heights smoothed over ~5 cm and interpolated linearly between its 2.5 cm vertices,
        // so over a print or a clod hollow it stands above the exact surface: the cloth rests on
        // the higher of the two. Then the cloth's own stiffness: it bridges hollows narrower than
        // a few centimetres (a dilation of the support by a parabola of radius `bend`).
        let support = drapeSupport(g.vertices.map { SIMD2($0.position.x, $0.position.z) }, columns: ns + 1, rows: nt + 1,
                                   terrain: terrain)
        // Where the soil has drifted over the hems the cloth is under it: those vertices come down to the
        // drawn ground (the higher of the exact surface and the mesh's smoothed one), so the soil over
        // the hem is the ground's own surface, carried on over the cloth's edge, and not a pit in it.
        var ground = [Float](repeating: 0, count: g.vertices.count)
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            ground[i] = max(terrain.height(x: p.x, z: p.z), terrain.height(x: p.x, z: p.z, footprint: 0.05))
            let y = p.y + support[i] + 0.004
            g.vertices[i].position.y = y + (ground[i] + 0.0008 - y) * ItemWeather.smooth(0.55, 0.92, drifts[i])
        }
        wrapBar(&g, bar, clothSide: -P)
        // The cloth's thickness at its edges: round every edge of the grid a thin turned-down skirt (to
        // the ground, or for the flap to the cloth under it), so a hem is a stitched double edge with a
        // rounded highlight, standing on the soil, and not a sheet's knife edge.
        let boundary = clothBoundary(columns: ns + 1, rows: nt + 1)
        let skirtFrom = g.vertices.count
        var skirtOf: [Int] = []
        for (a, inner) in boundary {
            var v = g.vertices[a]
            let out2 = simd_normalize(SIMD2(v.position.x - g.vertices[inner].position.x, v.position.z - g.vertices[inner].position.z)
                                      + SIMD2(1e-7, 0))
            // Down to the ground where the edge lies on it; where it has curled up, only the cloth's own
            // doubled thickness, with the shadowed gap under it (a wall to the ground drew a pink band).
            let gap = v.position.y - ground[a]
            let lift = ItemWeather.smooth(0.004, 0.009, gap)
            let bottom = flap[a] ? v.position.y - max(0.0016, flapLift[a] - 0.0006)
                : v.position.y - ((gap + 0.0015) * (1 - lift) + Hem.thickness * lift)
            v.position = SIMD3(v.position.x + out2.x * Hem.round, bottom, v.position.z + out2.y * Hem.round)
            g.vertices.append(v)
            skirtOf.append(a)
            ground.append(ground[a]); drifts.append(drifts[a]); sides.append(sides[a]); dusts.append(min(1, dusts[a] + 0.3))
            designs.append(designs[a])
        }
        for k in boundary.indices {
            let k1 = (k + 1) % boundary.count
            // Under the soil drifted over a hem there is no edge to see.
            guard drifts[boundary[k].0] < 0.3 || drifts[boundary[k1].0] < 0.3 else { continue }
            let a = UInt32(boundary[k].0), b = UInt32(boundary[k1].0)
            let a2 = UInt32(skirtFrom + k), b2 = UInt32(skirtFrom + k1)
            let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pa2 = g.vertices[Int(a2)].position
            let out = pa2 - pa + SIMD3(0, (pa.y - pa2.y), 0)    // the plan direction outwards
            if simd_dot(simd_cross(pb - pa, pa2 - pa), out) >= 0 { g.indices += [a, b, a2, b, b2, a2] } else { g.indices += [a, a2, b, b, a2, b2] }
        }
        IG.recomputeNormals(&g, weld: 1e-6)
        // Unfolded parts face up; make the winding agree with the normals per triangle.
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let i0 = Int(g.indices[t]), i1 = Int(g.indices[t + 1]), i2 = Int(g.indices[t + 2])
            let fnrm = simd_cross(g.vertices[i1].position - g.vertices[i0].position, g.vertices[i2].position - g.vertices[i0].position)
            let vn = g.vertices[i0].normal + g.vertices[i1].normal + g.vertices[i2].normal
            if simd_dot(fnrm, vn) < 0 { g.indices.swapAt(t + 1, t + 2) }
        }
        // Colours, now the cloth lies where it lies. Vertex colour multiplies the cloth's texture, channel
        // by channel: it takes the design's colour at a point most of the way to the dust's grey (a red
        // stripe greys, it does not just darken), so the dust reads as soil on white, red and blue, not
        // as a shadow; the fine dust is a light grey, lighter than the soil (`Dust.albedo`). Where the
        // cloth goes down under the soil drifted over a hem the colour reaches the soil's own tone before
        // the ground closes over the cloth, so there is no line where pale cloth meets the soil.
        var soilCover = [Float](repeating: 0, count: g.vertices.count)
        for i in g.vertices.indices {
            let drift = sides[i] > 0 ? drifts[i] * 0.5 : drifts[i]
            soilCover[i] = drift
            // The colour is the soil's well before the cloth goes down to the ground (by half the band),
            // so wherever the ground closes over it, it is soil-coloured there.
            let tone = ItemWeather.smooth(0, 0.5, drift)
            let design = designs[i]
            // (The cloth's Lambert shading under the low sun is about twice the regolith's at the same
            // albedo, so the soil tone on the cloth is the deposit's albedo scaled by `soilMatch`.)
            let target = simd_mix(SIMD3(repeating: Dust.albedo), ItemWeather.dustAlbedo * Dust.soilMatch, SIMD3(repeating: tone))
            let soil = simd_min(SIMD3(repeating: 1), target / simd_max(design, SIMD3(repeating: 0.05)))
            var mul = simd_mix(SIMD3(repeating: 1), soil, SIMD3(repeating: max(dusts[i] * Dust.strength, tone)))
            // The flap shows the cloth's back: the print came through, greyer than the face.
            if sides[i] > 0 {
                let grey = SIMD3(repeating: simd_dot(design, SIMD3(0.2126, 0.7152, 0.0722)) * 1.1)
                mul *= simd_mix(SIMD3(repeating: 1), simd_min(SIMD3(repeating: 1), grey / simd_max(design, SIMD3(repeating: 0.05))),
                                SIMD3(repeating: Dust.flapGrey))
            }
            g.vertices[i].color = ColorMath.packRGBA8(SIMD4(mul, 1))
        }
        // Where the soil covers the cloth entirely it is soil: those faces are drawn as the ground is
        // (`ItemMaterials.dust`, the regolith's photometry), so they join the soil round the cloth
        // instead of being cloth painted the soil's colour (a Lambert grey, lighter or darker than the
        // ground beside it depending on the view).
        // The faces are cut along the line where the cover reaches `soilFace`, so the soil's edge over the
        // cloth runs where the drift runs, not round whole cells of the grid (a staircase of notches).
        var (cloth, soil) = splitAtLevel(g, soilCover, level: Dust.soilFace)
        for i in soil.vertices.indices {
            soil.vertices[i].uv0 = SIMD2(soil.vertices[i].position.x, soil.vertices[i].position.z)
            soil.vertices[i].color = ColorMath.packRGBA8(SIMD4(SIMD3(repeating: Dust.driftShade), 1))
        }
        cloth = compact(cloth)
        soil = compact(soil)
        return Cloth(cloth: cloth, soil: soil)
    }

    /// Cuts a mesh along the line where a per-vertex value `f` crosses `level`: the parts below and
    /// above it, the crossing vertices interpolated along each cut edge (shared by both parts, so
    /// they meet without a gap). Uncompacted: both keep the full vertex array.
    static func splitAtLevel(_ g: MeshGeometry, _ f: [Float], level: Float) -> (below: MeshGeometry, above: MeshGeometry) {
        var verts = g.vertices
        var cut: [SIMD2<UInt32>: UInt32] = [:]
        func crossing(_ a: UInt32, _ b: UInt32) -> UInt32 {
            let key = SIMD2(min(a, b), max(a, b))
            if let k = cut[key] { return k }
            let va = g.vertices[Int(key.x)], vb = g.vertices[Int(key.y)]
            let fa = f[Int(key.x)], fb = f[Int(key.y)]
            let t = min(1, max(0, (level - fa) / (fb - fa)))
            var v = va
            v.position = simd_mix(va.position, vb.position, SIMD3(repeating: t))
            let n = simd_mix(va.normal, vb.normal, SIMD3(repeating: t))
            v.normal = simd_length(n) > 1e-6 ? simd_normalize(n) : va.normal
            v.uv0 = simd_mix(va.uv0, vb.uv0, SIMD2(repeating: t))
            v.color = ColorMath.packRGBA8(simd_mix(ItemWeather.unpack(va.color), ItemWeather.unpack(vb.color), SIMD4(repeating: t)))
            verts.append(v)
            cut[key] = UInt32(verts.count - 1)
            return cut[key]!
        }
        var below = MeshGeometry(), above = MeshGeometry()
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let tri = [g.indices[t], g.indices[t + 1], g.indices[t + 2]]
            let up = tri.map { f[Int($0)] > level }
            let n = up.filter { $0 }.count
            if n == 0 { below.indices += tri; continue }
            if n == 3 { above.indices += tri; continue }
            // The lone corner on its side first (a rotation keeps the winding).
            let lone = n == 1 ? up.firstIndex(of: true)! : up.firstIndex(of: false)!
            let a = tri[lone], b = tri[(lone + 1) % 3], c = tri[(lone + 2) % 3]
            let ab = crossing(a, b), ac = crossing(a, c)
            let single: [UInt32] = [a, ab, ac], pair: [UInt32] = [ab, b, c, ab, c, ac]
            if n == 1 { above.indices += single; below.indices += pair } else { below.indices += single; above.indices += pair }
        }
        below.vertices = verts
        above.vertices = verts
        return (below, above)
    }

    /// Columns and rows of the cloth's grid (1.52 × 0.91 m: ~6.3 mm cells).
    static let clothColumns = 240, clothRows = 144

    /// The crossbar lying on the soil: its axis from `start` to `end` (world), `radius` up to the
    /// telescoping joint at `joint` of its length, `step` less beyond it.
    struct Bar {
        var start: SIMD3<Float>
        var end: SIMD3<Float>
        var radius: Float
        var joint: Float
        var step: Float
    }

    /// The top hem is a sleeve round the crossbar: every cloth vertex over the bar is lifted onto it,
    /// a little clear of its surface, and on the cloth's side (`clothSide`, plan) the nylon drapes off
    /// the bar's top down to the ground. (The hem was laid on the bar's line, so half the bar's top
    /// showed beside it, and where the drapes moved the hem off the bar the gold tube poked through the
    /// canton as a thin bright line.)
    static func wrapBar(_ g: inout MeshGeometry, _ bar: Bar, clothSide: SIMD2<Float>) {
        let a = SIMD2(bar.start.x, bar.start.z), b = SIMD2(bar.end.x, bar.end.z)
        let len = simd_distance(a, b)
        let dir = (b - a) / len
        let across = SIMD2(-dir.y, dir.x) * (simd_dot(SIMD2(-dir.y, dir.x), clothSide) >= 0 ? 1 : -1)
        for i in g.vertices.indices {
            let p = g.vertices[i].position
            let q = SIMD2(p.x, p.z) - a
            let s = simd_dot(q, dir)
            guard s > -0.012 && s < len + 0.006 else { continue }
            let d = simd_dot(q, across)
            let f = min(max(s / len, 0), 1)
            let axisY = bar.start.y + (bar.end.y - bar.start.y) * f
            // The joint's collar (from 0.6 to 0.63 of the bar, 1.5 mm proud) is under the sleeve too.
            let collar: Float = abs(f - bar.joint + 0.005) < 0.025 ? 0.0016 : 0
            let r = (f < bar.joint ? bar.radius : bar.radius - bar.step) + collar + Hem.overBar
            // Past the bar's ends the sleeve tapers off over a centimetre.
            let fade = s < 0 ? 1 + s / 0.012 : (s > len ? 1 - (s - len) / 0.006 : 1)
            var lift = -Float.infinity
            if abs(d) < r { lift = axisY + sqrt(r * r - d * d) }
            if d > 0 { lift = max(lift, axisY + r - d * d / (2 * Hem.drape)) }
            let target = p.y + (lift - p.y) * max(0, fade)
            if target > p.y { g.vertices[i].position.y = target }
        }
    }

    /// The perimeter of a `columns` × `rows` grid (row-major), in order round it: each vertex with the
    /// neighbour one step inside it (diagonally at the corners).
    static func clothBoundary(columns: Int, rows: Int) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        func at(_ i: Int, _ j: Int) -> (Int, Int) {
            (j * columns + i, min(max(j, 1), rows - 2) * columns + min(max(i, 1), columns - 2))
        }
        for i in 0..<columns { out.append(at(i, 0)) }
        for j in 1..<rows { out.append(at(columns - 1, j)) }
        for i in stride(from: columns - 2, through: 0, by: -1) { out.append(at(i, rows - 1)) }
        for j in stride(from: rows - 2, through: 1, by: -1) { out.append(at(0, j)) }
        return out
    }

    /// The hems and edges: the doubled cloth `lift` m proud within `fly` and `bottom` m of those edges;
    /// the free edges curled up to `curl` m within `curlWidth` m of the edge where no soil holds them;
    /// the skirt round the edge set out `round` m; the sleeve `overBar` m clear of the bar, draping off
    /// it with a radius of `drape` m.
    enum Hem {
        static let lift: Float = 0.0007, fly: Float = 0.015, bottom: Float = 0.01
        static let curl: Float = 0.0045, curlWidth: Float = 0.035
        static let round: Float = 0.0012, thickness: Float = 0.0014
        static let overBar: Float = 0.0012, drape: Float = 0.011
    }

    /// The fallen cloth: the nylon, and the soil drifted over its hems (drawn as the ground).
    struct Cloth {
        var cloth: MeshGeometry
        var soil: MeshGeometry
    }

    /// The geometry with only the vertices its triangles use.
    static func compact(_ g: MeshGeometry) -> MeshGeometry {
        var remap = [Int32](repeating: -1, count: g.vertices.count)
        var out = MeshGeometry()
        for i in g.indices {
            if remap[Int(i)] < 0 { remap[Int(i)] = Int32(out.vertices.count); out.vertices.append(g.vertices[Int(i)]) }
            out.indices.append(UInt32(remap[Int(i)]))
        }
        out.generateTangents()
        return out
    }

    /// How far the cloth's low folds have sunk into the soil (m, before its 4 mm rest above the support).
    /// The valleys sink up to `sunk × valley`. (The hems no longer sink under the ground: where soil has
    /// drifted over them they come down to the drawn ground and those faces are drawn as soil.)
    enum Settle {
        static let sunk: Float = 0.007, valley: Float = 0.7
    }

    /// The dusting of the cloth: `valley` in the fold valleys, `edge` within `edgeWidth` m of the fly and
    /// bottom edges, a thin `film` in patches everywhere; at full cover the design is taken `strength` of
    /// the way to the soil's grey `albedo`.
    enum Dust {
        static let valley: Float = 1, edge: Float = 1, edgeWidth: Float = 0.05, film: Float = 0.3, flap: Float = 0.4
        /// Fine dust is lighter than the soil it came from: a light-to-mid grey on the cloth, never the
        /// dark of the regolith (at 0.24, deep in the valleys' shade, it drew black smears).
        static let albedo: Float = 0.3, strength: Float = 0.8
        /// Soil drifted over the hems (to the soil's tone, within about `driftWidth` m), and how far the
        /// flap's print is greyed (the cloth's back).
        static let driftWidth: Float = 0.06, flapGrey: Float = 0.8
        /// Faces whose corners are all covered more than `soilFace` are drawn as soil.
        static let soilFace: Float = 0.9
        /// The soil's albedo on the cloth relative to the deposit's, matching the regolith's shading.
        static let soilMatch: Float = 0.55
        /// The drifted soil's vertex colour (regolith-shaded, as `ItemWeather.depositShade`): fine soil over a
        /// thin layer, a touch lighter than the deposits on the jettisoned things, so it matches the ground
        /// round it (at 0.72 the drift was a darker band along the hem).
        static let driftShade: Float = 0.86
    }

    /// Height a sheet of cloth rests at over each point of a grid of ground positions (row-major,
    /// `columns` × `rows`): the higher of the exact surface and the drawn ground mesh, dilated by
    /// a parabola of radius `bend` over the neighbours within `reach` grid steps (the sheet
    /// spans small hollows instead of dipping into them).
    static func drapeSupport(_ plan: [SIMD2<Float>], columns: Int, rows: Int, terrain: LunarTerrain,
                             bend: Float = 0.06, reach: Int = 3) -> [Float] {
        let ground = plan.map { p in
            max(terrain.height(x: p.x, z: p.y), terrain.height(x: p.x, z: p.y, footprint: 0.05) + 0.002)
        }
        var out = ground
        for j in 0..<rows {
            for i in 0..<columns {
                let k = j * columns + i
                var best = ground[k]
                for dj in -reach...reach {
                    let jj = j + dj
                    guard jj >= 0 && jj < rows else { continue }
                    for di in -reach...reach where di != 0 || dj != 0 {
                        let ii = i + di
                        guard ii >= 0 && ii < columns else { continue }
                        let q = jj * columns + ii
                        let d2 = simd_distance_squared(plan[k], plan[q])
                        best = max(best, ground[q] - d2 / (2 * bend))
                    }
                }
                out[k] = best
            }
        }
        return out
    }

    // MARK: Solar wind staff

    /// The bare SWC staff, re-planted upright by Aldrin: a thin telescoping aluminium pole
    /// 1.5 m above the soil with the empty foil-roller housing across its top (the foil itself
    /// went home).
    static let swcLowerRadius: Float = 0.0127
    static let swcUpperRadius: Float = 0.0111

    static func solarWindStaff(_ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var b = MeshBatch()
        let p = ItemLayout.swc
        let g = terrain.point(x: p.x, z: p.y)
        let lean = SIMD3<Float>(0.012, 1, 0.006)   // a whisker off vertical
        let up = simd_normalize(lean)
        let base = g - up * 0.08                    // ~15 cm went in; model what is near the surface
        func at(_ s: Float) -> SIMD3<Float> { g + up * s }
        // Tube radii: 1 in below the joint, 7/8 in above (the model had 15–19 mm). From the walk
        // round the pole is still only a pixel or two wide, and its sunlit side, under a pixel,
        // breaks into dashes in the temporal resolve; neither the true thickness nor a matte
        // finish changed that, and a fatter pole would be wrong.
        b.add(Shapes.cylinder(from: base, to: at(0.78), radius: swcLowerRadius, segments: 16), m.aluminium)
        b.add(Shapes.cylinder(from: at(0.76), to: at(0.80), radius: swcLowerRadius + 0.002, segments: 16), m.aluminium)
        b.add(Shapes.cylinder(from: at(0.80), to: at(1.47), radius: swcUpperRadius, segments: 16), m.aluminium)
        // Roller housing across the top, axis north–south, from the staff towards the north.
        let top = at(1.48)
        let dir = Site.direction(bearing: 0)
        b.add(Shapes.chamferedBox(size: SIMD3(0.03, 0.04, 0.03), chamfer: 0.004, center: top), m.aluminium)
        b.add(Shapes.cylinder(from: top - dir * 0.02, to: top + dir * 0.33, radius: 0.013, segments: 14), m.aluminium)
        b.add(Shapes.cylinder(from: top + dir * 0.33, to: top + dir * 0.345, radius: 0.016, segments: 14), m.black)
        // The slot the foil ran out of, a dark line along the housing's underside.
        b.add(Shapes.box(SIMD3(-0.002, -0.0145, 0), SIMD3(0.002, -0.011, 0.31))
              .transformed(by: IG.translation(top) * IG.basis(heading: 270)), m.black)
        return b
    }
}
