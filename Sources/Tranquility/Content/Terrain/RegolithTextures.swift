import DemoKit
import Foundation
import Nightfall
import simd

/// Tiling detail for the regolith below the mesh's resolution, generated in code.
///
///   - Near (cells ≤ 2.5 cm): a 2 m tile at ~1 mm per texel: fine powder grain,
///     clods of 2-8 mm, a crumbly crust broken along irregular cracks, and
///     micro-craters of 1-6 cm (the 5878 close-up).
///   - Far (cells ≥ 5 cm): a self-similar crater field, N(>D) ∝ D^-2 like the real
///     equilibrium population, so it looks the same at every scale; each mesh level
///     maps it over 256 of its own cells, carrying the craters the mesh is too coarse
///     for (half a cell to a few cells across).
enum RegolithTextures {
    struct Set {
        var nearNormal: TextureAsset
        var nearAlbedo: TextureAsset
        var farNormal: TextureAsset
        var farAlbedo: TextureAsset
    }

    /// Mean of the albedo detail textures (the material's base colour divides it out).
    static let albedoMean: Float = 0.85

    static func make(size: Int = 2048, seed: UInt32 = 7) -> Set {
        var near: (TextureAsset, TextureAsset)!
        var far: (TextureAsset, TextureAsset)!
        DispatchQueue.concurrentPerform(iterations: 2) { k in
            if k == 0 { near = makeNear(size: size, seed: seed) } else { far = makeFar(size: size, seed: seed &+ 101) }
        }
        return Set(nearNormal: near.0, nearAlbedo: near.1, farNormal: far.0, farAlbedo: far.1)
    }

    /// A periodic height field with crater and bump stamping.
    struct Field {
        let n: Int
        var h: [Float]
        var tone: [Float]
        init(n: Int) { self.n = n; h = [Float](repeating: 0, count: n * n); tone = [Float](repeating: 0, count: n * n) }

        /// A crater (heights in texels) centred at (cx, cy) of radius r texels.
        mutating func crater(_ cx: Float, _ cy: Float, _ r: Float, depth: Float, rim: Float, crest: Float, reach: Float, bright: Float) {
            let shape = CraterShape(depth: depth, rim: rim, crest: crest, reach: reach)
            let ext = Int(ceil(r * reach)) + 1
            let x0 = Int(floor(cx)) - ext, y0 = Int(floor(cy)) - ext
            for y in y0...(y0 + 2 * ext) {
                for x in x0...(x0 + 2 * ext) {
                    let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy
                    let rr = sqrt(dx * dx + dy * dy) / r
                    if rr >= reach { continue }
                    let i = ((y % n + n) % n) * n + ((x % n + n) % n)
                    h[i] += shape.profile(rr)
                    if bright != 0 && rr < 1.5 { tone[i] += bright * (1 - TMath.smoothstep(0.8, 1.5, rr)) }
                }
            }
        }

        /// A rounded bump (a clod).
        mutating func bump(_ cx: Float, _ cy: Float, _ r: Float, height: Float, tone t: Float) {
            let ext = Int(ceil(r)) + 1
            let x0 = Int(floor(cx)) - ext, y0 = Int(floor(cy)) - ext
            for y in y0...(y0 + 2 * ext) {
                for x in x0...(x0 + 2 * ext) {
                    let dx = Float(x) + 0.5 - cx, dy = Float(y) + 0.5 - cy
                    let q = (dx * dx + dy * dy) / (r * r)
                    if q >= 1 { continue }
                    let i = ((y % n + n) % n) * n + ((x % n + n) % n)
                    let f = (1 - q) * (1 - q)
                    h[i] += height * f
                    tone[i] += t * f
                }
            }
        }
    }

    static func makeNear(size n: Int, seed: UInt32) -> (TextureAsset, TextureAsset) {
        let texel: Float = 2.0 / Float(n)          // metres per texel
        var f = Field(n: n)
        var rng = SplitMix(seed: UInt64(seed) &* 77)
        // Micro-craters 1-6 cm, equilibrium density, mostly subdued.
        let area = Float(2 * 2)
        let count = Int(0.034 / (0.01 * 0.01) * area * 0.75)
        for _ in 0..<count {
            let d = 0.01 / sqrt(1 - 0.96 * rng.unit())        // 1 cm … 5 cm
            let r = d / 2 / texel
            let fresh = rng.unit() < 0.15
            let depth = r * (fresh ? 0.35 : 0.12 + 0.12 * rng.unit())
            f.crater(rng.unit() * Float(n), rng.unit() * Float(n), r, depth: depth, rim: depth * (fresh ? 0.2 : 0.05),
                     crest: fresh ? 0.1 : 0.8, reach: fresh ? 2 : 1.5, bright: fresh ? 0.05 : 0)
        }
        // Clods: 2-8 mm lumps of caked soil, a few per cm² … sparser for the big ones.
        let clods = Int(area * 9000)
        for _ in 0..<clods {
            let d = 0.002 / pow(1 - 0.93 * rng.unit(), 0.45)
            let r = d / 2 / texel
            f.bump(rng.unit() * Float(n), rng.unit() * Float(n), r, height: r * (0.25 + 0.35 * rng.unit()), tone: (rng.unit() - 0.4) * 0.15)
        }
        // Crust cracks and powder grain.
        let period = 16
        f.h.withUnsafeMutableBufferPointer { hb in
            f.tone.withUnsafeMutableBufferPointer { tb in
                let hp = hb.baseAddress!, tp = tb.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    for x in 0..<n {
                        let u = (Float(x) + 0.5) / Float(n), v = (Float(y) + 0.5) / Float(n)
                        let crack = cellEdge(u * Float(period), v * Float(period), period: period, seed: seed)
                        let undul = Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 4, seed: seed &+ 5) - 0.5
                        let grain = Noise.tileable(u * 700, v * 700, period: 700, seed: seed &+ 9) - 0.5
                        let i = y * n + x
                        hp[i] += -1.2 * (1 - TMath.smoothstep(0.0, 0.05, crack)) + undul * 6 + grain * 0.5
                        tp[i] += grain * 0.25 + (Noise.tileable(u * 300, v * 300, period: 300, seed: seed &+ 11) - 0.5) * 0.18
                            - 0.05 * (1 - TMath.smoothstep(0, 0.05, crack))
                    }
                }
            }
        }
        return finish(f, name: "regolith.near", strength: 0.9)
    }

    static func makeFar(size n: Int, seed: UInt32) -> (TextureAsset, TextureAsset) {
        var f = Field(n: n)
        var rng = SplitMix(seed: UInt64(seed) &* 131)
        // Diameters 4 … 120 texels; N(>D) = 0.034 D^-2 per texel², times 1.2 for saturation.
        let area = Float(n * n)
        let dmin: Float = 4, dmax: Float = 120
        let count = Int(1.2 * 0.034 * area * (1 / (dmin * dmin) - 1 / (dmax * dmax)))
        for _ in 0..<count {
            let u = rng.unit()
            let d = 1 / sqrt(1 / (dmin * dmin) - u * (1 / (dmin * dmin) - 1 / (dmax * dmax)))
            let kind = rng.unit()
            let crater = CraterPopulation.makeCrater(centre: .zero, diameter: d, kind: kind, a: rng.unit(), b: rng.unit(), c: rng.unit(), e: rng.unit())
            let s = crater.shape
            f.crater(rng.unit() * Float(n), rng.unit() * Float(n), d / 2, depth: s.depth, rim: s.rim, crest: s.crest, reach: s.reach,
                     bright: crater.freshness > 0.6 ? 0.08 : 0)
        }
        f.h.withUnsafeMutableBufferPointer { hb in
            f.tone.withUnsafeMutableBufferPointer { tb in
                let hp = hb.baseAddress!, tp = tb.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    for x in 0..<n {
                        let u = (Float(x) + 0.5) / Float(n), v = (Float(y) + 0.5) / Float(n)
                        let i = y * n + x
                        hp[i] += (Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 5, seed: seed &+ 3) - 0.5) * 3
                        tp[i] += (Noise.tileableFBM(u * 16, v * 16, period: 16, octaves: 4, seed: seed &+ 4) - 0.5) * 0.12
                    }
                }
            }
        }
        return finish(f, name: "regolith.far", strength: 1.0)
    }

    /// Distance to the nearest edge between jittered cells (periodic), for cracks.
    static func cellEdge(_ x: Float, _ y: Float, period: Int, seed: UInt32) -> Float {
        let ix = Int(floor(x)), iy = Int(floor(y))
        var d1: Float = 9, d2: Float = 9
        for dy in -1...1 {
            for dx in -1...1 {
                let cx = ix + dx, cy = iy + dy
                let wx = ((cx % period) + period) % period, wy = ((cy % period) + period) % period
                var st = TMath.hash(Int32(wx), Int32(wy), seed)
                let px = Float(cx) + TMath.next(&st), py = Float(cy) + TMath.next(&st)
                let d = (px - x) * (px - x) + (py - y) * (py - y)
                if d < d1 { d2 = d1; d1 = d } else if d < d2 { d2 = d }
            }
        }
        return (sqrt(d2) - sqrt(d1)) * 0.5
    }

    /// Height field (texel units) → tangent-space normal map; tone → albedo detail (mean `albedoMean`).
    static func finish(_ f: Field, name: String, strength: Float) -> (TextureAsset, TextureAsset) {
        let n = f.n
        let normal = TextureGen.normalMap(name: name + ".normal", width: n, texelSize: 1, strength: strength) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            return f.h[y * n + x]
        }
        let albedo = TextureGen.color(name: name + ".albedo", width: n) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            let k = albedoMean * (1 + f.tone[y * n + x])
            return SIMD4(k, k, k, 1)
        }
        return (normal, albedo)
    }
}
