import Foundation
import Nightfall
import simd

/// Top-down map of the city's upward emission (nits) for the sky-glow, fog and
/// cloud under-lighting passes (`Environment.cityEmissionMap`).
///
/// STUB: sets nothing.
enum CityEmissionMap {
    static func apply(to scene: Scene, lights: [DistantLight], extra: [DistantLight], config: StahlConfig) {}
}
