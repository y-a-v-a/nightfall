import Foundation
import simd

/// Everything about the world that is not geometry: sky, moon, fog, clouds,
/// the distant city glow and wind. Read by Sky, Cloud, Fog, lighting and water.
public struct Environment: Sendable {
    public struct Moon: Sendable {
        /// Unit vector pointing towards the moon.
        public var direction: SIMD3<Float> = simd_normalize(SIMD3(-0.3, 0.45, -0.85))
        /// Illuminance at the ground (lux). Full moon ≈ 0.25.
        public var illuminance: Float = 0.12
        /// 0 = new, 1 = full.
        public var phase: Float = 0.8
        public var color: SIMD3<Float> = SIMD3(0.85, 0.9, 1.0)
        /// Angular radius (radians). The real moon is ≈ 0.0045.
        public var angularRadius: Float = 0.0045
        public init() {}
    }

    public struct Atmosphere: Sendable {
        public var planetRadius: Float = 6_360_000
        public var thickness: Float = 100_000
        public var rayleighScale: Float = 1
        public var mieScale: Float = 1
        /// Luminance of the urban sky glow at the horizon (nits) and its falloff with elevation.
        public var skyGlow: SIMD3<Float> = SIMD3(0.06, 0.035, 0.02)
        public var skyGlowFalloff: Float = 4
        public init() {}
    }

    public struct StarField: Sendable {
        /// Luminance scale of the brightest stars (nits).
        public var luminance: Float = 0.5
        public var density: Float = 0.5
        public var seed: Float = 1
        public var twinkle: Float = 0.3
        public init() {}
    }

    public struct CloudLayer: Sendable {
        public var coverage: Float = 0.3
        public var baseAltitude: Float = 1500
        public var thickness: Float = 800
        public var density: Float = 0.5
        public init() {}
    }

    public struct Fog: Sendable {
        /// Extinction at `baseHeight` (1/m).
        public var density: Float = 0.0015
        /// Exponential falloff with height (1/m).
        public var heightFalloff: Float = 0.02
        public var baseHeight: Float = 0
        /// Henyey-Greenstein anisotropy.
        public var anisotropy: Float = 0.6
        public var albedo: SIMD3<Float> = SIMD3(0.9, 0.9, 0.9)
        public init() {}
    }

    public struct Wind: Sendable {
        public var direction: SIMD2<Float> = SIMD2(1, 0)
        public var speed: Float = 3
        public var gustiness: Float = 0.3
        public init() {}
    }

    public var moon = Moon()
    /// Sun illuminance is 0 at night; kept for completeness.
    public var sunDirection: SIMD3<Float> = SIMD3(0, -1, 0)
    public var sunIlluminance: Float = 0
    public var atmosphere = Atmosphere()
    public var stars = StarField()
    public var clouds = CloudLayer()
    public var fog = Fog()
    public var wind = Wind()
    /// Ambient irradiance / π (what a white Lambertian surface reflects, nits)
    /// used by placeholder GI and as a last-resort fallback.
    public var ambient: SIMD3<Float> = SIMD3(0.004, 0.005, 0.007)
    /// Top-down map of city emission (nits per texel value) for far-fog
    /// scattering, and the world XZ rectangle it covers.
    public var cityEmissionMap: TextureID?
    public var cityEmissionBoundsMin: SIMD2<Float> = SIMD2(-1000, -1000)
    public var cityEmissionBoundsMax: SIMD2<Float> = SIMD2(1000, 1000)
    public var cityEmissionScale: Float = 1

    public init() {}

    func uniforms(time: Float) -> NFSceneUniforms {
        var u = NFSceneUniforms()
        u.moonDirection = SIMD4(simd_normalize(moon.direction), moon.illuminance)
        u.moonColor = SIMD4(moon.color, moon.phase)
        u.sunDirection = SIMD4(simd_normalize(sunDirection), sunIlluminance)
        u.skyGlow = SIMD4(atmosphere.skyGlow, atmosphere.skyGlowFalloff)
        u.ambient = SIMD4(ambient, 0)
        u.fogParams = SIMD4(fog.density, fog.heightFalloff, fog.baseHeight, fog.anisotropy)
        u.fogAlbedo = SIMD4(fog.albedo, 160)
        u.atmosphere = SIMD4(atmosphere.planetRadius, atmosphere.thickness, atmosphere.rayleighScale, atmosphere.mieScale)
        u.clouds = SIMD4(clouds.coverage, clouds.baseAltitude, clouds.thickness, clouds.density)
        u.wind = SIMD4(wind.direction.x, wind.direction.y, wind.speed, wind.gustiness)
        u.stars = SIMD4(stars.luminance, stars.density, stars.seed, stars.twinkle)
        u.cityEmissionBounds = SIMD4(cityEmissionBoundsMin.x, cityEmissionBoundsMin.y, cityEmissionBoundsMax.x, cityEmissionBoundsMax.y)
        u.cityEmissionScale = cityEmissionScale
        u.cityEmissionTexture = Int32(cityEmissionMap?.index ?? -1)
        u.moonAngularRadius = moon.angularRadius
        u.time = time
        return u
    }
}
