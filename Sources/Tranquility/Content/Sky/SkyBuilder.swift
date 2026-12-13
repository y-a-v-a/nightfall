import DemoKit
import Foundation
import Nightfall
import simd

/// The sky of an airless world: the sun, the Earth and the stars
/// (docs/reference/apollo-11-tranquility-base.md, section 2).
enum SkyBuilder {
    /// Sunlight at the Moon on 21 July 1969 (lux): 128 000 at 1 AU, the Earth near aphelion.
    static let sunIlluminance: Float = 124_000
    /// Angular radius of the Earth from the Moon (radians): 1.889° across.
    static let earthAngularRadius: Float = 0.01648
    /// The point of the Earth under the Moon at the first step: the central Pacific.
    static let subLunarLatitude: Float = -6.0
    static let subLunarLongitude: Float = -153.1
    /// The Earth's north pole, seen facing the Earth: this many degrees clockwise from "up".
    static let earthPoleAngle: Float = 70
    /// Texels round the Earth's equator in the baked map.
    static let earthTextureWidth = 4096

    static func apply(to scene: Scene, config: TranquilityConfig) {
        var env = Environment.airless(planetRadius: Site.moonRadius)
        env.sunDirection = config.sunDirection
        env.sunIlluminance = sunIlluminance
        // The mare below the horizon, where no mesh covers it.
        env.atmosphere.groundAlbedo = 0.085

        var earth = Environment.Planet(direction: config.earthDirection, angularRadius: earthAngularRadius)
        let view = earthView(config: config)
        earth.poleAxis = view.pole
        earth.rotation = view.rotation
        // The sunlit disc, baked for this sun and this view (`EarthLighting`): the renderer's
        // Lambert law multiplies the map by μ0, which the bake divides out, so the clouds, their
        // relief and shadows, the glint, the air's reddening and its blue limb are all in the map.
        // 4096 texels round the equator (~10 km): the 450 mm view spans the disc with ~1050 pixels.
        let values = EarthLighting.radiance(width: earthTextureWidth, seed: config.seed, view: view)
        let lit = TextureAsset(name: "Earth (lit)", width: earthTextureWidth, height: earthTextureWidth / 2, format: .rgba16Float,
                               pixels: values.withUnsafeBytes { Array($0) })
        if let path = config.debugPath("earth-albedo.png") { TextureGen.writePNG(EarthTexture.make(width: 2048, seed: config.seed), to: path) }
        if let path = config.debugPath("earth-lit.png") {
            TextureGen.writePNG(EarthLighting.preview(values, width: earthTextureWidth, view: view), to: path)
        }
        earth.albedoTexture = scene.add(lit)
        // What reflections, bounce light and the earthlight see: the colour of the disc as this
        // view sees it (the bake's own weather, sea and air: a blue disc with white weather) at
        // the Earth's measured brightness (`earthColor`).
        let mean = EarthLighting.meanAlbedo(values, width: earthTextureWidth, view: view)
        earth.color = earthColor(meanAlbedo: mean)
        contentLog(String(format: "sky: Earth's mean albedo %.3f %.3f %.3f, as a Lambert sphere %.3f %.3f %.3f",
                          mean.x, mean.y, mean.z, earth.color.x, earth.color.y, earth.color.z))
        // The air's blue rim is in the bake, on the lit limb only. (The renderer's limb glow reached
        // past the terminator and drew a faint blue band along the night side.)
        earth.limbGlow = .zero
        env.planet = earth

        configureStars(&env)

        if config.time == .night {
            // The sun is far below the horizon behind us; the nearly full Earth is the light.
            env.usePlanetAsNightLight()
        }
        scene.environment = env
    }

    /// The Earth's visual geometric albedo, its brightness at full phase over a white Lambert
    /// disc's: 0.367.
    static let earthGeometricAlbedo: Float = 0.367

    /// The planet colour for the renderer's Lambert sphere (whose geometric albedo is 2/3 of its
    /// colour): the hue of the baked disc (`EarthLighting.meanAlbedo`), at the Earth's measured
    /// brightness. A nearly full Earth then lights the lunar night with ~12 lux, from 59° up in
    /// the west, as measured, and blue. (A Lambert sphere is too dark near full phase: the clouds'
    /// and the sea's backscatter is missing from it, and the bake's own disc, so weighted, gave
    /// ~3 lux. With a fixed grey-blue (0.30, 0.33, 0.40) it gave 7, neutral, and the north-east
    /// work light's broad spill, a few lux out to 20 m, filled the Earth's shadows: the night
    /// soil looked like an overcast day.)
    static func earthColor(meanAlbedo a: SIMD3<Float>) -> SIMD3<Float> {
        let lum = simd_dot(a, SIMD3(0.2126, 0.7152, 0.0722))
        return a * (1.5 * earthGeometricAlbedo / max(lum, 1e-4))
    }

    static func configureStars(_ env: inout Environment) {
        // No air: the stars are steady, down to the sixth magnitude and past it (`density` is the
        // faintest magnitude drawn; at 1 the sky held the twenty brightest stars of the whole
        // sphere, and the night pictures were all but starless). A star's image is a Gaussian of
        // σ ≈ 0.7 pixel (`sky_stars`), so a star of magnitude 0 (2.5 µlx) peaks at
        // 2.5e-6 / (2π σ²) nits: ~3.5 nits for the gallery's 35 mm frame at 2560 x 1440 (a pixel
        // 0.48 mrad). At the night exposure (f/2, 1/2 s, ISO 400: mid-grey ~0.25 nits) the
        // brightest stars burn white, the fourth magnitude is a faint grey point, ~700 of them in
        // a hemisphere; by day (EV100 13) even Sirius is six stops under mid-grey, a black sky.
        env.stars.luminance = 3.5
        env.stars.density = 6.5
        env.stars.twinkle = 0
    }

    /// Settings that belong to the place: shadows out to the horizon, and a sky that is
    /// exactly black for bounce light (the only fill in the shadows is the sunlit ground).
    ///
    /// Under the 14° sun a shadow-map texel lies on the ground 1 / sin 14° ≈ 4 times longer
    /// than it is wide, along the shadow, and the sun's penumbra is only ~1 cm per metre
    /// from the caster, so the long shadows of people a few metres away show the texels as
    /// stair steps. Nearly logarithmic splits keep the first cascade to the nearest ~10 m
    /// (texels of ~7 mm for a 35 mm lens, ~1.7 cm before, when it reached 23 m; the second
    /// cascade gets finer too); stills also get maps of twice the resolution.
    static func configure(settings: inout RenderSettings, config: TranquilityConfig) {
        settings.shadows.maxDistance = 2500
        settings.shadows.splitLambda = 0.99
        if settings.quality == .film { settings.shadows.cascadeResolution = 4096 }
        settings.shadows.directionalContactShadows = true
        // A cascade's bounding sphere is mostly empty over flat ground: fitted to the heights of what
        // is in it, its texels along the light get 3-4 times finer past the first ~10 m (the long
        // shadow edges in the far cascades stair-stepped in 40 cm steps on the ground, ground.lroc).
        settings.shadows.fitCascadeHeight = true
        // The PCSS blocker search tolerates the ground's slope to the light over its whole disc,
        // under this sun about 0.4 m along the light: a shoe lying on the soil was never found as a
        // blocker, and its shadow came out lit with black speckle where the normal map tipped the
        // slope (overshoes, jettison.sun). Where the search finds nothing the narrowest filter decides.
        settings.shadows.narrowFilterWithoutBlockers = true
        // The long, thin shadows run at a shallow angle across the frame; worked out at half the
        // (already reduced) render resolution and upsampled, their edges stair-stepped in the
        // real-time presets. Full resolution, as `film` does.
        settings.shadows.halfResolutionVisibility = false
        settings.gi.exactSkyAboveScene = true
        // The ray-tracing ground lies up to 7 cm under the drawn ground; under the 14 degree sun that
        // is 0.29 m along the light, inside the drawn ground's shadow.
        settings.shadows.rayHitBias = 0.3
        // Limits for `--set autoExposure=1` (off by default: the named cameras carry the crew's settings).
        // Walking round the site the ground is two stops brighter down-sun than up-sun; a meter follows
        // that, within what a photographer would choose: EV100 11 to 15 by day, -1 to 3 at night. The
        // black sky fills half of most frames, so the meter reads the brighter half only.
        settings.post.minEV100 = config.time == .day ? 11 : -1
        settings.post.maxEV100 = config.time == .day ? 15 : 3
        settings.post.meteringLowPercentile = 0.6
    }

    /// How the site sees the Earth: the sun, the Earth's direction, its pole and rotation.
    static func earthView(config: TranquilityConfig) -> EarthLighting.View {
        // EarthTexture puts Greenwich at u = 0.5; the renderer puts longitude 0 at u = 0.
        EarthLighting.View(sun: config.sunDirection, toward: config.earthDirection,
                           pole: earthPole(towards: config.earthDirection), rotation: (subLunarLongitude + 180) * .pi / 180)
    }

    /// World direction of the Earth's north pole for an observer looking along `direction`.
    static func earthPole(towards direction: SIMD3<Float>) -> SIMD3<Float> {
        let e = simd_normalize(direction)
        let up = simd_normalize(SIMD3<Float>(0, 1, 0) - e.y * e)
        let right = simd_cross(e, up)
        let a = earthPoleAngle * .pi / 180
        let inSky = cos(a) * up + sin(a) * right
        // The pole leans away from the viewer by the sub-lunar latitude (south: towards us is negative).
        let lat = subLunarLatitude * .pi / 180
        return simd_normalize(cos(lat) * inSky + sin(lat) * -e)
    }
}
