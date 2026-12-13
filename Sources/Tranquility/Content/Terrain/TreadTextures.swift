import DemoKit
import Foundation
import Nightfall
import simd

/// The sole pattern of the prints the mesh is too coarse to carry, as an atlas of decals.
///
/// Under 2.5 cm cells the 2.5 cm rib pitch cannot be geometry, so every print looked like a
/// smooth pill outside the one 3 mm patch at AS11-40-5878. The triangles of each print's
/// floor get their own material and uvs in the print's sole coordinates (an affine map of
/// the world position, so interpolation across a triangle is exact), and this atlas supplies
/// the relief in a normal map and the caked grooves in the albedo, at ~0.8 mm per texel.
///
/// 4 × 4 cells, each 0.40 × 0.20 m of sole coordinates round the print's centre, for a right
/// foot (a left print mirrors its uvs). Rows from legible to churned:
///   0  fresh Apollo soles: transverse ribs a few millimetres high, slightly crumbled;
///   1  worn: ribs broken into patches, filled in places with powder;
///   2  smeared: rib fragments only, slip striations along the sole, fallen clods;
///   3  columns 0-1 the visitor's modern sole (chevrons, block-lug heel); columns 2-3 churned
///      Apollo prints with no tread left, only streaks and crumbs.
/// Every cell is flat at its border (plain grain), so mip levels never bleed a neighbour's ribs.
enum TreadTextures {
    static let columns = 4, rows = 4
    static let cellTexels = SIMD2<Int>(512, 256)
    /// Size of one cell in sole coordinates (m): along the sole, across it.
    static let cellExtent = SIMD2<Float>(0.40, 0.20)
    static var width: Int { columns * cellTexels.x }
    static var height: Int { rows * cellTexels.y }
    static var texelSize: Float { cellExtent.x / Float(cellTexels.x) }

    enum Style: Int, CaseIterable { case crisp, worn, smeared, churned, modern }

    static func style(column: Int, row: Int) -> Style {
        switch row {
        case 0: return .crisp
        case 1: return .worn
        case 2: return .smeared
        default: return column < 2 ? .modern : .churned
        }
    }

    /// The atlas cell for a print.
    static func cell(for pr: Bootprint) -> (column: Int, row: Int) {
        let pick = Int((pr.random * 977).truncatingRemainder(dividingBy: 1) * 4) % 4
        if pr.sole == .modern { return (pick % 2, 3) }
        switch pr.style {
        case .crisp: return (pick, 0)
        case .worn: return (pick, 1)
        case .smeared: return (pick, 2)
        default: return (2 + pick % 2, 3)
        }
    }

    /// Mean of the albedo atlas: the same as the regolith detail textures, so a print's floor
    /// is no brighter or darker than the soil next to it apart from its vertex colour.
    static let albedoMean = RegolithTextures.albedoMean

    static func make(seed: UInt32 = 11) -> (albedo: TextureAsset, normal: TextureAsset) {
        let w = width, h = height
        var height = [Float](repeating: 0, count: w * h)
        var tone = [Float](repeating: 0, count: w * h)
        height.withUnsafeMutableBufferPointer { hb in
            tone.withUnsafeMutableBufferPointer { tb in
                let hp = hb.baseAddress!, tp = tb.baseAddress!
                DispatchQueue.concurrentPerform(iterations: h) { y in
                    let row = y / cellTexels.y
                    for x in 0..<w {
                        let column = x / cellTexels.x
                        // Sole coordinates of the texel centre: u along the sole, t = q.y of a right foot.
                        let u = (Float(x % cellTexels.x) + 0.5) * texelSize - 0.5 * cellExtent.x
                        let t = -((Float(y % cellTexels.y) + 0.5) * texelSize - 0.5 * cellExtent.y)
                        let s = texel(u: u, t: t, style: style(column: column, row: row),
                                      seed: seed &+ UInt32(row * columns + column) &* 7_919)
                        hp[y * w + x] = s.height
                        tp[y * w + x] = s.tone
                    }
                }
            }
        }
        let normal = TextureGen.normalMap(name: "regolith.tread.normal", width: w, height: h, texelSize: texelSize) { u, v in
            let x = min(w - 1, Int(u * Float(w))), y = min(h - 1, Int(v * Float(h)))
            return height[y * w + x]
        }
        let mean = tone.reduce(0, +) / Float(tone.count)
        let albedo = TextureGen.color(name: "regolith.tread.albedo", width: w, height: h) { u, v in
            let x = min(w - 1, Int(u * Float(w))), y = min(h - 1, Int(v * Float(h)))
            let k = albedoMean * (1 + tone[y * w + x] - mean)
            return SIMD4(k, k, k, 1)
        }
        return (albedo, normal)
    }

    /// Height (m) and albedo tone offset of one texel of a cell.
    static func texel(u: Float, t: Float, style: Style, seed: UInt32) -> (height: Float, tone: Float) {
        let sole: Sole = style == .modern ? .modern : .apollo
        var pr = Bootprint(centre: .zero, heading: 0, foot: .right, sole: sole, depth: 0.015)
        pr.pristine = true
        let q = SIMD2(u, t)
        let s = pr.outline(q)
        // Fine powder grain and crumbs everywhere (also outside the sole, so a cell's border is
        // plain soil): 1-3 mm.
        let g1 = Noise.perlin(u * 900, t * 900, seed: seed &+ 1)
        let g2 = Noise.perlin(u * 380 + 3.1, t * 380 - 1.7, seed: seed &+ 2)
        var hgt = 0.00012 * g1 + 0.00022 * g2
        var tone = 0.03 * g1 + 0.025 * g2
        guard s < 0.004 else { return (hgt, tone) }
        let floorMask = TMath.smoothstep(0.004, -0.004, s)

        // How much of the sole pattern survives here, by style.
        let patch = Noise.fbm(u * 28 + 5.3, t * 28 - 2.1, octaves: 3, seed: seed &+ 3)       // ~3 cm patches
        let blotch = Noise.fbm(u * 9 + 1.7, t * 9 + 4.4, octaves: 2, seed: seed &+ 4)        // ~10 cm
        var keep: Float
        var amplitude: Float
        var striation: Float = 0
        var crumbs: Float = 0.3
        switch style {
        case .crisp:
            keep = 1 - 0.55 * TMath.smoothstep(0.15, 0.5, patch + 0.3 * blotch)
            amplitude = 0.0025
        case .modern:
            keep = 1 - 0.3 * TMath.smoothstep(0.25, 0.6, patch)
            amplitude = 0.0022
        case .worn:
            keep = TMath.smoothstep(-0.2, 0.2, patch + 0.45 * blotch) * 0.8
            amplitude = 0.0019
            crumbs = 0.6
        case .smeared:
            keep = TMath.smoothstep(0.05, 0.4, patch + 0.5 * blotch) * 0.55
            amplitude = 0.0015
            striation = 1
            crumbs = 0.9
        case .churned:
            keep = TMath.smoothstep(0.3, 0.55, patch + 0.4 * blotch) * 0.25
            amplitude = 0.001
            striation = 0.7
            crumbs = 1
        }
        // The ribs wander a little and shear where the sole slipped as it was lifted.
        let wobble = 0.0016 * Noise.perlin(u * 35 + 2.2, t * 35, seed: seed &+ 5)
            + striation * 0.004 * Noise.perlin(u * 6, t * 14, seed: seed &+ 6)
        var qr = q
        qr.x += wobble
        var relief = pr.tread(qr, pr.outline(qr), footprint: 0)     // 0 groove … 1 soil between ribs
        if sole == .apollo {
            // Each bar of squeezed-up soil has its own height and sharpness: some stand crisp, some
            // are rounded and slumped, some broken off along part of their length.
            let k = Int32((qr.x - pr.phase) / Bootprint.ribPitch + 0.5 + 1000) - 1000
            var hs = TMath.hash(k, Int32(bitPattern: seed), 0xBA25)
            let height = 0.5 + 0.6 * TMath.next(&hs)
            let width = 0.06 + 0.4 * TMath.next(&hs)
            let breaks = TMath.valueNoise(SIMD2(t * 45, Float(k) * 3.7), seed: seed &+ 11)
            let broken = TMath.smoothstep(0.18 + 0.2 * TMath.next(&hs), 0.05, breaks)
            relief = TMath.smoothstep(0.5 - width, 0.5 + width, relief) * height * (1 - 0.85 * broken)
        }
        // Rib crests crumble: a rib is broken into lumps along its length.
        let crumble = 0.75 + 0.25 * Noise.perlin(u * 70, t * 160, seed: seed &+ 7)
        let ribs = relief * keep * crumble
        // Crumbs of soil fallen into the grooves: lumps of 2-5 mm, lighter than the pressed floor.
        // Only the bigger lumps, in patches: a crumb in every cell read as a row of rivets.
        let crumb = max(0, TMath.clods(SIMD2(u, t) / 0.005, seed: seed &+ 13) - 0.5) * 2
            * TMath.smoothstep(0.35, 0.8, Noise.perlin(u * 40 + 1.3, t * 40, seed: seed &+ 14) + 0.5)
        let groove = (1 - relief) * TMath.smoothstep(-Bootprint.margin, -Bootprint.margin - 0.006, s)
        hgt += 0.0009 * crumb * groove * floorMask
        tone += 0.06 * crumb * groove * floorMask
        hgt += amplitude * ribs * floorMask
        // Where the ribs were lost the floor is a smooth smudge, slightly raised.
        hgt += amplitude * 0.35 * (1 - keep) * floorMask * TMath.smoothstep(-Bootprint.margin, -Bootprint.margin - 0.01, s)
        // Slip striations along the sole: fine grooves dragged lengthwise.
        if striation > 0 {
            let streak = Noise.perlin(u * 5 + 0.7, t * 190, seed: seed &+ 8) + 0.4 * Noise.perlin(u * 3, t * 330, seed: seed &+ 9)
            hgt += striation * 0.00035 * streak * floorMask
            tone += striation * 0.02 * streak * floorMask
        }
        // Clods knocked back into the print.
        let c = Noise.perlin(u * 130 + 7.7, t * 130 - 3.3, seed: seed &+ 10)
        let clod = TMath.smoothstep(0.35, 0.55, c) * crumbs
        hgt += 0.0011 * clod * floorMask
        tone += 0.05 * clod * floorMask
        // Caked soil: the compressed groove floors are darker, the soil squeezed up between
        // the ribs lighter (crisp prints in AS11-40-5878 show both).
        let inRibZone = TMath.smoothstep(-Bootprint.margin, -Bootprint.margin - 0.006, s)
        let ribTone = (relief - 0.5) * keep * inRibZone
        tone += (0.09 * ribTone - 0.03) * floorMask
        // The pressed margin is a little smoother and darker than the open soil.
        hgt *= 1 - 0.3 * floorMask * (1 - inRibZone) * (s < 0 ? 1 : 0)
        return (hgt, tone)
    }
}

extension Bootprint {
    /// How legible the sole is in the floor: lost to later traffic (`treadWear`), the lift-off
    /// blast (`softening`) and to shallow, lightly loaded contact.
    var legibility: Float {
        if pristine { return 1 }
        let load = TMath.smoothstep(0.004, 0.012, depth)
        let drag: Float = scuff > 0.09 ? 0.8 : 1
        return load * (1 - 0.65 * softening) * (1 - treadWear) * drag
    }

    var style: TreadTextures.Style {
        if sole == .modern { return .modern }
        let l = legibility
        if l > 0.66 { return .crisp }
        if l > 0.42 { return .worn }
        if l > 0.2 { return .smeared }
        return .churned
    }
}

/// Which floor triangles of the near ground take the tread atlas, and their uvs.
struct TreadDecals: Sendable {
    /// Tiles of 1.25 cm cells and coarser: below that the mesh resolves the ribs it is given.
    static let minLevel = 2
    let field: PrintField
    /// Prints that take a decal: not the 5878 print or the 6 mm tread foci, whose ribs are geometry.
    let eligible: [Bool]

    init(field: PrintField, treadFoci: [TerrainDetail.Focus]) {
        self.field = field
        eligible = field.prints.map { pr in
            !pr.pristine && !treadFoci.contains { simd_distance($0.centre, pr.centre) < 1e-4 }
        }
    }

    /// The print whose floor is at p (the lowest one there), if p is well inside it.
    @inline(__always)
    func owner(_ p: SIMD2<Float>) -> Int32 {
        guard let d = field.dominant(p), d.inside > 0.7, eligible[d.index] else { return -1 }
        return Int32(d.index)
    }

    /// The vertex re-mapped into print k's atlas cell, with its tangent along the sole.
    @inline(__always)
    func vertex(_ v: Vertex, print k: Int) -> Vertex {
        let pr = field.prints[k]
        let q = pr.soleCoordinates(SIMD2(v.position.x, v.position.z))
        let cell = TreadTextures.cell(for: pr)
        // A left print mirrors a right sole: q.y of a right foot is −q.y.
        let mirrored = pr.foot == .left
        let t = mirrored ? -q.y : q.y
        let extent = TreadTextures.cellExtent
        let local = SIMD2((q.x + 0.5 * extent.x) / extent.x, (-t + 0.5 * extent.y) / extent.y)
        let uv = (SIMD2(Float(cell.column), Float(cell.row)) + simd_clamp(local, SIMD2(repeating: 0.002), SIMD2(repeating: 0.998)))
            / SIMD2(Float(TreadTextures.columns), Float(TreadTextures.rows))
        var out = v
        out.uv0 = uv
        let n = v.normal
        let forward = SIMD3<Float>(cos(pr.heading), 0, sin(pr.heading))
        let tangent = simd_normalize(forward - n * simd_dot(n, forward))
        // Texture rows run along −q.y of the sole for a right foot (bitangent = cross(n, t) · w).
        out.tangent = SIMD4(tangent, mirrored ? 1 : -1)
        return out
    }
}
