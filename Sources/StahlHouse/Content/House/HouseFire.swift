import DemoKit
import Foundation
import Nightfall
import simd

/// The low log fire on the raised stone hearth: a bed of embers, three charred logs with
/// glowing cracks underneath, and two crossed soft flame cards (clear glass panes that only
/// add light, with a flame-shaped emission texture), plus one flickering area light.
///
/// Photometry: a small three-log fire gives roughly 1,500–3,000 lm, most of it low and
/// orange. Here: 1,800 lm from a 0.5 m × 0.07 m tube at ~1,950 K in the flames.
/// The flame cards peak at ~2,000 nits (a wood flame is ~2,000–6,000 nits). The hot embers
/// are ~220 nits and the dull ones ~45 nits, so they stay orange instead of clipping to white.
enum HouseFire {
    static let lumens: Float = 1800
    static let kelvin: Float = 1950
    static let tubeLength: Float = 0.5
    static let tubeRadius: Float = 0.07
    /// Lambertian capsule: L = Φ / (π A), A = 2πrL + 4πr².
    static var nits: Float {
        lumens / (.pi * (2 * .pi * tubeRadius * tubeLength + 4 * .pi * tubeRadius * tubeRadius))
    }

    /// The fire's materials (kept here so HouseMaterials stays untouched).
    struct Materials {
        let char: MaterialID      // charred log bark
        let emberHot: MaterialID
        let emberDim: MaterialID
        let flame: MaterialID     // clear pane + emission texture (forward glass pass)

        init(scene: Scene) {
            char = scene.add(Material(name: "fire.char", baseColor: SIMD3(0.045, 0.038, 0.033), roughness: 0.92))
            emberHot = scene.add(Material.emissive(name: "fire.ember.hot", color: SIMD3(1.0, 0.30, 0.05), nits: 220))
            emberDim = scene.add(Material.emissive(name: "fire.ember.dim", color: SIMD3(1.0, 0.17, 0.03), nits: 45))
            var f = Material.glass(name: "fire.flame", tint: SIMD3(1, 1, 1), roughness: 0.02)
            f.ior = 1.001                       // no Fresnel reflection: the card only adds light
            f.emissiveColor = ColorMath.blackbody(kelvin: 2100)
            f.emissiveLuminance = 2000
            f.emissiveTexture = scene.add(HouseFire.flameTexture())
            flame = scene.add(f)
        }
    }

    /// Flame tongues, linear RGB, black (no emission) around them. v = 0 is the top row.
    static func flameTexture() -> TextureAsset {
        TextureGen.color(name: "fire.flame", width: 128, height: 192, srgb: false) { u, v in
            let y = 1 - v                      // height up the card, 0 at the logs
            var best: Float = 0
            let tongues: [(Float, Float, Float)] = [(0.30, 0.10, 0.55), (0.43, 0.12, 0.85), (0.55, 0.11, 0.95),
                                                    (0.66, 0.10, 0.70), (0.77, 0.08, 0.45), (0.20, 0.07, 0.35)]
            for (k, t) in tongues.enumerated() {
                let (x0, w, h) = t
                guard y < h else { continue }
                let rise = y / h
                let sway = 0.035 * sin(rise * 7 + Float(k) * 1.7) * rise
                let half = w * pow(1 - rise, 0.65) * (0.75 + 0.25 * sin(rise * 3.1 + Float(k)))
                let d = abs(u - x0 - sway) / max(half, 1e-3)
                let edge = 1 - smoothstep(0.15, 1.0, d)
                best = max(best, edge * (1 - smoothstep(0.55, 1.0, rise)))
            }
            // Broken, flickery texture inside the tongues, and a soft glow sheet low down.
            let n = Noise.fbm(u * 9, y * 6, octaves: 3, seed: 5) * 0.5 + 0.5
            let base = (1 - smoothstep(0.0, 0.18, y)) * (1 - smoothstep(0.12, 0.42, abs(u - 0.5))) * 0.55
            // Fade to black at the bottom and top rows too, so the sampler never bleeds the bright
            // base into the top edge.
            let rim = smoothstep(0.0, 0.05, y) * (1 - smoothstep(0.93, 0.99, y)) * smoothstep(0.0, 0.04, u) * (1 - smoothstep(0.96, 1.0, u))
            let k = max(best * (0.55 + 0.6 * n), base) * rim
            // Hotter (yellower) low and in the middle, deeper orange at the tips.
            let hot = 1 - smoothstep(0.05, 0.6, y)
            let col = SIMD3<Float>(1, 0.62 + 0.25 * hot, 0.30 + 0.35 * hot)
            return SIMD4(col * k, 1)
        }
    }

    /// Builds the fire bed on a hearth centred at `c` (plan) with its top at `top`.
    /// Solid parts go to `solid`, glowing parts to `emissive`, the flame cards to `flames`
    /// (their own moving instance). Returns the light's centre.
    static func build(c: SIMD2<Float>, top: Float, solid: inout MeshBatch, emissive: inout MeshBatch, flames: inout MeshBatch,
                      _ m: HouseMaterials, _ f: Materials, rng: inout ContentRNG) -> SIMD3<Float> {
        // Ash pan and a low steel grate.
        solid.add(Soft.box(SIMD3(c.x - 0.62, top, c.y - 0.26), SIMD3(c.x + 0.62, top + 0.02, c.y + 0.26), radius: 0.008), m.darkMetal)
        for dz: Float in [-0.12, 0.12] {
            solid.add(Soft.tube([SIMD3(c.x - 0.36, top + 0.02, c.y + dz), SIMD3(c.x - 0.30, top + 0.07, c.y + dz),
                                 SIMD3(c.x + 0.30, top + 0.07, c.y + dz), SIMD3(c.x + 0.36, top + 0.02, c.y + dz)],
                                radius: 0.008, bend: 0.03, sides: 8), m.darkMetal)
        }
        // Ember bed: lumpy glowing coals over the pan, the hot ones near the middle.
        for k in 0..<46 {
            let a = rng.range(0, 2 * .pi), rr = sqrt(rng.unit())
            let p = SIMD3(c.x + cos(a) * rr * 0.42, top + 0.025, c.y + sin(a) * rr * 0.17)
            let s = rng.range(0.018, 0.04)
            var lump = Vegetation.blob(center: .zero, radius: 1, squash: 0.6, roughness: 0.5, seed: UInt32(300 + k))
            lump = lump.transformed(by: simd_float4x4(translation: p, rotation: simd_quatf(angle: rng.range(0, 6), axis: SIMD3(0, 1, 0)),
                                                      scale: SIMD3(s * 1.3, s, s)))
            let hot = rr < 0.55 && rng.chance(0.7)
            emissive.add(lump, hot ? f.emberHot : f.emberDim)
        }
        // Three logs: two crossing low, one resting on them; charred bark with glowing
        // splits on their undersides.
        let logs: [(SIMD3<Float>, Float, Float, Float)] = [
            (SIMD3(c.x - 0.12, top + 0.075, c.y - 0.03), 0.20, 0.62, 0.058),
            (SIMD3(c.x + 0.14, top + 0.075, c.y + 0.04), -0.24, 0.58, 0.052),
            (SIMD3(c.x + 0.01, top + 0.16, c.y + 0.0), 0.05, 0.55, 0.048),
        ]
        for (k, (p, yaw, len, r)) in logs.enumerated() {
            let dir = SIMD3(cos(yaw), 0, -sin(yaw))
            let a = p - dir * len / 2, b = p + dir * len / 2
            var path: [SIMD3<Float>] = []
            for s in 0...16 {
                let t = Float(s) / 16
                path.append(a + (b - a) * t + SIMD3(0, 0.008 * sin(t * 5 + Float(k)), 0.006 * cos(t * 4 + Float(k))))
            }
            // Mottled char: black patches and grey ash (vertex colour darkens the base).
            var log = Soft.tube(path, radius: r, sides: 16, taper: 0.15)
            for i in log.vertices.indices {
                let q = log.vertices[i].position * 28
                let n = Noise.fbm(q.x, q.y + q.z, octaves: 3, seed: UInt32(31 + k)) * 0.5 + 0.5
                let up = max(0, log.vertices[i].normal.y)
                // Knobbly, split bark rather than a smooth pipe.
                let ridge = Noise.ridged(q.x * 0.6, q.y * 2.5 + q.z * 0.6, octaves: 2, seed: UInt32(7 + k))
                log.vertices[i].position += log.vertices[i].normal * (r * (0.32 * ridge - 0.12))
                log.vertices[i].color = ColorMath.packRGBA8(SIMD4(SIMD3(repeating: 0.25 + 0.75 * n * (0.5 + 0.5 * up)), 1))
            }
            solid.add(log, f.char)
            // Glowing cracks: a slightly fatter, thin strip just under the log.
            for s in 0..<4 {
                let t0 = 0.12 + Float(s) * 0.2, t1 = t0 + rng.range(0.07, 0.13)
                let q0 = a + (b - a) * t0 - SIMD3(0, r * 0.62, 0), q1 = a + (b - a) * t1 - SIMD3(0, r * 0.62, 0)
                emissive.add(Soft.tube([q0, q1], radius: r * 0.42, sides: 8), k == 2 ? f.emberDim : f.emberHot)
            }
            // A glowing end grain on one end of each log.
            emissive.add(Shapes.cylinder(from: b - dir * 0.004, to: b + dir * 0.002, radius: r * 0.8, segments: 12), f.emberDim)
        }
        // Flame cards: two crossed panes standing on the logs (uv v = 0 at the top).
        let cardW: Float = 0.62, cardH: Float = 0.42
        for (yaw, scale) in [(Float(0.0), Float(1.0)), (Float(.pi / 2 + 0.35), Float(0.7))] {
            let w = cardW * scale, h = cardH * (0.85 + 0.15 * scale)
            let right = SIMD3(cos(yaw), 0, -sin(yaw)), up = SIMD3<Float>(0, 1, 0)
            let base = SIMD3(c.x, top + 0.09, c.y)
            let n = simd_cross(right, up)
            var g = MeshGeometry()
            for (cu, cv) in [(Float(0), Float(1)), (1, 1), (1, 0), (0, 0)] {
                let pos = base + right * ((cu - 0.5) * w) + up * ((1 - cv) * h)
                g.vertices.append(Vertex(position: pos, normal: n, tangent: SIMD4(right, 1), uv0: SIMD2(cu, cv)))
            }
            g.indices = [0, 1, 2, 0, 2, 3]
            flames.add(g, f.flame)
        }
        return SIMD3(c.x, top + 0.27, c.y)
    }

    /// The fire's area light (flickered by HouseRuntime). Returns its index.
    static func addLight(scene: Scene, at p: SIMD3<Float>) -> Int {
        let index = scene.areaLights.count
        scene.add(AreaLight(shape: .tube(length: tubeLength, radius: tubeRadius), transform: simd_float4x4(translation: Site.world(p)),
                            color: ColorMath.blackbody(kelvin: kelvin), luminance: nits, range: 10, shadowMode: .cached))
        return index
    }
}
