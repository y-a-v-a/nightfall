import XCTest
import Metal
import simd
@testable import Nightfall

/// A history pair whose producer was switched off this frame is not valid
/// history next frame.
final class HistoryValidityTests: XCTestCase {
    func testSwitchedOffProducersDoNotLeaveValidHistory() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        let keys: [TextureKey] = ["refl.accum", "gi.accum", .fogFarScatter]
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        for key in keys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) after normal frames") }
        renderer.pass(ReflectionPass.self)?.isEnabled = false
        renderer.settings.gi.enabled = false
        renderer.settings.volumetrics.enabled = false
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        for key in keys { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) while its producer is off") }
        renderer.pass(ReflectionPass.self)?.isEnabled = true
        renderer.settings.gi.enabled = true
        renderer.settings.volumetrics.enabled = true
        try renderer.render(scene: scene, camera: camera, to: target)
        for key in keys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) once written again") }
        renderer.waitUntilIdle()
    }
}

/// The sanitisers that keep NaN and Inf out of temporal histories must work
/// with the compile options every shader uses (fast math).
final class SanitizerTests: XCTestCase {
    func testSanitizersRemoveNaNAndInfUnderTheRealCompileOptions() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let real = try ShaderLibrary(device: device)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-sanitize-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: real.directory, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = """
        #include "ColorScience.h"
        #include "RTSampling.h"
        kernel void probe(device const float* input [[buffer(0)]], device float* output [[buffer(1)]],
                          uint i [[thread_position_in_grid]]) {
            float x = input[i];
            // Arithmetic first: fast math may assume its result is finite.
            output[i * 3 + 0] = nf_sanitize(float3(x) * input[7] + input[8]).x;
            output[i * 3 + 1] = rt_sanitize(float3(x)).x;
            output[i * 3 + 2] = rt_sanitize4(float4(x)).x;
        }
        """
        try probe.write(to: dir.appendingPathComponent("SanitizeProbe.metal"), atomically: true, encoding: .utf8)
        let library = try ShaderLibrary(device: device, directory: dir)
        let pipeline = try library.computePipeline(file: "SanitizeProbe.metal", function: "probe")
        let inputs: [Float] = [.nan, -.nan, .infinity, -.infinity, 1e6, 2, -3]
        let input = try XCTUnwrap(device.makeBuffer(bytes: inputs + [1, 0], length: (inputs.count + 2) * 4))
        let output = try XCTUnwrap(device.makeBuffer(length: inputs.count * 12))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setBuffer(input, offset: 0, index: 0)
        enc.setBuffer(output, offset: 0, index: 1)
        enc.dispatch(pipeline, width: inputs.count)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let out = output.contents().bindMemory(to: Float.self, capacity: inputs.count * 3)
        for (i, x) in inputs.enumerated() {
            for k in 0..<3 {
                let y = out[i * 3 + k]
                XCTAssertTrue(y.isFinite && y >= 0, "sanitiser \(k) turned \(x) into \(y)")
            }
            XCTAssertLessThanOrEqual(out[i * 3], 65504, "nf_sanitize clamps to half max")
        }
    }
}

/// Caches of scene content (irradiance cache, city light pyramid, distant
/// light panorama) are keyed on the upload, not on `Scene.revision`, which
/// two different scenes can share.
final class SceneIdentityTests: XCTestCase {
    func testTwoScenesWithTheSameRevisionGetDifferentUploads() throws {
        let context = try RenderContext()
        let a = RenderSmokeTests().makeScene()
        let b = RenderSmokeTests().makeScene()
        XCTAssertEqual(a.revision, b.revision, "the premise: revisions are per scene")
        let renderer = try Renderer(context: context, settings: .low)
        let first = try renderer.prepare(scene: a).uploadID
        let second = try renderer.prepare(scene: b).uploadID
        let again = try renderer.prepare(scene: a).uploadID
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(second, again)
        XCTAssertNotEqual(first, again, "uploading the same scene again is a new upload")
    }
}
