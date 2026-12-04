import XCTest
import Metal
import simd
@testable import Nightfall

/// The Swift mirrors in Passes/RTTypes.swift must match Shaders/RTTypes.h
/// exactly: sizes and offsets are compared against what the Metal compiler computes.
final class RTTypesLayoutTests: XCTestCase {
    struct Probe {
        let name: String
        let metal: String
        let swift: Int
    }

    var probes: [Probe] {
        [
            Probe(name: "RTCacheProbe", metal: "sizeof(RTCacheProbe)", swift: MemoryLayout<RTCacheProbe>.stride),
            Probe(name: "RTCacheProbe.coord", metal: "__builtin_offsetof(RTCacheProbe, coord)", swift: MemoryLayout<RTCacheProbe>.offset(of: \.coord)!),
            Probe(name: "RTCacheParams", metal: "sizeof(RTCacheParams)", swift: MemoryLayout<RTCacheParams>.stride),
            Probe(name: "RTCacheParams.spacing", metal: "__builtin_offsetof(RTCacheParams, spacing)", swift: MemoryLayout<RTCacheParams>.offset(of: \.spacing)!),
            Probe(name: "RTCacheParams.info", metal: "__builtin_offsetof(RTCacheParams, info)", swift: MemoryLayout<RTCacheParams>.offset(of: \.info)!),
            Probe(name: "RTCacheParams.tuning", metal: "__builtin_offsetof(RTCacheParams, tuning)", swift: MemoryLayout<RTCacheParams>.offset(of: \.tuning)!),
            Probe(name: "RTCacheUpdate", metal: "sizeof(RTCacheUpdate)", swift: MemoryLayout<RTCacheUpdate>.stride),
            Probe(name: "RTCacheUpdate.firstGroup", metal: "__builtin_offsetof(RTCacheUpdate, firstGroup)", swift: MemoryLayout<RTCacheUpdate>.offset(of: \.firstGroup)!),
            Probe(name: "RTPassParams", metal: "sizeof(RTPassParams)", swift: MemoryLayout<RTPassParams>.stride),
            Probe(name: "RTPassParams.scale", metal: "__builtin_offsetof(RTPassParams, scale)", swift: MemoryLayout<RTPassParams>.offset(of: \.scale)!),
            Probe(name: "RTPassParams.pixelOffset", metal: "__builtin_offsetof(RTPassParams, pixelOffset)", swift: MemoryLayout<RTPassParams>.offset(of: \.pixelOffset)!),
            Probe(name: "RTPassParams.maxDistance", metal: "__builtin_offsetof(RTPassParams, maxDistance)", swift: MemoryLayout<RTPassParams>.offset(of: \.maxDistance)!),
            Probe(name: "RTPassParams.tuning", metal: "__builtin_offsetof(RTPassParams, tuning)", swift: MemoryLayout<RTPassParams>.offset(of: \.tuning)!),
            Probe(name: "RTPassParams.tuning2", metal: "__builtin_offsetof(RTPassParams, tuning2)", swift: MemoryLayout<RTPassParams>.offset(of: \.tuning2)!),
            Probe(name: "RT_CACHE_PROBES_PER_CASCADE", metal: "RT_CACHE_PROBES_PER_CASCADE", swift: RTConstants.probesPerCascade),
            Probe(name: "RT_CACHE_VIS_TEXELS", metal: "RT_CACHE_VIS_TEXELS", swift: RTConstants.cacheVisibilityTexels),
        ]
    }

    func testExpectedSizes() {
        XCTAssertEqual(MemoryLayout<RTCacheProbe>.stride, 64)
        XCTAssertEqual(MemoryLayout<RTPassParams>.stride, 96)
        XCTAssertEqual(MemoryLayout<RTPassParams>.size, MemoryLayout<RTPassParams>.stride)
        XCTAssertEqual(MemoryLayout<RTCacheParams>.size, MemoryLayout<RTCacheParams>.stride)
    }

    func testPixelPatternCoversBlock() {
        // Over four frames the half-resolution pattern visits every pixel of a 2x2 block.
        let offsets = Set((0..<4).map { RTPixelPattern.offset(frame: $0, scale: 2) })
        XCTAssertEqual(offsets.count, 4)
        XCTAssertEqual(RTPixelPattern.offset(frame: 7, scale: 1), SIMD2<UInt32>(0, 0))
        // 4x4 blocks: every pixel once per 16 frames; 2x1: both pixels over 2 frames.
        XCTAssertEqual(Set((0..<16).map { RTPixelPattern.offset(frame: $0, block: SIMD2(4, 4)) }).count, 16)
        XCTAssertEqual(Set((0..<2).map { RTPixelPattern.offset(frame: $0, block: SIMD2(2, 1)) }).count, 2)
    }

    func testMetalAgreesWithSwift() throws {
        let context = try RenderContext()
        let probes = self.probes
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-rtlayout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for h in context.shaders.headerFiles {
            try FileManager.default.copyItem(at: context.shaders.directory.appendingPathComponent(h), to: dir.appendingPathComponent(h))
        }
        var src = "#include <metal_stdlib>\n#include \"ShaderTypes.h\"\n#include \"RTTypes.h\"\nusing namespace metal;\n"
        src += "kernel void probe(device uint* out [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n  if (tid != 0) return;\n"
        for (i, p) in probes.enumerated() { src += "  out[\(i)] = uint(\(p.metal));\n" }
        src += "}\n"
        try src.write(to: dir.appendingPathComponent("probe.metal"), atomically: true, encoding: .utf8)
        let lib = try ShaderLibrary(device: context.device, directory: dir)
        let pipeline = try lib.computePipeline(file: "probe.metal", function: "probe")
        let out = try context.makeBuffer(length: probes.count * 4, label: "probe")
        let cb = try context.makeCommandBuffer(label: "probe")
        let enc = cb.makeComputeCommandEncoder()!
        enc.setBuffer(out, offset: 0, index: 0)
        enc.dispatch(pipeline, width: 1)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = out.contents().bindMemory(to: UInt32.self, capacity: probes.count)
        for (i, p) in probes.enumerated() {
            XCTAssertEqual(Int(values[i]), p.swift, "\(p.name): Metal \(values[i]) vs Swift \(p.swift)")
        }
    }
}
