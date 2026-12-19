import XCTest
import Metal
import simd
@testable import Nightfall

/// An airless world (the Moon): black sky, an undimmed sun cut by the planet's horizon, no
/// aerial perspective, fog or ambient light.
final class AirlessWorldTests: XCTestCase {
    static let moonRadius: Float = 1_737_400

    static func sunDirection(elevationDegrees e: Float, azimuthDegrees az: Float = 30) -> SIMD3<Float> {
        let el = e * .pi / 180, a = az * .pi / 180
        return simd_normalize(SIMD3(cos(el) * sin(a), sin(el), -cos(el) * cos(a)))
    }

    static func lunarDay(elevation: Float = 14) -> Environment {
        var env = Environment.airless(planetRadius: moonRadius)
        env.sunDirection = sunDirection(elevationDegrees: elevation)
        env.sunIlluminance = 128_000
        return env
    }

    /// The sun reaches the ground undimmed and unreddened at any elevation above the horizon.
    func testSunIsNotDimmedOrReddenedInVacuum() {
        let camera = SIMD3<Float>(0, 1.7, 0)
        let full = AtmosphereModel.sunColor * 128_000
        for elevation: Float in [5, 14, 60] {
            let env = Self.lunarDay(elevation: elevation)
            let light = env.directionalLight(cameraPosition: camera)
            XCTAssertEqual(light.source, .sun, "elevation \(elevation)")
            XCTAssertEqual(light.illuminance, AtmosphereModel.luminance(full), accuracy: 1, "elevation \(elevation)")
            let expectedColor = full / AtmosphereModel.luminance(full)
            XCTAssertEqual(simd_length(light.color - expectedColor), 0, accuracy: 1e-5, "elevation \(elevation): reddened")
            XCTAssertEqual(light.angularRadius, 0.00465, accuracy: 1e-6)
            let p = AtmosphereModel.params(environment: env, cameraPosition: camera, time: 0, frameIndex: 0, settings: .high)
            XCTAssertEqual(simd_length(p.sunDisc.xyz - full), 0, accuracy: 0.5, "elevation \(elevation): disc dimmed")
            XCTAssertEqual(p.horizon.y, 0, "vacuum has no air")
        }
    }

    /// The sun sets behind the geometric horizon of the planet (below the horizontal for a camera
    /// above the ground), smoothly over its own disc.
    func testSunIsCutByThePlanetsHorizon() {
        let camera = SIMD3<Float>(0, 2, 0)
        let horizon = AtmosphereModel.horizonCosine(planetRadius: Self.moonRadius, altitude: 2)
        // sqrt(2 h / R) for h << R.
        XCTAssertEqual(horizon, -(2 * 2 / Self.moonRadius).squareRoot(), accuracy: 2e-6)
        let r = AtmosphereModel.sunAngularRadius
        func illuminance(atDirectionY y: Float) -> Float {
            var env = Self.lunarDay()
            env.sunDirection = simd_normalize(SIMD3((1 - y * y).squareRoot(), y, 0))
            return env.directionalLight(cameraPosition: camera).illuminance
        }
        let full = AtmosphereModel.luminance(AtmosphereModel.sunColor * 128_000)
        XCTAssertEqual(illuminance(atDirectionY: horizon + 2 * r), full, accuracy: 1)
        XCTAssertEqual(illuminance(atDirectionY: horizon - 2 * r), 0)
        // Half the disc above the horizon: half the light (smoothstep at its midpoint).
        XCTAssertEqual(illuminance(atDirectionY: horizon) / full, 0.5, accuracy: 0.02)
        // On the horizontal plane (y = 0) the sun is still fully up: the horizon is lower.
        XCTAssertGreaterThan(illuminance(atDirectionY: 0) / full, 0.6)
    }

    /// The airless convenience leaves nothing that scatters or glows.
    func testAirlessEnvironmentHasNoMedium() {
        let env = Environment.airless(planetRadius: Self.moonRadius)
        XCTAssertTrue(env.atmosphere.isVacuum)
        XCTAssertTrue(env.hasNoParticipatingMedium)
        XCTAssertEqual(env.ambient, .zero)
        XCTAssertEqual(env.clouds.coverage, 0)
        XCTAssertNil(env.cityEmissionMap)
        XCTAssertEqual(env.atmosphere.planetRadius, Self.moonRadius)
        XCTAssertFalse(Environment().hasNoParticipatingMedium, "Earth defaults have air and fog")
    }

    /// A small render in vacuum: the sky away from the sun is exactly black, the lit ground is lit,
    /// and the sun disc is the brightest thing in the picture without overflowing.
    func testVacuumSkyIsBlackAndFinite() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 1
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        scene.environment = Self.lunarDay()
        scene.environment.stars.luminance = 0     // stars would put dots in the sky
        let soil = scene.add(Material(name: "soil", baseColor: SIMD3(repeating: 0.12), roughness: 1))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(400, 400)).mesh(name: "ground", material: soil)))
        // Camera looking towards the sun, a little up, so the frame holds sky, sun and ground.
        let sun = scene.environment.sunDirection
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.7, 0), target: SIMD3(0, 1.7, 0) + SIMD3(sun.x, 0.05, sun.z) * 10)
        camera.iso = 100; camera.aperture = 8; camera.shutter = 1.0 / 250
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let tex = renderer.resources.texture(.sceneColor)
        let pixels = try readRGBA16Float(tex, context: context)
        let w = tex.width
        var maxL: Float = 0
        for y in 0..<90 { for x in 0..<160 {
            let p = pixels[y * w + x]
            XCTAssertTrue(p.x.isFinite && p.y.isFinite && p.z.isFinite, "pixel \(x),\(y) not finite: \(p)")
            maxL = max(maxL, p.x, p.y, p.z)
        } }
        // Top corners: sky far from the sun.
        for x in [2, 157] {
            let p = pixels[2 * w + x]
            XCTAssertEqual(p.x + p.y + p.z, 0, "sky at \(x),2 is not black: \(p)")
        }
        // Bottom centre: sunlit regolith-grey ground (~31 000 lux * 0.12 / pi = 1200 nits).
        let g = pixels[85 * w + 80]
        XCTAssertGreaterThan(g.y, 300)
        XCTAssertGreaterThanOrEqual(maxL, 50_000, "the sun disc should be in frame and clipped near the fp16 limit")
        XCTAssertLessThanOrEqual(maxL, 65_504)
    }

    // MARK: Planet

    /// Renders the sky towards a planet of angular radius `radius` through a lens of vertical field
    /// `fov` (radians), lit at phase angle `phaseDegrees`, and returns the sky
    /// pixels and, per pixel, the angle from the planet's centre (radians).
    private func renderPlanet(phaseDegrees: Float, planet: Bool, stars: Bool, radius: Float = 0.05, fov: Float = 0.25) throws
        -> (pixels: [SIMD4<Float>], angle: [Float], pixelAngle: Float, env: Environment) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 1
        settings.upscaling.mode = .native
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        var env = Environment.airless(planetRadius: Self.moonRadius)
        let toPlanet = simd_normalize(SIMD3<Float>(0, sin(Float.pi / 6), -cos(Float.pi / 6)))
        // Sun at phase angle alpha: the angle between the sun and the viewer seen from the planet.
        let side = simd_normalize(simd_cross(toPlanet, SIMD3(0, 1, 0)))
        let alpha = phaseDegrees * .pi / 180
        // Direction from the planet to the sun = cos(alpha) * (towards viewer) + sin(alpha) * side.
        env.sunDirection = simd_normalize(cos(alpha) * -toPlanet + sin(alpha) * side)
        env.sunIlluminance = 128_000
        env.stars.luminance = stars ? 5 : 0
        env.stars.density = 1
        if planet {
            var p = Environment.Planet(direction: toPlanet, angularRadius: radius)
            p.color = SIMD3(repeating: 0.3)
            env.planet = p
        }
        scene.environment = env
        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(repeating: 0.12), roughness: 1))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(100, 100)).mesh(name: "ground", material: ground)))
        let eye = SIMD3<Float>(0, 1.7, 0)
        var camera = Camera.lookingAt(eye: eye, target: eye + toPlanet * 10)
        camera.focalLength = 12 / tan(0.5 * fov)
        let size = 256
        let target = try ImageExport.makeTarget(context: context, width: size, height: size)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let tex = renderer.resources.texture(.sceneColor)
        let all = try readRGBA16Float(tex, context: context)
        let tanY = tan(0.5 * camera.verticalFOV(aspect: 1))
        var pixels: [SIMD4<Float>] = [], angle: [Float] = []
        for y in 0..<size { for x in 0..<size {
            pixels.append(all[y * tex.width + x])
            let nx = (Float(x) + 0.5) / Float(size) * 2 - 1, ny = 1 - (Float(y) + 0.5) / Float(size) * 2
            let d = simd_normalize(camera.forward + camera.right * (nx * tanY) + camera.up * (ny * tanY))
            angle.append(atan2(simd_length(simd_cross(d, toPlanet)), simd_dot(d, toPlanet)))
        } }
        return (pixels, angle, 2 * tanY / Float(size), env)
    }

    /// The lit part of the disc follows the phase: (1 + cos alpha) / 2 of its area, and its mean
    /// radiance is that of a Lambert sphere (the value ray misses use).
    func testPlanetPhase() throws {
        for phase: Float in [60, 90, 120] {
            // Earth's size from the Moon (the mean-radiance model is the distant, orthographic
            // Lambert sphere; seen from close by, less of the limb is visible).
            let R: Float = 0.0166
            let r = try renderPlanet(phaseDegrees: phase, planet: true, stars: false, radius: R, fov: 0.08)
            // Every pixel the disc touches, weighted by how much of it the disc covers (the
            // render blends the edge the same way), so the thin crescent at the limb counts.
            var inside: Float = 0, lit: Float = 0, sum: Float = 0
            for (p, a) in zip(r.pixels, r.angle) where a < R + 2 * r.pixelAngle {
                let w = simd_clamp((R - a) / r.pixelAngle + 0.5, 0, 1)
                inside += w
                if p.y > 0.5 * w { lit += w }
                sum += p.y
            }
            let discPixels = 2 * Float.pi * (1 - cos(R)) / (r.pixelAngle * r.pixelAngle)
            XCTAssertEqual(inside / discPixels, 1, accuracy: 0.01)
            let expected = (1 + cos(phase * .pi / 180)) / 2
            XCTAssertEqual(lit / inside, expected, accuracy: 0.02, "phase \(phase)")
            let mean = sum / discPixels
            let model = AtmosphereModel.luminance(AtmosphereModel.planetMeanRadiance(r.env))
            XCTAssertEqual(mean / model, 1, accuracy: 0.05, "phase \(phase): disc mean \(mean), model \(model)")
        }
    }

    /// The planet hides the stars, on its night side too.
    func testPlanetHidesStars() throws {
        let without = try renderPlanet(phaseDegrees: 120, planet: false, stars: true)
        let with = try renderPlanet(phaseDegrees: 120, planet: true, stars: true)
        let R: Float = 0.05
        var starsBehind = 0, starsLeft = 0, starsOutside = 0
        for i in 0..<with.pixels.count where with.angle[i] < R - 2 * with.pixelAngle && without.pixels[i].y > 1e-3 {
            // A star behind the disc. Where the planet is lit it is far brighter than any star
            // (thousands of nits); on its night side it must be exactly black.
            starsBehind += 1
            if with.pixels[i].y > 0 && with.pixels[i].y < 1 { starsLeft += 1 }
        }
        for i in 0..<with.pixels.count where with.angle[i] > R + 3 * with.pixelAngle && with.pixels[i].y > 1e-3 {
            starsOutside += 1
        }
        XCTAssertGreaterThan(starsBehind, 0, "no stars behind the disc to hide: the test is not testing anything")
        XCTAssertGreaterThan(starsOutside, 0, "stars outside the disc must stay")
        XCTAssertEqual(starsLeft, 0, "stars show through the planet")
    }
}
