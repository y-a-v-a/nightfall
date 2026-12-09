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
}
