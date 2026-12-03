import Foundation
import Nightfall
import simd

/// What the city generator returns.
struct CityResult {
    /// Rendered as sprites by DistantLightsPass.
    var distantLights: [DistantLight] = []
    /// Not rendered; only splatted into the city emission map (e.g. lit facades that are geometry).
    var emissionOnlyLights: [DistantLight] = []
    /// Animated parts (aircraft), or nil.
    var runtime: ContentRuntime?
}

/// Los Angeles from the foot of the hills to the horizon.
///
/// STUB: returns nothing.
enum CityBuilder {
    static func build(scene: Scene, config: StahlConfig, terrain: TerrainModel, rng: ContentRNG) -> CityResult {
        CityResult()
    }
}
