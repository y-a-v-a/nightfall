import XCTest
import Metal
import simd
import Nightfall

/// Swift mirrors of ShaderTypes.h must have exactly the layout Metal sees.
/// The expected numbers are checked twice: against Swift's MemoryLayout and
/// against sizeof/offsetof computed by the Metal compiler on the GPU.
final class ShaderTypesLayoutTests: XCTestCase {
    struct Probe {
        let name: String
        let metal: String       // expression evaluated in Metal
        let swift: Int
    }

    var probes: [Probe] {
        [
            Probe(name: "NFFrameUniforms", metal: "sizeof(NFFrameUniforms)", swift: MemoryLayout<NFFrameUniforms>.stride),
            Probe(name: "NFFrameUniforms.time", metal: "__builtin_offsetof(NFFrameUniforms, time)", swift: MemoryLayout<NFFrameUniforms>.offset(of: \.time)!),
            Probe(name: "NFFrameUniforms.frameIndex", metal: "__builtin_offsetof(NFFrameUniforms, frameIndex)", swift: MemoryLayout<NFFrameUniforms>.offset(of: \.frameIndex)!),
            Probe(name: "NFFrameUniforms.jitter", metal: "__builtin_offsetof(NFFrameUniforms, jitter)", swift: MemoryLayout<NFFrameUniforms>.offset(of: \.jitter)!),
            Probe(name: "NFFrameUniforms.renderCapacity", metal: "__builtin_offsetof(NFFrameUniforms, renderCapacity)", swift: MemoryLayout<NFFrameUniforms>.offset(of: \.renderCapacity)!),
            Probe(name: "NFFrameUniforms.prevRenderSize", metal: "__builtin_offsetof(NFFrameUniforms, prevRenderSize)", swift: MemoryLayout<NFFrameUniforms>.offset(of: \.prevRenderSize)!),
            Probe(name: "NFVertex", metal: "sizeof(NFVertex)", swift: MemoryLayout<NFVertex>.stride),
            Probe(name: "NFVertex.uv0", metal: "__builtin_offsetof(NFVertex, uv0)", swift: MemoryLayout<NFVertex>.offset(of: \.uv0)!),
            Probe(name: "NFVertex.color", metal: "__builtin_offsetof(NFVertex, color)", swift: MemoryLayout<NFVertex>.offset(of: \.color)!),
            Probe(name: "NFSubmesh", metal: "sizeof(NFSubmesh)", swift: MemoryLayout<NFSubmesh>.stride),
            Probe(name: "NFInstance", metal: "sizeof(NFInstance)", swift: MemoryLayout<NFInstance>.stride),
            Probe(name: "NFInstance.firstSubmesh", metal: "__builtin_offsetof(NFInstance, firstSubmesh)", swift: MemoryLayout<NFInstance>.offset(of: \.firstSubmesh)!),
            Probe(name: "NFMaterial", metal: "sizeof(NFMaterial)", swift: MemoryLayout<NFMaterial>.stride),
            Probe(name: "NFMaterial.roughness", metal: "__builtin_offsetof(NFMaterial, roughness)", swift: MemoryLayout<NFMaterial>.offset(of: \.roughness)!),
            Probe(name: "NFMaterial.baseColorTexture", metal: "__builtin_offsetof(NFMaterial, baseColorTexture)", swift: MemoryLayout<NFMaterial>.offset(of: \.baseColorTexture)!),
            Probe(name: "NFMaterial.shadingModel", metal: "__builtin_offsetof(NFMaterial, shadingModel)", swift: MemoryLayout<NFMaterial>.offset(of: \.shadingModel)!),
            Probe(name: "NFAreaLight", metal: "sizeof(NFAreaLight)", swift: MemoryLayout<NFAreaLight>.stride),
            Probe(name: "NFAreaLight.shape", metal: "__builtin_offsetof(NFAreaLight, shape)", swift: MemoryLayout<NFAreaLight>.offset(of: \.shape)!),
            Probe(name: "NFDistantLight", metal: "sizeof(NFDistantLight)", swift: MemoryLayout<NFDistantLight>.stride),
            Probe(name: "NFDistantLightTile", metal: "sizeof(NFDistantLightTile)", swift: MemoryLayout<NFDistantLightTile>.stride),
            Probe(name: "NFWaterSurface", metal: "sizeof(NFWaterSurface)", swift: MemoryLayout<NFWaterSurface>.stride),
            Probe(name: "NFSceneUniforms", metal: "sizeof(NFSceneUniforms)", swift: MemoryLayout<NFSceneUniforms>.stride),
            Probe(name: "NFSceneUniforms.directionalColor", metal: "__builtin_offsetof(NFSceneUniforms, directionalColor)", swift: MemoryLayout<NFSceneUniforms>.offset(of: \.directionalColor)!),
            Probe(name: "NFSceneUniforms.areaLightCount", metal: "__builtin_offsetof(NFSceneUniforms, areaLightCount)", swift: MemoryLayout<NFSceneUniforms>.offset(of: \.areaLightCount)!),
            Probe(name: "NFSceneUniforms.planetRadiance", metal: "__builtin_offsetof(NFSceneUniforms, planetRadiance)", swift: MemoryLayout<NFSceneUniforms>.offset(of: \.planetRadiance)!),
            Probe(name: "NFDrawData", metal: "sizeof(NFDrawData)", swift: MemoryLayout<NFDrawData>.stride),
            Probe(name: "NFShadowData", metal: "sizeof(NFShadowData)", swift: MemoryLayout<NFShadowData>.stride),
            Probe(name: "NFShadowData.cascadeCount", metal: "__builtin_offsetof(NFShadowData, cascadeCount)", swift: MemoryLayout<NFShadowData>.offset(of: \.cascadeCount)!),
            Probe(name: "NFShadowData.rayHitBias", metal: "__builtin_offsetof(NFShadowData, rayHitBias)", swift: MemoryLayout<NFShadowData>.offset(of: \.rayHitBias)!),
            Probe(name: "NFShadowData.flags", metal: "__builtin_offsetof(NFShadowData, flags)", swift: MemoryLayout<NFShadowData>.offset(of: \.flags)!),
            Probe(name: "NFShadowFlagFittedHeight", metal: "NFShadowFlagFittedHeight", swift: Int(NFShadowData.flagFittedHeight)),
            Probe(name: "NFShadowFlagNarrowFilterWithoutBlockers", metal: "NFShadowFlagNarrowFilterWithoutBlockers",
                  swift: Int(NFShadowData.flagNarrowFilterWithoutBlockers)),
            Probe(name: "NFLocalShadow", metal: "sizeof(NFLocalShadow)", swift: MemoryLayout<NFLocalShadow>.stride),
            Probe(name: "NFExposure", metal: "sizeof(NFExposure)", swift: MemoryLayout<NFExposure>.stride),
            Probe(name: "NFClusterEntry", metal: "sizeof(NFClusterEntry)", swift: MemoryLayout<NFClusterEntry>.stride),
            Probe(name: "NFSceneResources", metal: "sizeof(NFSceneResources)", swift: MemoryLayout<NFSceneResources>.stride),
            Probe(name: "NFSceneResources.accelerationStructure", metal: "__builtin_offsetof(NFSceneResources, accelerationStructure)", swift: MemoryLayout<NFSceneResources>.offset(of: \.accelerationStructure)!),
        ]
    }

    func testExpectedSizes() {
        XCTAssertEqual(MemoryLayout<NFFrameUniforms>.stride, 880)
        XCTAssertEqual(MemoryLayout<NFVertex>.stride, 64)
        XCTAssertEqual(MemoryLayout<NFSubmesh>.stride, 16)
        XCTAssertEqual(MemoryLayout<NFInstance>.stride, 240)
        XCTAssertEqual(MemoryLayout<NFMaterial>.stride, 144)
        XCTAssertEqual(MemoryLayout<NFAreaLight>.stride, 96)
        XCTAssertEqual(MemoryLayout<NFDistantLight>.stride, 32)
        XCTAssertEqual(MemoryLayout<NFDistantLightTile>.stride, 48)
        XCTAssertEqual(MemoryLayout<NFWaterSurface>.stride, 144)
        XCTAssertEqual(MemoryLayout<NFSceneUniforms>.stride, 320)
        XCTAssertEqual(MemoryLayout<NFDrawData>.stride, 16)
        XCTAssertEqual(MemoryLayout<NFShadowData>.stride, 320)
        XCTAssertEqual(MemoryLayout<NFLocalShadow>.stride, 96)
        XCTAssertEqual(MemoryLayout<NFExposure>.stride, 16)
        XCTAssertEqual(MemoryLayout<NFClusterEntry>.stride, 8)
        XCTAssertEqual(MemoryLayout<NFSceneResources>.stride, 112)
        // Size == stride: no trailing padding Swift would drop in setBytes.
        XCTAssertEqual(MemoryLayout<NFFrameUniforms>.size, MemoryLayout<NFFrameUniforms>.stride)
        XCTAssertEqual(MemoryLayout<NFMaterial>.size, MemoryLayout<NFMaterial>.stride)
    }

    func testMetalAgreesWithSwift() throws {
        let context = try RenderContext()
        let probes = self.probes
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-layout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.copyItem(at: context.shaders.directory.appendingPathComponent("ShaderTypes.h"), to: dir.appendingPathComponent("ShaderTypes.h"))
        var src = "#include <metal_stdlib>\n#include \"ShaderTypes.h\"\nusing namespace metal;\n"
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
