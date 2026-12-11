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

    // MARK: Foil (aluminised Kapton and Mylar), one repeat = 0.5 m

    /// The foil's crinkle over one repeat (n × n texels, texture units, wrapping): the facets of
    /// hand-crinkled film between sharp creases, 0.7-3.5 cm (log-distributed: many small, a few
    /// large), over a denser scatter of 3-12 mm crinkles, a little calmer in slow patches. The
    /// sheets' geometry keeps only their gentle buckles (`LanderKit.filmRelief`): this carries the
    /// crinkle, filtered (`foilMaps`) where it gets smaller than a pixel. Even over the sheet: in
    /// shadow a panel mirrors the black sky above and the bright ground below, and 6-8 cm facets
    /// and smooth patches (the earlier map) averaged, a few metres off, into 10-20 cm tilted
    /// patches that showed as dark and bright blotches, camouflage rather than film.
    ///
    /// The film lies in broad flat facets (`foilFacets`, 4-10 cm, tilted 6-14° between soft
    /// creases), swells gently over them (`foilBuckle`) and the crinkle over it all is shallow:
    /// a film in shade mirrors the sunlit ground and the black sky, and with the crinkle tilting
    /// every centimetre-sized facet by up to 15° each facet flipped between the two;
    /// Toksvig-filtered a few metres off, that was a dark, matte, lumpy brown (cork, bark). Now
    /// each broad facet mirrors the ground or the sky (or the horizon across it) as one smooth
    /// patch with straight edges, the crinkle breaking it up without scrambling it; smooth swells
    /// alone made round blobs (hammered copper).
    ///
    /// Returns the slope of the film (d height / du, d height / dv, texture units) per texel.
    static func foilSlopeField(n: Int) -> [SIMD2<Float>] {
        let (buckle, crinkle) = foilLayers(n: n)
        let facets = foilFacets(n: n)
        let texel = 1 / Float(n)
        var s = [SIMD2<Float>](repeating: .zero, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                let i = y * n + x
                let l = y * n + (x + n - 1) % n, r = y * n + (x + 1) % n
                let d = ((y + n - 1) % n) * n + x, u = ((y + 1) % n) * n + x
                let gx = (buckle[r] + crinkle[r] - buckle[l] - crinkle[l]) / (2 * texel)
                let gy = (buckle[u] + crinkle[u] - buckle[d] - crinkle[d]) / (2 * texel)
                s[i] = SIMD2(gx, gy) + facets[i]
            }
        }
        return s
    }

    /// The film's broad facets over one repeat (n × n texels, wrapping): an additively weighted
    /// Voronoi tiling of ~70 sites scattered at random (not on a jittered grid), each with its
    /// own head start, so the facets run from ~2 to ~12 cm with slightly bent borders (weights
    /// that scale the distance instead drew round cells: bubble wrap); each facet a
    /// plane tilted `foilFacetTilt` in its own direction, the tilts blended over ~3 mm at the
    /// creases between them. Returns each texel's slope. (A jittered 9 × 9 grid of equal
    /// cells, its creases blended over 2 mm, read on a sunlit panel as a regular honeycomb of
    /// bright-edged cells.)
    static func foilFacets(n: Int) -> [SIMD2<Float>] {
        var rng = ContentRNG(seed: 0xFACE7)
        var sites: [(p: SIMD2<Float>, w: Float, slope: SIMD2<Float>)] = []
        var tries = 0
        while sites.count < 72 && tries < 5000 {
            tries += 1
            let p = SIMD2(rng.unit(), rng.unit())
            // Keep sites apart (no slivers); the head start sets each facet's size.
            let w = 0.035 * pow(rng.unit(), 1.6)
            let crowded = sites.contains { q in
                var d = p - q.p
                d -= SIMD2(d.x.rounded(), d.y.rounded())
                return simd_length(d) < 0.03 + max(w, q.w)
            }
            if crowded { continue }
            let a = rng.range(0, 2 * .pi)
            let t = rng.range(foilFacetTilt.lowerBound, foilFacetTilt.upperBound)
            sites.append((p, w, SIMD2(cos(a), sin(a)) * t))
        }
        let edge: Float = 0.012   // 6 mm
        var out = [SIMD2<Float>](repeating: .zero, count: n * n)
        out.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: n) { y in
                let v = (Float(y) + 0.5) / Float(n)
                for x in 0..<n {
                    let p = SIMD2((Float(x) + 0.5) / Float(n), v)
                    var d1 = Float.greatestFiniteMagnitude, d2 = d1, s1 = SIMD2<Float>.zero, s2 = s1
                    for site in sites {
                        var d = p - site.p
                        d -= SIMD2(d.x.rounded(), d.y.rounded())
                        let dd = simd_length(d) - site.w
                        if dd < d1 { d2 = d1; s2 = s1; d1 = dd; s1 = site.slope } else if dd < d2 { d2 = dd; s2 = site.slope }
                    }
                    // (d2 - d1) is about twice the distance to the crease.
                    let w = 0.5 + 0.5 * CrinkleField.smooth((d2 - d1) / (2 * edge))
                    base[y * n + x] = s1 * w + s2 * (1 - w)
                }
            }
        }
        return out
    }

    /// Tilt (slope) of the film's broad facets: 6-14°. (2-5°: a panel in shade mirrored one
    /// band of horizon nearly everywhere, smeared by the denoiser into smoke.)
    static let foilFacetTilt: ClosedRange<Float> = 0.1...0.25

    /// The smooth swells and the crinkle of the film (heights, texture units).
    static func foilLayers(n: Int) -> (buckle: [Float], crinkle: [Float]) {
        var rng = ContentRNG(seed: 0xF011)
        // One repeat = 0.5 m, so 0.01 = 5 mm. Slopes are true slopes (height and width in texture units).
        let fine = CrinkleField(size: SIMD2(1, 1), density: 420, width: 0.006...0.025, length: 0.02...0.09,
                                slope: foilSlopes.fine, rng: &rng, period: SIMD2(1, 1))
        let mid = CrinkleField(size: SIMD2(1, 1), density: 330, width: 0.015...0.07, length: 0.05...0.25,
                               slope: foilSlopes.mid, rng: &rng, period: SIMD2(1, 1), sizeSkew: 1.2)
        // Swells 8-25 cm across: a sum of waves whose wave vectors are whole numbers per repeat
        // (2-6 cycles), so it tiles; random directions and phases, no lattice to show.
        var waves: [(k: SIMD2<Float>, phase: Float, amp: Float)] = []
        while waves.count < 14 {
            let k = SIMD2(Float(rng.int(13) - 6), Float(rng.int(13) - 6))
            let len = simd_length(k)
            guard len >= 2, len <= 6.5 else { continue }
            waves.append((k, rng.range(0, 2 * .pi), 1 / len))
        }
        let norm = 1 / sqrt(waves.reduce(0) { $0 + $1.amp * $1.amp * 0.5 })
        var h = [Float](repeating: 0, count: n * n), b = h
        h.withUnsafeMutableBufferPointer { buf in
            b.withUnsafeMutableBufferPointer { bb in
                let base = buf.baseAddress!, bbase = bb.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    let v = (Float(y) + 0.5) / Float(n)
                    for x in 0..<n {
                        let u = (Float(x) + 0.5) / Float(n)
                        let calm = Noise.tileableFBM(u * 5 + 0.7, v * 5, period: 5, octaves: 3, seed: 24)
                        let k: Float = 0.75 + 0.25 * CrinkleField.smooth((calm - 0.38) / 0.24)
                        // The facets are not flat: a soft undulation over them (~1.5 cm, a few degrees).
                        let warp = 0.0005 * (Noise.tileableFBM(u * 32 + 0.3, v * 32, period: 32, octaves: 3, seed: 25) - 0.5)
                        base[y * n + x] = k * (fine.height(SIMD2(u, v)) + mid.height(SIMD2(u, v))) + warp
                        var s: Float = 0
                        for w in waves { s += w.amp * sin(2 * .pi * (w.k.x * u + w.k.y * v) + w.phase) }
                        bbase[y * n + x] = foilBuckle * norm * s
                    }
                }
            }
        }
        // Creases rounded over a millimetre or so: dead-straight creases between flat facets read,
        // close up, as glass shards rather than film.
        return (b, boxBlur(h, n: n, radius: max(1, n / 512), passes: 2))
    }

    /// RMS height of the foil's swells (texture units, 1 = 0.5 m: ~0.5 mm): RMS slope ~0.0125.
    static let foilBuckle: Float = 0.001

    /// Crease slopes of the foil's normal map: the 3-12 mm crinkles and the 0.7-3.5 cm facets
    /// (2-6° tilts; 5-15° scrambled the reflections of a film in shade).
    static let foilSlopes = (fine: Float(0.04)...Float(0.1), mid: Float(0.02)...Float(0.06))

    /// Roughness of the film where its crinkle is resolved: 0.05-0.11, a near mirror, varying over a few
    /// centimetres, so some facets are sharper mirrors than others. (Broad patches of gloss made
    /// broad patches of crisp and blurred reflection: blotches again.)
    static func foilGloss(_ u: Float, _ v: Float) -> Float {
        let n = Noise.tileableFBM(u * 16, v * 16, period: 16, octaves: 3, seed: 11)
        return min(max(0.08 + 0.03 * (n - 0.5) * 2, 0.05), 0.11)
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

    /// The foil's normal map and its ORM (r = occlusion, g = roughness on a material roughness
    /// of 1, b = metallic), both `size` square so their mips line up. The normal map's mips are
    /// the hardware's box filter (the mean of the normals, as `toksvig` assumes); the ORM's are
    /// built here, each level's roughness Toksvig-filtered from the normals it covers. Under the
    /// night work lamps the unfiltered crinkle sparkled: at 10-20 m one pixel covers a few
    /// centimetres of film, and with the mean normal and the old sharp 0.1-0.25 roughness every
    /// pixel whose few crinkles faced the lamp lit up on its own.
    static func foilMaps(size n: Int = 1024) -> (normal: TextureAsset, orm: TextureAsset) {
        let slope = foilSlopeField(n: n)
        var normals = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: n * n)
        var npx = [UInt8](repeating: 255, count: n * n * 4)
        for y in 0..<n {
            for x in 0..<n {
                // Same conventions as TextureGen.normalMap (+v is +row).
                let g = slope[y * n + x]
                let nn = simd_normalize(SIMD3<Float>(-g.x, -g.y, 1))
                normals[y * n + x] = nn
                let i = (y * n + x) * 4
                npx[i] = UInt8((nn.x * 0.5 + 0.5) * 255 + 0.5)
                npx[i + 1] = UInt8((nn.y * 0.5 + 0.5) * 255 + 0.5)
                npx[i + 2] = UInt8((nn.z * 0.5 + 0.5) * 255 + 0.5)
            }
        }
        let normal = TextureAsset(name: "lander.foil.normal", width: n, height: n, format: .rgba8Unorm, pixels: npx)

        // Level 0: the resolved roughness. Then 2 × 2 sums of normals and α² down to 1 × 1.
        var sumN = normals
        var sumA2 = [Float](repeating: 0, count: n * n)
        for y in 0..<n {
            for x in 0..<n {
                let r = foilGloss((Float(x) + 0.5) / Float(n), (Float(y) + 0.5) / Float(n))
                sumA2[y * n + x] = r * r * r * r
            }
        }
        var levels: [[UInt8]] = []
        var w = n, count: Float = 1
        while true {
            var px = [UInt8](repeating: 255, count: w * w * 4)
            for i in 0..<(w * w) {
                let len = simd_length(sumN[i]) / count
                let r = toksvig(meanNormalLength: len, alpha2: sumA2[i] / count)
                px[i * 4 + 1] = UInt8(min(max(r, 0), 1) * 255 + 0.5)
            }
            levels.append(px)
            guard w > 1 else { break }
            let w2 = w / 2
            var nN = [SIMD3<Float>](repeating: .zero, count: w2 * w2), nA = [Float](repeating: 0, count: w2 * w2)
            for y in 0..<w2 {
                for x in 0..<w2 {
                    let a = 2 * y * w + 2 * x, b = a + w
                    nN[y * w2 + x] = sumN[a] + sumN[a + 1] + sumN[b] + sumN[b + 1]
                    nA[y * w2 + x] = sumA2[a] + sumA2[a + 1] + sumA2[b] + sumA2[b + 1]
                }
            }
            sumN = nN; sumA2 = nA; w = w2; count *= 4
        }
        let orm: TextureAsset
        if let device = MTLCreateSystemDefaultDevice() {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: n, height: n, mipmapped: true)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            let t = device.makeTexture(descriptor: d)!
            t.label = "lander.foil.orm"
            for (k, px) in levels.enumerated() where k < t.mipmapLevelCount {
                let lw = max(1, n >> k)
                px.withUnsafeBytes { t.replace(region: MTLRegionMake2D(0, 0, lw, lw), mipmapLevel: k, withBytes: $0.baseAddress!,
                                               bytesPerRow: lw * 4) }
            }
            orm = TextureAsset(name: "lander.foil.orm", texture: t)
        } else {
            orm = TextureAsset(name: "lander.foil.orm", width: n, height: n, format: .rgba8Unorm, pixels: levels[0])
        }
        return (normal, orm)
    }

    /// Base-colour multiplier for every foil: nearly uniform, a faint film unevenness and the
    /// odd fingerprint. Ageing is per panel (vertex tints), not blotches.
    static func foilAlbedo(size: Int = 256) -> TextureAsset {
        TextureGen.color(name: "lander.foil.albedo", width: size) { u, v in
            let film = Noise.tileableFBM(u * 32, v * 32, period: 32, octaves: 2, seed: 22)
            let smudge = Noise.tileableFBM(u * 12 + 3, v * 12, period: 12, octaves: 3, seed: 23)
            var c = SIMD3<Float>(repeating: 0.95 + 0.05 * film)
            if smudge > 0.78 { c *= SIMD3(0.96, 0.95, 0.94) }
            return SIMD4(c, 1)
        }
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
        var a = src
        for _ in 0..<passes {
            var tmp = a
            for y in 0..<n {
                for x in 0..<n {
                    var s: Float = 0
                    for k in -r...r { s += a[y * n + (x + k + n) % n] }
                    tmp[y * n + x] = s / Float(2 * r + 1)
                }
            }
            for y in 0..<n {
                for x in 0..<n {
                    var s: Float = 0
                    for k in -r...r { s += tmp[((y + k + n) % n) * n + x] }
                    a[y * n + x] = s / Float(2 * r + 1)
                }
            }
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
    /// stitch lines along the diamonds between the tie-downs, light-grey thread in 5 mm stitches
    /// sunk in a soft groove; at every tie-down a grey button 12 mm across in a dimple the
    /// blanket puckers into, 6-9 short creases radiating from it; between them the black film
    /// (a touch warm), faintly crinkled, a semi-gloss sheen. At the hero views' 4-9 mm a pixel
    /// the stitching reads as lines and the buttons as points, a manufactured blanket; at night
    /// they stay small against the cushions (`Pillows`), which carry the shading.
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
                            let g = quiltGeometry(s, t)
                            let pk = puckers[g.tieID]
                            // Height (m): crinkle, the groove and its thread, the pucker, the button.
                            var height = 0.5 * crinkle.height(SIMD2(s, t)) * P
                            let groove = exp(-(g.stitch / 0.005) * (g.stitch / 0.005))
                            height -= 0.0012 * groove
                            let dashPhase = (g.along / 0.0065).truncatingRemainder(dividingBy: 1)
                            let dash = CrinkleField.smooth((0.62 - abs(dashPhase - 0.4) * 1.6) / 0.12)
                            let thread = CrinkleField.smooth((0.0008 - g.stitch) / texel + 0.5) * dash
                            height += 0.00035 * thread * (1 - g.stitch / 0.0009)
                            let rr = g.tie
                            let fade = 1 - CrinkleField.smooth((rr - 0.008) / 0.038)
                            let creases = pow(0.5 + 0.5 * cos(Float(pk.count) * g.angle + pk.phase + 0.6 * sin(3 * g.angle)), 3)
                            let pucker = rr > 0.006 ? fade * creases * pk.depth : 0
                            height -= 0.0009 * pucker + 0.0016 * exp(-(rr / 0.014) * (rr / 0.014))
                            let button = CrinkleField.smooth((0.006 - rr) / texel + 0.5)
                            height += button * (0.0022 + 0.0008 * max(0, 1 - (rr / 0.006) * (rr / 0.006)))
                            hp[y * n + x] = height

                            // Albedo (linear): film, darker down the groove and the pucker creases;
                            // light thread; the button grey with a darker rim and a dark hole.
                            let tone = 1 + 0.08 * (Noise.tileableFBM(s * 6, t * 6, period: 6, octaves: 3, seed: 91) - 0.5) * 2
                            var c = film * tone * (1 - 0.35 * groove) * (1 - 0.2 * pucker)
                            c = c * (1 - thread) + SIMD3(0.1, 0.1, 0.095) * thread
                            let rim = CrinkleField.smooth((rr - 0.0045) / texel)
                            let hole = CrinkleField.smooth((0.0016 - rr) / texel + 0.5)
                            var bc = SIMD3<Float>(repeating: 0.22) * (1 - 0.5 * rim)
                            bc = bc * (1 - hole) + SIMD3(repeating: 0.03) * hole
                            c = c * (1 - button) + bc * button
                            let i = (y * n + x) * 4
                            for k in 0..<3 { ap[i + k] = UInt8(ColorMath.linearToSrgb(min(max(c[k], 0), 1)) * 255 + 0.5) }
                            // ORM: occlusion, roughness, metallic.
                            var o = SIMD3<Float>(1 - 0.15 * groove - 0.1 * pucker, 0.8, 0.85)
                            o = o * (1 - thread) + SIMD3(0.9, 0.95, 0) * thread
                            o = o * (1 - button) + SIMD3(1, 0.45, 0.6) * button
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
                    // Brushed stainless: fine horizontal streaks, a soft sheen gradient.
                    let su = Float(x - px0) / Float(pw), sv = Float(y - py0) / Float(ph)
                    let brush = Noise.tileable(su * 3, sv * 260, period: 260, seed: 111)
                    let cloud = Noise.fbm(su * 3, sv * 3, octaves: 3, seed: 112)
                    let steel = 0.68 + 0.08 * brush + 0.05 * cloud
                    let lin = steel * (1 - m) + 0.035 * m
                    let s = UInt8(ColorMath.linearToSrgb(lin) * 255)
                    albedo[i] = s; albedo[i + 1] = s; albedo[i + 2] = UInt8(min(255, Float(s) * 1.01))
                    let rough = (0.22 + 0.08 * brush) * (1 - m) + 0.75 * m
                    orm[i] = UInt8((1 - 0.4 * m) * 255)
                    orm[i + 1] = UInt8(rough * 255)
                    orm[i + 2] = UInt8((1 - m) * 255)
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
