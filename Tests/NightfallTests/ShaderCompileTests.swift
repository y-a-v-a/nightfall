import XCTest
import Metal
import Nightfall

final class ShaderCompileTests: XCTestCase {
    func testEveryShaderFileCompiles() throws {
        let context = try RenderContext()
        let files = context.shaders.shaderFiles
        XCTAssertGreaterThanOrEqual(files.count, 23, "expected one .metal per pass")
        var failures: [String] = []
        for file in files {
            do { _ = try context.shaders.library(file: file) } catch { failures.append("\(error)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n\n"))
    }

    func testEveryHeaderCompilesStandalone() throws {
        let context = try RenderContext()
        var failures: [String] = []
        for header in context.shaders.headerFiles {
            let source = "#include \"\(header)\"\n"
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-header-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            for h in context.shaders.headerFiles {
                try FileManager.default.copyItem(at: context.shaders.directory.appendingPathComponent(h), to: dir.appendingPathComponent(h))
            }
            try source.write(to: dir.appendingPathComponent("probe.metal"), atomically: true, encoding: .utf8)
            let lib = try ShaderLibrary(device: context.device, directory: dir)
            do { _ = try lib.library(file: "probe.metal") } catch { failures.append("\(header): \(error)") }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n\n"))
    }

    func testEveryPassBuildsItsPipelines() throws {
        let context = try RenderContext()
        let passes = try Renderer.makeDefaultPasses(context: context)
        XCTAssertEqual(passes.count, 25)
        // Data-flow order that wiring mistakes have broken before (see Renderer.makeDefaultPasses).
        func index<T: RenderPass>(_ type: T.Type) -> Int { passes.firstIndex { $0 is T } ?? -1 }
        XCTAssertLessThan(index(SkyPass.self), index(DiffuseGIPass.self), "GI samples this frame's sky LUT")
        XCTAssertLessThan(index(SkyPass.self), index(ReflectionPass.self), "reflections sample this frame's sky LUT")
        XCTAssertLessThan(index(DistantLightsPanoramaPass.self), index(ReflectionPass.self), "the panorama is ready for reflections")
        XCTAssertLessThan(index(VolumetricFogPass.self), index(DistantLightsPass.self), "lights are dimmed by the fog's own transmittance")
        // The lights are drawn at output resolution after the temporal resolve, so they stay sharp single
        // pixels (atmosphere round 2). Water never covers them on screen; glass passes them undimmed (~10 %).
        XCTAssertLessThan(index(TemporalResolvePass.self), index(DistantLightsPass.self), "lights are drawn after TAA, at output resolution")
        XCTAssertLessThan(index(ForwardReflectionsPass.self), index(WaterPass.self), "water and glass read this frame's reflections")
        XCTAssertLessThan(index(WaterPass.self), index(TransparentPass.self))
        XCTAssertLessThan(index(TransparentPass.self), index(TemporalResolvePass.self))
    }
}
