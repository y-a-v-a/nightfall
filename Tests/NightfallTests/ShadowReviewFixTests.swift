import XCTest
import Metal
import simd
import Nightfall

/// Regression tests for the shadow and direct lighting review fixes.
final class ShadowReviewFixTests: XCTestCase {

    // MARK: - Helpers

    private struct Rig {
        let context: RenderContext
        let renderer: Renderer
        let shadow: ShadowPass
        let scene: Scene
        let camera: Camera
        let target: MTLTexture

        func render(_ frames: Int = 1) throws {
            for _ in 0..<frames { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
        }
    }

    /// A ground, a few boxes, and `lights` shadowed sphere lights in a row.
    private func makeRig(lights: Int, mode: AreaLight.ShadowMode = .cached, settings: RenderSettings = .high,
                         passes: [RenderPass]? = nil) throws -> Rig {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: settings, passes: passes)
        renderer.fixedTimeStep = 1.0 / 60.0
        guard let shadow = renderer.pass(ShadowPass.self) else { throw XCTSkip("no ShadowPass") }
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: grey))
        scene.addInstance(of: ground)
        let box = scene.add(MeshBuilder.box(size: SIMD3(0.6, 1, 0.6)).mesh(name: "box", material: grey))
        for i in 0..<6 {
            scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(Float(i) * 1.5 - 4, 0.5, -1)))
        }
        for i in 0..<lights { scene.add(Self.light(i, mode: mode)) }
        scene.environment.moon.illuminance = 0.25
        let camera = Camera.lookingAt(eye: SIMD3(0, 3, 7), target: SIMD3(0, 0.5, -1))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        return Rig(context: context, renderer: renderer, shadow: shadow, scene: scene, camera: camera, target: target)
    }

    private static func light(_ i: Int, mode: AreaLight.ShadowMode = .cached) -> AreaLight {
        let x = Float(i % 8) * 1.1 - 4, z = Float(i / 8) * -1.2 + 0.5
        return AreaLight(shape: .sphere(radius: 0.05), transform: simd_float4x4(translation: SIMD3(x, 2, z)),
                         luminance: 20000, range: 8, shadowMode: mode)
    }

    // MARK: - 1. Records of removed lights

    /// Shrinking `areaLights` used to trap on `lights[k]` for records of the
    /// removed lights. Removing one from the middle keeps the maps of the
    /// lights after it (their records follow them to their new index).
    func testRemovingAndAppendingShadowedLightsAtRuntime() throws {
        let rig = try makeRig(lights: 6)
        try rig.render(4)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 6)

        // Remove the last two.
        rig.scene.areaLights.removeLast(2)
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 4)

        // Remove one from the middle: the others keep their maps.
        rig.scene.areaLights.remove(at: 1)
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 3)
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 0, "lights after the removed one lost their cached maps")

        // Append some back, then remove everything.
        rig.scene.areaLights.append(Self.light(10))
        rig.scene.areaLights.append(Self.light(11))
        try rig.render(2)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 5)
        rig.scene.areaLights.removeAll()
        try rig.render(2)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 0)
        XCTAssertEqual(rig.shadow.lastStats.atlasUsage, 0, "the removed lights' tiles were not freed")
    }
}
