import XCTest
import simd
import Nightfall   // not @testable: only what an app can use

/// The README's "Quick start", as a test: create a renderer, build a small
/// scene, render it to a texture and read the pixels back.
final class QuickStartTests: XCTestCase {
    func testQuickStart() throws {
        // 1. A context (Metal device, queue, shaders) and a renderer.
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .recommended(for: context.capabilities, quality: .high))

        // 2. A scene: a floor, a box and a light above them.
        let scene = Scene()
        let concrete = scene.add(Material(name: "concrete", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.8))
        let paint = scene.add(Material(name: "paint", baseColor: SIMD3(0.8, 0.1, 0.1), roughness: 0.4))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(10, 10)).mesh(name: "floor", material: concrete)))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: paint)),
                          transform: simd_float4x4(translation: SIMD3(0, 0.5, 0)))
        scene.add(AreaLight(shape: .rect(width: 1, height: 1),
                            transform: AreaLight.transform(at: SIMD3(0, 3, 0), facing: SIMD3(0, -1, 0)),
                            luminance: 2000, range: 20, shadowMode: .cached))

        // 3. A camera and a target texture.
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)

        // 4. Render. Temporal effects (anti-aliasing, GI, reflections) settle
        //    over a few frames, as they would in a live view.
        for _ in 0..<8 {
            try renderer.render(scene: scene, camera: camera, to: target)
        }

        // 5. Read the pixels back (waits for the GPU) or save a PNG.
        let image = try ImageExport.read(target, context: context)
        XCTAssertEqual(image.width, 320)
        XCTAssertEqual(image.height, 180)
        let centre = image.pixel(x: 160, y: 110)   // the red box
        XCTAssertGreaterThan(centre.x, centre.y, "the box is red")
        XCTAssertGreaterThan(Int(centre.x), 20, "the box is lit")
    }
}
