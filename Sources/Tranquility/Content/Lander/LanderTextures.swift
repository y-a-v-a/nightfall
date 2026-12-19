import CoreGraphics
import CoreText
import DemoKit
import Foundation
import Metal
import Nightfall
import simd

/// Procedural textures for the descent stage. Tiling textures take texel-centre
/// coordinates u, v in [0, 1); geometry sets uvs so one repeat is 0.5 m (foil)
/// or 1 m (black blanket, aluminium).
enum LanderTextures {
    @inline(__always) static func lin(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
        SIMD3(ColorMath.srgbToLinear(Float(r) / 255), ColorMath.srgbToLinear(Float(g) / 255), ColorMath.srgbToLinear(Float(b) / 255))
    }

    // MARK: Foil (aluminised Kapton and Mylar), one repeat = `foilRepeat`

    /// Metres of film per repeat of the foil maps (the films' sheets lay their uvs at 1 / this per
    /// metre, `LanderKit.filmStyle`). A metre, so a 1-2 m panel shows its long wrinkles once or
    /// twice, not a 0.5 m tile of them four times over.
    static let foilRepeat: Float = 1

    /// One long soft wrinkle or one sharp crease of the film (metres within a repeat).
    struct FoilFold {
        var c: SIMD2<Float>
        var t: SIMD2<Float>, n: SIMD2<Float>
        var halfLength: Float, width: Float, amp: Float
        /// A crease: a sharp crest with soft flanks; otherwise a soft Gaussian swell.
        var sharp: Bool
    }

    /// The film's relief over one repeat (`foilRepeat`, wrapping), as the descent stage's Kapton
    /// was laid on: sheets taped down in rectangular panels, each pressed into LARGE soft wrinkles,
    /// 12-55 cm long and 2-9 cm across, roughly parallel (running along v, the panels' height, within
    /// ~15°, the direction wandering slowly over the repeat), a few sharp crease lines running
    /// across them in any direction, and a faint crinkle. Gentle: wrinkles tilt the film by 1-3°,
    /// creases by up to ~6°, the crinkle by ~1°. (At 2-6° the wrinkles drew long dark and light
    /// stripes on the shaded faces.)
    ///
    /// (History: hand-crinkled facets of 1-12 cm tilted 6-14° (a Voronoi tiling, blob-like cells)
    /// showed in shade as camouflage: each facet mirrored the black sky or the bright ground, and
    /// as cork and bark where the crinkle was strong; a few metres off the mips averaged them into
    /// flat orange paint. Long wrinkles along the panel tilt the film mostly sideways, which in
    /// shade keeps each reflection at the same height above or below the horizon: a calm tone,
    /// with elongated highlights along the wrinkles in sun; and they are large enough to show the
    /// same way from 2 m and from 25 m.)
    static let foilFolds: [FoilFold] = {
        var rng = ContentRNG(seed: 0xF011D)
        var folds: [FoilFold] = []
        let L = foilRepeat
        // Soft wrinkles: mostly ridges (the film puckers out), log-distributed lengths.
        for _ in 0..<120 {
            let c = SIMD2(rng.unit(), rng.unit()) * L
            let drift = 0.22 * sin(2 * .pi * (c.x / L + 0.3)) + 0.12 * sin(2 * .pi * (c.y / L) * 2 + 1.1)
            let a: Float = rng.chance(0.85) ? .pi / 2 + drift + 0.2 * rng.gauss() : rng.range(0, .pi)
            let len = 0.12 * pow(0.55 / 0.12, pow(rng.unit(), 1.4)) * L
            let width = min(max(len * rng.range(0.07, 0.12), 0.01), 0.045)
            let slope = rng.range(0.02, 0.05)
            let sign: Float = rng.chance(0.65) ? 1 : -1
            let t = SIMD2(cos(a), sin(a))
            folds.append(FoilFold(c: c, t: t, n: SIMD2(-t.y, t.x), halfLength: len / 2, width: width,
                                  amp: sign * slope * width / 0.86, sharp: false))
        }
        // A few sharp creases, long, in any direction.
        for _ in 0..<9 {
            let c = SIMD2(rng.unit(), rng.unit()) * L
            let a = rng.range(0, .pi)
            let len = rng.range(0.25, 0.75) * L
            let width = rng.range(0.02, 0.05)
            let slope = rng.range(0.06, 0.11)
            let t = SIMD2(cos(a), sin(a))
            folds.append(FoilFold(c: c, t: t, n: SIMD2(-t.y, t.x), halfLength: len / 2, width: width,
                                  amp: (rng.chance(0.5) ? 1 : -1) * slope * width / 2, sharp: true))
        }
        return folds
    }()

    /// Height (m) of one fold at offset `d` (m, wrapped) from its centre.
    @inline(__always) static func foldHeight(_ f: FoilFold, _ d: SIMD2<Float>) -> Float {
        let along = abs(simd_dot(d, f.t)) / f.halfLength
        guard along < 1 else { return 0 }
        let x = simd_dot(d, f.n)
        let taper = 1 - CrinkleField.smooth((along - 0.3) / 0.7)
        if f.sharp {
            // Crest rounded over ~1.5 mm, flanks easing out to nothing at `width`.
            let r: Float = 0.0015
            let s = sqrt(x * x + r * r) - r, sw = sqrt(f.width * f.width + r * r) - r
            guard s < sw else { return 0 }
            let k = 1 - s / sw
            return f.amp * k * k * taper
        }
        let q = x / f.width
        guard q * q < 9 else { return 0 }
        return f.amp * exp(-q * q) * taper
    }

    /// The crumple of the film over one repeat (wrapping): `coarse`, long straight creases (5-35 cm,
    /// their flanks 0.8-4 cm wide, tilted 0.7-1.7°) crossing every which way, so the film between them
    /// breaks into flat polygonal facets 1-5 cm across; `fine`, the crinkle of thin film handled
    /// and pressed down, facets of 1-5 mm tilted 4-7°. Summed tents (`CrinkleField`)
    /// have planar sides and sharp crests: each facet throws its own crisp glint of the sun, as
    /// metallised Kapton does, where soft Gaussian wrinkles alone (the old map) shaded like paper
    /// or cloth. (Short tents, as many as long ones, dented the film like hammered copper.)
    /// (History: facets of 1-12 cm at 6-14° made camouflage blotches in shade; facets this
    /// small break the tone at the crinkle's scale, a few pixels in the hero views. With the
    /// coarse facets at 2-5° and the fine at 2-4°, the shaded faces lit only by the ground still
    /// broke into orange and brown blotches 5-20 cm across, each coarse facet mirroring the bright
    /// ground or the black sky: rust or camouflage (a shaded vertical face seen from eye height
    /// mirrors the horizon, so a degree of tilt flips a facet between the two; at 1-3° the
    /// close-ups still did). Now the tilt is in the millimetre crinkle,
    /// which glints close up and averages, a few metres off, into the even sheen of a metal film.)
    ///
    /// Now the tilt is in the coarse facets again, but as crinkle: straight creases 3-14 cm long
    /// crossing every which way, the film between them flat facets of 1-4 cm tilted 3-8° from
    /// their neighbours, under a glossy lobe (`foilGloss`). The millimetre crinkle stays, faint
    /// (1.5-3°). Each facet is a small mirror: in the sun a scatter of sharp, broken glints, in
    /// shade a mosaic of small bright reflections of the sunlit ground beside dark ones of the black
    /// sky, at the crinkle's scale. The millimetre crinkle at 4-7° made the sunlit film a gold
    /// glitter of tiny flakes close up ("wood shavings", earthrise), and with the broad
    /// billows and the soft 0.28 lobe the shaded film read as diffuse brown blotches (rust, or
    /// camouflage) with no sharp reflections in it; the folds and swells under the facets are
    /// now gentle (`foilHeight`).
    static let foilCrumple: (coarse: CrinkleField, fine: CrinkleField) = {
        var rng = ContentRNG(seed: 0xC2A4)
        let L = foilRepeat
        let coarse = CrinkleField(size: SIMD2(L, L), density: 1800, width: 0.006...0.03, length: 0.03...0.14,
                                  slope: 0.04...0.09, rng: &rng, period: SIMD2(L, L), sizeSkew: 1.3)
        // Dense and faint, overlapping into one fine texture: as 16 000 isolated tents a metre at 4-7°
        // each showed close up as its own short stroke, a litter of flakes.
        let fine = CrinkleField(size: SIMD2(L, L), density: 45000, width: 0.001...0.004, length: 0.003...0.012,
                                slope: 0.015...0.03, rng: &rng, period: SIMD2(L, L))
        return (coarse, fine)
    }()

    /// The film's height (m) over one repeat, n × n texels: `foilFolds`, slow swells, the crumple
    /// (`foilCrumple`) and a faint crinkle.
    static func foilHeight(n: Int) -> [Float] {
        let L = foilRepeat
        let folds = foilFolds
        // Bucket the folds (and their wrapped copies) on a coarse grid.
        let cells = 10
        let cell = L / Float(cells)
        var buckets = [[Int]](repeating: [], count: cells * cells)
        for (i, f) in folds.enumerated() {
            let reach = f.halfLength + (f.sharp ? f.width : 3 * f.width) + cell * 0.75
            for cy in 0..<cells {
                for cx in 0..<cells {
                    var d = SIMD2((Float(cx) + 0.5) * cell, (Float(cy) + 0.5) * cell) - f.c
                    d -= L * SIMD2((d.x / L).rounded(), (d.y / L).rounded())
                    if simd_length(d) < reach { buckets[cy * cells + cx].append(i) }
                }
            }
        }
        var rng = ContentRNG(seed: 0xC41C)
        let crinkle = CrinkleField(size: SIMD2(L, L), density: 700, width: 0.004...0.014, length: 0.012...0.045,
                                   slope: 0.008...0.02, rng: &rng, period: SIMD2(L, L))
        // Swells 20-50 cm across: waves with whole wave numbers per repeat (2-5), so it tiles.
        var waves: [(k: SIMD2<Float>, phase: Float, amp: Float)] = []
        while waves.count < 12 {
            let k = SIMD2(Float(rng.int(11) - 5), Float(rng.int(11) - 5))
            let len = simd_length(k)
            guard len >= 2, len <= 5.5 else { continue }
            waves.append((k, rng.range(0, 2 * .pi), 1 / len))
        }
        // RMS slope of the swells ~0.012.
        let norm = 1 / sqrt(waves.reduce(0) { $0 + $1.amp * $1.amp * 0.5 })
        let swell: Float = 0.012 * L / (2 * .pi) * 0.25
        let crumple = foilCrumple
        var h = [Float](repeating: 0, count: n * n)
        h.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                let v = (Float(y) + 0.5) / Float(n) * L
                for x in 0..<n {
                    let u = (Float(x) + 0.5) / Float(n) * L
                    let p = SIMD2(u, v)
                    var s: Float = 0
                    let bucket = buckets[min(cells - 1, Int(v / cell)) * cells + min(cells - 1, Int(u / cell))]
                    for i in bucket {
                        let f = folds[i]
                        var d = p - f.c
                        d -= L * SIMD2((d.x / L).rounded(), (d.y / L).rounded())
                        s += foldHeight(f, d)
                    }
                    var w: Float = 0
                    for wv in waves { w += wv.amp * sin(2 * .pi * (wv.k.x * u + wv.k.y * v) / L + wv.phase) }
                    // The film was crumpled more in some places than in others: smoother stretches
                    // between harder-crushed ones, over 20-50 cm, so a panel is not one even texture.
                    let crush = 0.75 + 0.5 * Noise.tileableFBM(u / L * 3, v / L * 3, period: 3, octaves: 2, seed: 0xC2A5)
                    // (The folds and swells at 40 %, then 20 %: their 10-50 cm tilts mirrored sky
                    // or ground across whole stretches of a shaded panel, the blotches; at 40 %
                    // the plaque close-up still showed rounded patches 5-10 cm across.)
                    base[y * n + x] = 0.2 * (s + swell * norm * w) + crinkle.height(p) + crush * crumple.coarse.height(p)
                        + (0.5 + 0.5 * crush) * crumple.fine.height(p)
                }
            }
        }
        return h
    }

    /// The slope of the film (d height / d u, d height / d v: metres per metre) per texel over one
    /// repeat (n × n, wrapping), from `foilHeight`.
    static func foilSlopeField(n: Int) -> [SIMD2<Float>] {
        slopeField(foilHeight(n: n), n: n, texel: foilRepeat / Float(n))
    }

    /// Central-difference slopes of an n × n height field (`texel` metres apart, wrapping).
    static func slopeField(_ h: [Float], n: Int, texel: Float) -> [SIMD2<Float>] {
        var s = [SIMD2<Float>](repeating: .zero, count: n * n)
        s.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                for x in 0..<n {
                    let l = y * n + (x + n - 1) % n, r = y * n + (x + 1) % n
                    let d = ((y + n - 1) % n) * n + x, u = ((y + 1) % n) * n + x
                    base[y * n + x] = SIMD2(h[r] - h[l], h[u] - h[d]) / (2 * texel)
                }
            }
        }
        return s
    }

    /// Roughness of the film where its relief is resolved: 0.29-0.35, varying over a few
    /// centimetres. Half a century of ultraviolet has dulled the Kapton: a sheen that shows the
    /// wrinkles as soft elongated highlights rather than a mirror of the ground and the sky (at
    /// 0.15-0.33 over sharp facets each facet in shade still mirrored one or the other; at
    /// 0.22-0.28 over the long wrinkles the shaded faces still showed dappled, leaf-like blotches of
    /// sky and sunlit ground; with the wrinkles at 0.8 (`LanderMaterials`) the sunlit panels keep
    /// their long highlights). (Broad patches of gloss made broad patches of crisp and blurred
    /// reflection: blotches.)
    ///
    /// Then 0.17-0.25 over the crumple (`foilCrumple`): thin metallised film is glossy, and its
    /// crisp facets need a sharp lobe to glint; the blotches above came from tilts 10-30 cm across,
    /// which the crumple breaks into facets of a few centimetres.
    ///
    /// Now 0.24-0.32: a shaded vertical panel seen from eye height mirrors the horizon, and with a
    /// lobe of ~2° every degree of tilt in the sheet's billows flipped it between the black sky and
    /// the bright ground (orange and brown blotches in the plaque close-up); the steeper millimetre
    /// crinkle (`foilCrumple.fine`) still glints in the sun through this lobe.
    ///
    /// Now 0.16-0.22: the tilts are in facets of 1-4 cm (`foilCrumple`), so a sharp lobe draws
    /// each facet's reflection crisp and the tone breaks up at that scale, not in blotches.
    static func foilGloss(_ u: Float, _ v: Float) -> Float {
        let n = Noise.tileableFBM(u * 16, v * 16, period: 16, octaves: 3, seed: 11)
        return min(max(0.19 + 0.03 * (n - 0.5) * 2, 0.16), 0.22)
    }

    /// Toksvig-filtered roughness: GGX α² of a texel grows by the spread of the unit normals it
    /// averages (a von Mises-Fisher fit to their mean length |n̄|: κ = (3|n̄| - |n̄|³)/(1 - |n̄|²),
    /// slope variance 1/κ per axis, α² += 2/κ), so crinkles smaller than a pixel widen the
    /// highlight instead of sparkling. Returns the (perceptual) roughness.
    static func toksvig(meanNormalLength len: Float, alpha2: Float) -> Float {
        let l = min(max(len, 1e-3), 1)
        guard l < 0.99999 else { return sqrt(sqrt(alpha2)) }
        let kappa = (3 * l - l * l * l) / (1 - l * l)
        return sqrt(sqrt(alpha2 + 2 / kappa))
    }

    /// Unit normals and their rgba8 pixels from a slope field (same conventions as
    /// TextureGen.normalMap: +v is +row).
    static func normalPixels(_ slope: [SIMD2<Float>]) -> (normals: [SIMD3<Float>], pixels: [UInt8]) {
        var normals = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: slope.count)
        var npx = [UInt8](repeating: 255, count: slope.count * 4)
        for i in slope.indices {
            let g = slope[i]
            let nn = simd_normalize(SIMD3<Float>(-g.x, -g.y, 1))
            normals[i] = nn
            npx[i * 4] = UInt8((nn.x * 0.5 + 0.5) * 255 + 0.5)
            npx[i * 4 + 1] = UInt8((nn.y * 0.5 + 0.5) * 255 + 0.5)
            npx[i * 4 + 2] = UInt8((nn.z * 0.5 + 0.5) * 255 + 0.5)
        }
        return (normals, npx)
    }

    /// An ORM texture (r = occlusion 1, g = roughness on a material roughness of 1, b = metallic 1)
    /// over n × n `normals` whose resolved roughness is `roughness` per texel, with every mip
    /// built here: each level's roughness Toksvig-filtered from the normals it covers.
    /// `metallic` (optional, per texel) goes in blue, box-averaged down the mips.
    static func filteredORM(name: String, normals: [SIMD3<Float>], roughness: [Float], metallic: [Float]? = nil, n: Int) -> TextureAsset {
        // Level 0: the resolved roughness. Then 2 × 2 sums of normals and α² down to 1 × 1.
        var sumN = normals
        var sumA2 = roughness.map { $0 * $0 * $0 * $0 }
        var sumM = metallic ?? []
        var levels: [[UInt8]] = []
        var w = n, count: Float = 1
        while true {
            var px = [UInt8](repeating: 255, count: w * w * 4)
            for i in 0..<(w * w) {
                let len = simd_length(sumN[i]) / count
                let r = toksvig(meanNormalLength: len, alpha2: sumA2[i] / count)
                px[i * 4 + 1] = UInt8(min(max(r, 0), 1) * 255 + 0.5)
                if !sumM.isEmpty { px[i * 4 + 2] = UInt8(min(max(sumM[i] / count, 0), 1) * 255 + 0.5) }
            }
            levels.append(px)
            guard w > 1 else { break }
            let w2 = w / 2
            var nN = [SIMD3<Float>](repeating: .zero, count: w2 * w2), nA = [Float](repeating: 0, count: w2 * w2)
            var nM = [Float](repeating: 0, count: sumM.isEmpty ? 0 : w2 * w2)
            for y in 0..<w2 {
                for x in 0..<w2 {
                    let a = 2 * y * w + 2 * x, b = a + w
                    nN[y * w2 + x] = sumN[a] + sumN[a + 1] + sumN[b] + sumN[b + 1]
                    nA[y * w2 + x] = sumA2[a] + sumA2[a + 1] + sumA2[b] + sumA2[b + 1]
                    if !sumM.isEmpty { nM[y * w2 + x] = sumM[a] + sumM[a + 1] + sumM[b] + sumM[b + 1] }
                }
            }
            sumN = nN; sumA2 = nA; sumM = nM; w = w2; count *= 4
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            return TextureAsset(name: name, width: n, height: n, format: .rgba8Unorm, pixels: levels[0])
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        let t = device.makeTexture(descriptor: d)!
        t.label = name
        for (k, px) in levels.enumerated() where k < t.mipmapLevelCount {
            let lw = max(1, n >> k)
            px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, lw, lw), mipmapLevel: k, withBytes: $0.baseAddress!,
                                           bytesPerRow: lw * 4) }
        }
        return TextureAsset(name: name, texture: t)
    }

    /// How far each texel of an n × n height field lies below its neighbourhood (a Gaussian-ish
    /// blur of `radius` texels, wrapping), in units of the field's RMS of that: > 0 down a crease
    /// or a valley between facets, < 0 along a ridge.
    static func cavity(_ h: [Float], n: Int, radius: Int) -> [Float] {
        let blur = boxBlur(h, n: n, radius: radius, passes: 2)
        var c = [Float](repeating: 0, count: n * n)
        var ss: Float = 0
        for i in c.indices { c[i] = blur[i] - h[i]; ss += c[i] * c[i] }
        let sigma = max(sqrt(ss / Float(c.count)), 1e-9)
        for i in c.indices { c[i] /= sigma }
        return c
    }

    /// The foil's normal map, its ORM (r = occlusion, g = roughness on a material roughness
    /// of 1, b = metallic) and its base-colour multiplier, all over one repeat of the film
    /// (`foilHeight`). The normal map and ORM are `size` square (2048 over a metre: ~0.5 mm a
    /// texel, for the close views) so their mips line up. The normal map's mips are
    /// the hardware's box filter (the mean of the normals, as `toksvig` assumes); the ORM's are
    /// built here, each level's roughness Toksvig-filtered from the normals it covers. Under the
    /// night work lamps the unfiltered crinkle sparkled: at 10-20 m one pixel covers a few
    /// centimetres of film, and with the mean normal and the old sharp 0.1-0.25 roughness every
    /// pixel whose few crinkles faced the lamp lit up on its own.
    ///
    /// The base colour (half size) darkens the film down its creases (`cavity`, `foilCreaseShade`):
    /// a crease of thin film is a fold the light reaches less of and that reflects some of what it
    /// gets onto the film beside it; with a faint film unevenness and the odd fingerprint.
    static func foilMaps(size n: Int = 2048) -> (normal: TextureAsset, orm: TextureAsset, albedo: TextureAsset) {
        let height = foilHeight(n: n)
        let slope = slopeField(height, n: n, texel: foilRepeat / Float(n))
        let (normals, npx) = normalPixels(slope)
        let normal = TextureAsset(name: "lander.foil.normal", width: n, height: n, format: .rgba8Unorm, pixels: npx)
        var gloss = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n { gloss[y * n + x] = foilGloss((Float(x) + 0.5) / Float(n), (Float(y) + 0.5) / Float(n)) }
        }
        let orm = filteredORM(name: "lander.foil.orm", normals: normals, roughness: gloss, n: n)
        // Creases over ~3 mm and the valleys between facets over ~1.5 cm.
        let fine = cavity(height, n: n, radius: max(1, n / 512)), broad = cavity(height, n: n, radius: max(1, n / 128))
        let m = n / 2
        var apx = [UInt8](repeating: 255, count: m * m * 4)
        for y in 0..<m {
            for x in 0..<m {
                var k: Float = 0
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                    let i = (2 * y + dy) * n + 2 * x + dx
                    let c = foilCreaseShade.fine * min(max(fine[i] - 0.5, 0), 3) + foilCreaseShade.broad * min(max(broad[i], 0), 3)
                    k += exp(-c) / 4
                }
                let u = (Float(x) + 0.5) / Float(m), v = (Float(y) + 0.5) / Float(m)
                let film = Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 2, seed: 22)
                let smudge = Noise.tileableFBM(u * 12 + 3, v * 12, period: 12, octaves: 3, seed: 23)
                var c = SIMD3<Float>(repeating: (0.95 + 0.05 * film) * k)
                if smudge > 0.78 { c *= SIMD3(0.96, 0.95, 0.94) }
                let i = (y * m + x) * 4
                for j in 0..<3 { apx[i + j] = UInt8(ColorMath.linearToSrgb(min(max(c[j], 0), 1)) * 255 + 0.5) }
            }
        }
        let albedo = TextureAsset(name: "lander.foil.albedo", width: m, height: m, format: .rgba8Unorm_srgb, pixels: apx)
        return (normal, orm, albedo)
    }

    /// The wrapped films' roughness where their wrinkles are resolved (`wrapFilmMaps`).
    static let wrapFilmGloss: Float = 0.15

    /// Film wrapped tight round a strut (`LanderMaterials.goldWrap`, `silverWrap`), over one
    /// repeat (`foilRepeat`; u round the tube, v along it): pulled taut along the strut, so its
    /// creases are long straight wrinkles mostly along the tube (2-20 cm long, a few millimetres to
    /// two centimetres across, tilted 3-8°), a few crossing them where the film was folded over at
    /// the wrap's overlap, over a faint crinkle, under a glossy lobe (0.13-0.17). Each wrinkle's
    /// flank mirrors a long, sharp streak of the sunlit ground or the black sky along the strut, as
    /// on the struts in AS11-40-5927. (The panels' hand-crumpled film, with its dark creases, on
    /// a 15 cm tube read as cork or speckled bark.)
    static func wrapFilmMaps(size n: Int = 1024) -> (normal: TextureAsset, orm: TextureAsset) {
        let L = foilRepeat
        var rng = ContentRNG(seed: 0xA7F1)
        let wrinkles = CrinkleField(size: SIMD2(L, L), density: 700, width: 0.004...0.02, length: 0.02...0.2,
                                    slope: 0.06...0.14, rng: &rng, period: SIMD2(L, L), direction: SIMD2(1, 0),
                                    directionBias: 0.75, sizeSkew: 1.2)
        let fine = CrinkleField(size: SIMD2(L, L), density: 9000, width: 0.001...0.004, length: 0.004...0.02,
                                slope: 0.01...0.025, rng: &rng, period: SIMD2(L, L), direction: SIMD2(1, 0), directionBias: 0.5)
        var h = [Float](repeating: 0, count: n * n)
        h.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                let v = (Float(y) + 0.5) / Float(n) * L
                for x in 0..<n {
                    let p = SIMD2((Float(x) + 0.5) / Float(n) * L, v)
                    base[y * n + x] = wrinkles.height(p) + fine.height(p)
                }
            }
        }
        let slope = slopeField(h, n: n, texel: L / Float(n))
        let (normals, npx) = normalPixels(slope)
        let normal = TextureAsset(name: "lander.wrapfilm.normal", width: n, height: n, format: .rgba8Unorm, pixels: npx)
        var gloss = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                let g = Noise.tileableFBM(Float(x) / Float(n) * 8, Float(y) / Float(n) * 8, period: 8, octaves: 2, seed: 31)
                gloss[y * n + x] = wrapFilmGloss + 0.02 * (g - 0.5) * 2
            }
        }
        let orm = filteredORM(name: "lander.wrapfilm.orm", normals: normals, roughness: gloss, n: n)
        return (normal, orm)
    }

    /// Log-albedo per RMS of `cavity` down the film's creases (`fine`, over ~3 mm, above half an
    /// RMS) and in the valleys between its facets (`broad`, over ~1.5 cm).
    static let foilCreaseShade = (fine: Float(0.22), broad: Float(0.05))

    // MARK: Footpad cover: crumpled gold film, dusted with the soil thrown up at landing

    /// The pad maps span this many metres of pad coordinates (x, z about the socket, centred): the
    /// 0.94 m pad sits inside the uv disc of radius 0.5, so a pad may turn them any way.
    static let padSpan: Float = 0.96

    /// The crumple of the pads' film (pad coordinates + `padSpan` / 2, not wrapping): crushed at
    /// landing far harder than the stage's hanging panels: long straight creases crossing into
    /// facets 1-7 cm across tilted 11-26°, finely crinkled over them. A dish lying nearly flat
    /// under a 14° sun mirrors the black sky; only facets tilted this far catch the sun and the
    /// bright ground, so the film glints and breaks up like the struts' wraps. (Tilted 4-10°, under
    /// a haze of dust, it mirrored the sky over most of the dish and read as mustard paint.)
    static let padCrumple: (coarse: CrinkleField, fine: CrinkleField) = {
        var rng = ContentRNG(seed: 0x9AD5)
        let S = SIMD2<Float>(padSpan, padSpan)
        let coarse = CrinkleField(size: S, density: 420, width: 0.01...0.05, length: 0.05...0.28, slope: 0.2...0.48, rng: &rng,
                                  sizeSkew: 1.3)
        let fine = CrinkleField(size: S, density: 6000, width: 0.002...0.008, length: 0.006...0.025, slope: 0.06...0.13, rng: &rng)
        return (coarse, fine)
    }()

    /// The pad cover's relief (m) at pad point p: the crumple.
    static func padHeight(_ p: SIMD2<Float>) -> Float {
        let q = p + padSpan / 2
        return padCrumple.coarse.height(q) + padCrumple.fine.height(q)
    }

    /// The broad part of the relief, for the cover's mesh (1.2-2 cm cells): the coarse crumple
    /// averaged over a ring 1.2 cm round p, so the mesh carries the big folds, not their aliases.
    static func padMeshHeight(_ p: SIMD2<Float>) -> Float {
        let q = p + padSpan / 2
        var s = padCrumple.coarse.height(q)
        for k in 0..<6 {
            let a = Float(k) * .pi / 3
            s += padCrumple.coarse.height(q + SIMD2(cos(a), sin(a)) * 0.012)
        }
        return s / 7
    }

    /// The side (an angle in the maps' pad coordinates) the pad slid to: the soil lies thickest
    /// there and heaps against the rim. Each pad turns the maps to point it down-range
    /// (`LanderGear.padCover`).
    static let padDustSide: Float = 0.6

    /// The soil heaped against the inside of the rim on the side the pad slid to, 0…1 at pad point
    /// p: a crescent ~6 cm wide hugging the lip, fading out ±60° round, its inner edge wavy.
    static func padHeap(_ p: SIMD2<Float>) -> Float {
        let r = simd_length(p)
        var dth = atan2(p.y, p.x) - padDustSide
        dth -= 2 * .pi * (dth / (2 * .pi)).rounded()
        let wave = 0.014 * Noise.fbm(dth * 4, 1.3, octaves: 3, seed: 0x4EA9)
        let across = CrinkleField.smooth((r - 0.385 + wave) / 0.06)
        let along = exp(-dth * dth / (2 * 0.5 * 0.5))
        return across * along
    }

    /// How thick the soil thrown up at landing lies on the pad at pad point p (0 or less clean
    /// film, 1 and more film buried; `padDustCover`), `cavity` how far the film lies below its
    /// neighbourhood (RMS units): heavy towards the rim, where the soil the pad dug into splashed
    /// over it, more on the side it slid to and heaped against the rim there (`padHeap`); thin
    /// towards the socket, which the engine's blast scoured; caught in the creases; patchy over
    /// 8 cm and grainy at the finest scale, so it thins out over centimetres into a scatter of
    /// grains instead of ending at an edge.
    static func padDust(_ p: SIMD2<Float>, cavity: Float) -> Float {
        let r = simd_length(p)
        let dth = atan2(p.y, p.x) - padDustSide
        let rim = pow(CrinkleField.smooth((r - 0.15) / 0.31), 1.5)
        let lean = 1 + 0.35 * cos(dth)
        let patches = Noise.fbm(p.x / 0.08, p.y / 0.08, octaves: 4, seed: 0x5A1D)
        let grain = Noise.fbm(p.x / 0.0025, p.y / 0.0025, octaves: 2, seed: 0x5A1E)
        return 0.7 * rim * lean + 0.25 * patches + 0.1 * min(max(cavity, 0), 3) + 1.2 * padHeap(p) + 0.12 * grain - 0.12
    }

    /// How much of the film the soil hides at thickness d (`padDust`): none below 0.1, all above
    /// 0.9, smoothly between. (Soil cut at one thickness, alpha-tested, made hard painted islands.)
    @inline(__always) static func padDustCover(_ d: Float) -> Float {
        CrinkleField.smooth((d - 0.1) / 0.8)
    }

    /// The soil on the pads (linear): the defaultLit film is lit by Lambert's law, darker than the
    /// regolith model at a low sun, so this is lighter than the soil's own 0.16 × its tint
    /// would be under it, to look the same grey.
    static let padSoil = SIMD3<Float>(0.17, 0.164, 0.154)

    struct PadMaps {
        var normal: TextureAsset
        var orm: TextureAsset
        /// Gold film, darker down the creases, blending to the grey soil where the dust lies.
        var albedo: TextureAsset
    }

    /// The pad cover's maps over `padSpan` (`size` square for the relief, half that for the
    /// colour): the crumple (`padHeight`), flattened where the soil fills it; the film glossy
    /// (0.18, Toksvig-filtered) and metal (0.88: an eighth of diffuse gold, the film's haze, so
    /// facets mirroring the black sky keep a gold floor), dulling to matte, non-metallic soil as the dust
    /// thickens (`padDust`, `padDustCover`): a blend, with no edge anywhere. One set for the four
    /// pads, each turning it its own way.
    static func padMaps(size n: Int = 2048) -> PadMaps {
        var h = [Float](repeating: 0, count: n * n)
        h.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                for x in 0..<n {
                    let p = (SIMD2(Float(x), Float(y)) + 0.5) / Float(n) * padSpan - padSpan / 2
                    base[y * n + x] = padHeight(p)
                }
            }
        }
        let texel = padSpan / Float(n)
        let fine = cavity(h, n: n, radius: max(1, n / 384)), broad = cavity(h, n: n, radius: max(1, n / 96))
        var cover = [Float](repeating: 0, count: n * n)
        cover.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                for x in 0..<n {
                    let i = y * n + x
                    let p = (SIMD2(Float(x), Float(y)) + 0.5) / Float(n) * padSpan - padSpan / 2
                    base[i] = padDustCover(padDust(p, cavity: 0.5 * fine[i] + broad[i]))
                }
            }
        }
        // The soil fills the creases: the relief under it flattens.
        var slope = slopeField(h, n: n, texel: texel)
        for i in slope.indices { slope[i] *= 1 - 0.8 * cover[i] }
        let (normals, npx) = normalPixels(slope)
        var rough = [Float](repeating: 0, count: n * n), metal = rough
        for i in rough.indices {
            let s = cover[i].squareRoot()
            rough[i] = 0.18 + 0.82 * s
            metal[i] = 0.88 * (1 - s)
        }
        let ormAsset = filteredORM(name: "lander.pad.orm", normals: normals, roughness: rough, metallic: metal, n: n)
        let m = n / 2
        var albedo = [UInt8](repeating: 255, count: m * m * 4)
        let gold = SIMD3<Float>(0.68, 0.47, 0.15)
        for y in 0..<m {
            for x in 0..<m {
                var shade: Float = 0, c: Float = 0
                for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                    let i = (2 * y + dy) * n + 2 * x + dx
                    let k = 0.26 * min(max(fine[i] - 0.5, 0), 3) + 0.12 * min(max(broad[i], 0), 3)
                    shade += exp(-k) / 4
                    c += cover[i] / 4
                }
                let p = (SIMD2(Float(x), Float(y)) + 0.5) / Float(m) * padSpan - padSpan / 2
                // The soil mottled, darker down the creases it fills.
                let mott = 0.6 * Noise.fbm(p.x / 0.02, p.y / 0.02, octaves: 3, seed: 0x5A1F)
                    + 0.4 * Noise.fbm(p.x / 0.003, p.y / 0.003, octaves: 2, seed: 0x5A20)
                let soil = padSoil * (1 + 0.18 * mott) * (0.8 + 0.2 * shade)
                let col = gold * shade * (1 - c) + soil * c
                let i = (y * m + x) * 4
                for k in 0..<3 { albedo[i + k] = UInt8(ColorMath.linearToSrgb(min(max(col[k], 0), 1)) * 255 + 0.5) }
            }
        }
        return PadMaps(normal: TextureAsset(name: "lander.pad.normal", width: n, height: n, format: .rgba8Unorm, pixels: npx),
                       orm: ormAsset,
                       albedo: TextureAsset(name: "lander.pad.albedo", width: m, height: m, format: .rgba8Unorm_srgb, pixels: albedo))
    }

    // MARK: Black blanket (black Kapton, painted Inconel), one repeat = 1 m

    /// The black blanket's relief over one repeat (n × n texels, metres, wrapping): `soft`, the
    /// buckles and long folds, mostly running across the panel (the blanket was pressed round the
    /// structure and hangs between its fastener rows), rounded off by a ~1.7 cm blur because the film over 25
    /// layers of Mylar does not take sharp creases; `fine`, a scatter of small sharper crinkles
    /// where it was handled and a faint grain.
    static let blackRelief: (n: Int, soft: [Float], fine: [Float]) = {
        let n = 512
        var rng = ContentRNG(seed: 0xB1AC)
        let buckle = CrinkleField(size: SIMD2(1, 1), density: 90, width: 0.03...0.16, length: 0.1...0.45,
                                  slope: 0.06...0.16, rng: &rng, period: SIMD2(1, 1), direction: SIMD2(0, 1), directionBias: 0.9)
        let crinkle = CrinkleField(size: SIMD2(1, 1), density: 240, width: 0.008...0.03, length: 0.03...0.1,
                                   slope: 0.05...0.16, rng: &rng, period: SIMD2(1, 1))
        let folds = blackFolds
        var soft = [Float](repeating: 0, count: n * n), fine = soft
        for y in 0..<n {
            for x in 0..<n {
                let p = SIMD2((Float(x) + 0.5) / Float(n), (Float(y) + 0.5) / Float(n))
                soft[y * n + x] = buckle.height(p) + folds.height(p)
                fine[y * n + x] = 0.4 * crinkle.height(p) + 0.0012 * Noise.tileableFBM(p.x * 10, p.y * 10, period: 10, octaves: 3, seed: 31)
                    + 0.00004 * Noise.tileable(p.x * 200, p.y * 200, period: 200, seed: 32)
            }
        }
        soft = boxBlur(soft, n: n, radius: max(1, n / 64), passes: 3)
        return (n, soft, fine)
    }()

    /// The long folds of the black blanket (one repeat, wrapping): creases 25-80 cm long, three in
    /// four running across the panel within ~15°, ridges and valleys; in the relief and in the tone.
    static let blackFolds: CrinkleField = {
        var rng = ContentRNG(seed: 0xF01D)
        return CrinkleField(size: SIMD2(1, 1), density: 26,
                            width: 0.03...0.1, length: 0.25...0.8, slope: 0.08...0.15, rng: &rng, period: SIMD2(1, 1),
                            direction: SIMD2(0, 1), directionBias: 0.75)
    }()

    /// Separable box blur, wrapping, `passes` times (3 passes ≈ a Gaussian of σ ≈ radius).
    static func boxBlur(_ src: [Float], n: Int, radius r: Int, passes: Int) -> [Float] {
        // A running sum along each row, then each column (the same sums as a loop over the window).
        var a = src
        let inv = 1 / Float(2 * r + 1)
        func pass(_ src: [Float], _ dst: inout [Float], stride: Int, step: Int) {
            src.withUnsafeBufferPointer { sb in
                dst.withUnsafeMutableBufferPointer { db in
                    let s0 = sb.baseAddress!, d0 = db.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: n) { line in
                        let o = line * stride
                        var s: Float = 0
                        for k in -r...r { s += s0[o + ((k % n + n) % n) * step] }
                        for x in 0..<n {
                            d0[o + x * step] = s * inv
                            s += s0[o + ((x + r + 1) % n) * step] - s0[o + ((x - r + n * (r / n + 1)) % n) * step]
                        }
                    }
                }
            }
        }
        var tmp = a
        for _ in 0..<passes {
            pass(a, &tmp, stride: n, step: 1)
            pass(tmp, &a, stride: 1, step: n)
        }
        return a
    }

    /// The black blanket's wrinkles as a normal map (`blackRelief`), mostly tilting the film up and
    /// down: at the material's normal scale they break its sheen close up without blotching it
    /// under a raking lamp (where a small tilt makes a large change); the folds read by `blackAlbedo`.
    static func blackNormal(size: Int = 512) -> TextureAsset {
        let r = blackRelief, n = r.n
        return TextureGen.normalMap(name: "lander.black.normal", width: size, texelSize: 1 / Float(size), strength: 1) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            return r.soft[y * n + x] + r.fine[y * n + x]
        }
    }

    /// Log-albedo weights of the folds in `blackTone`: the soft shade down a valley (`valley`, its
    /// width `line` × the fold's, 1.5-3.5 cm) and the broader band round it, the faint lift along a
    /// ridge. Kept soft: the pillows and seams are geometry now (`Blanket.Pillows`), the tone
    /// only supports them; the earlier 1.1 / 0.35 lines, 1-2 cm wide, read as scratches close up.
    static let foldTone = (valley: Float(0.45), band: Float(0.4), ridge: Float(0.1), line: Float(0.35))

    /// The black blanket's tone (log of the albedo factor) over one repeat: a soft shade down each
    /// valley crease of `blackFolds` and a faint lift along each ridge (`foldTone`), the small
    /// crinkles' relief below/above its neighbourhood a little darker/lighter, and slow patches of
    /// duller film. That holds whatever the light: under the low sun behind the camera, where
    /// tilted wrinkles hardly change the shading, and under a lamp raking the panel, where they
    /// change it a lot (the normal map is kept gentle, so they do not blotch there).
    static let blackTone: (n: Int, logk: [Float]) = {
        let r = blackRelief, n = r.n
        let local = boxBlur(r.fine, n: n, radius: n / 64, passes: 2)
        var hp = [Float](repeating: 0, count: n * n)
        var ss: Float = 0
        for i in hp.indices { hp[i] = r.fine[i] - local[i]; ss += hp[i] * hp[i] }
        let sigma = max(sqrt(ss / Float(hp.count)), 1e-6)
        // Log-albedo weights: valley line and band, ridge line, crinkles (per σ), slow patches.
        let cv: Float = Self.foldTone.valley, cb: Float = Self.foldTone.band, cr: Float = Self.foldTone.ridge
        let cf: Float = 0.1, cl: Float = 0.3
        var logk = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                let p = SIMD2((Float(x) + 0.5) / Float(n), (Float(y) + 0.5) / Float(n))
                var l: Float = 0
                for f in blackFolds.folds {
                    var d = p - f.c
                    d.x -= d.x.rounded(); d.y -= d.y.rounded()
                    let across = abs(simd_dot(d, f.n)), along = abs(simd_dot(d, f.t)) / f.halfLength
                    let w = min(max(Self.foldTone.line * f.width, 0.015), 0.035)
                    let bw = 0.45 * f.width
                    guard across < max(3 * w, 2.5 * bw), along < 1 else { continue }
                    let win = along < 0.55 ? 1 : 1 - CrinkleField.smooth((along - 0.55) / 0.45)
                    let line = exp(-(across / w) * (across / w)) * win
                    let band = exp(-(across / bw) * (across / bw)) * win
                    l += f.amp < 0 ? -cv * line - cb * band : cr * line + 0.5 * cb * band
                }
                l += cf * min(max(hp[y * n + x] / sigma, -3), 3)
                l += cl * (Noise.tileableFBM(p.x * 4, p.y * 4, period: 4, octaves: 3, seed: 53) - 0.5) * 2
                logk[y * n + x] = l
            }
        }
        return (n, logk)
    }()

    /// `blackTone` as a texture: exp(tone) scaled so the brightest texel is 1; the material's base
    /// colour is divided by `blackAlbedoMean`, so the film's mean albedo stays as set.
    static func blackAlbedo(size: Int = 512) -> TextureAsset {
        let t = blackTone, n = t.n
        let top = t.logk.max() ?? 0
        return TextureGen.color(name: "lander.black.albedo", width: size) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            return SIMD4(SIMD3(repeating: exp(t.logk[y * n + x] - top)), 1)
        }
    }

    /// Mean of `blackAlbedo` (linear).
    static let blackAlbedoMean: Float = {
        let t = blackTone
        let top = t.logk.max() ?? 0
        return t.logk.reduce(0) { $0 + exp($1 - top) } / Float(t.logk.count)
    }()

    /// Roughness multiplier, 0.8–1 (on the material's 0.85: 0.68–0.85). Matte film, rougher where dust and
    /// handling scuffed it.
    static func blackORM(size: Int = 256) -> TextureAsset {
        TextureGen.orm(name: "lander.black.orm", width: size) { u, v in
            let n = Noise.tileableFBM(u * 7, v * 7, period: 7, octaves: 4, seed: 51)
            let scuff = Noise.tileableFBM(u * 3 + 0.3, v * 3, period: 3, octaves: 3, seed: 52)
            var g = 0.78 + 0.25 * n
            if scuff > 0.6 { g += 0.5 * (scuff - 0.6) }
            return SIMD3(1, min(max(g, 0.8), 1), 1)
        }
    }

    // MARK: Quilted black blanket, one repeat = two pitches × two rows of its lattice

    /// The quilt's nominal lattice (m): the standoffs `pitch` apart along a row, rows `step`
    /// apart (`Pillows`, `Blanket.Style.black`); a sheet's own differ by a few per cent.
    static let quiltLattice = (pitch: Float(0.3), step: Float(0.21))

    /// `quiltGeometry` where the stitching actually runs: it was sewn by hand over a lofted
    /// blanket, so its lines wander by up to ~8 mm and the diamonds come out uneven (tileable, so
    /// the tile still repeats). (Ruled straight, the lattice read as a CG diamond grid.)
    static func quiltSewnGeometry(_ s: Float, _ t: Float) -> (stitch: Float, along: Float, tie: Float, angle: Float, tieID: Int) {
        let ws = s + 0.012 * (Noise.tileableFBM(s * 4, t * 4, period: 4, octaves: 3, seed: 93) - 0.5) * 2
        let wt = t + 0.016 * (Noise.tileableFBM(s * 4 + 7, t * 4, period: 4, octaves: 3, seed: 94) - 0.5) * 2
        return quiltGeometry(ws - ws.rounded(.down), wt - wt.rounded(.down))
    }

    /// What the quilt texture shows at tile point (s, t) ∈ [0, 1)², the tile two pitches by two
    /// rows (lattice a = 2s, b = 2t; standoffs at whole b, and whole a for even b, half for odd):
    /// the distance (m) to the nearest stitch line and how far along it, and the distance to the
    /// nearest tie-down point and the direction from it.
    static func quiltGeometry(_ s: Float, _ t: Float) -> (stitch: Float, along: Float, tie: Float, angle: Float, tieID: Int) {
        let (P, S) = quiltLattice
        let a = 2 * s, b = 2 * t
        let f1 = a - 0.5 * b, f2 = a + 0.5 * b
        let d1 = abs(f1 - f1.rounded()), d2 = abs(f2 - f2.rounded())
        let k = P * S / sqrt(0.25 * P * P + S * S)
        let along = b * sqrt(0.25 * P * P + S * S)
        var best = Float.greatestFiniteMagnitude, ang: Float = 0, id = 0
        let b0 = Int(b.rounded())
        for bb in (b0 - 1)...(b0 + 1) {
            let shift: Float = ((bb % 2) + 2) % 2 == 1 ? 0.5 : 0
            let a0 = Int((a - shift).rounded())
            for aa in (a0 - 1)...(a0 + 1) {
                let d = SIMD2((a - (Float(aa) + shift)) * P, (b - Float(bb)) * S)
                let l = simd_length(d)
                if l < best {
                    best = l; ang = atan2(d.y, d.x)
                    id = (((aa * 2 + (shift > 0 ? 1 : 0)) % 4) + 4) % 4 + 4 * (((bb % 2) + 2) % 2)
                }
            }
        }
        return (min(d1, d2) * k, along, best, ang, id)
    }

    /// The quilted black blanket's albedo, normal and ORM maps over one tile (`quiltGeometry`):
    /// fine stitch lines along the diamonds between the tie-downs, grey thread in 5 mm stitches
    /// sunk in a shallow groove, the faintest dip where two lines cross; between them the black
    /// film (a touch warm), faintly crinkled, a semi-gloss sheen. At the hero views' 4-9 mm a
    /// pixel the stitching reads as thin lines on a flat stitched thermal blanket. (A grey button
    /// at every tie-down in a puckered dimple, over 3-5 cm cushions, read as tufted sofa
    /// upholstery.)
    static func quiltMaps(size n: Int = 1024) -> (albedo: TextureAsset, normal: TextureAsset, orm: TextureAsset) {
        let (P, S) = quiltLattice
        var rng = ContentRNG(seed: 0x9017)
        let crinkle = CrinkleField(size: SIMD2(1, 1), density: 140, width: 0.012...0.05, length: 0.03...0.14,
                                   slope: 0.008...0.025, rng: &rng, period: SIMD2(1, 1))
        // Each of the tile's 8 tie-downs puckers its own way.
        let puckers = (0..<8).map { _ in (count: 6 + rng.int(4), phase: rng.range(0, 2 * .pi), depth: rng.range(0.6, 1.0)) }
        var h = [Float](repeating: 0, count: n * n)
        var albedo = [UInt8](repeating: 255, count: n * n * 4)
        var ormFull = [SIMD3<Float>](repeating: .zero, count: n * n)
        let film = SIMD3<Float>(0.029, 0.022, 0.016)
        let texel = 2 * P / Float(n)
        h.withUnsafeMutableBufferPointer { hb in
            albedo.withUnsafeMutableBufferPointer { ab in
                ormFull.withUnsafeMutableBufferPointer { ob in
                    let hp = hb.baseAddress!, ap = ab.baseAddress!, op = ob.baseAddress!
                    DispatchQueue.concurrentPerform(iterations: n) { y in
                        let t = (Float(y) + 0.5) / Float(n)
                        for x in 0..<n {
                            let s = (Float(x) + 0.5) / Float(n)
                            let g = quiltSewnGeometry(s, t)
                            let pk = puckers[g.tieID]
                            // How plainly the thread shows: pulled into the film in places, dusted over
                            // in others, here and there a stretch of stitches missing.
                            let show = CrinkleField.smooth((Noise.tileableFBM(s * 10, t * 10, period: 10, octaves: 2, seed: 95) - 0.3) / 0.35)
                            // Height (m): crinkle, the groove and its thread, the pucker, the button.
                            var height = 0.5 * crinkle.height(SIMD2(s, t)) * P
                            let groove = exp(-(g.stitch / 0.004) * (g.stitch / 0.004))
                            height -= 0.0007 * groove
                            let dashPhase = (g.along / 0.0065).truncatingRemainder(dividingBy: 1)
                            let dash = CrinkleField.smooth((0.62 - abs(dashPhase - 0.4) * 1.6) / 0.12)
                            let thread = CrinkleField.smooth((0.0008 - g.stitch) / texel + 0.5) * dash * (0.1 + 0.9 * show)
                            height += 0.00035 * thread * (1 - g.stitch / 0.0009)
                            let rr = g.tie
                            height -= 0.0004 * exp(-(rr / 0.012) * (rr / 0.012)) * pk.depth
                            hp[y * n + x] = height

                            // Albedo (linear): film, a little darker down the groove; grey thread.
                            let tone = 1 + 0.08 * (Noise.tileableFBM(s * 6, t * 6, period: 6, octaves: 3, seed: 91) - 0.5) * 2
                            var c = film * tone * (1 - 0.18 * groove * (0.5 + 0.5 * show))
                            c = c * (1 - thread) + SIMD3(0.038, 0.037, 0.035) * thread
                            let i = (y * n + x) * 4
                            for k in 0..<3 { ap[i + k] = UInt8(ColorMath.linearToSrgb(min(max(c[k], 0), 1)) * 255 + 0.5) }
                            // ORM: occlusion, roughness, metallic.
                            var o = SIMD3<Float>(1 - 0.1 * groove, 0.8, 0.85)
                            o = o * (1 - thread) + SIMD3(0.9, 0.95, 0) * thread
                            op[y * n + x] = o
                        }
                    }
                }
            }
        }
        var npx = [UInt8](repeating: 255, count: n * n * 4)
        let dx = 2 * P / Float(n), dy = 2 * S / Float(n)
        for y in 0..<n {
            for x in 0..<n {
                let xl = h[y * n + (x + n - 1) % n], xr = h[y * n + (x + 1) % n]
                let yd = h[((y + n - 1) % n) * n + x], yu = h[((y + 1) % n) * n + x]
                let nn = simd_normalize(SIMD3<Float>(-(xr - xl) / (2 * dx), -(yu - yd) / (2 * dy), 1))
                let i = (y * n + x) * 4
                npx[i] = UInt8((nn.x * 0.5 + 0.5) * 255 + 0.5)
                npx[i + 1] = UInt8((nn.y * 0.5 + 0.5) * 255 + 0.5)
                npx[i + 2] = UInt8((nn.z * 0.5 + 0.5) * 255 + 0.5)
            }
        }
        // ORM at half size (2 × 2 means).
        let m = n / 2
        var opx = [UInt8](repeating: 255, count: m * m * 4)
        for y in 0..<m {
            for x in 0..<m {
                let a = 2 * y * n + 2 * x
                let o = (ormFull[a] + ormFull[a + 1] + ormFull[a + n] + ormFull[a + n + 1]) / 4
                let i = (y * m + x) * 4
                for k in 0..<3 { opx[i + k] = UInt8(min(max(o[k], 0), 1) * 255 + 0.5) }
            }
        }
        return (TextureAsset(name: "lander.quilt.albedo", width: n, height: n, format: .rgba8Unorm_srgb, pixels: albedo),
                TextureAsset(name: "lander.quilt.normal", width: n, height: n, format: .rgba8Unorm, pixels: npx),
                TextureAsset(name: "lander.quilt.orm", width: m, height: m, format: .rgba8Unorm, pixels: opx))
    }

    // MARK: Aluminium (ladder, porch, frames), one repeat = 1 m

    static func brushedNormal(size: Int = 256) -> TextureAsset {
        TextureGen.normalMap(name: "lander.alu.normal", width: size, texelSize: 0.002, strength: 1) { u, v in
            0.00004 * Noise.tileable(u * 4, v * 200, period: 200, seed: 61) + 0.00002 * Noise.tileable(u * 2, v * 90, period: 90, seed: 62)
        }
    }

    static func aluminiumORM(size: Int = 256) -> TextureAsset {
        TextureGen.orm(name: "lander.alu.orm", width: size) { u, v in
            let n = Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 4, seed: 71)
            let line = Noise.tileable(u * 3, v * 120, period: 120, seed: 72)
            return SIMD3(1, 0.75 + 0.3 * n + 0.1 * line, 1)
        }
    }

    /// The porch's handrails: anodised tube, handled and dusted, its gloss broken into patches of
    /// 5-20 cm (one repeat = 1 m). On a thin cylinder one line always faces the half vector, so a
    /// uniform lobe lit the whole rail along its length against the sun, a neon tube; patches of
    /// dull dust between glossier stretches leave short highlights.
    static func railORM(size: Int = 128) -> TextureAsset {
        TextureGen.orm(name: "lander.rail.orm", width: size) { u, v in
            let n = Noise.tileableFBM(u * 9, v * 9, period: 9, octaves: 3, seed: 73)
            let scuff = Noise.tileable(u * 23, v * 23, period: 23, seed: 74)
            let dull = min(max((n - 0.42) * 4, 0), 1)
            return SIMD3(1, 0.5 + 0.45 * dull + 0.08 * scuff, 1)
        }
    }

    // MARK: Engine bell (radiation-cooled columbium, aluminide coating)

    /// u round the bell, v down it (one repeat = the visible bell).
    static func bellAlbedo(size: Int = 512) -> TextureAsset {
        TextureGen.color(name: "lander.bell.albedo", width: size) { u, v in
            let band = 0.5 + 0.5 * sin(v * 2 * .pi * 9 + 0.6 * Noise.tileable(u * 8, v * 2, period: 8, seed: 81))
            let n = Noise.tileableFBM(u * 12, v * 6, period: 12, octaves: 4, seed: 82)
            let streak = Noise.tileable(u * 60, v * 2, period: 60, seed: 83)
            var k: Float = 0.8 + 0.15 * band * 0.4 + 0.25 * (n - 0.5) + 0.1 * (streak - 0.5)
            // Heat tint: faintly warmer and lighter towards the exit.
            let warm = SIMD3<Float>(1.0 + 0.12 * v, 1.0 + 0.04 * v, 1.0 - 0.05 * v)
            k = min(max(k, 0.4), 1)
            return SIMD4(simd_clamp(warm * k * 0.95, SIMD3(repeating: 0), SIMD3(repeating: 1)), 1)
        }
    }

    // MARK: White fabric (beta cloth bags, packing), one repeat = 0.25 m

    static func clothNormal(size: Int = 256) -> TextureAsset {
        TextureGen.normalMap(name: "lander.cloth.normal", width: size, texelSize: 0.25 / Float(size), strength: 1) { u, v in
            let wx = sin(u * 2 * .pi * 64), wy = sin(v * 2 * .pi * 64)
            return 0.0002 * (wx * wx + wy * wy) + 0.0006 * Noise.tileableFBM(u * 8, v * 8, period: 8, octaves: 3, seed: 101)
        }
    }

    // MARK: MESA thermal blanket (white beta cloth over the insulation), one repeat = 0.5 m

    /// Stitch lines per repeat each way: the blanket is quilted in 12.5 cm squares.
    static let betaQuilt: Float = 2

    /// The MESA blanket's relief (m) at tile point (u, v) ∈ [0, 1)²: low cushions between the stitch lines,
    /// a groove where the thread pulls the layers together, a tack at every crossing, soft
    /// handling wrinkles and the weave of the cloth.
    static func betaHeight(_ u: Float, _ v: Float) -> Float {
        let q = betaQuilt
        let fu = (u * q).truncatingRemainder(dividingBy: 1), fv = (v * q).truncatingRemainder(dividingBy: 1)
        // Cushion: domed between the lines, pulled down into them.
        let cushion = 0.0045 * pow(max(sin(.pi * fu) * sin(.pi * fv), 0), 0.6)
        let du = min(fu, 1 - fu) / q * 0.5, dv = min(fv, 1 - fv) / q * 0.5   // metres to the nearest line
        let groove = 0.0006 * (exp(-(du / 0.003) * (du / 0.003)) + exp(-(dv / 0.003) * (dv / 0.003)))
        let tack = 0.0006 * exp(-(du * du + dv * dv) / (0.004 * 0.004))
        let wrinkle = 0.0028 * Noise.tileableFBM(u * 6, v * 6, period: 6, octaves: 4, seed: 141)
        let weave = 0.00005 * (sin(u * 2 * .pi * 128) * sin(v * 2 * .pi * 128))
        return cushion - groove - tack + wrinkle + weave
    }

    /// The MESA's thermal blanket: white beta cloth, aged to a warm off-white and smudged grey
    /// with the dust the crew's gloves brought to it, quilted in 12.5 cm squares (darker thread
    /// in the grooves, a tack at each crossing). Matte, a faint sheen on the cushions. (The plain
    /// cloth material read as a flat white CG box.)
    static func betaMaps(size n: Int = 512) -> (albedo: TextureAsset, normal: TextureAsset, orm: TextureAsset) {
        let q = betaQuilt
        func lines(_ u: Float, _ v: Float) -> (line: Float, tack: Float) {
            let fu = (u * q).truncatingRemainder(dividingBy: 1), fv = (v * q).truncatingRemainder(dividingBy: 1)
            let du = min(fu, 1 - fu) / q * 0.5, dv = min(fv, 1 - fv) / q * 0.5
            let line = max(exp(-(du / 0.0012) * (du / 0.0012)), exp(-(dv / 0.0012) * (dv / 0.0012)))
            return (line, exp(-(du * du + dv * dv) / (0.0035 * 0.0035)))
        }
        let albedo = TextureGen.color(name: "lander.beta.albedo", width: n) { u, v in
            let (line, tack) = lines(u, v)
            let grime = Noise.tileableFBM(u * 5 + 0.7, v * 5, period: 5, octaves: 4, seed: 142)
            let smudge = Noise.tileableFBM(u * 14, v * 14 + 0.3, period: 14, octaves: 3, seed: 143)
            var c = SIMD3<Float>(0.66, 0.645, 0.61)
            // Dust worked into the weave in broad patches, finer smudges where it was handled.
            let dust = min(max((grime - 0.45) * 1.6, 0), 0.4) + min(max((smudge - 0.62) * 1.5, 0), 0.2)
            c = c * (1 - dust) + SIMD3(0.3, 0.285, 0.26) * dust
            c *= 1 - 0.07 * line
            c *= 1 - 0.15 * tack
            return SIMD4(c, 1)
        }
        let normal = TextureGen.normalMap(name: "lander.beta.normal", width: n, texelSize: 0.5 / Float(n), strength: 1) { u, v in
            betaHeight(u, v)
        }
        let orm = TextureGen.orm(name: "lander.beta.orm", width: n / 2) { u, v in
            let (line, tack) = lines(u, v)
            return SIMD3(1 - 0.12 * line - 0.15 * tack, 1 - 0.05 * line, 1)
        }
        return (albedo, normal, orm)
    }

    // MARK: Labels atlas: plaque, "UNITED STATES" placard, flag decal

    /// Where each label sits in the atlas (uv rectangles: origin top-left, size).
    enum Atlas {
        static let size = 1024
        static let plaque = (origin: SIMD2<Float>(0, 0), size: SIMD2<Float>(0.5, 0.59))
        static let placard = (origin: SIMD2<Float>(0.5, 0), size: SIMD2<Float>(0.5, 0.25))
        static let flag = (origin: SIMD2<Float>(0.52, 0.29), size: SIMD2<Float>(0.44, 0.23))

        /// uv of the point (s, t) ∈ [0, 1]² of a rectangle (s across, t down).
        static func uv(_ r: (origin: SIMD2<Float>, size: SIMD2<Float>), _ s: Float, _ t: Float) -> SIMD2<Float> {
            r.origin + r.size * SIMD2(s, t)
        }
    }

    struct LabelTextures {
        var albedo: TextureAsset
        var orm: TextureAsset
        var normal: TextureAsset
    }

    /// The atlas. The plaque's engraving is drawn as a mask (lines, text, signatures, two
    /// hemispheres), filled black in a brushed stainless field; the placard and flag are paint.
    static func labels() -> LabelTextures {
        let n = Atlas.size
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        // Colour layer for the painted labels.
        let rgbaCtx = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: cs,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        rgbaCtx.setFillColor(CGColor(srgbRed: 0.5, green: 0.5, blue: 0.5, alpha: 1))
        rgbaCtx.fill(CGRect(x: 0, y: 0, width: n, height: n))
        drawPlacard(rgbaCtx, rect(Atlas.placard, n))
        drawFlag(rgbaCtx, rect(Atlas.flag, n))

        // Engraving mask for the plaque (white = engraved).
        let pr = rect(Atlas.plaque, n)
        let pw = Int(pr.width), ph = Int(pr.height)
        let gray = CGColorSpaceCreateDeviceGray()
        let maskCtx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw, space: gray,
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        drawPlaqueEngraving(maskCtx, width: CGFloat(pw), height: CGFloat(ph))
        let maskData = maskCtx.data!.assumingMemoryBound(to: UInt8.self)
        var mask = [Float](repeating: 0, count: pw * ph)
        for i in 0..<(pw * ph) { mask[i] = Float(maskData[i]) / 255 }
        addHemispheres(&mask, width: pw, height: ph)

        let colour = rgbaCtx.data!.assumingMemoryBound(to: UInt8.self)
        var albedo = [UInt8](repeating: 255, count: n * n * 4)
        var orm = [UInt8](repeating: 255, count: n * n * 4)
        var height = [Float](repeating: 0, count: n * n)
        let px0 = Int(pr.minX), py0 = n - Int(pr.maxY)   // top-left of the plaque in memory rows
        for y in 0..<n {
            for x in 0..<n {
                let i = (y * n + x) * 4
                let inPlaque = x >= px0 && x < px0 + pw && y >= py0 && y < py0 + ph
                if inPlaque {
                    let m = mask[(y - py0) * pw + (x - px0)]
                    // Brushed stainless: fine horizontal streaks, a soft sheen gradient. A satin
                    // brush (roughness 0.36-0.46) under a film of dust (a fifth diffuse): the plaque
                    // leans back 35° with the strut, so a polished one mirrored the black sky and read
                    // as dark glass in the shade; this one keeps a grey floor from the sunlit ground
                    // and its black-filled engraving reads dark on it.
                    let su = Float(x - px0) / Float(pw), sv = Float(y - py0) / Float(ph)
                    let brush = Noise.tileable(su * 3, sv * 260, period: 260, seed: 111)
                    let cloud = Noise.fbm(su * 3, sv * 3, octaves: 3, seed: 112)
                    let steel = 0.62 + 0.1 * brush + 0.05 * cloud
                    let lin = steel * (1 - m) + 0.03 * m
                    let s = UInt8(ColorMath.linearToSrgb(lin) * 255)
                    albedo[i] = s; albedo[i + 1] = s; albedo[i + 2] = UInt8(min(255, Float(s) * 1.01))
                    let rough = (0.36 + 0.1 * brush) * (1 - m) + 0.8 * m
                    orm[i] = UInt8((1 - 0.4 * m) * 255)
                    orm[i + 1] = UInt8(rough * 255)
                    orm[i + 2] = UInt8(0.8 * (1 - m) * 255)
                    height[y * n + x] = -0.00025 * m + 0.000004 * brush
                } else {
                    albedo[i] = colour[i]; albedo[i + 1] = colour[i + 1]; albedo[i + 2] = colour[i + 2]
                    // Paint: rough, not metal.
                    orm[i] = 255
                    orm[i + 1] = UInt8(0.7 * 255)
                    orm[i + 2] = 0
                    height[y * n + x] = 0.00002 * Noise.tileable(Float(x) * 0.25, Float(y) * 0.25, period: n / 4, seed: 113)
                }
            }
        }
        let texel: Float = 0.229 / Float(ph)   // ~0.37 mm per texel on the plaque
        var npx = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                let xl = height[y * n + max(x - 1, 0)], xr = height[y * n + min(x + 1, n - 1)]
                let yu = height[max(y - 1, 0) * n + x], yd = height[min(y + 1, n - 1) * n + x]
                let nn = simd_normalize(SIMD3<Float>(-(xr - xl) / (2 * texel), -(yd - yu) / (2 * texel), 1))
                let i = (y * n + x) * 4
                npx[i] = UInt8((nn.x * 0.5 + 0.5) * 255 + 0.5)
                npx[i + 1] = UInt8((nn.y * 0.5 + 0.5) * 255 + 0.5)
                npx[i + 2] = UInt8((nn.z * 0.5 + 0.5) * 255 + 0.5)
            }
        }
        return LabelTextures(
            albedo: TextureAsset(name: "lander.labels.albedo", width: n, height: n, format: .rgba8Unorm_srgb, pixels: albedo),
            orm: TextureAsset(name: "lander.labels.orm", width: n, height: n, format: .rgba8Unorm, pixels: orm),
            normal: TextureAsset(name: "lander.labels.normal", width: n, height: n, format: .rgba8Unorm, pixels: npx))
    }

    /// CoreGraphics rectangle (origin bottom-left) of an atlas region.
    private static func rect(_ r: (origin: SIMD2<Float>, size: SIMD2<Float>), _ n: Int) -> CGRect {
        let x = CGFloat(r.origin.x) * CGFloat(n), w = CGFloat(r.size.x) * CGFloat(n)
        let h = CGFloat(r.size.y) * CGFloat(n)
        let yTop = CGFloat(r.origin.y) * CGFloat(n)
        return CGRect(x: x, y: CGFloat(n) - yTop - h, width: w, height: h)
    }

    private static func font(_ names: [String], _ size: CGFloat) -> CTFont {
        for name in names {
            let f = CTFontCreateWithName(name as CFString, size, nil)
            if (CTFontCopyPostScriptName(f) as String) == name { return f }
        }
        return CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    /// Draws a line of text centred on `cx` with its baseline at `y` (CG coordinates).
    private static func text(_ ctx: CGContext, _ s: String, font: CTFont, color: CGColor, cx: CGFloat, y: CGFloat,
                             tracking: CGFloat = 0, fitWidth: CGFloat? = nil) {
        var attrs: [CFString: Any] = [kCTFontAttributeName: font, kCTForegroundColorAttributeName: color]
        if tracking != 0 { attrs[kCTKernAttributeName] = tracking }
        let str = CFAttributedStringCreate(nil, s as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(str)
        let b = CTLineGetBoundsWithOptions(line, [])
        ctx.saveGState()
        var scale: CGFloat = 1
        if let fw = fitWidth, b.width > fw { scale = fw / b.width }
        ctx.translateBy(x: cx - b.width * scale / 2, y: y)
        ctx.scaleBy(x: scale, y: 1)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    /// "UNITED / STATES": black capitals on an aged white placard with a thin gold border.
    private static func drawPlacard(_ ctx: CGContext, _ r: CGRect) {
        ctx.setFillColor(CGColor(srgbRed: 0.80, green: 0.78, blue: 0.72, alpha: 1))
        ctx.fill(r)
        // Dust and UV yellowing towards the bottom edge.
        for k in 0..<60 {
            let fx = CGFloat(Hash.unit(k, 1, 7)), fy = CGFloat(Hash.unit(k, 2, 7))
            let s = 4 + 30 * CGFloat(Hash.unit(k, 3, 7))
            ctx.setFillColor(CGColor(srgbRed: 0.62, green: 0.58, blue: 0.50, alpha: 0.10))
            ctx.fillEllipse(in: CGRect(x: r.minX + fx * r.width - s / 2, y: r.minY + fy * r.height * 0.6 - s / 2, width: s * 2, height: s))
        }
        let inset = r.insetBy(dx: r.width * 0.035, dy: r.height * 0.07)
        ctx.setStrokeColor(CGColor(srgbRed: 0.70, green: 0.55, blue: 0.22, alpha: 1))
        ctx.setLineWidth(r.height * 0.022)
        ctx.stroke(inset)
        let black = CGColor(srgbRed: 0.05, green: 0.05, blue: 0.05, alpha: 1)
        let f = font(["Helvetica-Bold", "Arial-BoldMT"], r.height * 0.36)
        text(ctx, "UNITED", font: f, color: black, cx: r.midX, y: r.minY + r.height * 0.55, tracking: r.height * 0.02,
             fitWidth: inset.width * 0.9)
        text(ctx, "STATES", font: f, color: black, cx: r.midX, y: r.minY + r.height * 0.15, tracking: r.height * 0.02,
             fitWidth: inset.width * 0.9)
    }

    /// The flag decal, faded by 57 years of unfiltered sunlight.
    private static func drawFlag(_ ctx: CGContext, _ r: CGRect) {
        let red = CGColor(srgbRed: 0.70, green: 0.48, blue: 0.44, alpha: 1)
        let white = CGColor(srgbRed: 0.78, green: 0.76, blue: 0.70, alpha: 1)
        let blue = CGColor(srgbRed: 0.42, green: 0.44, blue: 0.52, alpha: 1)
        ctx.setFillColor(white)
        ctx.fill(r)
        let sh = r.height / 13
        for k in 0..<13 where k % 2 == 0 {
            ctx.setFillColor(red)
            ctx.fill(CGRect(x: r.minX, y: r.maxY - CGFloat(k + 1) * sh, width: r.width, height: sh))
        }
        let canton = CGRect(x: r.minX, y: r.maxY - 7 * sh, width: r.width * 0.4, height: 7 * sh)
        ctx.setFillColor(blue)
        ctx.fill(canton)
        ctx.setFillColor(white)
        for row in 0..<9 {
            let count = row % 2 == 0 ? 6 : 5
            for col in 0..<count {
                let fx = (CGFloat(col) + (row % 2 == 0 ? 0.5 : 1.0)) / 6
                let fy = (CGFloat(row) + 0.5) / 9
                let s = canton.height * 0.055
                ctx.fillEllipse(in: CGRect(x: canton.minX + fx * canton.width - s, y: canton.maxY - fy * canton.height - s,
                                           width: 2 * s, height: 2 * s))
            }
        }
        // Thin dark edge where the decal lifts.
        ctx.setStrokeColor(CGColor(srgbRed: 0.25, green: 0.24, blue: 0.22, alpha: 1))
        ctx.setLineWidth(2)
        ctx.stroke(r.insetBy(dx: 1, dy: 1))
    }

    /// The plaque's engraving as white on black: border, text, signatures and names.
    private static func drawPlaqueEngraving(_ ctx: CGContext, width w: CGFloat, height h: CGFloat) {
        ctx.setFillColor(gray: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let white = CGColor(gray: 1, alpha: 1)
        ctx.setStrokeColor(white)
        // Border line, a little inside the edge.
        ctx.setLineWidth(2)
        ctx.stroke(CGRect(x: 0, y: 0, width: w, height: h).insetBy(dx: w * 0.035, dy: h * 0.03))
        // Hemisphere outlines (the coastlines are added per pixel: `addHemispheres`).
        for hemi in hemispheres(width: Int(w), height: Int(h)) {
            let rr = CGFloat(hemi.radius), cx = CGFloat(hemi.centre.x), cy = h - CGFloat(hemi.centre.y)
            ctx.setLineWidth(1.8)
            ctx.strokeEllipse(in: CGRect(x: cx - rr, y: cy - rr, width: 2 * rr, height: 2 * rr))
        }
        let f = font(["Futura-Medium", "Helvetica"], h * 0.034)
        let lines = ["HERE MEN FROM THE PLANET EARTH", "FIRST SET FOOT UPON THE MOON", "JULY 1969, A.D.",
                     "WE CAME IN PEACE FOR ALL MANKIND"]
        for (k, s) in lines.enumerated() {
            let y = h * (0.555 - 0.052 * CGFloat(k)) - (k == 3 ? h * 0.012 : 0)
            text(ctx, s, font: f, color: white, cx: w / 2, y: y, tracking: 0.6, fitWidth: w * 0.84)
        }
        // Signatures: three astronauts in a row, the President centred below.
        let small = font(["Futura-Medium", "Helvetica"], h * 0.0145)
        let sigs: [(CGFloat, CGFloat, String, String, Int)] = [
            (0.21, 0.27, "NEIL A. ARMSTRONG", "ASTRONAUT", 1),
            (0.50, 0.29, "MICHAEL COLLINS", "ASTRONAUT", 2),
            (0.79, 0.27, "EDWIN E. ALDRIN, JR.", "ASTRONAUT", 3),
            (0.50, 0.12, "RICHARD NIXON", "PRESIDENT, UNITED STATES OF AMERICA", 4),
        ]
        for (fx, fy, name, title, seed) in sigs {
            let cx = w * fx, base = h * fy
            signature(ctx, cx: cx, y: base + h * 0.035, width: w * (seed == 4 ? 0.3 : 0.22), height: h * 0.045, seed: seed)
            text(ctx, name, font: small, color: white, cx: cx, y: base, fitWidth: w * 0.28)
            text(ctx, title, font: small, color: white, cx: cx, y: base - h * 0.02, fitWidth: w * 0.42)
        }
    }

    /// A handwritten-looking stroke: a run of loops and slants with a flourish.
    private static func signature(_ ctx: CGContext, cx: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, seed: Int) {
        var rng = ContentRNG(seed: UInt64(seed) &* 7919)
        let path = CGMutablePath()
        var x = cx - width / 2
        path.move(to: CGPoint(x: x, y: y + height * 0.2))
        let steps = 9 + rng.int(5)
        for k in 0..<steps {
            let dx = width / CGFloat(steps)
            let up = height * CGFloat(rng.range(0.3, 1.0)) * (k == 0 ? 1.4 : 1)
            let down = -height * CGFloat(rng.range(0.0, 0.35))
            path.addCurve(to: CGPoint(x: x + dx, y: y + down),
                          control1: CGPoint(x: x + dx * CGFloat(rng.range(-0.4, 0.6)), y: y + up),
                          control2: CGPoint(x: x + dx * CGFloat(rng.range(0.4, 1.4)), y: y + up * 0.6))
            x += dx
        }
        // Underline flourish.
        path.addCurve(to: CGPoint(x: cx - width * 0.45, y: y - height * 0.15),
                      control1: CGPoint(x: x + width * 0.1, y: y - height * 0.4),
                      control2: CGPoint(x: cx, y: y - height * 0.05))
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineWidth(1.6)
        ctx.setLineCap(.round)
        ctx.addPath(path)
        ctx.strokePath()
    }

    /// The plaque's two hemispheres (memory rows, top = 0): centres and radius in texels of a
    /// `w` × `h` plaque, and the longitude each is centred on (the Americas west, Europe, Africa
    /// and Asia east).
    static func hemispheres(width w: Int, height h: Int) -> [(centre: SIMD2<Float>, radius: Float, longitude: Float)] {
        let rr = Float(w) * 0.19
        return [(SIMD2(Float(w) * 0.30, Float(h) * 0.20), rr, -85), (SIMD2(Float(w) * 0.70, Float(h) * 0.20), rr, 70)]
    }

    /// Two hemispheres as on the real plaque: the coastlines of the continents (the Earth atlas
    /// of `EarthTexture`, seen in orthographic projection) engraved as clean lines of even width,
    /// nothing inside them. Each texel is supersampled 4 × 4: an engraved line is where land and
    /// sea meet within ~0.7 texel, so it comes out ~1.5 texels (0.5 mm) wide and anti-aliased.
    /// (Noise-shaped land with a frosted fill and a graticule read as mottled noise.)
    static func addHemispheres(_ mask: inout [Float], width w: Int, height h: Int) {
        let ss = 4
        for hemi in hemispheres(width: w, height: h) {
            let c = hemi.centre, rr = hemi.radius
            let x0 = max(0, Int(c.x - rr) - 1), x1 = min(w - 1, Int(c.x + rr) + 1)
            let y0 = max(0, Int(c.y - rr) - 1), y1 = min(h - 1, Int(c.y + rr) + 1)
            let sw = (x1 - x0 + 1) * ss, sh = (y1 - y0 + 1) * ss
            // Land at every subsample (-1 outside the disc).
            var land = [Int8](repeating: -1, count: sw * sh)
            land.withUnsafeMutableBufferPointer { buf in
                let base = buf.baseAddress!
                DispatchQueue.concurrentPerform(iterations: sh) { j in
                    for i in 0..<sw {
                        let p = SIMD2(Float(x0) + (Float(i) + 0.5) / Float(ss), Float(y0) + (Float(j) + 0.5) / Float(ss))
                        let q = (p - c) / rr
                        let r2 = simd_length_squared(q)
                        guard r2 < 0.985 else { continue }
                        let z = sqrt(1 - r2)
                        let lat = asin(-q.y) * 180 / .pi
                        let lon = hemi.longitude + atan2(q.x, z) * 180 / .pi
                        base[j * sw + i] = EarthTexture.isLand(latitude: lat, longitude: lon) ? 1 : 0
                    }
                }
            }
            // A subsample is on the line where land meets sea within `reach` subsamples.
            let reach = 3
            for y in y0...y1 {
                for x in x0...x1 {
                    var on = 0
                    for sj in 0..<ss {
                        for si in 0..<ss {
                            let i = (x - x0) * ss + si, j = (y - y0) * ss + sj
                            let me = land[j * sw + i]
                            guard me == 1 else { continue }
                            var coast = false
                            search: for dj in -reach...reach {
                                for di in -reach...reach where di * di + dj * dj <= reach * reach {
                                    let ii = i + di, jj = j + dj
                                    guard ii >= 0, ii < sw, jj >= 0, jj < sh else { continue }
                                    if land[jj * sw + ii] == 0 { coast = true; break search }
                                }
                            }
                            if coast { on += 1 }
                        }
                    }
                    let m = Float(on) / Float(ss * ss)
                    mask[y * w + x] = max(mask[y * w + x], min(1, m * 1.15))
                }
            }
        }
    }
}
