import DemoKit
import Foundation
import Nightfall
import simd

/// Insulation the ascent engine blew off the descent stage at lift-off (reference 7, 4.7):
/// crumpled scraps of aluminised Kapton (amber on the film side, silver on the metal side),
/// browned Kapton, aluminised Mylar and a few pieces of the nickel/Inconel base-heat-shield
/// foil, 5–32 cm, crumpled and lying draped on the soil. Placement is `ItemLayout.foilScraps(seed:)`.
enum DebrisBuilder {
    static func build(into cluster: inout ItemCluster, _ m: ItemMaterials, seed: UInt64, terrain: LunarTerrain) {
        for (k, s) in ItemLayout.foilScraps(seed: seed).enumerated() {
            cluster.add("foil.\(k)", scrap(s, m, terrain: terrain))
        }
    }

    static func scrap(_ s: ItemLayout.Scrap, _ m: ItemMaterials, terrain: LunarTerrain) -> MeshBatch {
        var rng = ContentRNG(seed: s.seed)
        var b = MeshBatch()
        // Bigger pieces fold more. The relief is a fair share of the piece (crumpled film pressed
        // half flat, sharp folds, the torn edges curling up): nearly flat sheets were one mirror
        // that sent the whole sun to an up-sun camera, a white rectangle on the soil.
        let folds = 4 + Int(s.size / 0.05) + rng.int(3)
        let relief = min(0.035, s.size * rng.range(0.13, 0.19))
        let res = s.size > 0.25 ? 30 : s.size > 0.12 ? 22 : 14
        let top = IG.crumpledSheet(size: s.size, aspect: rng.range(0.45, 0.9), folds: folds, relief: relief, seed: rng.next(), res: res,
                                  faceted: false, edgeSink: min(0.004, s.size * 0.03), tear: 1.7, creaseWidth: 0.6)
        let under = IG.underside(top, thickness: 0.001)
        let frame = IG.translation(terrain.point(x: s.centre.x, z: s.centre.y)) * IG.basis(heading: s.heading)
        // Each scrap's own tone: films vary in age and in how much dust settled on them. Dusted down to
        // about the soil's own albedo: a crumpled scrap's facets turned to the low sun take several times
        // the light the flat ground does, and at 0.7–0.9 they came out as white flecks on the soil in the
        // up-sun and ladder views.
        var tone = SIMD3<Float>(repeating: rng.range(0.32, 0.48)) * SIMD3(1, rng.range(0.94, 1.02), rng.range(0.9, 1.0))
        // The far ones, thrown out past the walk, lie in the open under more dust and are a pixel or
        // two across from anywhere we look: at full tone their sunlit sheen came out as lone white
        // pixels on the grey soil in the walk's up-sun views, sparks rather than litter.
        let far = ItemWeather.smooth(15, 40, simd_length(s.centre))
        tone *= 1 - 0.4 * far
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
