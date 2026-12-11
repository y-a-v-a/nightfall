import DemoKit
import Foundation
import Nightfall
import simd

/// Insulation the ascent engine blew off the descent stage at lift-off (reference 7, 4.7):
/// crumpled scraps of aluminised Kapton (amber on the film side, silver on the metal side),
/// browned Kapton, aluminised Mylar and a few pieces of the nickel/Inconel base-heat-shield
/// foil, 5–50 cm, lying draped on the soil. Placement is `ItemLayout.foilScraps(seed:)`.
enum DebrisBuilder {
    static func build(into cluster: inout ItemCluster, _ m: ItemMaterials, seed: UInt64, terrain: LunarTerrain) {
        for (k, s) in ItemLayout.foilScraps(seed: seed).enumerated() {
            cluster.add("foil.\(k)", scrap(s, m, terrain: terrain))
        }
    }

    static func scrap(_ s: ItemLayout.Scrap, _ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var rng = ContentRNG(seed: s.seed)
        var b = MeshBatch()
        // Bigger pieces fold more and stand a little prouder; thin films hug the ground.
        let folds = 4 + Int(s.size / 0.05) + rng.int(3)
        let relief = min(0.015, s.size * rng.range(0.035, 0.06))
        let res = s.size > 0.25 ? 26 : s.size > 0.12 ? 18 : 12
        let top = IG.crumpledSheet(size: s.size, aspect: rng.range(0.45, 0.9), folds: folds, relief: relief, seed: rng.next(), res: res,
                                  faceted: false, edgeSink: min(0.004, s.size * 0.03))
        let under = IG.underside(top, thickness: 0.0005)
        let frame = IG.translation(terrain.point(x: s.centre.x, z: s.centre.y)) * IG.basis(heading: s.heading)
        // Each scrap's own tone: films vary in age and in how much dust settled on them.
        let tone = SIMD3<Float>(repeating: rng.range(0.82, 1.0)) * SIMD3(1, rng.range(0.94, 1.02), rng.range(0.9, 1.0))
        let (upper, lower): (MaterialID, MaterialID)
        switch s.kind {
        case .kapton:
            // Which side landed up is chance.
            (upper, lower) = rng.chance(0.55) ? (m.foilGold, m.foilSilver) : (m.foilSilver, m.foilGold)
        case .agedKapton: (upper, lower) = rng.chance(0.6) ? (m.foilAged, m.foilSilver) : (m.foilSilver, m.foilAged)
        case .mylar: (upper, lower) = (m.foilSilver, m.foilSilver)
        case .inconel: (upper, lower) = (m.foilInconel, m.foilInconel)
        }
        // Smooth normals over the creases: flat facets a centimetre across each sent the sun's
        // glint to the camera or not, and a few metres off that read as a cluster of white
        // pixels on the ground (glitter, not foil). The film's crumple is in the geometry; the
        // materials' roughness and their faint crinkle map soften the glint into a sheen.
        b.add(IG.tint(IG.drape(top, frame, lift: 0.0012, terrain, faceted: false), tone), upper)
        b.add(IG.tint(IG.drape(under, frame, lift: 0.0012, terrain, faceted: false), tone), lower)
        return b
    }
}
