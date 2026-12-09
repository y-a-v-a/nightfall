import XCTest
import Metal
import simd
@testable import Nightfall

/// The airless-world, planet and regolith work must not change how a world with air renders. These
/// numbers were recorded on the code before that work (commit 96a5909) and are compared after it.
final class EarthBaselineTests: XCTestCase {

    /// A small scene under Earth's air: grey ground, a red box, the default moon, optionally a sun.
    private func earthScene(sunElevationDegrees: Float?) -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.4, 0.4, 0.4), roughness: 0.7))
        let red = scene.add(Material(name: "red", baseColor: SIMD3(0.7, 0.1, 0.08), roughness: 0.4))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(400, 400)).mesh(name: "ground", material: grey)))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: red)),
                          transform: simd_float4x4(translation: SIMD3(0, 0.5, 0)))
        if let e = sunElevationDegrees {
            let r = e * .pi / 180
            scene.environment.sunDirection = simd_normalize(SIMD3(cos(r) * 0.6, sin(r), -cos(r) * 0.8))
            scene.environment.sunIlluminance = 128_000
        }
        return scene
    }

    /// Sky-view LUT texels and scene-colour pixels of the last frame, after 6 frames at a fixed time step.
    private func measure(sunElevationDegrees: Float?) throws -> [Float] {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 1
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = earthScene(sunElevationDegrees: sunElevationDegrees)
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.6, 6), target: SIMD3(0, 1.2, 0))
        camera.iso = sunElevationDegrees == nil ? 3200 : 100
        let target = try ImageExport.makeTarget(context: context, width: 128, height: 72)
        for _ in 0..<6 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let lut = renderer.resources.texture(.skyViewLUT)
        let lutPixels = try readRGBA16Float(lut, context: context)
        var values: [Float] = []
        for (u, v) in [(10, 5), (96, 30), (150, 50), (40, 53), (100, 56), (20, 80)] {
            let p = lutPixels[v * lut.width + u]
            values += [p.x, p.y, p.z]
        }
        let color = renderer.resources.texture(.sceneColorHistory)
        let colorPixels = try readRGBA16Float(color, context: context)
        for (x, y) in [(64, 4), (20, 20), (64, 40), (64, 66), (110, 60)] {
            let p = colorPixels[y * color.width + x]
            values += [p.x, p.y, p.z]
        }
        let light = scene.environment.directionalLight(cameraPosition: camera.position)
        values += [light.illuminance, light.color.x, light.color.y, light.color.z, light.angularRadius]
        return values
    }

    private func check(_ name: String, _ values: [Float], _ expected: [Float]) {
        print("\(name) = [" + values.map { String(format: "%.6g", $0) }.joined(separator: ", ") + "]")
        guard !expected.isEmpty else { return }
        XCTAssertEqual(values.count, expected.count)
        for (i, (v, e)) in zip(values, expected).enumerated() {
            XCTAssertTrue(v.isFinite, "\(name)[\(i)] not finite")
            XCTAssertEqual(v, e, accuracy: max(abs(e) * 0.01, 1e-5), "\(name)[\(i)]")
        }
    }

    // Recorded on 96a5909 (before the airless / planet / regolith work), M2.
    static let earthDayBefore: [Float] = [535, 1081, 2394, 1593, 3044, 5672, 5808, 6608, 6096, 9336, 9144, 7548, 1201, 971, 728,
                                          1170, 909.5, 607, 6428, 6732, 7900, 4880, 5356, 5892, 1424, 358.75, 315, 5888, 4784, 3640,
                                          14256, 11320, 7948, 86460, 1.24103, 0.964471, 0.642198, 0.00465]
    static let earthNightBefore: [Float] = [0.000616074, 0.00137615, 0.00356865, 0.0167999, 0.0126266, 0.0135345, 0.0657959,
                                            0.0432434, 0.0295258, 0.065979, 0.0425415, 0.0286255, 0.0197144, 0.0120697,
                                            0.00743103, 0.0196838, 0.012001, 0.00725174, 0.024231, 0.0216064, 0.0239868,
                                            0.0419312, 0.0370789, 0.0374146, 0.00736237, 0.00137901, 0.00128651, 0.0135956,
                                            0.0127792, 0.0138321, 0.011528, 0.010643, 0.0114517, 0.12, 0.85, 0.9, 1, 0.0045]

    func testEarthDayIsUnchanged() throws {
        check("earthDay", try measure(sunElevationDegrees: 20), Self.earthDayBefore)
    }

    func testEarthNightIsUnchanged() throws {
        check("earthNight", try measure(sunElevationDegrees: nil), Self.earthNightBefore)
    }
}
