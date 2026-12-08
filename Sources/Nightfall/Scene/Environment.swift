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
        /// Altitude above sea level (m) of world y = 0. The atmosphere model
        /// works in altitude, so a scene that puts its origin on a hillside at
        /// 240 m sets 240 here (added by the atmosphere group).
        public var worldOriginAltitude: Float = 0
        /// Ozone absorption multiplier (1 = Earth average). Ozone tints the
        /// twilight and the moonlit zenith slightly blue.
        public var ozoneScale: Float = 1
        public init() {}
    }

    public struct StarField: Sendable {
        /// Luminance scale of the brightest stars (nits).
        public var luminance: Float = 0.5
        public var density: Float = 0.5
        public var seed: Float = 1
        public var twinkle: Float = 0.3
        // How SkyPass reads these: `luminance` is the peak on-screen luminance
        // (nits, before extinction) of a magnitude-0 star; fainter stars scale
        // by 10^(-0.4 m). `density` in [0, 1] sets the faintest magnitude drawn:
        // m_limit = 1 + 6 × density (0.5 → 4, about what a camera sees under a
        // city sky). `twinkle` in [0, 1] scales scintillation, stronger near
        // the horizon.
        public init() {}
    }

    public struct CloudLayer: Sendable {
        /// Fraction of the sky covered, 0…1. 0 skips the cloud pass entirely.
        public var coverage: Float = 0.3
        /// Altitude of the cloud base above sea level (m).
        public var baseAltitude: Float = 1500
        /// Vertical extent of the layer (m).
        public var thickness: Float = 800
        /// Extinction scale, 0…1 (1 = 0.12 /m inside fully dense cloud).
        public var density: Float = 0.5
        /// Shape, 0…1: 0 = flat stratus deck, 1 = heaped cumulus (added by the atmosphere group).
        public var type: Float = 0.3
        /// Horizontal size of the larger cloud features (m).
        public var featureSize: Float = 4000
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
        // Added by the atmosphere group. The marine layer is a slab of haze of
        // constant extinction from the ground up to `marineLayerTop`, fading
        // out over `marineLayerFade` metres above that. It adds to the
        // exponential height fog above.
        /// Extinction inside the marine layer (1/m). 0 = no layer. 0.0003 gives
        /// ~10 km visibility; 0.002 is a thick, milky haze.
        public var marineLayerDensity: Float = 0
        /// World y (m) of the top of the marine layer.
        public var marineLayerTop: Float = 0
        /// Thickness (m) of the soft transition at the top of the layer.
        public var marineLayerFade: Float = 50
        /// How much 3D noise breaks up the height fog near the camera, 0…1.
        public var noiseAmount: Float = 0.5
        /// Size of the fog noise features (m).
        public var noiseScale: Float = 30
        /// How far (m) the far fog raymarch goes for sky pixels; geometry is
        /// fogged to its own depth however far it is.
        public var maxDistance: Float = 40_000
        public init() {}
    }

    public struct Wind: Sendable {
        public var direction: SIMD2<Float> = SIMD2(1, 0)
        public var speed: Float = 3
        public var gustiness: Float = 0.3
        public init() {}
    }

    /// The one directional light that lights surfaces (deferred, forward and
    /// ray-traced hits), casts the cascaded shadows and lights the fog with
    /// those shadows: the sun when it is up, otherwise the moon. Worked out
    /// each frame by `directionalLight(cameraPosition:)`.
    public struct DirectionalLight: Equatable, Sendable {
        public enum Source: Equatable, Sendable { case none, moon, sun }
        public var source: Source
        /// Unit vector pointing towards the light.
        public var direction: SIMD3<Float>
        /// Normalised colour; `color * illuminance` is the rgb illuminance.
        public var color: SIMD3<Float>
        /// Illuminance at the ground on a surface facing the light (lux).
        public var illuminance: Float
        /// Angular radius of the disc (radians): sets the shadow penumbra and highlight size.
        public var angularRadius: Float
    }

    public var moon = Moon()
    /// Unit vector pointing towards the sun.
    public var sunDirection: SIMD3<Float> = SIMD3(0, -1, 0)
    /// Illuminance of the sun at the top of the atmosphere (lux; the real sun
    /// is about 128 000). 0 = no sun, as at night. The air dims and reddens it
    /// on the way down (more so near the horizon), and it fades out as the
    /// disc sets. Lights the sky, clouds and fog, and, while it is brighter
    /// at the ground than the moon, surfaces and shadows too
    /// (`directionalLight(cameraPosition:)`).
    public var sunIlluminance: Float = 0
    public var atmosphere = Atmosphere()
    public var stars = StarField()
    public var clouds = CloudLayer()
    public var fog = Fog()
    public var wind = Wind()
    /// Ambient irradiance / π (what a white Lambertian surface reflects, nits):
    /// the fallback for GI rays and reflections that miss, glass and in-water scattering.
    public var ambient: SIMD3<Float> = SIMD3(0.004, 0.005, 0.007)
    /// Top-down map of city emission (nits per texel value) for far-fog
    /// scattering, and the world XZ rectangle it covers.
    ///
    /// Precisely (as read by SkyPass, CloudPass and VolumetricFogPass): texel
    /// rgb × `cityEmissionScale` is the average upward luminance (cd/m²) of
    /// the ground inside that texel, seen from straight above: street lights,
    /// lit windows, the light they bounce off the ground, all averaged over
    /// the texel's area. The ground is treated as a Lambertian emitter, so
    /// upward flux is π × that value in lm/m². Typical values: dark land or
    /// sea 0, suburbs 0.05–0.3, a dense centre 0.5–2, a single texel on a big
    /// lit boulevard up to ~5. u runs along +X from `cityEmissionBoundsMin.x`
    /// to `cityEmissionBoundsMax.x`; v runs along +Z from `cityEmissionBoundsMin.y`
    /// (v = 0, first row) to `cityEmissionBoundsMax.y`. Outside the rectangle
    /// the city is dark, so leave a dark margin. Any colour format works
    /// (`.rgba16Float` recommended); the renderer resamples it to 512² once.
    /// When nil, the sky falls back to the painted `atmosphere.skyGlow` term.
    public var cityEmissionMap: TextureID?
    public var cityEmissionBoundsMin: SIMD2<Float> = SIMD2(-1000, -1000)
    public var cityEmissionBoundsMax: SIMD2<Float> = SIMD2(1000, 1000)
    public var cityEmissionScale: Float = 1
    /// World y (m) of the ground the emission map lies on (e.g. the basin
    /// floor). Heights above it set how blurred the city looks from the haze
    /// and clouds overhead (added by the atmosphere group).
    public var cityEmissionHeight: Float = 0
    /// Artistic multiplier on all city light scattered by the sky, haze and
    /// clouds (1 = physical). Keep it at 1 unless the map is known to be off.
    public var cityGlowStrength: Float = 1
    /// How much light the city's lamps send sideways, relative to the map
    /// (unitless). The map only describes light going up (what a satellite
    /// sees). The lamps we see from the hills also shine sideways, and that
    /// light lights the low haze over the city much more than the upward light
    /// does. The sideways lamp intensity per square metre of city is taken as
    /// `cityHorizontalEmission × map luminance` (cd/m² per nit).
    /// For a map built with "upward flux = k × lamp intensity" this is π / k:
    /// the stahl map uses k = 5, so 0.63. 0 turns the effect off.
    /// (Added by the atmosphere group.)
    public var cityHorizontalEmission: Float = 0.63
    /// Fraction of that sideways light with no upward cutoff, 0…1. Street lamps
    /// are shielded (nothing above ~15° over the horizontal), but lit windows,
    /// signs, floodlit façades and headlights shine out at every elevation, so
    /// they light the haze high above them too. 0 treats the whole city as
    /// shielded street lamps.
    public var cityUnshieldedFraction: Float = 0.4

    public init() {}

    /// The directional light seen from `cameraPosition` (the air between the
    /// camera and the sun depends a little on the camera's altitude): the sun
    /// while it is brighter at the ground than the moon, else the moon. Where
    /// the two are close the light fades out and back in from the new
    /// direction. With `sunIlluminance` 0 it is exactly the moon.
    public func directionalLight(cameraPosition: SIMD3<Float>) -> DirectionalLight {
        AtmosphereModel.directionalLight(environment: self, cameraPosition: cameraPosition)
    }

    func uniforms(time: Float, fogRange: Float, light: DirectionalLight) -> NFSceneUniforms {
        var u = NFSceneUniforms()
        u.moonDirection = SIMD4(simd_normalize(moon.direction), moon.illuminance)
        u.moonColor = SIMD4(moon.color, moon.phase)
        u.sunDirection = SIMD4(simd_normalize(sunDirection), sunIlluminance)
        u.skyGlow = SIMD4(atmosphere.skyGlow, atmosphere.skyGlowFalloff)
        u.ambient = SIMD4(ambient, 0)
        u.fogParams = SIMD4(fog.density, fog.heightFalloff, fog.baseHeight, fog.anisotropy)
        u.fogAlbedo = SIMD4(fog.albedo, fogRange)
        u.atmosphere = SIMD4(atmosphere.planetRadius, atmosphere.thickness, atmosphere.rayleighScale, atmosphere.mieScale)
        u.clouds = SIMD4(clouds.coverage, clouds.baseAltitude, clouds.thickness, clouds.density)
        u.wind = SIMD4(wind.direction.x, wind.direction.y, wind.speed, wind.gustiness)
        u.stars = SIMD4(stars.luminance, stars.density, stars.seed, stars.twinkle)
        u.cityEmissionBounds = SIMD4(cityEmissionBoundsMin.x, cityEmissionBoundsMin.y, cityEmissionBoundsMax.x, cityEmissionBoundsMax.y)
        u.directionalLight = SIMD4(light.direction, light.illuminance)
        u.directionalColor = SIMD4(light.color, light.angularRadius)
        u.cityEmissionScale = cityEmissionScale
        u.cityEmissionTexture = Int32(cityEmissionMap?.index ?? -1)
        u.moonAngularRadius = moon.angularRadius
        u.time = time
        return u
    }
}
