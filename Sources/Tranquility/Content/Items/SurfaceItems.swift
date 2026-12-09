import DemoKit
import Foundation
import Nightfall
import simd

/// Everything else left on the surface: the flag, the TV camera and its cable,
/// the EASEP experiments, the jettisoned equipment, tools and foil debris
/// (docs/reference/apollo-11-tranquility-base.md, sections 5 and 7).
///
/// Objects are built in world space resting on `LunarTerrain` (heights are always
/// queried, never assumed) and merged into a few cluster meshes, one draw per
/// material each. Positions come from `ItemLayout`. Static props: `.default`
/// instance flags (shadows, ray tracing, static), like the Stahl House props.
enum SurfaceItems {
    /// Builds the clusters without touching a scene (tests inspect every object).
    static func assemble(scene materialsScene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) -> [ItemCluster] {
        let m = ItemMaterials(scene: materialsScene)
        var easep = ItemCluster(name: "items.easep")
        EASEPBuilder.build(into: &easep, m, terrain: terrain, rng: rng.fork("easep"))
        var flag = ItemCluster(name: "items.flag")
        FlagBuilder.build(into: &flag, m, terrain: terrain, rng: rng.fork("flag"))
        var tv = ItemCluster(name: "items.tv")
        TVBuilder.build(into: &tv, m, terrain: terrain, rng: rng.fork("tv"))
        var pile = ItemCluster(name: "items.jettison")
        JettisonBuilder.build(into: &pile, m, terrain: terrain, rng: rng.fork("jettison"))
        var debris = ItemCluster(name: "items.debris")
        DebrisBuilder.build(into: &debris, m, seed: config.seed, terrain: terrain)
        // Dust on everything that faces up and where it sits in the soil (the flag's cloth
        // carries its own in its texture).
        return [weathered(easep, 0, m, terrain), weathered(flag, 0, m, terrain), weathered(tv, 0, m, terrain),
                weathered(pile, 1, m, terrain), weathered(debris, 0, m, terrain)]
    }

    /// The cluster with `ItemWeather` applied to every piece (`amount` 0 still applies the
    /// materials' clean tones).
    static func weathered(_ c: ItemCluster, _ amount: Float, _ m: ItemMaterials, _ terrain: LunarTerrain) -> ItemCluster {
        var out = c
        for i in out.pieces.indices {
            let seed = UInt32(truncatingIfNeeded: out.pieces[i].name.utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 })
            out.pieces[i].batch = ItemWeather.apply(out.pieces[i].batch, m, terrain: terrain, amount: amount * out.pieces[i].weather, seed: seed)
        }
        return out
    }

    static func build(scene: Scene, config: TranquilityConfig, terrain: LunarTerrain, rng: ContentRNG) {
        let clusters = assemble(scene: scene, config: config, terrain: terrain, rng: rng)
        var tris = 0, draws = 0
        for c in clusters {
            let b = c.merged
            tris += b.triangleCount
            draws += b.parts.count
            contentLog(String(format: "items:   %@ %d objects, %.1f k triangles, %d draws", c.name, c.pieces.count, Double(b.triangleCount) / 1000, b.parts.count))
            b.addInstance(to: scene, name: c.name, flags: .default)
        }
        contentLog(String(format: "items: %d clusters, %d objects, %.0f k triangles, %d draws",
                          clusters.count, clusters.reduce(0) { $0 + $1.pieces.count }, Double(tris) / 1000, draws))
    }
}
