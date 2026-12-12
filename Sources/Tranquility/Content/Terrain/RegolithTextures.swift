import DemoKit
import Foundation
import Nightfall
import simd

/// Tiling detail for the regolith below the mesh's resolution, generated in code.
///
///   - Near (cells ≤ 2.5 cm): a 2 m tile at ~1 mm per texel: fine powder grain,
///     clods of 2-8 mm, lumpy powder, and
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
        // Micro-craters 1-5 cm: a few per cent of the equilibrium count (about 20 per m²), nearly
        // all degraded to soft dimples. At full density they pocked the soil like a sponge.
        let area = Float(2 * 2)
        let count = Int(0.034 / (0.01 * 0.01) * area * 0.75 * 0.06)
        for _ in 0..<count {
            let d = 0.01 / sqrt(1 - 0.96 * rng.unit())        // 1 cm … 5 cm
            let r = d / 2 / texel
            let fresh = rng.unit() < 0.08
            let depth = r * (fresh ? 0.2 : 0.05 + 0.06 * rng.unit())
            f.crater(rng.unit() * Float(n), rng.unit() * Float(n), r, depth: depth, rim: depth * (fresh ? 0.12 : 0.02),
                     crest: fresh ? 0.4 : 1.5, reach: fresh ? 1.8 : 1.5, bright: fresh ? 0.03 : 0)
        }
        // Clods: 2-8 mm lumps of caked soil, about one per cm² … sparser for the big ones.
        let clods = Int(area * 4300)
        for _ in 0..<clods {
            let d = 0.002 / pow(1 - 0.93 * rng.unit(), 0.45)
            let r = d / 2 / texel
            f.bump(rng.unit() * Float(n), rng.unit() * Float(n), r, height: r * (0.18 + 0.24 * rng.unit()), tone: (rng.unit() - 0.4) * 0.08)
        }
        // Grains of 1-2 mm: many small sharp bumps, lighter or darker than the powder.
        for _ in 0..<Int(area * 11000) {
            let r = (0.5 + 0.7 * rng.unit()) * 0.001 / texel
            f.bump(rng.unit() * Float(n), rng.unit() * Float(n), r, height: r * (0.12 + 0.22 * rng.unit()), tone: (rng.unit() - 0.5) * 0.08)
        }
        // A sparse population of small pebbles, distinct from the soft powder
        // and clods. Keep albedo quiet: most contrast comes from relief in the sun.
        for _ in 0..<Int(area * 150) {
            let r = (0.0015 + 0.0035 * pow(rng.unit(), 2)) / texel
            f.bump(rng.unit() * Float(n), rng.unit() * Float(n), r,
                   height: r * (0.35 + 0.3 * rng.unit()), tone: -0.035 * rng.unit())
        }
        // Powder grain at 1-3 texels and a soft lumpy undulation (no crust polygons: the
        // reference frames show none at this scale, only clods and the odd pit).
        f.h.withUnsafeMutableBufferPointer { hb in
            f.tone.withUnsafeMutableBufferPointer { tb in
                let hp = hb.baseAddress!, tp = tb.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    for x in 0..<n {
                        let u = (Float(x) + 0.5) / Float(n), v = (Float(y) + 0.5) / Float(n)
                        let undul = Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 5, seed: seed &+ 5) - 0.5
                        let lumps = Noise.tileableFBM(u * 64, v * 64, period: 64, octaves: 3, seed: seed &+ 7) - 0.5
                        let grain = Noise.tileable(u * 700, v * 700, period: 700, seed: seed &+ 9) - 0.5
                        let i = y * n + x
                        let white = Float(TMath.hash(UInt32(i) &* 2_654_435_761 ^ seed) >> 8) / 16_777_216 - 0.5
                        hp[i] += undul * 8 + lumps * 1.25 + grain * 0.14 + white * 0.025
                        tp[i] += grain * 0.035 + white * 0.008 + (Noise.tileable(u * 300, v * 300, period: 300, seed: seed &+ 11) - 0.5) * 0.035
                    }
                }
            }
        }
        // The crevices between clods and grains darker, their tops lighter: millimetre relief the
        // bounce light cannot resolve. In the stage's shadow, lit only from the sunlit ground
        // round it, the normal map's relief does not show and this is all the texture the soil
        // has (without it the shadowed soil read as smooth clay). In the sun it deepens the grain a
        // little. Up to ±20 % in tone, the relief measured against its mean over 7 texels (±8 %
        // did not show in the shadow).
        let relief = boxBlur(f.h, n: n, radius: 3)
        for i in f.h.indices {
            let c = f.h[i] - relief[i]
            f.tone[i] += 0.2 * max(-1, min(1, c / 0.2))
        }
        return finish(f, name: "regolith.near", strength: 0.9)
    }

    /// A periodic box blur of an n × n field (2r + 1 texels square), separable.
    static func boxBlur(_ a: [Float], n: Int, radius r: Int) -> [Float] {
        var tmp = [Float](repeating: 0, count: n * n)
        var out = [Float](repeating: 0, count: n * n)
        let w = 1 / Float(2 * r + 1)
        a.withUnsafeBufferPointer { src in
            tmp.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    for x in 0..<n {
                        var sum: Float = 0
                        for k in -r...r { sum += s[y * n + (x + k + n) % n] }
                        d[y * n + x] = sum * w
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBufferPointer { dst in
                let s = src.baseAddress!, d = dst.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    for x in 0..<n {
                        var sum: Float = 0
                        for k in -r...r { sum += s[((y + k + n) % n) * n + x] }
                        d[y * n + x] = sum * w
                    }
                }
            }
        }
        return out
    }

    static func makeFar(size n: Int, seed: UInt32) -> (TextureAsset, TextureAsset) {
        var f = Field(n: n)
        var rng = SplitMix(seed: UInt64(seed) &* 131)
        // Diameters 4 … 28 texels (half a cell to 3.5 cells: anything larger is geometry, and
        // larger normal-only bowls band into concentric rings in an 8-bit normal map);
        // N(>D) = 0.034 D^-2 per texel², thinned to a quarter like the geometric population
        // (a full-density field reads as pimples at every distance).
        let area = Float(n * n)
        let dmin: Float = 4, dmax: Float = 28
        let count = Int(0.25 * 0.034 * area * (1 / (dmin * dmin) - 1 / (dmax * dmax)))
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
                        // Lumps and grain down to the texel: the soil stays granular out to where the
                        // mesh takes over, instead of turning to smooth plaster.
                        let lumps = Noise.tileableFBM(u * 256, v * 256, period: 256, octaves: 2, seed: seed &+ 5) - 0.5
                        let grain = Noise.tileable(u * 700, v * 700, period: 700, seed: seed &+ 6) - 0.5
                        hp[i] += (Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 5, seed: seed &+ 3) - 0.5) * 2 + lumps * 0.35 + grain * 0.12
                        tp[i] += (Noise.tileableFBM(u * 16, v * 16, period: 16, octaves: 4, seed: seed &+ 4) - 0.5) * 0.12 + grain * 0.15
                    }
                }
            }
        }
        return finish(f, name: "regolith.far", strength: 1.0)
    }

    /// Height field (texel units) → tangent-space normal map; tone → albedo detail (mean `albedoMean`).
    static func finish(_ f: Field, name: String, strength: Float) -> (TextureAsset, TextureAsset) {
        let n = f.n
        let normal = TextureGen.normalMap(name: name + ".normal", width: n, texelSize: 1, strength: strength) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            return f.h[y * n + x]
        }
        // Both detail textures average exactly `albedoMean`, so the near and far materials
        // meet without a step in brightness.
        let toneMean = f.tone.reduce(0, +) / Float(f.tone.count)
        let albedo = TextureGen.color(name: name + ".albedo", width: n) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            let k = albedoMean * (1 + f.tone[y * n + x] - toneMean)
            return SIMD4(k, k, k, 1)
        }
        return (normal, albedo)
    }
}
