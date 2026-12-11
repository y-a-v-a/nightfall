import DemoKit
import Foundation
import Nightfall
import simd

/// The descent stage of the lunar module "Eagle" as left after lift-off
/// (reference sections 4, 7). Modelled in the lander build frame (see
/// `LanderLayout`) and placed with `Site.landerToWorld`.
///
/// Geometry is merged by material into one instance, `lander.stage` (≈ 14 draws, static,
/// shadows, ray traced): body, blankets, deck, engine, gear, ladder, porch, equipment. Settled
/// dust is not a separate layer: up-facing facets of the top deck's blankets are given the
/// regolith-coated material (`LanderKit.settleDust`).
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

        for l in legs {
            contentLog(String(format: "lander: %@ pad: ground %.3f m, pad bottom %.3f m (%.0f mm in), moved %+.0f mm along the strut",
                              l.leg.name, l.ground, l.worldPadBottom.y, l.penetration * 1000, l.shift * 1000))
        }
        let tris = kit.batch.triangleCount
        let black = ((kit.batch.parts[kit.m.black]?.indices.count ?? 0) + (kit.batch.parts[kit.m.dusty]?.indices.count ?? 0)) / 3
        contentLog("lander: \(tris) triangles, \(black) in black blanket and dusty film")
        return Result(legs: legs, triangles: tris)
    }
}
