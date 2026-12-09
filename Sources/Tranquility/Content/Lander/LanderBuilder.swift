import DemoKit
import Foundation
import Nightfall
import simd

/// The descent stage of the lunar module "Eagle" as left after lift-off.
/// Modelled in the lander frame (see `Site.landerToWorld`). SCAFFOLD: a box.
enum LanderBuilder {
    static func build(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) {
        let foil = scene.add(Material(name: "kapton stand-in", baseColor: SIMD3(0.8, 0.55, 0.2), metallic: 1, roughness: 0.35))
        let box = MeshBuilder.box(size: SIMD3(4.2, 1.65, 4.2))
        scene.addInstance(of: scene.add(box.mesh(name: "descent stage", material: foil)),
                          transform: Site.landerToWorld * simd_float4x4(translation: SIMD3(0, 2.4, 0)), name: "descent stage")
    }
}
