import Foundation
import Nightfall
import simd

/// The house's lights as photometric area lights, each with a matching
/// emissive mesh so reflections and the ray-traced views see the emitter.
///
/// The house is lit the way a photographer would leave it for a night picture: the opal
/// globes, table lamps and a dim kitchen are on; the terrace is mostly dark with a few
/// pools of light; the pool glows from below.
///
/// Assumptions (lumens leaving the fixture, luminance from `Photometry`):
///   - Prescolite opal globes ×3: 1,700 lm each leaving a 0.25 m-radius sphere ≈ 690 nits
///     (a 150 W incandescent, ~2,600 lm, through ~65 % opal glass), 2,850 K. Cached shadows.
///   - Luminous kitchen ceiling: a quarter on, 2,600 lm out of a 3.84 × 6.0 m diffuser
///     ≈ 36 nits, 3,300 K, textured with the panel grid. Cached shadows.
///   - Underwater pool lights ×2: incandescent niche lamps, ~800 lm each after the lens and
///     an ageing reflector, from a 0.14 m-radius lens ≈ 4,200 nits, 3,000 K. The water absorbs
///     the red, so the warm lamp turns the white plaster deep turquoise; with 1,600 lm in a
///     60 m² pool the floor sits about a stop over middle grey at EV100 2.6. Cached shadows.
///   - Soffit downlights: R20 30 W flood ≈ 250 cd on axis from a 50 mm-radius lens
///     ≈ 32,000 nits, 2,850 K, no shadows. Only the entry walk (3) and the carport (1) are
///     on; the two over the living-wing terrace are off, so that terrace stays dark.
///   - Table lamps ×3: 60 W ≈ 800 lm, ~500 lm through the drum shade (0.15 m radius sphere
///     equivalent) ≈ 560 nits, 2,700 K. No shadows.
///   - Fire: ~1,500 lm of flame from a 0.7 m × 0.07 m tube ≈ 1,300 nits, 1,900 K, flickering.
///     Cached shadows (it does not move; the hood must block it).
enum HouseLights {
    typealias L = HouseLayout

    static let globeLumens: Float = 1_700
    static let kitchenLumens: Float = 2_600
    static let poolLightLumens: Float = 800
    static let downlightCandela: Float = 250
    static let downlightNits: Float = downlightCandela / (Float.pi * 0.05 * 0.05)
    static let poolLightNits: Float = Photometry.panelLuminance(lumens: poolLightLumens, area: .pi * 0.14 * 0.14)
    static let fireNits: Float = 1500 / (.pi * (2 * .pi * 0.07 * 0.7 + 4 * .pi * 0.07 * 0.07))

    /// Soffit downlight positions (reference frame, plan) and whether each is on.
    static let downlights: [(position: SIMD2<Float>, on: Bool)] = [
        (SIMD2(-16.5, 7.5), true), (SIMD2(-10.6, 7.6), true), (SIMD2(-4.6, 7.5), true),   // entry walk
        (SIMD2(-1.3, 10.4), false), (SIMD2(-1.3, 15.6), false),                           // living-wing terrace
        (SIMD2(-15.2, 3.0), true),                                                        // carport
    ]

    /// Underwater pool lights: position (reference) and the direction they face.
    static let poolLights: [(SIMD3<Float>, SIMD3<Float>)] = [
        (SIMD3(-8.6, -0.65, L.poolWest.max.y + L.lip - 0.005), SIMD3(0, 0, -1)),
        (SIMD3(-5.0, -0.60, L.poolNorth.min.y - L.lip + 0.005), SIMD3(0, 0, 1)),
    ]

    struct Handles {
        var fireLight: Int
        var fireLuminance: Float
    }

    static func build(scene: Scene, solid: inout MeshBatch, emissive: inout MeshBatch, spots: HouseInterior.LampSpots,
                      _ m: HouseMaterials) -> Handles {
        func w(_ p: SIMD3<Float>) -> SIMD3<Float> { Site.world(p) }
        let down = SIMD3<Float>(0, -1, 0)

        // Globe pendants: opal sphere, stem and ceiling canopy.
        for z in L.globeZ {
            let c = SIMD3(L.globeX, L.globeCentreY, z)
            emissive.add(MeshBuilder.sphere(radius: L.globeRadius, segments: 40, rings: 20, center: c), m.globe)
            let top = c.y + L.globeRadius
            solid.add(Shapes.lathe([SIMD2(0, top - 0.02), SIMD2(0.045, top - 0.015), SIMD2(0.035, top + 0.03), SIMD2(0, top + 0.03)], segments: 16,
                                   center: SIMD3(c.x, 0, c.z)), m.trim)
            solid.add(Shapes.cylinder(from: SIMD3(c.x, top + 0.03, c.z), to: SIMD3(c.x, L.ceiling, c.z), radius: 0.006, segments: 8), m.darkMetal)
            solid.add(Shapes.cylinder(from: SIMD3(c.x, L.ceiling - 0.03, c.z), to: SIMD3(c.x, L.ceiling, c.z), radius: 0.06, segments: 16), m.trim)
            scene.add(AreaLight(shape: .sphere(radius: L.globeRadius), transform: simd_float4x4(translation: w(c)),
                                color: Photometry.warm2850, luminance: m.globeNits, range: 28, shadowMode: .cached))
        }

        // Luminous kitchen ceiling (textured rect, facing down).
        let k0 = L.kitchenMin, k1 = L.kitchenMax
        let kc = SIMD3((k0.x + k1.x) * 0.5, L.luminousCeilingY - 0.005, (k0.y + k1.y) * 0.5)
        scene.add(AreaLight(shape: .rect(width: k1.x - k0.x, height: k1.y - k0.y), transform: AreaLight.transform(at: w(kc), facing: down),
                            color: ColorMath.blackbody(kelvin: 3300), luminance: m.luminousNits, texture: m.luminousTexture,
                            range: 22, shadowMode: .cached))

        // Pool lights: niche ring and lens in the wall.
        for (p, dir) in poolLights {
            let back = p - dir * 0.03
            solid.add(Shapes.cylinder(from: back, to: p + dir * 0.012, radius: 0.19, segments: 24), m.stainless)
            emissive.add(Shapes.cylinder(from: p, to: p + dir * 0.016, radius: 0.14, segments: 24), m.poolLens)
            scene.add(AreaLight(shape: .disk(radius: 0.14), transform: AreaLight.transform(at: w(p + dir * 0.02), facing: dir),
                                color: Photometry.warm3000, luminance: poolLightNits, range: 18, shadowMode: .cached))
        }

        // Soffit downlights: a small cylinder can under the deck ribs.
        for (d, on) in downlights {
            let y = L.ceiling
            solid.add(Shapes.cylinder(from: SIMD3(d.x, y - 0.07, d.y), to: SIMD3(d.x, y + 0.02, d.y), radius: 0.075, segments: 20), m.trim)
            let lens = HG.flat(d.x - 0.045, d.y - 0.045, d.x + 0.045, d.y + 0.045, y: y - 0.072, up: false)
            guard on else { solid.add(lens, m.gypsum); continue }   // switched off: a matte lens
            emissive.add(lens, m.downlightLens)
            scene.add(AreaLight(shape: .spot(radius: 0.05, innerAngle: 0.38, outerAngle: 0.62),
                                transform: AreaLight.transform(at: w(SIMD3(d.x, y - 0.075, d.y)), facing: down),
                                color: Photometry.warm2850, luminance: downlightNits, range: 14, shadowMode: .none))
        }

        // Table lamps (shades are emissive meshes from the interior).
        let lampNits = Photometry.sphereLuminance(lumens: 500, radius: 0.15)
        for p in [spots.livingLamp, spots.masterLamp, spots.childLamp] {
            scene.add(AreaLight(shape: .sphere(radius: 0.13), transform: simd_float4x4(translation: w(p)),
                                color: Photometry.incandescent2700, luminance: lampNits, range: 9, shadowMode: .none))
        }

        // Fire.
        let fireIndex = scene.areaLights.count
        scene.add(AreaLight(shape: .tube(length: 0.7, radius: 0.07), transform: simd_float4x4(translation: w(spots.fire)),
                            color: ColorMath.blackbody(kelvin: 1900), luminance: fireNits, range: 12, shadowMode: .cached))
        return Handles(fireLight: fireIndex, fireLuminance: fireNits)
    }
}
