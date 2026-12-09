import DemoKit
import Foundation
import Nightfall
import simd

/// Procedural textures for the house. All tileable; generated in code.
/// The pixel closures take texel-centre coordinates u, v in [0, 1).
enum HouseTextures {
    @inline(__always) static func lin(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
        SIMD3(ColorMath.srgbToLinear(Float(r) / 255), ColorMath.srgbToLinear(Float(g) / 255), ColorMath.srgbToLinear(Float(b) / 255))
    }

    /// Distance (in texture units) to the nearest line of a periodic grid with `n` lines per unit.
    @inline(__always) static func lineDistance(_ x: Float, _ n: Float) -> Float {
        let f = x * n - floor(x * n)
        return min(f, 1 - f) / n
    }

    // MARK: Concrete paving (one 20-ft bay per texture repeat; uvs are in bays)

    /// Terrace concrete: light, smooth, fine aggregate speckle, faint trowel marks,
    /// scored joints on the bay lines and at mid-bay (every 3.05 m).
    static func terraceAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.terrace.albedo", width: 1024) { u, v in
            let n = Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 5, seed: 101)
            let speck = Noise.tileable(u * 400, v * 400, period: 400, seed: 102)
            let blot = Noise.tileableFBM(u * 3, v * 3, period: 3, octaves: 3, seed: 103)
            var k: Float = 0.92 + 0.10 * (n - 0.5) + 0.07 * (blot - 0.5)
            if speck > 0.86 { k *= 0.88 } else if speck < 0.08 { k *= 1.05 }
            // Joints: 8 mm saw cuts (one texel ≈ 6 mm), slightly dirty.
            let dj = min(lineDistance(u, 2), lineDistance(v, 2)) * 6.096
            if dj < 0.004 { k *= 0.45 } else if dj < 0.012 { k *= 0.85 + 0.15 * (dj - 0.004) / 0.008 }
            let base = SIMD3<Float>(0.40, 0.385, 0.355)
            return SIMD4(base * k, 1)
        }
    }

    static func terraceNormal() -> TextureAsset {
        TextureGen.normalMap(name: "house.terrace.normal", width: 1024, texelSize: 6.096 / 1024, strength: 1) { u, v in
            var h = Noise.tileableFBM(u * 64, v * 64, period: 64, octaves: 3, seed: 104) * 0.0006
            let dj = min(lineDistance(u, 2), lineDistance(v, 2)) * 6.096
            if dj < 0.006 { h -= 0.004 * (1 - dj / 0.006) }
            return h
        }
    }

    /// Interior floor: sealed and waxed warm-grey concrete slab (the texture repeats every 3 m),
    /// cloudy trowel variation and faint traffic wear.
    static func floorAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.floor.albedo", width: 1024) { u, v in
            let n = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 5, seed: 111)
            let m = Noise.tileableFBM(u * 40, v * 40, period: 40, octaves: 2, seed: 112)
            let speck = Noise.tileable(u * 300, v * 300, period: 300, seed: 113)
            var k: Float = 0.86 + 0.26 * (n - 0.5) + 0.08 * (m - 0.5)
            if speck > 0.88 { k *= 0.9 }
            return SIMD4(SIMD3<Float>(0.215, 0.200, 0.180) * k, 1)
        }
    }

    /// Floor gloss: waxed patches (roughness × 0.4) fading to duller worn areas (× 1.0),
    /// so reflections of the glass wall and lamps break up instead of mirroring.
    static func floorORM() -> TextureAsset {
        TextureGen.orm(name: "house.floor.orm", width: 512) { u, v in
            let n = Noise.tileableFBM(u * 3, v * 3, period: 3, octaves: 4, seed: 114)
            let swirl = Noise.tileableFBM(u * 18, v * 18, period: 18, octaves: 3, seed: 115)
            let g = min(1, max(0.35, 0.45 + 0.7 * (n - 0.4) + 0.25 * (swirl - 0.5)))
            return SIMD3(1, g, 1)
        }
    }

    /// Faint unevenness of a hand-trowelled slab (long, low waves and fine grain).
    static func floorNormal() -> TextureAsset {
        TextureGen.normalMap(name: "house.floor.normal", width: 512, texelSize: 3.0 / 512, strength: 1) { u, v in
            Noise.tileableFBM(u * 5, v * 5, period: 5, octaves: 4, seed: 116) * 0.0025
                + Noise.tileableFBM(u * 60, v * 60, period: 60, octaves: 2, seed: 117) * 0.0002
        }
    }

    /// Rougher board-marked concrete for the cantilever beams, the pad edge and curbs.
    static func roughConcreteAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.concrete.rough", width: 512) { u, v in
            let n = Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 5, seed: 121)
            let board = 0.04 * sin(v * 2 * .pi * 16) + 0.05 * (Noise.tileable(0.5, v * 16, period: 16, seed: 122) - 0.5)
            let k: Float = 0.82 + 0.25 * (n - 0.5) + board
            return SIMD4(SIMD3<Float>(0.40, 0.385, 0.36) * k, 1)
        }
    }

    // MARK: Pool

    /// 1-inch blue glass mosaic of the waterline band (uvs in metres; 1 m repeat), grout lines,
    /// per-tile shade variation.
    static func poolTileAlbedo() -> TextureAsset {
        let tiles: Float = 40   // 25 mm tiles
        return TextureGen.color(name: "house.pool.tile", width: 1024) { u, v in
            let tx = Int(floor(u * tiles)), ty = Int(floor(v * tiles))
            let gu = lineDistance(u, tiles) * tiles, gv = lineDistance(v, tiles) * tiles
            if min(gu, gv) < 0.06 { return SIMD4(0.55, 0.57, 0.56, 1) }
            let r = Hash.unit(tx, ty, 5)
            let deep = lin(22, 92, 138), light = lin(54, 140, 176)
            let c = deep + (light - deep) * r
            return SIMD4(c, 1)
        }
    }

    static func poolTileNormal() -> TextureAsset {
        let tiles: Float = 40
        return TextureGen.normalMap(name: "house.pool.tile.normal", width: 1024, texelSize: 1.0 / 1024, strength: 1) { u, v in
            let gu = lineDistance(u, tiles) * tiles, gv = lineDistance(v, tiles) * tiles
            let e = min(gu, gv)
            return e < 0.06 ? -0.0012 : -0.0012 * max(0, 1 - (e - 0.06) / 0.08)
        }
    }

    /// White marcite plaster of the pool shell with a faint mottling.
    static func poolPlasterAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.pool.plaster", width: 512) { u, v in
            let n = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 5, seed: 131)
            let k: Float = 0.92 + 0.12 * (n - 0.5)
            return SIMD4(SIMD3<Float>(0.56, 0.62, 0.64) * k, 1)
        }
    }

    // MARK: Steel and paint

    /// Painted steel: orange-peel micro texture for the satin enamel.
    static func paintNormal() -> TextureAsset {
        TextureGen.normalMap(name: "house.paint.normal", width: 256, texelSize: 0.5 / 256, strength: 1) { u, v in
            Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 3, seed: 141) * 0.00008
        }
    }

    /// Faint shade variation for painted steel and gypsum (uvs in metres; 2 m repeat).
    static func paintAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.paint.albedo", width: 256) { u, v in
            let n = Noise.tileableFBM(u * 4, v * 4, period: 4, octaves: 4, seed: 142)
            let k: Float = 0.96 + 0.07 * (n - 0.5)
            return SIMD4(k, k, k, 1)
        }
    }

    /// Light grey roofing gravel seen from above (1 m repeat).
    static func gravelAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.gravel", width: 512) { u, v in
            // Voronoi-like pebbles: nearest of a few jittered points per cell.
            let cells: Float = 48
            let cx = floor(u * cells), cy = floor(v * cells)
            var best: Float = 9, id = 0
            for dy in -1...1 {
                for dx in -1...1 {
                    let ix = Int(cx) + dx, iy = Int(cy) + dy
                    let wx = ((ix % 48) + 48) % 48, wy = ((iy % 48) + 48) % 48
                    let px = (Float(ix) + Hash.unit(wx, wy, 1)) / cells
                    let py = (Float(iy) + Hash.unit(wx, wy, 2)) / cells
                    let d = simd_distance(SIMD2(u, v), SIMD2(px, py))
                    if d < best { best = d; id = wx * 97 + wy }
                }
            }
            let shade = 0.55 + 0.5 * Hash.unit(id, 3)
            let edge: Float = best * cells > 0.48 ? 0.55 : 1
            let tint = SIMD3<Float>(0.42, 0.40, 0.37) + SIMD3(0.06, 0.04, 0.02) * Hash.unit(id, 4)
            return SIMD4(tint * shade * edge, 1)
        }
    }

    // MARK: Wood, fabric, rugs, stone

    /// Philippine mahogany veneer: warm red-brown with straight grain along u (1 m repeat).
    static func woodAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.wood.mahogany", width: 512) { u, v in
            let warp = Noise.tileableFBM(u * 2, v * 8, period: 8, octaves: 3, seed: 151) * 0.6
            let g = sin((v * 90 + warp * 6) * 2 * .pi) * 0.5 + 0.5
            let fine = Noise.tileable(u * 6, v * 300, period: 300, seed: 152)
            let k: Float = 0.78 + 0.22 * g * g + 0.1 * (fine - 0.5)
            return SIMD4(lin(118, 58, 36) * k, 1)
        }
    }

    /// Open-pore grain of the veneer under a satin lacquer: shallow grooves along the grain.
    static func woodNormal() -> TextureAsset {
        TextureGen.normalMap(name: "house.wood.normal", width: 512, texelSize: 1.0 / 512, strength: 1) { u, v in
            let warp = Noise.tileableFBM(u * 2, v * 8, period: 8, octaves: 3, seed: 151) * 0.6
            let g = sin((v * 90 + warp * 6) * 2 * .pi) * 0.5 + 0.5
            let pores = Noise.tileable(u * 6, v * 300, period: 300, seed: 152)
            return -0.00012 * g * g - 0.00008 * max(0, pores - 0.6)
        }
    }

    /// Satin lacquer gloss: smoother on the flat of the grain, duller in the pores and where hands wear it.
    static func woodORM() -> TextureAsset {
        TextureGen.orm(name: "house.wood.orm", width: 256) { u, v in
            let wear = Noise.tileableFBM(u * 3, v * 3, period: 3, octaves: 3, seed: 153)
            let pores = Noise.tileable(u * 6, v * 300, period: 300, seed: 152)
            return SIMD3(1, min(1, 0.7 + 0.35 * wear + 0.3 * max(0, pores - 0.6)), 1)
        }
    }

    /// Upholstery weave (0.25 m repeat): a fine basket weave as a normal map.
    static func weaveNormal() -> TextureAsset {
        TextureGen.normalMap(name: "house.weave.normal", width: 256, texelSize: 0.25 / 256, strength: 1) { u, v in
            let n: Float = 64
            let a = sin(u * n * 2 * .pi) * 0.5 + 0.5, b = sin(v * n * 2 * .pi) * 0.5 + 0.5
            let checker = (Int(floor(u * n)) + Int(floor(v * n))) % 2 == 0
            return (checker ? a : b) * 0.0004
        }
    }

    static func weaveAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.weave.albedo", width: 256) { u, v in
            let n = Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 3, seed: 161)
            let s = Noise.tileable(u * 128, v * 128, period: 128, seed: 162)
            let k: Float = 0.9 + 0.1 * (n - 0.5) + 0.12 * (s - 0.5)
            return SIMD4(k, k, k, 1)
        }
    }

    /// Dark shaggy rug: long fibre clumps (1 m repeat), near-black brown with lighter tips.
    static func shagAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.rug.shag", width: 512) { u, v in
            let clump = Noise.tileable(u * 90, v * 90, period: 90, seed: 171)
            let n = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 3, seed: 172)
            let k: Float = 0.55 + 0.75 * clump * clump + 0.2 * (n - 0.5)
            return SIMD4(lin(46, 36, 28) * k, 1)
        }
    }

    static func shagNormal() -> TextureAsset {
        TextureGen.normalMap(name: "house.rug.shag.normal", width: 512, texelSize: 1.0 / 512, strength: 1) { u, v in
            Noise.tileable(u * 90, v * 90, period: 90, seed: 171) * 0.004
        }
    }

    /// Flat-woven earthy rug (dining, bedroom): sage, Jamaica brown and oatmeal bands with a weave.
    static func flatRugAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.rug.flat", width: 512) { u, v in
            let bands: [SIMD3<Float>] = [lin(150, 140, 112), lin(104, 112, 86), lin(92, 64, 44), lin(150, 140, 112), lin(176, 166, 140)]
            let t = v * 10
            var c = bands[Int(floor(t)) % bands.count]
            let border = min(min(u, 1 - u), min(v, 1 - v))
            if border < 0.04 { c = lin(64, 46, 34) }
            let w: Float = (Int(floor(u * 160)) + Int(floor(v * 160))) % 2 == 0 ? 0.94 : 1.04
            let n = Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 2, seed: 181)
            return SIMD4(c * w * (0.92 + 0.16 * n), 1)
        }
    }

    /// Ashlar stone of the raised fire-box: irregular courses with mortar (1 m repeat).
    static func stoneAlbedo() -> TextureAsset {
        TextureGen.color(name: "house.stone", width: 512) { u, v in
            let courses: Float = 8
            let row = Int(floor(v * courses))
            let len: Float = 3 + Float(row % 3)
            let off = Hash.unit(row, 7)
            let x = u * len + off
            let col = Int(floor(x))
            let fx = x - floor(x), fy = v * courses - floor(v * courses)
            let mortar = min(min(fx, 1 - fx) / len, min(fy, 1 - fy) / courses)
            if mortar < 0.004 { return SIMD4(lin(120, 112, 100), 1) }
            let s = Hash.unit(col + 31 * row, row, 9)
            let n = Noise.tileableFBM(u * 16, v * 16, period: 16, octaves: 3, seed: 191)
            let base = lin(118, 104, 88) + (lin(160, 146, 126) - lin(118, 104, 88)) * s
            return SIMD4(base * (0.85 + 0.3 * n), 1)
        }
    }

    // MARK: Luminous ceiling

    /// The hanging plastic illuminated ceiling: diffuser panels in a light metal grid
    /// (2 × 3 panels per m², used as both the panel's emissive texture and the rect light's texture).
    static func luminousCeiling() -> TextureAsset {
        TextureGen.color(name: "house.luminous.ceiling", width: 256, height: 384, srgb: false) { u, v in
            // 6 × 9 panels over 3.84 × 6.0 m: ~0.64 × 0.67 m each.
            let gu = lineDistance(u, 6) * 6, gv = lineDistance(v, 9) * 9
            let e = min(gu, gv)
            if e < 0.02 { return SIMD4(0.18, 0.18, 0.18, 1) }
            // Tubes behind the diffuser: brighter stripes along v.
            let tube = 0.85 + 0.15 * cos(u * 6 * 2 * .pi * 2)
            let edge = 0.9 + 0.1 * smoothstep(0.02, 0.12, e)
            let k = tube * edge
            return SIMD4(k, k, k, 1)
        }
    }

    /// Flat colour swatch used by small parts (white texture fallback avoided; kept for completeness).
    static func white(name: String) -> TextureAsset {
        TextureGen.color(name: name, width: 4) { _, _ in SIMD4(1, 1, 1, 1) }
    }
}
