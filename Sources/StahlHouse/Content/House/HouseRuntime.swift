import DemoKit
import Foundation
import Nightfall
import simd

/// Per-frame animation of the house: only the fire. Its light flickers
/// (sum of incommensurate sines plus small noise, ±~20 %), and the flame mesh
/// breathes a little in height about the hearth. Nothing else moves.
final class HouseRuntime: ContentRuntime {
    let fireLight: Int
    let baseLuminance: Float
    let flameInstance: InstanceID?
    let flamePivot: SIMD3<Float>   // world

    init(fireLight: Int, baseLuminance: Float, flameInstance: InstanceID?, flamePivot: SIMD3<Float>) {
        self.fireLight = fireLight
        self.baseLuminance = baseLuminance
        self.flameInstance = flameInstance
        self.flamePivot = flamePivot
    }

    /// Flicker factor around 1 for time `t` (seconds). Deterministic.
    static func flicker(_ t: Double) -> Float {
        let a = sin(t * 7.3) * 0.08 + sin(t * 12.9 + 1.3) * 0.06 + sin(t * 3.1 + 0.4) * 0.05
        let n = Double(Noise.perlin(Float(t * 9.0), 0.5, seed: 77)) * 0.12
        return Float(1 + a + n)
    }

    func update(scene: Scene, time: Double) {
        let f = Self.flicker(time)
        if fireLight < scene.areaLights.count {
            scene.areaLights[fireLight].luminance = baseLuminance * f
        }
        if let id = flameInstance, id.index < scene.instances.count {
            let sy = 0.85 + 0.3 * (f - 0.8)
            let sway = Float(sin(time * 2.3)) * 0.04
            let m = simd_float4x4(translation: flamePivot)
                * simd_float4x4(rotationAbout: SIMD3(0, 0, 1), angle: sway)
                * simd_float4x4(scale: SIMD3(1, sy, 1))
                * simd_float4x4(translation: -flamePivot)
            scene.instances[id.index].transform = m * Site.houseToWorld
        }
    }
}
