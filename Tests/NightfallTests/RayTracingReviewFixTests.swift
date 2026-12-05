import XCTest
import Metal
import simd
@testable import Nightfall

/// Regression tests for the ray-tracing review fixes (history validity,
/// mirrored instances, upsample alignment, the Hi-Z trace's edge cells,
/// shadow masks, glass layers, texture uploads, the R2 sequence).
final class RayTracingReviewFixTests: XCTestCase {
    // MARK: - Helpers

    /// Compiles `source` (a .metal file that may include the renderer's
    /// headers) with the real compile options and returns its library.
    private func probeLibrary(_ device: MTLDevice, _ source: String) throws -> ShaderLibrary {
        let real = try ShaderLibrary(device: device)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-rtfix-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: real.directory, to: dir)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try source.write(to: dir.appendingPathComponent("Probe.metal"), atomically: true, encoding: .utf8)
        return try ShaderLibrary(device: device, directory: dir)
    }

    private func run(_ device: MTLDevice, _ body: (MTLComputeCommandEncoder) throws -> Void) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        try body(enc)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
    }

    // MARK: - R2 sequence in fixed point

    /// The frame's R2 offset keeps its precision after 2^24 frames (float32
    /// `float(f) * a` had no fractional bits left there).
    func testR2OffsetIsExactForLargeFrameIndices() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let library = try probeLibrary(device, """
        #include "RTSampling.h"
        kernel void probe(device const uint* frames [[buffer(0)]], device float2* out [[buffer(1)]],
                          uint i [[thread_position_in_grid]]) {
            out[i] = rt_r2(frames[i]);
        }
        """)
        let pipeline = try library.computePipeline(file: "Probe.metal", function: "probe")
        let frames: [UInt32] = [0, 1, 2, 1000, 16_385, 70_001, 5_000_000, 123_456_789, 4_000_000_000]
        let input = try XCTUnwrap(device.makeBuffer(bytes: frames, length: frames.count * 4))
        let output = try XCTUnwrap(device.makeBuffer(length: frames.count * 8))
        try run(device) { enc in
            enc.setBuffer(input, offset: 0, index: 0)
            enc.setBuffer(output, offset: 0, index: 1)
            enc.dispatch(pipeline, width: frames.count)
        }
        let out = output.contents().bindMemory(to: SIMD2<Float>.self, capacity: frames.count)
        let a1 = 0.7548776662466927, a2 = 0.5698402909980532
        for (i, f) in frames.enumerated() {
            // Exact reference: f * a modulo 1, in the same 0.32 fixed point.
            let e1 = Double((UInt64(f) * 3_242_174_889) & 0xFFFF_FFFF) / 4_294_967_296
            let e2 = Double((UInt64(f) * 2_447_445_414) & 0xFFFF_FFFF) / 4_294_967_296
            XCTAssertEqual(Double(out[i].x), e1, accuracy: 1e-6, "frame \(f)")
            XCTAssertEqual(Double(out[i].y), e2, accuracy: 1e-6, "frame \(f)")
            // And the fixed point is the R2 sequence itself.
            if f < 100_000 {
                let r1 = (Double(f) * a1).truncatingRemainder(dividingBy: 1)
                let r2 = (Double(f) * a2).truncatingRemainder(dividingBy: 1)
                XCTAssertEqual(Double(out[i].x), r1, accuracy: 1e-4, "frame \(f)")
                XCTAssertEqual(Double(out[i].y), r2, accuracy: 1e-4, "frame \(f)")
            }
            XCTAssertTrue((0..<1).contains(out[i].x) && (0..<1).contains(out[i].y))
        }
    }
}
