import DemoKit
import Foundation
import Nightfall
import simd

/// The sky of an airless world: the sun, the Earth, the stars.
/// SCAFFOLD: the sun and a black sky.
enum SkyBuilder {
    static func apply(to scene: Scene, config: TranquilityConfig) {
        var env = Environment()
        env.sunDirection = config.sunDirection
        env.sunIlluminance = config.time == .day ? 124_000 : 0
        env.moon.illuminance = 0
        env.atmosphere.planetRadius = Site.moonRadius
        env.atmosphere.rayleighScale = 0
        env.atmosphere.mieScale = 0
        env.atmosphere.ozoneScale = 0
        env.atmosphere.skyGlow = .zero
        env.clouds.coverage = 0
        env.fog.density = 0
        env.ambient = .zero
        scene.environment = env
    }
}
