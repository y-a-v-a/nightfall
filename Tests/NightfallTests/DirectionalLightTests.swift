import XCTest
import Metal
import simd
import Nightfall

/// The one directional light that lights surfaces and casts the cascaded
/// shadows: the sun when it is up, otherwise the moon (Environment.directionalLight).
final class DirectionalLightTests: XCTestCase {
    static func direction(altitude degrees: Float, azimuth: Float = 290) -> SIMD3<Float> {
        let h = degrees * .pi / 180, a = azimuth * .pi / 180
        return SIMD3(sin(a) * cos(h), sin(h), -cos(a) * cos(h))
    }

    static func environment(sunAltitude: Float?) -> Environment {
        var env = Environment()
        env.moon.direction = simd_normalize(SIMD3(-0.3, 0.6, -0.7))
        env.moon.illuminance = 0.13
        if let h = sunAltitude {
            env.sunDirection = direction(altitude: h)
            env.sunIlluminance = 128_000
        }
        return env
    }

    /// With no sun the light is the moon, bit for bit: the night picture must not change.
    func testNoSunIsExactlyTheMoon() {
        let env = Self.environment(sunAltitude: nil)
        let light = env.directionalLight(cameraPosition: SIMD3(0, 250, 0))
        XCTAssertEqual(light.source, .moon)
        XCTAssertEqual(light.direction, simd_normalize(env.moon.direction))
        XCTAssertEqual(light.color, env.moon.color)
        XCTAssertEqual(light.illuminance, env.moon.illuminance)
        XCTAssertEqual(light.angularRadius, env.moon.angularRadius)
        // A sun well below the horizon changes nothing either.
        XCTAssertEqual(Self.environment(sunAltitude: -5).directionalLight(cameraPosition: .zero), env.directionalLight(cameraPosition: .zero))
    }

    /// A high sun is the light, with about the right brightness at the ground;
    /// a low sun is dimmer and redder (more air on the way).
    func testSunIsDimmedAndReddenedByTheAir() {
        let high = Self.environment(sunAltitude: 60).directionalLight(cameraPosition: .zero)
        let low = Self.environment(sunAltitude: 3).directionalLight(cameraPosition: .zero)
        XCTAssertEqual(high.source, .sun)
        XCTAssertEqual(low.source, .sun)
        XCTAssertEqual(high.direction, Self.direction(altitude: 60))
        // Clear-sky direct sun at 60 degrees: roughly 80-110 klux on a surface facing it.
        XCTAssertGreaterThan(high.illuminance, 70_000)
        XCTAssertLessThan(high.illuminance, 120_000)
        XCTAssertLessThan(low.illuminance, high.illuminance * 0.5)
        XCTAssertGreaterThan(low.color.x / low.color.z, 1.5 * high.color.x / high.color.z, "a low sun is redder")
    }

    /// Around sunset the light hands over from the sun to the moon without a
    /// jump: in steps of 0.01 degrees (the sun's disc, 0.53 degrees wide,
    /// sets over ~50 of them) the rgb illuminance never changes by more than
    /// 3 % of what it was at 1 degree, and where the direction switches the
    /// light is almost off.
    func testHandOverNearTheHorizonIsSmooth() {
        let start = Self.environment(sunAltitude: 1).directionalLight(cameraPosition: SIMD3(0, 250, 0))
        let startRGB = simd_length(start.color * start.illuminance)
        var previous: Environment.DirectionalLight?
        var switches = 0
        var h: Float = 1.0
        while h >= -1.0 {
            let light = Self.environment(sunAltitude: h).directionalLight(cameraPosition: SIMD3(0, 250, 0))
            if let p = previous {
                if p.source != light.source {
                    switches += 1
                    XCTAssertLessThan(max(light.illuminance, p.illuminance), 0.001 * start.illuminance,
                                      "the direction switched at \(h) degrees while the light was on")
                } else {
                    let step = simd_length(light.color * light.illuminance - p.color * p.illuminance)
                    XCTAssertLessThan(step, 0.03 * startRGB, "jump at \(h) degrees")
                }
            }
            previous = light
            h -= 0.01
        }
        XCTAssertEqual(switches, 1, "the light should hand over once")
        XCTAssertEqual(previous?.source, .moon)
        XCTAssertEqual(previous?.illuminance, 0.13, "below the horizon the moon is back at full strength")
    }

    // MARK: - Rendered

    /// A long block on a white ground lit by the sun from the side, seen from
    /// above. Returns the mean linear luminance (0-1, sRGB decoded) of two strips of ground
    /// left and right of the block.
    private func renderStrips(sunAltitude: Float?, sunAzimuth: Float) throws -> (left: Double, right: Double) {
        let context = try RenderContext()
        var settings = RenderSettings.recommended(for: context.capabilities, quality: .high)
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        let white = scene.add(Material(name: "white", baseColor: SIMD3(0.7, 0.7, 0.7), roughness: 0.9))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: white)))
        let block = scene.add(MeshBuilder.box(size: SIMD3(1, 2, 8)).mesh(name: "block", material: white))
        scene.addInstance(of: block, transform: simd_float4x4(translation: SIMD3(0, 1, 0)))
        var env = Environment()
        env.moon.illuminance = 0
        env.fog.density = 0
        env.clouds.coverage = 0
        env.ambient = SIMD3(repeating: 0)
        if let h = sunAltitude {
            env.sunDirection = Self.direction(altitude: h, azimuth: sunAzimuth)
            env.sunIlluminance = 128_000
        }
        scene.environment = env
        var camera = Camera.lookingAt(eye: SIMD3(0, 14, 0.5), target: SIMD3(0, 0, 0))
        // Sunny-16 exposure (EV100 15).
        camera.aperture = 16
        camera.shutter = 1.0 / 125.0
        camera.iso = 100
        let target = try ImageExport.makeTarget(context: context, width: 96, height: 64)
        for _ in 0..<8 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try ImageExport.read(target, context: context)
        // Ground 1-2 m either side of the block, middle third of the rows.
        // Seen from 14 m with the default lens, 1 m of ground is about 4.6 pixels:
        // the strips cover 0.65-1.5 m from the block centre, inside the 2.4 m shadow.
        func strip(_ x0: Int, _ x1: Int) -> Double {
            var sum = 0.0, n = 0
            for y in 22..<42 { for x in x0..<x1 {
                let i = (y * image.width + x) * 4
                func linear(_ v: UInt8) -> Double {
                    let c = Double(v) / 255
                    return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
                }
                sum += 0.2126 * linear(image.pixels[i]) + 0.7152 * linear(image.pixels[i + 1]) + 0.0722 * linear(image.pixels[i + 2])
                n += 1
            } }
            return sum / Double(n)
        }
        return (strip(41, 45), strip(51, 55))
    }

    /// The sun lights surfaces, and its cascaded shadow falls on the side away
    /// from it: swapping the sun from east to west swaps the dark strip.
    func testSunLightsSurfacesAndCastsShadows() throws {
        let dark = try renderStrips(sunAltitude: nil, sunAzimuth: 90)
        let east = try renderStrips(sunAltitude: 40, sunAzimuth: 90)
        let west = try renderStrips(sunAltitude: 40, sunAzimuth: 270)
        print("ground strips (left, right): no sun \(dark), sun east \(east), sun west \(west)")
        XCTAssertLessThan(max(dark.left, dark.right), 0.002, "without a sun or moon the ground is black")
        let lit = max(east.left, east.right), shadow = min(east.left, east.right)
        XCTAssertGreaterThan(lit, 0.1, "the sun lights the ground")
        // The shadow still gets light bounced off the sunlit ground and block.
        XCTAssertLessThan(shadow, lit * 0.15, "the block shades the ground on the far side")
        // The other sun: the other strip is in shadow.
        XCTAssertEqual(east.left < east.right, west.left > west.right, "the shadow follows the sun")
        XCTAssertLessThan(min(west.left, west.right), max(west.left, west.right) * 0.15)
    }
}
