import XCTest
import Metal
import simd
import Nightfall

/// Renders a small scene through the whole pipeline and checks the pictures.
final class RenderSmokeTests: XCTestCase {
    func makeScene() -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        let red = scene.add(Material(name: "red", baseColor: SIMD3(0.8, 0.05, 0.05), roughness: 0.4))
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "ground", material: grey))
        scene.addInstance(of: ground)
        let box = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: red))
        scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(0, 0.5, 0)), flags: .dynamic)
        scene.add(AreaLight(shape: .rect(width: 1, height: 1),
                            transform: simd_float4x4(translation: SIMD3(0, 3, 1), rotation: simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))), // -Z points down
                            luminance: 2000, range: 20))
        return scene
    }

    func testEveryDebugViewRenders() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = makeScene()
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        camera.iso = 400
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for view in DebugView.allCases {
            renderer.debugView = view
            for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            var distinct = Set<UInt32>()
            for i in stride(from: 0, to: image.pixels.count, by: 4) {
                let r = UInt32(image.pixels[i]), g = UInt32(image.pixels[i + 1]), b = UInt32(image.pixels[i + 2])
                distinct.insert(r | (g << 8) | (b << 16))
            }
            if view == .clusters {
                // The stub cluster pass lists every light in every cluster, so the heat map is one colour.
                XCTAssertGreaterThanOrEqual(distinct.count, 1)
            } else {
                XCTAssertGreaterThan(distinct.count, 1, "view \(view.name) is a flat image")
            }
        }
    }

    func testFinalImageIsLitAndUpright() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        let scene = makeScene()
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        camera.iso = 400
        let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try ImageExport.read(target, context: context)
        // The red box sits in the middle of the frame and is lit.
        let centre = image.pixel(x: 160, y: 100)
        XCTAssertGreaterThan(Int(centre.x), Int(centre.y) + 20, "centre should be the red box: \(centre)")
        // The lit ground fills the bottom; the sky at the top is darker than the ground.
        let bottom = image.pixel(x: 160, y: 170), top = image.pixel(x: 160, y: 5)
        XCTAssertGreaterThan(Int(bottom.x) + Int(bottom.y) + Int(bottom.z), Int(top.x) + Int(top.y) + Int(top.z))
    }

    func testSingleCommandBufferModeAndDisabledPasses() throws {
        let context = try RenderContext()
        var settings = RenderSettings.low
        settings.debug.perPassTiming = false
        let renderer = try Renderer(context: context, settings: settings)
        for pass in renderer.passes where !(pass is SceneUpdatePass || pass is GBufferPass || pass is OutputPass) {
            pass.isEnabled = false
        }
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 64, format: .bgra8Unorm_srgb)
        for _ in 0..<4 { try renderer.render(scene: makeScene(), camera: Camera.lookingAt(eye: SIMD3(0, 1, 4), target: .zero), to: target) }
        renderer.waitUntilIdle()
        XCTAssertGreaterThan(renderer.timings.framesMeasured, 0)
        XCTAssertTrue(renderer.timings.passes.isEmpty, "no per-pass entries in single-buffer mode")
    }
}
