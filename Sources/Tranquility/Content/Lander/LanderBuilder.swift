import DemoKit
import Foundation
import Nightfall
import simd

/// The descent stage of the lunar module "Eagle" as left after lift-off
/// (reference sections 4, 7). Modelled in the lander build frame (see
/// `LanderLayout`) and placed with `Site.landerToWorld`.
///
/// Geometry is merged by material into two instances (≈ 12 draws):
///   lander.stage   body, blankets, deck, engine, gear, ladder, porch, equipment  (static, shadows, ray traced)
///   lander.dust    alpha-tested dust film on the pads, deck and MESA            (static, ray traced, no shadow)
enum LanderBuilder {
    /// What the last build did with the pads (for logs and tests).
    struct Result {
        var legs: [LanderLayout.LegFit]
        var triangles: Int
    }

    static func build(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) {
        _ = make(scene: scene, config: config, terrain: terrain, rng: rng)
    }

    /// Builds the stage into `scene` and reports the fitted legs and the triangle count.
    static func make(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) -> Result {
        _ = config
        let toWorld = Site.landerToWorld
        let legs = LanderLayout.fitLegs(heightAt: { terrain.height(x: $0, z: $1) }, normalAt: { terrain.normal(x: $0, z: $1) },
                                        toWorld: toWorld)
        let ground = LanderGround(toWorld: toWorld, heightAt: { terrain.height(x: $0, z: $1) })
        var kit = LanderKit(materials: LanderMaterials(scene: scene), rng: rng, ground: ground)

        LanderBody.build(&kit)
        LanderGear.build(&kit, fits: legs)
        LanderEquipment.seqTapes(&kit, fits: legs)
        LanderEquipment.flagDecal(&kit)

        kit.batch.addInstance(to: scene, name: "lander.stage", transform: toWorld, flags: .default)
        kit.dust.addInstance(to: scene, name: "lander.dust", transform: toWorld, flags: [.rayTraced, .isStatic, .visible])

        for l in legs {
            contentLog(String(format: "lander: %@ pad: ground %.3f m, pad bottom %.3f m (%.0f mm in), moved %+.0f mm along the strut",
                              l.leg.name, l.ground, l.worldPadBottom.y, l.penetration * 1000, l.shift * 1000))
        }
        let tris = kit.batch.triangleCount + kit.dust.triangleCount
        return Result(legs: legs, triangles: tris)
    }
}
