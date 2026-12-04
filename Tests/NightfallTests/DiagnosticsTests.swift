import XCTest
import Metal
import simd
import Nightfall

/// Developer switches live in `RenderDiagnostics`; the library never reads the
/// environment and never prints.
final class DiagnosticsTests: XCTestCase {
    func testDefaultsChangeNothingAndAnEmptyEnvironmentGivesTheDefaults() {
        XCTAssertEqual(RenderDiagnostics.fromEnvironment([:]), RenderDiagnostics())
        let d = RenderDiagnostics()
        XCTAssertEqual(d.lighting, .normal)
        XCTAssertEqual(d.lightingTerms, 0xFFFF_FFFF)
        XCTAssertTrue(d.rayTracingExcludedPrefixes.isEmpty)
        XCTAssertFalse(d.giReference)
        XCTAssertTrue(d.giCachePrior)
        XCTAssertNil(d.giTraceFraction)
        XCTAssertNil(d.reflectionScale)
        XCTAssertEqual(d.forwardReflectionBlock, 4)
        XCTAssertNil(d.shaderDirectory)
    }

    func testEveryVariableKeepsItsName() {
        let d = RenderDiagnostics.fromEnvironment([
            "NIGHTFALL_LIGHTING": "reference:64",
            "NIGHTFALL_LIGHTING_TERMS": "0x0f",
            "NIGHTFALL_RT_EXCLUDE": "city,hill",
            "NIGHTFALL_RT_STATS": "1",
            "NIGHTFALL_GI_REFERENCE": "1",
            "NIGHTFALL_GI_REFERENCE_BOUNCES": "3",
            "NIGHTFALL_GI_SCREEN": "1",
            "NIGHTFALL_GI_PRIOR": "0",
            "NIGHTFALL_GI_DEBUG": "cache",
            "NIGHTFALL_GI_FRACTION": "16",
            "NIGHTFALL_GI_STATS": "1",
            "NIGHTFALL_GI_STATS_EVERY": "8",
            "NIGHTFALL_REFL_DEBUG": "raw",
            "NIGHTFALL_REFL_HALF": "1",
            "NIGHTFALL_REFL_SCALE": "4",
            "NIGHTFALL_FWR_SCALE": "2",
            "NIGHTFALL_FWR_OFF": "6",
            "NIGHTFALL_SHADOW_STATS": "1",
            "NIGHTFALL_SHADER_DIR": "/tmp/shaders",
        ])
        XCTAssertEqual(d.lighting, .reference(samples: 64))
        XCTAssertEqual(d.lightingTerms, 0x0f)
        XCTAssertEqual(d.rayTracingExcludedPrefixes, ["city", "hill"])
        XCTAssertTrue(d.logRayTracingStats)
        XCTAssertTrue(d.giReference)
        XCTAssertEqual(d.giReferenceBounces, 3)
        XCTAssertTrue(d.giScreenTrace)
        XCTAssertFalse(d.giCachePrior)
        XCTAssertEqual(d.giDebug, .cache)
        XCTAssertEqual(d.giTraceFraction, .sixteenth)
        XCTAssertTrue(d.logGIStats)
        XCTAssertEqual(d.giStatsInterval, 8)
        XCTAssertEqual(d.reflectionDebug, .raw)
        XCTAssertTrue(d.reflectionHalfResolution)
        XCTAssertEqual(d.reflectionScale, 4)
        XCTAssertEqual(d.forwardReflectionBlock, 2)
        XCTAssertEqual(d.forwardReflectionDisabledFlags, 6)
        XCTAssertTrue(d.logShadowStats)
        XCTAssertEqual(d.shaderDirectory?.path, "/tmp/shaders")
        XCTAssertEqual(RenderDiagnostics.fromEnvironment(["NIGHTFALL_LIGHTING": "unshadowed"]).lighting, .unshadowed)
    }

    /// Library sources may not read the environment (outside
    /// `RenderDiagnostics.fromEnvironment`) or print.
    func testLibrarySourcesDoNotReadTheEnvironmentOrPrint() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let sources = root.appendingPathComponent("Sources/Nightfall")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 40)
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            for (i, line) in lines.enumerated() {
                let code = line.components(separatedBy: "//").first ?? ""
                let where_ = "\(file.lastPathComponent):\(i + 1)"
                if file.lastPathComponent != "RenderDiagnostics.swift" {
                    XCTAssertFalse(code.contains("ProcessInfo") || code.contains("getenv("), "reads the environment: \(where_)")
                }
                XCTAssertFalse(code.range(of: #"(^|[^A-Za-z_.])print\("#, options: .regularExpression) != nil, "prints: \(where_)")
            }
        }
    }

    /// A process environment does not change what the renderer does: only
    /// `Renderer.diagnostics` does.
    func testDiagnosticsReachThePassesAndTheLogHook() throws {
        setenv("NIGHTFALL_GI_FRACTION", "1", 1)
        defer { unsetenv("NIGHTFALL_GI_FRACTION") }
        let context = try RenderContext()
        var lines: [String] = []
        context.log = { lines.append($0) }
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 128, height: 64)
        var settings = RenderSettings.high
        settings.upscaling.mode = .native
        let renderer = try Renderer(context: context, settings: settings)
        try renderer.render(scene: scene, camera: camera, to: target)
        // Default quarter-rate GI: half-size trace textures, whatever the environment says.
        XCTAssertEqual(renderer.resources.texture("gi.raw").width, 64)
        XCTAssertTrue(lines.isEmpty)

        renderer.diagnostics.giTraceFraction = .full
        renderer.diagnostics.logRayTracingStats = true
        renderer.diagnostics.rayTracingExcludedPrefixes = ["nothing"]
        try renderer.render(scene: scene, camera: camera, to: target)
        renderer.waitUntilIdle()
        XCTAssertEqual(renderer.resources.texture("gi.raw").width, 128)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Ray tracing:") }, "changed exclusions re-upload the scene and log: \(lines)")
    }
}
