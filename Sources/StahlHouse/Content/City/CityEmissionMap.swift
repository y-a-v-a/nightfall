import DemoKit
import Foundation
import Nightfall
import simd

/// Top-down map of the city's upward emission for the sky-glow, fog and cloud
/// under-lighting passes (`Environment.cityEmissionMap`).
///
/// **What a texel holds:** the average upward luminance (nits, linear Rec.709 RGB)
/// of the ground and everything on it within the texel, as seen from above, with
/// `cityEmissionScale` = 1. It is derived from the same lights the renderer draws:
///
///   upward flux of a light  Φ_up ≈ 5 × I        (lm, I = `DistantLight.intensity` in cd)
///   texel luminance         L = Σ Φ_up / (π · A_texel)
///
/// The factor 5 comes from the lamp model in `CityPhotometry`: a lamp's total flux
/// is ≈ 4π·I / visibleFraction (≈ 30 × I for visibleFraction ≈ 0.4), and about
/// 16 % of it goes up (≈ 3 % direct uplight + 15 % pavement reflectance × the
/// ~90 % aimed down). Lit windows of building geometry are added as
/// emission-only lights with the same convention. Dense LA then comes out at
/// ~0.1–0.5 nits, which matches satellite night radiance of bright urban areas.
///
/// **Colour.** By that split, about 80 % of the upward light (13.5 of 16.5 %) has
/// bounced off the ground first, and takes on the ground's colour. Aged asphalt,
/// concrete, roofs and dry soil reflect a little more red than blue (≈ 1.12 : 1 : 0.78
/// in linear R : G : B), so the light going up is warmer than the lamps
/// (`groundTint`). This is what turns the underside of the clouds, the haze and the
/// sky glow a warm peach: with LA's lamp mix (4000 K LEDs, some sodium, warm
/// windows) the lamps alone average about 3900 K.
///
/// The map covers X −52…52 km, Z −16…88 km (101.6 m texels at 1024²), which holds
/// every light from Mt Wilson to Avalon. After splatting it is blurred (σ ≈ 150 m),
/// since the passes use it for low-frequency glow.
enum CityEmissionMap {
    static let boundsMin = SIMD2<Float>(-52_000, -16_000)
    static let boundsMax = SIMD2<Float>(52_000, 88_000)
    static let resolution = 1024
    static let upwardFluxPerCandela: Float = 5
    /// Share of the upward light that bounced off the ground (see the comment above).
    static let groundBounceShare: Float = 0.8
    /// Relative colour of urban ground reflectance (linear Rec.709), normalised to luminance 1.
    static let groundReflectanceColour: SIMD3<Float> = {
        let c = SIMD3<Float>(1.12, 1.0, 0.78)
        return c / ColorMath.luminance(c)
    }()
    /// What the upward light is multiplied by: the direct share keeps the lamp colour, the
    /// bounced share takes the ground's. Luminance is unchanged.
    static var groundTint: SIMD3<Float> {
        SIMD3(repeating: 1 - groundBounceShare) + groundBounceShare * groundReflectanceColour
    }

    static func apply(to scene: Scene, lights: [DistantLight], extra: [DistantLight], config: StahlConfig) {
        let rgb = render(lights: lights + extra)
        let tex = TextureGen.hdr(name: "city.emissionMap", width: resolution, height: resolution, rgb: rgb, mipmaps: false)
        let id = scene.add(tex)
        scene.environment.cityEmissionMap = id
        scene.environment.cityEmissionBoundsMin = boundsMin
        scene.environment.cityEmissionBoundsMax = boundsMax
        scene.environment.cityEmissionScale = 1
        if let path = config.debugPath("city_emission_map.png") {
            TextureGen.writePNG(tex, to: path, hdrScale: 8)
        }
        if config.debugDirectory != nil {
            CityPreview.writeAll(lights: lights, config: config, emission: rgb)
        }
    }

    /// Splats and blurs the lights. Row 0 is Z = boundsMin.y (north), column 0 is X = boundsMin.x (west).
    static func render(lights: [DistantLight]) -> [SIMD3<Float>] {
        let n = resolution
        let size = boundsMax - boundsMin
        let texel = size / Float(n)
        let area = texel.x * texel.y
        let k = upwardFluxPerCandela / (.pi * area)
        let tint = groundTint
        // Splat in parallel into per-thread maps, then sum (deterministic: fixed chunking, summed in order).
        let chunks = 8
        var partial = [[SIMD3<Float>]](repeating: [], count: chunks)
        partial.withUnsafeMutableBufferPointer { pb in
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var map = [SIMD3<Float>](repeating: .zero, count: n * n)
                let lo = lights.count * c / chunks, hi = lights.count * (c + 1) / chunks
                for i in lo..<hi {
                    let l = lights[i]
                    let g = (SIMD2(l.position.x, l.position.z) - boundsMin) / texel - 0.5
                    let ix = Int(floor(g.x)), iz = Int(floor(g.y))
                    let f = g - SIMD2(Float(ix), Float(iz))
                    let e = l.color * tint * (l.intensity * k)
                    for (dx, dz, w) in [(0, 0, (1 - f.x) * (1 - f.y)), (1, 0, f.x * (1 - f.y)), (0, 1, (1 - f.x) * f.y), (1, 1, f.x * f.y)] {
                        let x = min(n - 1, max(0, ix + dx)), z = min(n - 1, max(0, iz + dz))
                        map[z * n + x] += e * w
                    }
                }
                pb[c] = map
            }
        }
        var map = partial[0]
        for c in 1..<chunks { for i in 0..<(n * n) { map[i] += partial[c][i] } }
        return blur(map, n: n, sigma: 1.5)
    }

    private static func blur(_ src: [SIMD3<Float>], n: Int, sigma: Float) -> [SIMD3<Float>] {
        let r = Int(ceil(sigma * 3))
        var w = (-r...r).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
        let s = w.reduce(0, +)
        w = w.map { $0 / s }
        var tmp = [SIMD3<Float>](repeating: .zero, count: n * n)
        var out = tmp
        src.withUnsafeBufferPointer { sb in
            tmp.withUnsafeMutableBufferPointer { tb in
                DispatchQueue.concurrentPerform(iterations: n) { z in
                    for x in 0..<n {
                        var acc = SIMD3<Float>.zero
                        for k in -r...r { acc += sb[z * n + min(n - 1, max(0, x + k))] * w[k + r] }
                        tb[z * n + x] = acc
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { tb in
            out.withUnsafeMutableBufferPointer { ob in
                DispatchQueue.concurrentPerform(iterations: n) { z in
                    for x in 0..<n {
                        var acc = SIMD3<Float>.zero
                        for k in -r...r { acc += tb[min(n - 1, max(0, z + k)) * n + x] * w[k + r] }
                        ob[z * n + x] = acc
                    }
                }
            }
        }
        return out
    }
}
