import XCTest
import Metal
import simd
@testable import Nightfall

final class CoreReviewFixTests: XCTestCase {
    func testPresetsAreSanitizedFixedPoints() {
        for quality in RenderSettings.Quality.allCases {
            let settings = RenderSettings.preset(quality)
            XCTAssertEqual(settings.sanitized(), settings, "\(quality)")
        }
    }

    func testSanitizationClampsHostileValues() {
        var settings = RenderSettings()
        settings.shadows.localAtlasResolution = 3000
        XCTAssertEqual(settings.sanitized().shadows.localAtlasResolution, 2048)
        settings.shadows.localAtlasResolution = 0
        settings.shadows.cascadeCount = 0
        settings.clouds.maxSteps = 8
        settings.volumetrics.froxelRange = 0
        settings.upscaling.renderScale = .nan
        settings.dynamicResolution.minScale = 0.9
        settings.dynamicResolution.maxScale = 0.3
        let safe = settings.sanitized()
        XCTAssertEqual(safe.shadows.localAtlasResolution, 512)
        XCTAssertEqual(safe.shadows.cascadeCount, 1)
        XCTAssertEqual(safe.clouds.maxSteps, 12)
        XCTAssertEqual(safe.volumetrics.froxelRange, 1)
        XCTAssertEqual(safe.upscaling.renderScale, RenderSettings().upscaling.renderScale)
        XCTAssertLessThanOrEqual(safe.dynamicResolution.minScale, safe.dynamicResolution.maxScale)
        settings.shadows.cascadeCount = 9
        XCTAssertEqual(settings.sanitized().shadows.cascadeCount, 4)
        XCTAssertEqual(settings.shadows.localAtlasResolution, 0, "sanitizing leaves the input alone")
        XCTAssertEqual(safe.sanitized(), safe)
    }

    func testOtherSanitizationBounds() {
        var settings = RenderSettings()
        settings.shadows.cascadeResolution = Int.max
        settings.shadows.localUpdatesPerFrame = Int.min
        settings.shadows.maxDistance = -1
        settings.shadows.contactShadowLength = -1
        settings.gi.raysPerPixel = 99
        settings.gi.maxHistory = 0
        settings.reflections.maxRoughness = 2
        settings.reflections.mirrorRayLength = -1
        settings.volumetrics.froxelGrid = SIMD3(Int.min, Int.max, Int.max)
        settings.volumetrics.temporalBlend = 1
        settings.volumetrics.farSteps = 0
        settings.clouds.lightSteps = 99
        settings.clouds.temporalBlend = -1
        settings.upscaling.jitterSequenceLength = 0
        settings.upscaling.sharpness = 2
        settings.upscaling.taaMinBlend = 0
        settings.skin.samples = 1000
        settings.dynamicResolution.step = 0
        settings.dynamicResolution.targetFrameMilliseconds = -1
        settings.post.edrHeadroom = 0
        settings.post.minEV100 = 10
        settings.post.maxEV100 = -10
        settings.post.meteringLowPercentile = 2
        settings.post.meteringHighPercentile = -1
        settings.post.apertureBlades = -1
        settings.post.maxBokehRadius = 1
        settings.distantLights.maxMirrorPlanes = -1
        settings.distantLights.minFootprintPixels = 0
        settings.distantLights.maxPointSizePixels = 0
        settings.distantLights.maxLightsPerPixel = 0
        let safe = settings.sanitized()
        XCTAssertEqual(safe.shadows.cascadeResolution, 8192)
        XCTAssertEqual(safe.shadows.localUpdatesPerFrame, 1)
        XCTAssertGreaterThan(safe.shadows.maxDistance, 0)
        XCTAssertEqual(safe.shadows.contactShadowLength, 0)
        XCTAssertEqual(safe.gi.raysPerPixel, 16)
        XCTAssertEqual(safe.gi.maxHistory, 1)
        XCTAssertEqual(safe.reflections.maxRoughness, 1)
        XCTAssertEqual(safe.reflections.mirrorRayLength, 1)
        XCTAssertEqual(safe.volumetrics.froxelGrid, SIMD3(8, 512, 256))
        XCTAssertEqual(safe.volumetrics.temporalBlend, 0.98)
        XCTAssertEqual(safe.volumetrics.farSteps, 1)
        XCTAssertEqual(safe.clouds.lightSteps, 32)
        XCTAssertEqual(safe.clouds.temporalBlend, 0)
        XCTAssertEqual(safe.upscaling.jitterSequenceLength, 1)
        XCTAssertEqual(safe.upscaling.sharpness, 1)
        XCTAssertEqual(safe.upscaling.taaMinBlend, 0.01)
        XCTAssertEqual(safe.skin.samples, 63)
        XCTAssertEqual(safe.dynamicResolution.step, 0.005)
        XCTAssertEqual(safe.dynamicResolution.targetFrameMilliseconds, 1)
        XCTAssertEqual(safe.post.edrHeadroom, 1)
        XCTAssertLessThanOrEqual(safe.post.minEV100, safe.post.maxEV100)
        XCTAssertGreaterThanOrEqual(safe.post.meteringLowPercentile, 0)
        XCTAssertLessThan(safe.post.meteringLowPercentile, safe.post.meteringHighPercentile)
        XCTAssertLessThanOrEqual(safe.post.meteringHighPercentile, 1)
        XCTAssertEqual(safe.post.apertureBlades, 0)
        XCTAssertEqual(safe.post.maxBokehRadius, 0.25)
        XCTAssertEqual(safe.distantLights.maxMirrorPlanes, 0)
        XCTAssertEqual(safe.distantLights.minFootprintPixels, 0.5)
        XCTAssertEqual(safe.distantLights.maxPointSizePixels, 1)
        XCTAssertGreaterThan(safe.distantLights.maxLightsPerPixel, 0)
    }

    func testNonFiniteFloatsUseFieldDefaults() {
        let fields: [WritableKeyPath<RenderSettings, Float>] = [
            \.shadows.maxDistance, \.reflections.maxRoughness, \.volumetrics.froxelRange,
            \.clouds.temporalBlend, \.upscaling.renderScale, \.dynamicResolution.step,
            \.post.exposureCompensation, \.post.grain, \.distantLights.twinkle,
            \.water.shorelineSoftness, \.skin.defaultScatterWidth
        ]
        let defaults = RenderSettings()
        for invalid: Float in [.nan, .infinity, -.infinity] {
            var settings = defaults
            for field in fields { settings[keyPath: field] = invalid }
            XCTAssertEqual(settings.sanitized(), defaults)
        }
    }

    func testHostileSettingsRenderThreeFrames() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let context = try RenderContext()
        var settings = RenderSettings.low
        settings.shadows.localAtlasResolution = 0
        settings.shadows.cascadeCount = 9
        settings.clouds.maxSteps = 8
        settings.volumetrics.froxelRange = 0
        settings.skin.samples = 1000
        let renderer = try Renderer(context: context, settings: settings)
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        defer { renderer.waitUntilIdle() }
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        XCTAssertEqual(renderer.settings, settings)
        XCTAssertEqual(renderer.resources.settings, settings.sanitized())
    }

    func testJitterLengthFollowsRenderScale() {
        XCTAssertEqual(Renderer.jitterLength(base: 8, renderScale: 1), 8)
        XCTAssertEqual(Renderer.jitterLength(base: 8, renderScale: 0.5), 32)
        XCTAssertEqual(Renderer.jitterLength(base: 8, renderScale: 0.25), 64)
        XCTAssertEqual(Renderer.jitterLength(base: 1024, renderScale: 1), 1024)
        for base in [Int.min, -1, 0, 1, 8, Int.max] {
            for scale: Float in [-1, 0, .leastNonzeroMagnitude, 0.25, 0.5, 1, .nan, .infinity] {
                XCTAssertGreaterThanOrEqual(Renderer.jitterLength(base: base, renderScale: scale), 1)
            }
        }
    }

    func testReadbackRejectsFloatTarget() throws {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
        let context = try RenderContext()
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36, format: .rgba16Float)
        XCTAssertThrowsError(try ImageExport.read(target, context: context)) { error in
            guard case NightfallError.unsupported = error else {
                return XCTFail("Expected unsupported, got \(error)")
            }
        }
    }
}
