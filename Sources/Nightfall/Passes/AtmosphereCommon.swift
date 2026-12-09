import Foundation
import Metal
import simd

/// Parameter block shared by SkyPass, CloudPass and VolumetricFogPass, bound
/// at `buffer(2)`. Mirrors `AtmosphereParams` in `Shaders/Atmosphere.h`
/// field for field (every field is a float4, so the layouts match without
/// padding rules). Field meanings are documented in the header.
struct AtmosphereParams {
    var rayleigh = SIMD4<Float>.zero
    var mie = SIMD4<Float>.zero
    var mieExtinction = SIMD4<Float>.zero
    var ozone = SIMD4<Float>.zero
    var planet = SIMD4<Float>.zero
    var moonDir = SIMD4<Float>.zero
    var moonE = SIMD4<Float>.zero
    var moonDisc = SIMD4<Float>.zero
    var moonGround = SIMD4<Float>.zero
    var sunDir = SIMD4<Float>.zero
    var sunE = SIMD4<Float>.zero
    var sunGround = SIMD4<Float>.zero
    var cityBounds = SIMD4<Float>.zero
    var city = SIMD4<Float>.zero
    var cityGlow = SIMD4<Float>.zero
    var skyGlowFallback = SIMD4<Float>.zero
    var fog = SIMD4<Float>.zero
    var fogAlbedo = SIMD4<Float>.zero
    var marine = SIMD4<Float>.zero
    var fogNoise = SIMD4<Float>.zero
    var fogFar = SIMD4<Float>.zero
    var stars = SIMD4<Float>.zero
    var clouds = SIMD4<Float>.zero
    var cloudShape = SIMD4<Float>.zero
    var camera = SIMD4<Float>.zero
    var misc = SIMD4<Float>.zero
    var citySide = SIMD4<Float>.zero
    var horizon = SIMD4<Float>.zero
    var sunDisc = SIMD4<Float>.zero
    var planetDir = SIMD4<Float>.zero
    var planetAxis = SIMD4<Float>.zero
    var planetAlbedo = SIMD4<Float>.zero
    var planetLimb = SIMD4<Float>.zero
    var planetSun = SIMD4<Float>.zero

    static let fieldCount = 34
}

/// Builds `AtmosphereParams` for a frame. Pure CPU work, a few microseconds.
enum AtmosphereModel {
    static let cityPyramidSize = 512
    /// The narrow forward lobe added to the fog's phase function (Atmosphere.h atmo_fog_phase):
    /// the aureole around the moon and around lights in haze.
    static let fogSharpLobeWeight: Float = 0.12
    static let fogSharpLobeG: Float = 0.93

    // Earth defaults (Hillaire 2020), per km.
    static let rayleighScattering = SIMD3<Float>(5.802, 13.558, 33.1) * 1e-3
    static let rayleighScaleHeight: Float = 8
    static let mieScattering: Float = 3.996e-3
    static let mieExtinction: Float = 4.40e-3
    static let mieScaleHeight: Float = 1.2
    static let mieG: Float = 0.8
    static let ozoneAbsorption = SIMD3<Float>(0.650, 1.881, 0.085) * 1e-3
    static let ozonePeak: Float = 25
    static let ozoneHalfWidth: Float = 15

    /// This frame's parameters. SkyPass (twice), CloudPass, VolumetricFogPass and DistantLightsPass all ask
    /// for them; they are built once per frame (everything they depend on is fixed for the frame) and the
    /// others get the same block.
    static func params(frame: FrameContext) -> AtmosphereParams {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if let cached = cachedFrame, cached === frame { return cachedParams }
        let p = params(environment: frame.sceneModel.environment, cameraPosition: frame.uniforms.cameraPosition.xyz,
                       time: frame.uniforms.time, frameIndex: frame.frameIndex, settings: frame.settings)
        cachedFrame = frame
        cachedParams = p
        return p
    }

    private static let cacheLock = NSLock()
    /// The frame `cachedParams` were built for (weak: a frame that is gone never matches a new one).
    private static weak var cachedFrame: FrameContext?
    private static var cachedParams = AtmosphereParams()
    /// `moonMeanShade` of the last phase angle asked for (it changes over days, not frames).
    private static var cachedShade: (phaseAngle: Float, shade: Float)?

    /// The sun's colour outside the atmosphere and its angular radius (radians).
    static let sunColor = SIMD3<Float>(1, 0.98, 0.95)
    static let sunAngularRadius: Float = 0.00465

    /// Just the fields that describe the air (enough for `transmittance`).
    static func airParams(_ atm: Environment.Atmosphere) -> AtmosphereParams {
        var p = AtmosphereParams()
        p.rayleigh = SIMD4(rayleighScattering * atm.rayleighScale, rayleighScaleHeight)
        p.mie = SIMD4(SIMD3(repeating: mieScattering * atm.mieScale), mieScaleHeight)
        p.mieExtinction = SIMD4(SIMD3(repeating: mieExtinction * atm.mieScale), mieG)
        p.ozone = SIMD4(ozoneAbsorption * atm.ozoneScale, ozonePeak)
        let ground = atm.planetRadius / 1000
        p.planet = SIMD4(ground, ground + max(atm.thickness, 1000) / 1000, atm.worldOriginAltitude / 1000, ozoneHalfWidth)
        return p
    }

    static func params(environment env: Environment, cameraPosition cam: SIMD3<Float>, time: Float,
                       frameIndex: Int, settings: RenderSettings) -> AtmosphereParams {
        var p = airParams(env.atmosphere)
        let atm = env.atmosphere
        let cameraAltitudeKm = cam.y / 1000 + p.planet.z
        p.camera = SIMD4(cam, cameraAltitudeKm)

        // Moon. The content gives the illuminance at the ground; the LUTs want
        // it at the top of the atmosphere.
        let moonDir = simd_normalize(env.moon.direction)
        let moonGround = env.moon.color * env.moon.illuminance
        let moonT = max(transmittance(p, altitudeKm: cameraAltitudeKm, direction: moonDir), 0.05)
        p.moonDir = SIMD4(moonDir, max(env.moon.angularRadius, 1e-4))
        p.moonE = SIMD4(moonGround / moonT, env.moon.phase)
        let phaseAngle = acos(simd_clamp(2 * env.moon.phase - 1, -1, 1))
        p.moonGround = SIMD4(moonGround, phaseAngle)
        // The lit limb faces the sun: project the sun direction onto the disc.
        var axis = env.sunDirection - simd_dot(env.sunDirection, moonDir) * moonDir
        if simd_length_squared(axis) < 1e-6 {
            axis = SIMD3(0, -1, 0) - moonDir.y * moonDir
            if simd_length_squared(axis) < 1e-6 { axis = SIMD3(1, 0, 0) }
        }
        axis = simd_normalize(axis)
        let solidAngle = 2 * Float.pi * (1 - cos(p.moonDir.w))
        p.moonDisc = SIMD4(axis, 1 / max(solidAngle * moonMeanShade(phaseAngle: phaseAngle), 1e-9))

        // Sun. The content gives the illuminance at the top of the atmosphere;
        // the air dims and reddens it on the way down.
        let sunDir = simd_normalize(env.sunDirection)
        let sunOn = env.sunIlluminance > 0
        p.sunDir = SIMD4(sunDir, sunAngularRadius)
        p.sunE = SIMD4(sunColor * max(env.sunIlluminance, 0), sunOn ? 1 : 0)
        p.sunGround = SIMD4(sunGround(env, p, altitudeKm: cameraAltitudeKm), 0)
        // The disc itself: dimmed by the air along its direction, but not by how much of it has
        // set (the sky pass cuts it at the horizon pixel by pixel).
        p.sunDisc = SIMD4(sunThroughAir(env, p, altitudeKm: cameraAltitudeKm), 0)
        // The geometric horizon of the planet seen from the camera, how much air there is
        // (scales star twinkle) and whether the moon's disc is drawn.
        let air = simd_clamp(max(atm.rayleighScale, atm.mieScale), 0, 1)
        p.horizon = SIMD4(horizonCosine(planetRadius: atm.planetRadius, altitude: cameraAltitudeKm * 1000), air,
                          env.moon.discVisible ? 1 : 0, 0)
        planetParams(env, &p)

        // City emission.
        let bmin = env.cityEmissionBoundsMin, bmax = env.cityEmissionBoundsMax
        p.cityBounds = SIMD4(bmin.x, bmin.y, bmax.x, bmax.y)
        let texel = max(bmax.x - bmin.x, bmax.y - bmin.y) / Float(cityPyramidSize)
        let mips = Float(Int(log2(Float(cityPyramidSize))) + 1)
        p.city = SIMD4(env.cityEmissionHeight, max(texel, 0.01), mips, env.cityEmissionMap == nil ? 0 : 1)
        p.cityGlow = SIMD4(SIMD3(repeating: max(env.cityGlowStrength, 0)), simd_clamp(atm.groundAlbedo, 0, 1))
        p.skyGlowFallback = SIMD4(atm.skyGlow, atm.skyGlowFalloff)

        // Fog.
        let f = env.fog
        let wind = env.wind.direction * env.wind.speed * time
        p.fog = SIMD4(max(f.density, 0), max(f.heightFalloff, 1e-5), f.baseHeight, simd_clamp(f.anisotropy, -0.9, 0.9))
        p.fogAlbedo = SIMD4(f.albedo, settings.volumetrics.froxelRange)
        p.marine = SIMD4(max(f.marineLayerDensity, 0), f.marineLayerTop, max(f.marineLayerFade, 1), 0)
        p.fogNoise = SIMD4(simd_clamp(f.noiseAmount, 0, 1), max(f.noiseScale, 1), wind.x, wind.y)
        p.fogFar = SIMD4(max(f.maxDistance, settings.volumetrics.froxelRange + 1), fogSharpLobeWeight, fogSharpLobeG, 0)

        // Stars.
        let s = env.stars
        p.stars = SIMD4(max(s.luminance, 0), 1 + 6 * simd_clamp(s.density, 0, 1), s.seed, simd_clamp(s.twinkle, 0, 1))

        // Clouds.
        let c = env.clouds
        let cloudWind = env.wind.direction * env.wind.speed * 2.5 * time
        p.clouds = SIMD4(simd_clamp(c.coverage, 0, 1), c.baseAltitude - atm.worldOriginAltitude, max(c.thickness, 10), max(c.density, 0))
        p.cloudShape = SIMD4(simd_clamp(c.type, 0, 1), max(c.featureSize, 100), cloudWind.x, cloudWind.y)

        p.misc = SIMD4(time, Float(frameIndex % 65536), 1, 0)
        p.citySide = SIMD4(max(env.cityHorizontalEmission, 0), simd_clamp(env.cityUnshieldedFraction, 0, 1), 0, 0)
        return p
    }

    /// Sun illuminance at the ground (rgb lux) seen from `altitudeKm`. The air
    /// dims and reddens the top-of-atmosphere value; the light then fades out
    /// as the sun's disc sinks below the horizon. Continuous: the air is
    /// measured no lower than the horizon, so nothing jumps while the disc sets.
    static func sunGround(_ env: Environment, _ p: AtmosphereParams, altitudeKm: Float) -> SIMD3<Float> {
        guard env.sunIlluminance > 0 else { return .zero }
        let dir = simd_normalize(env.sunDirection)
        // The disc sets behind the planet's geometric horizon (below the horizontal for a camera
        // above the ground; on the Moon at 2 m, 0.0015 rad), not behind the horizontal plane.
        let horizon = horizonCosine(planetRadius: env.atmosphere.planetRadius, altitude: altitudeKm * 1000)
        let s = sin(sunAngularRadius)
        let x = simd_clamp((dir.y - horizon + s) / (2 * s), 0, 1)
        let discAbove = x * x * (3 - 2 * x)
        return sunThroughAir(env, p, altitudeKm: altitudeKm) * discAbove
    }

    /// The sun's illuminance (rgb lux) after the air between it and the camera, ignoring the
    /// horizon. The air is measured no lower than the horizontal, so it is continuous as the sun
    /// sets. With no air it is exactly the top-of-atmosphere value.
    static func sunThroughAir(_ env: Environment, _ p: AtmosphereParams, altitudeKm: Float) -> SIMD3<Float> {
        guard env.sunIlluminance > 0 else { return .zero }
        let dir = simd_normalize(env.sunDirection)
        let towardsHorizon = simd_normalize(SIMD3(dir.x, max(dir.y, 0) + 1e-6, dir.z))
        let air = env.atmosphere.isVacuum ? SIMD3<Float>(repeating: 1)
                                          : transmittanceRGB(p, altitudeKm: altitudeKm, direction: towardsHorizon)
        return sunColor * env.sunIlluminance * air
    }

    /// The planet (Environment.planet) for the sky pass: direction and size, pole and rotation,
    /// albedo, limb glow and the sunlight that falls on it (top of atmosphere, no air).
    static func planetParams(_ env: Environment, _ p: inout AtmosphereParams) {
        guard let pl = env.planet, pl.angularRadius > 0 else {
            p.planetSun = .zero
            return
        }
        let dir = simd_normalize(pl.direction)
        p.planetDir = SIMD4(dir, min(pl.angularRadius, 1.5))
        var pole = pl.poleAxis
        if simd_length_squared(pole) < 1e-12 { pole = SIMD3(0, 1, 0) }
        p.planetAxis = SIMD4(simd_normalize(pole), pl.rotation)
        let scale = max(pl.albedoScale, 0)
        p.planetAlbedo = SIMD4(simd_max(pl.color, .zero) * scale, Float(pl.albedoTexture?.index ?? -1))
        p.planetLimb = SIMD4(simd_max(pl.limbGlow, .zero), scale)
        p.planetSun = SIMD4(sunColor * max(env.sunIlluminance, 0), 1)
    }

    /// Mean radiance (rgb nits) of the planet's disc: a Lambert sphere of albedo `color ×
    /// albedoScale` lit by the sun (top of atmosphere). Over the disc a fully lit Lambert sphere
    /// averages 2/3 of the radiance of a disc facing the sun; the phase law of a Lambert sphere,
    /// Φ(α) = (sin α + (π − α) cos α) / π, scales it at phase angle α (Russell 1916).
    static func planetMeanRadiance(_ env: Environment) -> SIMD3<Float> {
        guard let pl = env.planet, pl.angularRadius > 0, env.sunIlluminance > 0 else { return .zero }
        let toViewer = -simd_normalize(pl.direction)
        let alpha = acos(simd_clamp(simd_dot(simd_normalize(env.sunDirection), toViewer), -1, 1))
        let phase = (sin(alpha) + (Float.pi - alpha) * cos(alpha)) / Float.pi
        let albedo = simd_max(pl.color, .zero) * max(pl.albedoScale, 0)
        return sunColor * env.sunIlluminance * albedo / Float.pi * (2.0 / 3.0) * max(phase, 0)
    }

    /// Whether ray-traced reflections and GI that miss should see the planet's disc: yes, unless
    /// its light already lights the scene as the directional light (the moon pointed at it with
    /// its own disc hidden: earthlight), which would count it twice.
    static func raysSeePlanet(_ env: Environment, light: Environment.DirectionalLight) -> Bool {
        guard let pl = env.planet, pl.angularRadius > 0 else { return false }
        guard light.source == .moon, !env.moon.discVisible else { return true }
        let c = simd_dot(simd_normalize(env.moon.direction), simd_normalize(pl.direction))
        return acos(simd_clamp(c, -1, 1)) > pl.angularRadius + env.moon.angularRadius
    }

    /// Cosine of the zenith angle of the geometric horizon of a sphere of `planetRadius` (m) seen
    /// from `altitude` (m) above it: -sqrt(h (2R + h)) / (R + h), worked out in double precision
    /// (in float, R / (R + h) rounds to 1 for a camera a few metres up). 0 at the ground.
    static func horizonCosine(planetRadius: Float, altitude: Float) -> Float {
        let r = Double(max(planetRadius, 1)), h = Double(max(altitude, 0))
        return Float(-(h * (2 * r + h)).squareRoot() / (r + h))
    }

    /// The one directional light that lights surfaces and casts the cascaded
    /// shadows (see `Environment.DirectionalLight`): the brighter of sun and
    /// moon at the ground. When both are close, the winner is dimmed by the
    /// loser's share, so the light fades out and back in from the new
    /// direction instead of jumping. With no sun it is exactly the moon.
    static func directionalLight(environment env: Environment, cameraPosition: SIMD3<Float>) -> Environment.DirectionalLight {
        let moon = env.moon
        var light = Environment.DirectionalLight(source: moon.illuminance > 0 ? .moon : .none,
                                                 direction: simd_normalize(moon.direction), color: moon.color,
                                                 illuminance: max(moon.illuminance, 0), angularRadius: moon.angularRadius)
        guard env.sunIlluminance > 0 else { return light }
        let p = airParams(env.atmosphere)
        let sun = sunGround(env, p, altitudeKm: cameraPosition.y / 1000 + p.planet.z)
        let sunLum = luminance(sun)
        guard sunLum > 0 else { return light }
        let moonLum = luminance(moon.color) * light.illuminance
        if sunLum >= moonLum {
            light = Environment.DirectionalLight(source: .sun, direction: simd_normalize(env.sunDirection), color: sun / sunLum,
                                                 illuminance: sunLum - moonLum, angularRadius: sunAngularRadius)
        } else {
            light.illuminance *= 1 - sunLum / moonLum
        }
        return light
    }

    static func luminance(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }

    /// Transmittance of the atmosphere from `altitudeKm` towards `direction`
    /// (Rayleigh + Mie + ozone, numerically integrated; CPU twin of the LUT).
    static func transmittance(_ p: AtmosphereParams, altitudeKm: Float, direction: SIMD3<Float>) -> Float {
        luminance(transmittanceRGB(p, altitudeKm: altitudeKm, direction: direction))
    }

    /// The same per colour channel.
    static func transmittanceRGB(_ p: AtmosphereParams, altitudeKm: Float, direction: SIMD3<Float>) -> SIMD3<Float> {
        let r = p.planet.x + max(altitudeKm, 0.0005)
        let mu = direction.y
        let top = p.planet.y
        let disc = r * r * (mu * mu - 1) + top * top
        guard disc >= 0 else { return .zero }
        // Below the horizon the path hits the ground.
        let groundDisc = r * r * (mu * mu - 1) + p.planet.x * p.planet.x
        if mu < 0 && groundDisc >= 0 { return .zero }
        let tTop = -r * mu + sqrt(disc)
        let steps = 64
        let dt = tTop / Float(steps)
        var tau = SIMD3<Float>.zero
        for i in 0..<steps {
            let t = (Float(i) + 0.5) * dt
            let rr = sqrt(r * r + t * t + 2 * r * mu * t)
            let h = max(rr - p.planet.x, 0)
            let dR = exp(-h / p.rayleigh.w), dM = exp(-h / p.mie.w)
            let dO = max(0, 1 - abs(h - p.ozone.w) / p.planet.w)
            let ext = p.rayleigh.xyz * dR + p.mieExtinction.xyz * dM + p.ozone.xyz * dO
            tau += ext * dt
        }
        return SIMD3<Float>(exp(-tau.x), exp(-tau.y), exp(-tau.z))
    }

    /// Mean of the moon disc's shading function over the disc (matches
    /// `sky_background`, with the maria at their mean albedo of 0.85), so
    /// the drawn disc integrates to the moon's illuminance.
    static func moonMeanShade(phaseAngle: Float) -> Float {
        shadeLock.lock()
        defer { shadeLock.unlock() }
        if let c = cachedShade, c.phaseAngle == phaseAngle { return c.shade }
        let shade = computeMoonMeanShade(phaseAngle: phaseAngle)
        cachedShade = (phaseAngle, shade)
        return shade
    }

    private static let shadeLock = NSLock()

    private static func computeMoonMeanShade(phaseAngle: Float) -> Float {
        let n = 48
        var sum: Float = 0
        var count: Float = 0
        let s = SIMD3<Float>(sin(phaseAngle), 0, cos(phaseAngle))
        for j in 0..<n {
            for i in 0..<n {
                let x = (Float(i) + 0.5) / Float(n) * 2 - 1
                let y = (Float(j) + 0.5) / Float(n) * 2 - 1
                let rr = x * x + y * y
                guard rr <= 1 else { continue }
                let z = sqrt(1 - rr)
                let mu0 = max(simd_dot(SIMD3(x, y, z), s), 0)
                let ls = mu0 / (mu0 + z + 1e-4)
                sum += (ls * (0.82 + 0.18 * sqrt(z)) + 0.0004) * 0.85
                count += 1
            }
        }
        return sum / max(count, 1)
    }
}

extension MTLComputeCommandEncoder {
    func setAtmosphere(_ params: AtmosphereParams) {
        setValue(params, index: NFBufferIndex.pass)
    }
}
