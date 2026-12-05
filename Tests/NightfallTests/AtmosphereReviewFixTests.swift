import XCTest
import Metal
import simd
@testable import Nightfall

/// Regression tests for the review of the atmosphere, cloud, fog, water, glass and city-light passes.
final class AtmosphereReviewFixTests: XCTestCase {

    // MARK: Helpers

    /// Compiles `body` as the body of a one-thread kernel (with `in` = the float inputs, `out` = the float
    /// outputs, and `a` = an AtmosphereParams block) against the renderer's own shader sources, with the
    /// runtime compile options (fast math), runs it and returns `outputs` floats.
    private func runProbe(_ context: RenderContext, includes: [String], prelude: String = "", body: String,
                          inputs: [Float], outputs: Int, atmosphere: AtmosphereParams = AtmosphereParams()) throws -> [Float] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-atmoprobe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = context.shaders.directory
        let files = try FileManager.default.contentsOfDirectory(atPath: src.path).filter { $0.hasSuffix(".h") || $0.hasSuffix(".metal") }
        for f in files { try FileManager.default.copyItem(at: src.appendingPathComponent(f), to: dir.appendingPathComponent(f)) }
        var s = "#include <metal_stdlib>\nusing namespace metal;\n"
        for i in includes { s += "#include \"\(i)\"\n" }
        s += prelude + "\n"
        s += "kernel void probe_main(device const float* in [[buffer(20)]], device float* out [[buffer(21)]],\n"
        s += "                       constant AtmosphereParams& a [[buffer(22)]], uint tid [[thread_position_in_grid]]) {\n"
        s += "  if (tid != 0) return;\n" + body + "\n}\n"
        try s.write(to: dir.appendingPathComponent("probe_main.metal"), atomically: true, encoding: .utf8)
        let lib = try ShaderLibrary(device: context.device, directory: dir)
        let pipeline = try lib.computePipeline(file: "probe_main.metal", function: "probe_main")
        let inBuffer = try context.makeBuffer(length: max(inputs.count, 1) * 4, label: "probe.in")
        inputs.withUnsafeBytes { inBuffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let outBuffer = try context.makeBuffer(length: max(outputs, 1) * 4, label: "probe.out")
        var atmo = atmosphere
        let cb = try context.makeCommandBuffer(label: "probe")
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setBuffer(inBuffer, offset: 0, index: 20)
        enc.setBuffer(outBuffer, offset: 0, index: 21)
        enc.setBytes(&atmo, length: MemoryLayout<AtmosphereParams>.stride, index: 22)
        enc.dispatch(pipeline, width: 1)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = outBuffer.contents().bindMemory(to: Float.self, capacity: outputs)
        return (0..<outputs).map { p[$0] }
    }

    private static func isFinite(_ v: SIMD4<Float>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite }

    /// A cloudy night: a flat ground, the default cloud deck, a camera looking up at it.
    private func cloudyScene() -> Scene {
        let scene = Scene()
        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(0.2, 0.2, 0.2), roughness: 0.9))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(2000, 2000)).mesh(name: "ground", material: ground)))
        scene.environment.clouds.coverage = 0.7
        scene.environment.clouds.density = 0.8
        return scene
    }

    // MARK: Finding 11: cloud step count

    /// maxSteps below 12 used to hand `clamp(x, 12, maxSteps)` a lower bound above its upper bound.
    func testCloudsWithEightMaxStepsRenderFinite() throws {
        let context = try RenderContext()
        var settings = RenderSettings.low
        settings.dynamicResolution.enabled = false
        settings.clouds.maxSteps = 8
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = cloudyScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 2, 0), target: SIMD3(0, 400, -1000))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let layer = try readRGBA16Float(renderer.resources.texture(.cloudLayer), context: context)
        XCTAssertTrue(layer.allSatisfy(Self.isFinite), "cloud layer has NaN or Inf")
        XCTAssertTrue(layer.contains { $0.w < 0.99 }, "some cloud is drawn")
    }
}
