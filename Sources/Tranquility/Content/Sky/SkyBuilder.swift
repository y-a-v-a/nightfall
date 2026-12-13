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
        let lit = EarthLighting.lit(width: earthTextureWidth, seed: config.seed, view: view)
        if let path = config.debugPath("earth-albedo.png") { TextureGen.writePNG(EarthTexture.make(width: 2048, seed: config.seed), to: path) }
        if let path = config.debugPath("earth-lit.png"), case .pixels(let bytes) = lit.source {
            let values = bytes.withUnsafeBytes { Array($0.bindMemory(to: Float16.self)) }
            TextureGen.writePNG(EarthLighting.preview(values, width: earthTextureWidth, view: view), to: path)
        }
        earth.albedoTexture = scene.add(lit)
        // Mean albedo of the cloudy disc: what reflections and bounce light see.
        earth.color = SIMD3(0.30, 0.33, 0.40)
        // The air's blue rim is in the bake, on the lit limb only. (The renderer's limb glow reached
        // past the terminator and drew a faint blue band along the night side.)
        earth.limbGlow = .zero
        env.planet = earth

        // No air: the stars are steady and far more numerous than from any place on Earth.
        // At a sunlit exposure they are still 15 stops under the ground and do not show.
        env.stars.luminance = 0.6
        env.stars.density = 1
        env.stars.twinkle = 0

        if config.time == .night {
            // The sun is far below the horizon behind us; the nearly full Earth is the light.
            env.usePlanetAsNightLight()
        }
        scene.environment = env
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
