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
        b.add(cloth(top2: SIMD2(hingeC.x, hingeC.z), P: P, C: C, barHeight: barR * 2, terrain: terrain, rng: &rng), m.flagCloth)
        return b
    }

    /// The cloth lying on the soil: cloth coordinates s (hoist → fly, 1.52 m) and t (top hem →
    /// bottom, 0.91 m), mapped onto the ground between the crossbar (along C) and the upper
    /// staff (back along −P), with gathered ripples near the hem, slow drapes, and the bottom
    /// fly corner folded back over itself.
    static func cloth(top2: SIMD2<Float>, P: SIMD2<Float>, C: SIMD2<Float>, barHeight: Float, terrain: LunarTerrain,
                      rng: inout ContentRNG) -> MeshGeometry {
        let W: Float = 1.52, H: Float = 0.91
        let ns = 120, nt = 72
        let seed = UInt32(truncatingIfNeeded: rng.next())
        // Fold line for the fly-bottom corner, in cloth coordinates: at 45° to the hem, so the stripes
        // on the turned-back flap (its back, the design mirrored) run square across those under it,
        // as a folded corner of a striped cloth does. (At 38° they lay at 76°, and with no visible turn
        // of the cloth at the crease the flap read as a texture-mapping error.)
        let f0 = SIMD2<Float>(W - 0.38, H), f1 = SIMD2<Float>(W, H - 0.38)
        let fd = simd_normalize(f1 - f0)
        let fn = SIMD2<Float>(fd.y, -fd.x)   // points towards the corner side? checked below
        let cornerSide: Float = simd_dot(SIMD2(W, H) - f0, fn) > 0 ? 1 : -1
        let phase = rng.range(0, 6.28)

        var g = MeshGeometry()
        // Vertices of the folded-back flap: their triangles are mirror images, wound the other way.
        var flap: [Bool] = []
        for j in 0...nt {
            for i in 0...ns {
                var s = Float(i) / Float(ns) * W
                var t = Float(j) / Float(nt) * H
                var lifted: Float = 0
                // Corner folded back: mirror across the fold line.
                var side = simd_dot(SIMD2(s, t) - f0, fn) * cornerSide
                // Vertices within a grid step of the crease sit on it, so the folded edge is a
                // straight line instead of a saw-tooth of the grid's cells.
                let snap = 1.05 * max(W / Float(ns), H / Float(nt))
                if abs(side) < snap {
                    let q = SIMD2(s, t) - fn * cornerSide * side
                    s = q.x; t = q.y
                    side = 0
                    lifted = 0.005   // the crease: half way up the turn of the fold
                }
                // The cloth under the crease rises into the turn of the fold, so the folded edge is a
                // rounded lip with its own highlight and shadow, not a printed line.
                if side < 0 && side > -0.04 { lifted = 0.0042 * pow(1 + side / 0.04, 2) }
                flap.append(side > 0)
                // The texture follows the cloth point, the snapped one on the crease included (with
                // the grid's uv there the stripes jogged a cell sideways all along the fold).
                let uv = SIMD2(s / W, t / H)
                if side > 0 {
                    let q = SIMD2(s, t) - fn * cornerSide * (2 * side)
                    s = q.x; t = q.y
                    lifted = 0.0065 + 0.01 * min(1, side / 0.06) * max(0, 1 - side / 0.25)
                }
                let tn = t / H
                // Gathering: the hem is held 1.18/1.52 of the cloth's width; lower down it spreads.
                let k = 0.776 + (0.95 - 0.776) * pow(tn, 0.7)
                // Irregular folds: the spacing wanders (warped coordinate), each fold slants
                // its own way and some stand prouder than others.
                let sw = s + 0.07 * Noise.perlin(s * 2.1, 0.37, seed: seed &+ 8)
                let arg = 2 * .pi * sw / 0.26 + phase + 1.6 * tn + 2.6 * Noise.perlin(s * 1.4, tn * 1.3, seed: seed &+ 7)
                let ripple = sin(arg)
                let strength = max(0.15, 0.7 + 1.1 * Noise.perlin(s * 3.2 + 7, tn * 1.4, seed: seed &+ 9))
                let amp = (0.017 * pow(max(0, 1 - tn), 1.3)) * strength + 0.005
                var along = s * k - 0.35 * amp * cos(arg)   // folds fall over sideways
                var down = t * 0.985 + 0.008 * Noise.perlin(s * 3, t * 3, seed: seed)
                // Slow drapes over the uneven soil.
                along += 0.03 * Noise.perlin(s * 1.3 + 3, t * 1.3, seed: seed &+ 1)
                down += 0.02 * Noise.perlin(s * 1.1, t * 1.1 + 5, seed: seed &+ 2)
                // Thin nylon lying slack: flat between the folds, each fold a narrow ridge where the cloth
                // doubled over (a raised power of the wave: crests a few centimetres wide, not the broad
                // swells of a cushion), and a scatter of small sharp creases across them.
                var h = amp * pow(0.5 + 0.5 * ripple, 3.5) * 1.15
                let small = sin(2 * .pi * (s * 0.8 + t * 0.6) / 0.09 + 3 * Noise.perlin(s * 3 + 1, t * 3, seed: seed &+ 14))
                h += 0.0045 * pow(0.5 + 0.5 * small, 6) * max(0, Noise.perlin(s * 3.5 + 9, t * 3.5, seed: seed &+ 15) + 0.15)
                h += 0.004 * max(0, Noise.perlin(s * 4, t * 4, seed: seed &+ 3) + 0.2)
                // The top hem wraps the bar: rises to its top over the first few centimetres.
                h = max(h, barHeight * max(0, 1 - t / 0.05))
                // The hoist edge sits just clear of the staff.
                let hoistGap: Float = 0.016
                let p2 = top2 + C * (along + hoistGap) - P * down
                h += lifted
                // The low folds have sunk into the loose soil over the years: along the fly and bottom
                // edges and in the deepest valleys the cloth lies a few millimetres down in it, so the
                // soil closes over it in patches; the crests, and the cloth by the folded-back flap
                // (lifted over it), stay clear.
                let low = 1 - ItemWeather.smooth(0.002, 0.009, h)
                let edge = min(W - s, H - t, s + 0.03) // the hoist is under the staff
                let nearEdge = 1 - ItemWeather.smooth(0.01, Settle.edgeWidth, edge)
                let patchy = ItemWeather.smooth(-0.35, 0.45, Noise.perlin(s * 9 + 4, t * 9 - 1, seed: seed &+ 12)
                                       + 0.5 * Noise.perlin(s * 31, t * 31 + 3, seed: seed &+ 13))
                let clearOfFlap = lifted > 0 ? 0 : ItemWeather.smooth(0.03, 0.08, abs(side))
                let lumpy = max(0, Noise.perlin(s * 5 + 2, t * 5, seed: seed &+ 11) + 0.3)
                h -= Settle.sunk * max(low * Settle.valley, nearEdge * Settle.edge) * clearOfFlap * (0.4 + 0.6 * lumpy)
                // Dust, in the albedo: fine soil settled in the fold valleys and along the edges the
                // cloth lies on, and drifted onto the folded-back flap's crease; uneven, in patches.
                var dust = Dust.valley * low * (ripple < -0.3 ? 1 : 0.6)
                dust = max(dust, Dust.edge * (1 - ItemWeather.smooth(0.0, Dust.edgeWidth, edge)))
                if lifted > 0 && side == 0 { dust = max(dust, Dust.edge * 0.8) }
                // The turned-back flap shows the cloth's back, its print paler and greyer, and has
                // held more dust on its raised edges.
                if side > 0 { dust = max(dust, Dust.flap * (0.5 + 0.5 * ItemWeather.smooth(0.08, 0.25, side))) }
                dust = min(1, dust * (0.4 + 0.8 * patchy) + Dust.film * patchy)
                // Vertex colour multiplies the cloth's texture, channel by channel: it takes the design's
                // colour at this point most of the way to the soil's grey (a red stripe greys, it does not
                // just darken), so the dust reads as soil on white, red and blue, not as a shadow.
                let d = ItemTextures.flagDesign(x: uv.x * W, y: uv.y * H, texel: 0.01)
                let design = simd_mix(simd_mix(ItemTextures.flagWhite, ItemTextures.flagRed, SIMD3(repeating: d.red)),
                                      ItemTextures.flagBlue, SIMD3(repeating: d.blue))
                // Along the fly and bottom hems the soil has drifted over the cloth: there the dust goes to the
                // soil's own tone (`ItemWeather.dustAlbedo`), so the edge fades into the ground in a lumpy
                // band instead of ending as a clean cut line (the settled dust elsewhere is paler, finer).
                let drift = (1 - ItemWeather.smooth(0.0, Dust.driftWidth * (0.5 + lumpy), edge)) * (0.6 + 0.4 * patchy)
                let target = simd_mix(SIMD3(repeating: Dust.albedo), ItemWeather.dustAlbedo, SIMD3(repeating: drift))
                let soil = simd_min(SIMD3(repeating: 1), target / simd_max(design, SIMD3(repeating: 0.05)))
                var mul = simd_mix(SIMD3(repeating: 1), soil, SIMD3(repeating: max(dust * Dust.strength, drift)))
                // The flap shows the cloth's back: the print came through, greyer than the face.
                if side > 0 {
                    let grey = SIMD3(repeating: simd_dot(design, SIMD3(0.2126, 0.7152, 0.0722)) * 1.1)
                    mul *= simd_mix(SIMD3(repeating: 1), simd_min(SIMD3(repeating: 1), grey / simd_max(design, SIMD3(repeating: 0.05))),
                                    SIMD3(repeating: Dust.flapGrey))
                }
                g.vertices.append(Vertex(position: SIMD3(p2.x, h, p2.y), normal: SIMD3(0, 1, 0), uv0: uv,
                                         color: ColorMath.packRGBA8(SIMD4(mul, 1))))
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
        // Drape on the terrain (heights above are relative to the soil). The ground mesh is drawn
        // from heights smoothed over ~5 cm and interpolated linearly between its 2.5 cm vertices,
        // so over a print or a clod hollow it stands above the exact surface: the cloth rests on
        // the higher of the two. Then the cloth's own stiffness: it bridges hollows narrower than
        // a few centimetres (a dilation of the support by a parabola of radius `bend`).
        let support = drapeSupport(g.vertices.map { SIMD2($0.position.x, $0.position.z) }, columns: ns + 1, rows: nt + 1,
                                   terrain: terrain)
        for i in g.vertices.indices {
            g.vertices[i].position.y += support[i] + 0.004
        }
        IG.recomputeNormals(&g, weld: 1e-6)
        // Unfolded parts face up; make the winding agree with the normals per triangle.
        for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
            let i0 = Int(g.indices[t]), i1 = Int(g.indices[t + 1]), i2 = Int(g.indices[t + 2])
            let fnrm = simd_cross(g.vertices[i1].position - g.vertices[i0].position, g.vertices[i2].position - g.vertices[i0].position)
            let vn = g.vertices[i0].normal + g.vertices[i1].normal + g.vertices[i2].normal
            if simd_dot(fnrm, vn) < 0 { g.indices.swapAt(t + 1, t + 2) }
        }
        return g
    }

    /// How far the cloth's low folds have sunk into the soil (m, before its 4 mm rest above the support).
    /// The valleys sink up to `sunk × valley`, the cloth within `edgeWidth` m of the fly and bottom edges
    /// up to `sunk × edge` (deeper, so the soil closes over the hem in places).
    enum Settle {
        static let sunk: Float = 0.007, valley: Float = 0.7, edge: Float = 1.3, edgeWidth: Float = 0.06
    }

    /// The dusting of the cloth: `valley` in the fold valleys, `edge` within `edgeWidth` m of the fly and
    /// bottom edges, a thin `film` in patches everywhere; at full cover the design is taken `strength` of
    /// the way to the soil's grey `albedo`.
    enum Dust {
        static let valley: Float = 1, edge: Float = 1, edgeWidth: Float = 0.07, film: Float = 0.3, flap: Float = 0.4
        static let albedo: Float = 0.24, strength: Float = 0.9
        /// Soil drifted over the hems (to the soil's tone, within about `driftWidth` m), and how far the
        /// flap's print is greyed (the cloth's back).
        static let driftWidth: Float = 0.09, flapGrey: Float = 0.8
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
