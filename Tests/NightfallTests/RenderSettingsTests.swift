import XCTest
import Nightfall

/// The quality presets must be coherent: each step up from low to ultra never lowers
/// quality in any group, and the features that define the look stay on everywhere.
final class RenderSettingsTests: XCTestCase {
    private let presets = RenderSettings.Quality.allCases.map(RenderSettings.preset)

    func testPresetsNeverLowerQualityGoingUp() {
        func check<T: Comparable>(_ name: String, _ value: (RenderSettings) -> T) {
            for (lower, higher) in zip(presets, presets.dropFirst()) {
                XCTAssertLessThanOrEqual(value(lower), value(higher), "\(name): \(lower.quality) > \(higher.quality)")
            }
        }
        func on(_ b: Bool) -> Int { b ? 1 : 0 }
        check("shadows.cascadeCount") { $0.shadows.cascadeCount }
        check("shadows.cascadeResolution") { $0.shadows.cascadeResolution }
        check("shadows.localAtlasResolution") { $0.shadows.localAtlasResolution }
        check("shadows.localUpdatesPerFrame") { $0.shadows.localUpdatesPerFrame }
        check("shadows.pcss") { on($0.shadows.pcss) }
        check("gi.fullResolution") { on(!$0.gi.halfResolution) }
        check("gi.irradianceCache") { on($0.gi.irradianceCache) }
        check("gi.traceFraction") { 1.0 / Double($0.gi.traceFraction.rawValue) }
        check("reflections.rayTraced") { on($0.reflections.rayTraced) }
        check("reflections.fullResolution") { on(!$0.reflections.halfResolution) }
        check("reflections.maxRoughness") { $0.reflections.maxRoughness }
        check("volumetrics.froxels") { $0.volumetrics.froxelGrid.x * $0.volumetrics.froxelGrid.y * $0.volumetrics.froxelGrid.z }
        check("volumetrics.farSteps") { $0.volumetrics.farSteps }
        check("clouds.maxSteps") { $0.clouds.maxSteps }
        check("clouds.lightSteps") { $0.clouds.lightSteps }
        check("upscaling.renderScale") { $0.upscaling.renderScale }
        check("distantLights.maxLightsPerPixel") { $0.distantLights.maxLightsPerPixel }
        check("distantLights.panorama") { on($0.distantLights.panorama) }
        check("water.reflectionSteps") { $0.water.reflectionSteps }
        check("water.rayTracedReflections") { on($0.water.rayTracedReflections) }
        check("transparents.reflectionSteps") { $0.transparents.reflectionSteps }
        check("transparents.rayTracedReflections") { on($0.transparents.rayTracedReflections) }
        check("transparents.secondSurfaceReflection") { on($0.transparents.secondSurfaceReflection) }
        check("skin.samples") { $0.skin.samples }
    }

    /// Every preset draws every part of the night: these are the look, not quality extras.
    func testEveryPresetKeepsTheLook() {
        for s in presets {
            let name = "\(s.quality)"
            XCTAssertTrue(s.shadows.enabled, name)
            XCTAssertTrue(s.gi.enabled, name)
            XCTAssertTrue(s.reflections.enabled, name)
            XCTAssertTrue(s.volumetrics.enabled, name)
            // The far raymarch is the haze over the basin and the extinction the city lights get.
            XCTAssertTrue(s.volumetrics.farRaymarch, name)
            XCTAssertTrue(s.clouds.enabled, name)
            XCTAssertTrue(s.distantLights.enabled, name)
            XCTAssertTrue(s.water.enabled, name)
            XCTAssertTrue(s.transparents.enabled, name)
            XCTAssertTrue(s.skin.enabled, name)
            // Slow fallback, off in every preset now that ShadowPass renders real maps.
            XCTAssertFalse(s.volumetrics.rayTracedShadowFallback, name)
            // Outside the energy budget (the fog already scatters the city light).
            XCTAssertEqual(s.distantLights.haloStrength, 0, name)
        }
    }

    /// The low-sun shadow options are opt-in for the scene (the Moon turns them on): every preset,
    /// and the plain defaults, keep the square cascades and the lit early-out the night scenes were
    /// tuned with.
    func testLowSunShadowOptionsAreOffByDefault() {
        for s in presets + [RenderSettings()] {
            XCTAssertFalse(s.shadows.narrowFilterWithoutBlockers, "\(s.quality)")
            XCTAssertFalse(s.shadows.fitCascadeHeight, "\(s.quality)")
        }
    }
}
