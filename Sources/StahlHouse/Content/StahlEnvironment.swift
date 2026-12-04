import Foundation
import Nightfall
import simd

/// Sky, moon, haze, wind and city glow for the two night presets.
/// World Y is height above sea level, so fog and cloud heights are altitudes.
enum StahlEnvironment {
    /// Unit vector towards an object at compass `azimuth` and `altitude` (degrees).
    static func direction(azimuth: Float, altitude: Float) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, h = altitude * .pi / 180
        return SIMD3(sin(a) * cos(h), sin(h), -cos(a) * cos(h))
    }

    static func make(_ preset: NightPreset, era: LightingEra) -> Environment {
        var e = Environment()
        switch preset {
        case .clear:
            // The Shulman night, 9 May 1960 around 21:30 PDT (reference 3 and 4.10): Moon ~98 % full,
            // ~34° high at azimuth ~135° (between the 21:00 and 22:00 positions, 30°/128° and 38°/142°).
            // Full-moon illuminance at the zenith is ~0.25 lux; at 34° with ~0.3 airmass extinction
            // at 240 m it is ≈ 0.13 lux.
            e.moon.direction = direction(azimuth: 135, altitude: 34)
            e.moon.illuminance = 0.13
            e.moon.phase = 0.98
            e.moon.color = SIMD3(0.88, 0.91, 1.0)
            // Haze: ~20 km visibility at the basin floor (Koschmieder V = 3.912 / β → β ≈ 2e-4 /m),
            // concentrated in the lowest ~500 m (scale height 400 m above sea level).
            e.fog.density = 2.0e-4
            e.fog.heightFalloff = 1.0 / 400
            e.fog.baseHeight = 0
            e.fog.anisotropy = 0.7
            e.fog.albedo = SIMD3(0.92, 0.92, 0.93)
            // Bortle 8–9: only the brightest stars.
            e.stars.luminance = 0.25
            e.stars.density = 0.06
            e.stars.twinkle = 0.25
            // Clouds off.
            e.clouds.coverage = 0
            e.clouds.baseAltitude = 1800
            e.clouds.thickness = 400
            e.clouds.density = 0.3
            // Light night land breeze from the mountains towards the sea (blowing to the SSW), ~1.5 m/s.
            e.wind.direction = simd_normalize(SIMD2(-0.35, 1.0))
            e.wind.speed = 1.5
            e.wind.gustiness = 0.25
        case .hazy:
            // A moonless, hazier night with a thin marine layer lit from below by the city.
            e.moon.direction = direction(azimuth: 250, altitude: -20)
            e.moon.illuminance = 0
            e.moon.phase = 0.1
            // ~9 km visibility (β ≈ 4.3e-4 /m), deeper haze layer (scale height 600 m).
            e.fog.density = 4.3e-4
            e.fog.heightFalloff = 1.0 / 600
            e.fog.baseHeight = 0
            e.fog.anisotropy = 0.65
            e.fog.albedo = SIMD3(0.93, 0.93, 0.94)
            e.stars.luminance = 0.15
            e.stars.density = 0.02
            e.stars.twinkle = 0.2
            // May-grey stratocumulus a few hundred metres above the house (reference 4.9: base 300–600 m),
            // broken into cells ~800 m across (featureSize / 2) with a few gaps where the sky shows.
            e.clouds.coverage = 0.65
            e.clouds.baseAltitude = 650
            e.clouds.thickness = 250
            e.clouds.density = 0.45
            e.clouds.type = 0.2
            e.clouds.featureSize = 1600
            e.wind.direction = simd_normalize(SIMD2(0.6, -0.8))   // weak onshore drift
            e.wind.speed = 1.0
            e.wind.gustiness = 0.15
        }
        // Urban sky glow at the horizon (nits) by lamp era (reference 4.9): LED neutral grey-white with a
        // slight warm cast, HPS orange-pink, 1960 a weaker blue-green-white. A Bortle 9 horizon towards the
        // basin is ~0.1–0.3 cd/m² (sky ~16–17 mag/arcsec² at the zenith is ~0.02 cd/m²).
        // The values below are the lower end of that range: at a photographic exposure for a lit
        // interior (EV100 ≈ 3) the sky must fall five or more stops under middle grey to read as
        // the deep, faintly warm black of a night photograph.
        let haze: Float = preset == .hazy ? 1.6 : 1.0
        switch era {
        case .led: e.atmosphere.skyGlow = SIMD3(0.075, 0.066, 0.055) * haze
        case .sodium: e.atmosphere.skyGlow = SIMD3(0.10, 0.06, 0.03) * haze
        case .shulman1960: e.atmosphere.skyGlow = SIMD3(0.03, 0.035, 0.035) * haze
        }
        e.atmosphere.skyGlowFalloff = 5
        e.atmosphere.mieScale = preset == .hazy ? 2.0 : 1.3
        // Ambient fallback (GI misses, glass, in-water scattering): the city's sky glow, faint.
        e.ambient = SIMD3(0.0025, 0.0024, 0.0026)

        // MARK: Atmosphere-group recommended haze (round 2) — content, please review and keep or move.
        // The haze over LA at night sits in a low layer under an inversion, mostly below the house
        // (240 m). Seen from the house, the long horizontal paths through that layer glow with
        // city light (the horizon band), while looking up crosses very little of it (dark sky).
        // The old single exponential (2e-4 /m, scale height 400 m) put as much haze above the house
        // as in a band, which washed the whole sky to one flat brown.
        // Visibility over the basin floor (y ≈ 75 m) is unchanged: Koschmieder V = 3.912 / σ.
        switch preset {
        case .clear:
            // σ(75 m) = 1.6e-4·e^(-75/180) + 0.9e-4 ≈ 1.95e-4 /m  →  V ≈ 20 km.
            // Layer top at 550 m (fading out by ~700 m): LA's night inversion usually sits at
            // 400-800 m, and reference 4.9 puts the haze in "the lowest ~500 m". With the top at
            // 380 m (only 140 m above the house) a line of sight 2° up left the lit haze within
            // 4 km, so the horizon band was a thin line; at 550 m it is several degrees tall and
            // fades into the clear air above it. The band's peak is unchanged (it is the
            // saturated glow of the lit haze), and so is the visibility over the basin floor.
            e.fog.density = 1.6e-4
            e.fog.heightFalloff = 1.0 / 180
            e.fog.baseHeight = 0
            e.fog.marineLayerDensity = 0.9e-4
            e.fog.marineLayerTop = 550
            e.fog.marineLayerFade = 300
        case .hazy:
            // σ(75 m) = 3.0e-4·e^(-75/250) + 2.2e-4 ≈ 4.4e-4 /m  →  V ≈ 9 km. Layer top under the 650 m deck.
            e.fog.density = 3.0e-4
            e.fog.heightFalloff = 1.0 / 250
            e.fog.baseHeight = 0
            e.fog.marineLayerDensity = 2.2e-4
            e.fog.marineLayerTop = 520
            e.fog.marineLayerFade = 200
        }
        // MARK: end of atmosphere-group block
        return e
    }
}
