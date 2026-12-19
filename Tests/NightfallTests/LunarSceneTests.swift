import XCTest
import Metal
import simd
@testable import Nightfall

/// End to end on the Moon: regolith terrain, a box and the lander stand-in under a 14 degree sun in
/// vacuum (LunarSceneSupport.swift).
final class LunarSceneTests: XCTestCase {
    /// Pixel of world point `p` in a `width` x `height` render through `camera`.
    static func project(_ p: SIMD3<Float>, camera: Camera, width: Int, height: Int) -> SIMD2<Int> {
        let aspect = Float(width) / Float(height)
        let clip = camera.projectionMatrix(aspect: aspect) * camera.viewMatrix * SIMD4(p, 1)
        let ndc = SIMD2(clip.x, clip.y) / clip.w
        return SIMD2(Int((ndc.x * 0.5 + 0.5) * Float(width)), Int((0.5 - ndc.y * 0.5) * Float(height)))
    }

    static func luminance(_ p: SIMD4<Float>) -> Float { 0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z }

    /// The box's shadow on the regolith is dark but not black (the sunlit ground around it lights
    /// it through GI), the sky is exactly black, nothing is NaN or infinite, and the sunlit ground
    /// has the brightness the regolith BRDF gives it.
    func testShadowSkyAndFiniteness() throws {
        let context = try RenderContext()
        var settings = LunarScene.settings(film: false, context: context)
        settings.gi.enabled = true
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let env = LunarScene.dayEnvironment()
        let scene = LunarScene.make(environment: env)
        var camera = Camera.lookingAt(eye: SIMD3(6, 1.7, -3), target: SIMD3(10.5, 0.2, -10.5))
        camera.focalLength = 24
        camera.aperture = 11; camera.shutter = 1.0 / 250; camera.iso = 100
        let (w, h) = (320, 180)
        let target = try ImageExport.makeTarget(context: context, width: w, height: h)
        for _ in 0..<24 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let tex = renderer.resources.texture(.sceneColor)
        let pixels = try readRGBA16Float(tex, context: context)
        var bad = 0
        for y in 0..<h { for x in 0..<w {
            let p = pixels[y * tex.width + x]
            if !(p.x.isFinite && p.y.isFinite && p.z.isFinite) || p.x < 0 || p.y < 0 || p.z < 0 { bad += 1 }
        } }
        XCTAssertEqual(bad, 0, "non-finite or negative pixels")

        func sample(_ world: SIMD3<Float>) -> Float {
            let px = Self.project(world, camera: camera, width: w, height: h)
            var sum: Float = 0
            for dy in -1...1 { for dx in -1...1 {
                let x = min(max(px.x + dx, 0), w - 1), y = min(max(px.y + dy, 0), h - 1)
                sum += Self.luminance(pixels[y * tex.width + x])
            } }
            return sum / 9
        }
        func ground(_ x: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, LunarScene.height(x, z) + 0.01, z) }
        // The sun is in the east (+X), 14 degrees up: the 1 m box at (12, -10), 16 m from the lander,
        // throws a 4 m shadow west. Its bounce light comes mostly from the sunlit lander.
        let shadow = sample(ground(10.2, -10.0))
        let lit = sample(ground(10.2, -12.2))
        let sky = pixels[2 * tex.width + w / 2]
        print("Lunar end to end: lit ground \(lit) nits, box shadow \(shadow) nits, sky \(sky)")
        XCTAssertEqual(sky.x + sky.y + sky.z, 0, "the sky is not black")
        XCTAssertGreaterThan(lit, 300, "sunlit regolith")
        XCTAssertLessThan(lit, 3000, "sunlit regolith")
        XCTAssertLessThan(shadow, 0.1 * lit, "the shadow is not dark")
        XCTAssertGreaterThan(shadow, 0.002 * lit, "the shadow is black: no bounce light from the sunlit ground")
    }

    /// Earthlit night: the moon slot carries Earth's light (about 10-15 lux from a full Earth),
    /// the ground is dimly lit, the sun is below the horizon and the sky is black apart from Earth
    /// and the stars.
    func testEarthlitNight() throws {
        let env = LunarScene.nightEnvironment()
        let light = env.directionalLight(cameraPosition: SIMD3(0, 1.7, 0))
        XCTAssertEqual(light.source, .moon)
        XCTAssertGreaterThan(light.illuminance, 8)
        XCTAssertLessThan(light.illuminance, 20)
        XCTAssertEqual(light.angularRadius, 0.0166, accuracy: 1e-6)
        XCTAssertFalse(env.moon.discVisible)
        // Ray misses must not add Earth's disc on top of its light.
        let u = env.uniforms(time: 0, fogRange: 100, light: light)
        XCTAssertEqual(u.planetRadiance.w, 0)
        // In daylight they do (Earth is not the light then).
        let day = LunarScene.dayEnvironment()
        XCTAssertEqual(day.uniforms(time: 0, fogRange: 100, light: day.directionalLight(cameraPosition: SIMD3(0, 1.7, 0))).planetRadiance.w, 1)
    }

    /// Writes the pictures (1280x720, film preset) when NF_LUNAR_PICTURES names a directory.
    func testRenderPictures() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["NF_LUNAR_PICTURES"] else {
            throw XCTSkip("set NF_LUNAR_PICTURES=<directory> to render the lunar pictures")
        }
        let dir = URL(fileURLWithPath: dirPath)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let context = try RenderContext()
        let frames = Int(ProcessInfo.processInfo.environment["NF_LUNAR_FRAMES"] ?? "") ?? 64
        let only = ProcessInfo.processInfo.environment["NF_LUNAR_ONLY"]
        struct Shot { var name: String; var env: Environment; var eye: SIMD3<Float>; var target: SIMD3<Float>
                      var focal: Float; var ev: (Float, Float, Float); var figure: SIMD3<Float>? }
        let day = LunarScene.dayEnvironment()
        let sun = day.sunDirection
        let flatSun = simd_normalize(SIMD3(sun.x, 0, sun.z))
        let shots = [
            // Down-sun: the photographer's shadow points at the antisolar point, where the
            // opposition surge brightens the soil.
            Shot(name: "1-down-sun", env: day, eye: SIMD3(-14, 1.7, 9), target: SIMD3(-14, 1.7, 9) - flatSun * 10 + SIMD3(0, -2.6, 0),
                 focal: 24, ev: (8, 1.0 / 250, 100), figure: SIMD3(-14, 0, 9) + flatSun * 0.6),
            // Cross-sun: the lander lit from the side, long shadows across the frame.
            Shot(name: "2-cross-sun", env: day, eye: SIMD3(-2, 1.7, 17), target: SIMD3(0, 2.2, 0),
                 focal: 28, ev: (8, 1.0 / 250, 100), figure: nil),
            // Up-sun: the sun in frame behind the lander, the lander in its own shadow.
            Shot(name: "3-up-sun", env: day, eye: SIMD3(-16, 1.6, 2), target: SIMD3(0, 3.0, -0.5),
                 focal: 24, ev: (8, 1.0 / 250, 100), figure: nil),
            // Earth 66 degrees up in the west, through a 200 mm lens.
            Shot(name: "4-earth", env: day, eye: SIMD3(0, 1.7, 12), target: SIMD3(0, 1.7, 12) + LunarScene.earthDirection * 10,
                 focal: 200, ev: (8, 1.0 / 250, 100), figure: nil),
            // Earthlit night.
            Shot(name: "5-earthlit-night", env: LunarScene.nightEnvironment(), eye: SIMD3(-2, 1.7, 17), target: SIMD3(0, 2.2, 0),
                 focal: 28, ev: (2.8, 1.0 / 4, 1600), figure: nil),
        ]
        for shot in shots where only == nil || shot.name.hasPrefix(only!) {
            var settings = LunarScene.settings(film: true, context: context)
            let dbg = ProcessInfo.processInfo.environment
            if dbg["NF_DBG_NOLENS"] != nil { settings.post.lens = false }
            if dbg["NF_DBG_NOBLOOM"] != nil { settings.post.bloom = false }
            let renderer = try Renderer(context: context, settings: settings)
            renderer.fixedTimeStep = 1.0 / 60.0
            let scene = LunarScene.make(environment: shot.env, figureAt: shot.figure)
            var camera = Camera.lookingAt(eye: shot.eye, target: shot.target)
            camera.focalLength = shot.focal
            camera.aperture = shot.ev.0; camera.shutter = shot.ev.1; camera.iso = shot.ev.2
            let target = try ImageExport.makeTarget(context: context, width: 1280, height: 720)
            for _ in 0..<frames { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            let url = dir.appendingPathComponent("\(shot.name).png")
            try ImageExport.writePNG(target, to: url, context: context)
            // Sanity numbers for the report: the scene-referred picture's range.
            let tex = renderer.resources.texture(.sceneColor)
            let px = try readRGBA16Float(tex, context: context)
            var maxL: Float = 0, bad = 0
            for p in px {
                if !(p.x.isFinite && p.y.isFinite && p.z.isFinite) { bad += 1; continue }
                maxL = max(maxL, Self.luminance(p))
            }
            print("\(shot.name): EV100 \(camera.ev100), max scene luminance \(maxL) nits, non-finite pixels \(bad), written \(url.path)")
            XCTAssertEqual(bad, 0)
        }
    }
}
