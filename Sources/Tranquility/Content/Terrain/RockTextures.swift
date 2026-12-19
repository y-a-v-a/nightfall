import DemoKit
import Foundation
import Nightfall
import simd

/// Detail below the rock meshes' resolution, generated in code: a tile of about
/// 0.2 m (on a 0.7 m rock; the uvs are in the rock's unit box) at 0.2 mm a texel.
///
///   - Fracture surface: a hackly roughness of a millimetre or so, the fine grain
///     of the crystals, and step lines where the fracture jumped from one plane to
///     the next (contours of a smooth field, made into small cliffs).
///   - Zap pits: micrometeorite craters of 1-5 mm with a dark glass-lined floor
///     and a pale halo of shattered rock round it.
///   - Albedo: white plagioclase specks and dark pyroxene/ilmenite grains in a grey
///     groundmass, mottled at a few centimetres.
///   - The vesicular variant adds a few hundred round gas vesicles, deep and dark.
enum RockTextures {
    struct Set {
        var normal: TextureAsset
        var albedo: TextureAsset
    }

    /// Texture tile in metres on a 0.7 m rock (`RockMeshes.geometry`'s uv scale is 3.5 per unit).
    static let tile: Float = 0.2
    /// Mean of the albedo textures (the material's base colour divides it out).
    static let albedoMean: Float = 0.68

    static func make(size: Int = 1024, seed: UInt32 = 11) -> (fine: Set, vesicular: Set) {
        var sets = [Set?](repeating: nil, count: 2)
        DispatchQueue.concurrentPerform(iterations: 2) { k in
            sets[k] = make(size: size, seed: seed, vesicles: k == 1)
        }
        return (sets[0]!, sets[1]!)
    }

    private static func make(size n: Int, seed: UInt32, vesicles: Bool) -> Set {
        let texel = tile / Float(n)
        var h = [Float](repeating: 0, count: n * n)      // metres
        var tone = [Float](repeating: 0, count: n * n)   // relative albedo change
        h.withUnsafeMutableBufferPointer { hb in
            tone.withUnsafeMutableBufferPointer { tb in
                let hp = hb.baseAddress!, tp = tb.baseAddress!
                DispatchQueue.concurrentPerform(iterations: n) { y in
                    for x in 0..<n {
                        let u = (Float(x) + 0.5) / Float(n), v = (Float(y) + 0.5) / Float(n)
                        let i = y * n + x
                        // Hackly roughness and crystal grain.
                        let rough = Noise.tileableFBM(u * 10, v * 10, period: 10, octaves: 5, seed: seed) - 0.5
                        let grainU = Noise.tileable(u * 380, v * 380, period: 380, seed: seed &+ 1) - 0.5
                        // Fracture steps: a smooth field cut into a few terraces with a short cliff at each
                        // level, the cliffs fading in and out along their length.
                        let field = Noise.tileableFBM(u * 2, v * 2, period: 2, octaves: 3, seed: seed &+ 2) * 3
                        let fade = TMath.smoothstep(0.45, 0.65, Noise.tileableFBM(u * 4, v * 4, period: 4, octaves: 2, seed: seed &+ 6))
                        let terrace = (floor(field) + TMath.smoothstep(0, 0.06, field - floor(field))) / 3 - field / 3
                        hp[i] = rough * 0.0011 + grainU * 0.00012 + terrace * 0.0009 * fade
                        // Groundmass with plagioclase specks and dark grains, mottled.
                        let speck = Noise.tileable(u * 150, v * 150, period: 150, seed: seed &+ 3)
                        let dark = Noise.tileable(u * 210, v * 210, period: 210, seed: seed &+ 4)
                        let mottle = Noise.tileableFBM(u * 5, v * 5, period: 5, octaves: 3, seed: seed &+ 5) - 0.5
                        var t = 0.5 * TMath.smoothstep(0.66, 0.74, speck) - 0.28 * TMath.smoothstep(0.3, 0.24, dark)
                        t += 0.16 * mottle + 0.6 * grainU * 0.2
                        tp[i] = t
                    }
                }
            }
        }
        var rng = SplitMix(seed: UInt64(seed) &* 0x51ED ^ (vesicles ? 0xF00D : 0))
        func stamp(_ cx: Float, _ cy: Float, radius r: Float, depth: Float, rim: Float, floorTone: Float, halo: Float) {
            let ext = Int(ceil(r * 2.2)) + 1
            let x0 = Int(floor(cx)) - ext, y0 = Int(floor(cy)) - ext
            for yy in y0...(y0 + 2 * ext) {
                for xx in x0...(x0 + 2 * ext) {
                    let dx = Float(xx) + 0.5 - cx, dy = Float(yy) + 0.5 - cy
                    let q = sqrt(dx * dx + dy * dy) / r
                    guard q < 2.2 else { continue }
                    let i = ((yy % n + n) % n) * n + ((xx % n + n) % n)
                    if q < 1 {
                        h[i] -= depth * sqrt(max(0, 1 - q * q * q * q)) * texel
                        tone[i] += floorTone * (1 - q * q)
                    } else {
                        h[i] += rim * texel * max(0, 1 - (q - 1) / 0.35) * min(1, (q - 1) / 0.1 + 0.3)
                        tone[i] += halo * (1 - TMath.smoothstep(1, 2.2, q))
                    }
                }
            }
        }
        // Zap pits: N(>r) ∝ r^-2 from 0.4 mm to 2.5 mm radius.
        for _ in 0..<70 {
            let rm = 0.0004 / sqrt(max(0.025, rng.unit()))
            let r = min(rm, 0.0025) / texel
            stamp(rng.unit() * Float(n), rng.unit() * Float(n), radius: r, depth: 0.55 * r, rim: 0.12 * r, floorTone: -0.55, halo: 0.25)
        }
        if vesicles {
            for _ in 0..<260 {
                let rm = 0.0004 / pow(max(0.03, rng.unit()), 0.45)
                let r = min(rm, 0.003) / texel
                stamp(rng.unit() * Float(n), rng.unit() * Float(n), radius: r, depth: 1.1 * r, rim: 0, floorTone: -0.6, halo: 0)
            }
        }
        let name = vesicles ? "rock.vesicular" : "rock.fine"
        let normal = TextureGen.normalMap(name: name + ".normal", width: n, texelSize: texel, strength: 1) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            return h[y * n + x]
        }
        let mean = tone.reduce(0, +) / Float(tone.count)
        let albedo = TextureGen.color(name: name + ".albedo", width: n) { u, v in
            let x = min(n - 1, Int(u * Float(n))), y = min(n - 1, Int(v * Float(n)))
            let k = albedoMean * max(0.2, 1 + tone[y * n + x] - mean)
            return SIMD4(k, k, k * 0.985, 1)
        }
        return Set(normal: normal, albedo: albedo)
    }
}
