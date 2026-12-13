import Foundation
import simd

/// How fine the ground mesh must be at each point: the desired cell size g(x, z)
/// in metres. It is the smallest of
///   - cones round "focus" places (the site, the camera stations), growing by
///     `slope` metres per metre of distance (a roughly constant angle seen from there);
///   - 2.5 cm wherever the soil was trampled (from the disturbance map), so the
///     bootprints are real geometry with walls and raised edges;
///   - very fine discs where cameras look closely (the AS11-40-5878 print at 3 mm,
///     so its ribs are geometry).
/// g is a continuous function of position only: the mesh's footprint (features
/// smaller than ~2 g fade out) is the same on both sides of every tile boundary.
enum TerrainDetail {
    struct Focus: Sendable {
        var centre: SIMD2<Float>
        var radius: Float
        var cell: Float
        var slope: Float
        /// Beyond this distance the cells grow faster (`farSlope`).
        var knee: Float = .greatestFiniteMagnitude
        var farSlope: Float = 0

        @inline(__always)
        func cell(atDistance d: Float) -> Float {
            let e = max(0, d - radius)
            return cell + slope * min(e, knee) + farSlope * max(0, e - knee)
        }
    }

    /// Cell size of mesh level 0 (m); level L has cells of base · 2^L, 32 per tile side.
    static let baseCell: Float = 1.0 / 320.0
    static let quads = 32
    /// Root of the quadtree: level 18, a tile of 26.2 km centred on the lander.
    static let rootLevel = 18
    /// Debug builds (the test suite) mesh the ground 4× coarser: unoptimised Swift takes
    /// many minutes over the full mesh. Heights, layout and rocks are the same.
    #if DEBUG
    static let meshScale: Float = 4
    #else
    static let meshScale: Float = 1
    #endif
    /// Cell size the trampled soil gets.
    static let trampledCell: Float = 0.025

    static let foci: [Focus] = [
        // The site, out to the horizon and beyond (2.5 cm under the lander, ~9 m cells at 1 km).
        Focus(centre: .zero, radius: 6, cell: 0.025, slope: 0.009, knee: 60, farSlope: 0.014),
        // The near theta rim crosses the left of the 51-second view. Resolve
        // its narrow crest with four cells so its self-shadow is not a single tooth.
        Focus(centre: SIMD2(-14.5, -24.5), radius: 3.2, cell: 0.1, slope: 0.06),
        // The AS11-40-5878 print: 3 mm cells so the ribs are geometry.
        Focus(centre: Traverses.famousPrint, radius: 0.3, cell: 0.0033, slope: 0.06),
        // Camera foregrounds (TerrainCameras): 1.25 cm.
        Focus(centre: SIMD2(5.9, 7.9), radius: 1.8, cell: 0.0125, slope: 0.03),       // hero
        Focus(centre: SIMD2(12.2, 13.4), radius: 1.3, cell: 0.0125, slope: 0.03),     // the visitor's prints
        Focus(centre: SIMD2(5.4, 12.1), radius: 2.0, cell: 0.0125, slope: 0.03),      // our long shadow, down-sun (visitor-shadow, hero)
        Focus(centre: SIMD2(-5.8, -3.8), radius: 1.5, cell: 0.0125, slope: 0.03),     // eye level over the trampled core
        // The overshoes close-up, the pair lying in the sun at the edge of the stage's shadow: 1.25 cm
        // cells round them (the clod-scale material, and prints with walls; the dent and lip each shoe
        // pressed into the soil are a few cells across). (Finer, 5 mm cells under each shoe resolved
        // clods that broke the shoes' shadow edges up into black speckle under the 14° sun.)
        Focus(centre: SIMD2(-9.0, 3.2), radius: 0.85, cell: 0.0125, slope: 0.02),
        // The fly end of the fallen flag and the soil round it (flag.close): 1.25 cm cells and the
        // clod-scale material, so the ground the cloth lies on has its grains and the hems can sink
        // into it (at the site cone's 6 cm cells the soil under the close-up was mush).
        Focus(centre: SIMD2(-9.95, -6.95), radius: 1.0, cell: 0.0125, slope: 0.02),
        Focus(centre: SIMD2(51.8, 7.9), radius: 1.6, cell: 0.0125, slope: 0.03),      // Little West rim, looking back
        Focus(centre: SIMD2(56.1, 8.6), radius: 4, cell: 0.025, slope: 0.009),
        Focus(centre: SIMD2(30.5, 9.4), radius: 1.5, cell: 0.0125, slope: 0.03),      // grazing view along the run
        Focus(centre: SIMD2(30.5, 9.4), radius: 4, cell: 0.025, slope: 0.009),
        Focus(centre: SIMD2(5.3, 3.1), radius: 0.9, cell: 0.0063, slope: 0.04),       // rock close-up (gt7)
    ]

    @inline(__always)
    static func fociCell(_ p: SIMD2<Float>) -> Float {
        var g = Float.greatestFiniteMagnitude
        for f in foci { g = min(g, f.cell(atDistance: simd_distance(p, f.centre))) }
        return min(g, 400)
    }

    /// Lower bound of `fociCell` over a rectangle (exact for these cones).
    static func fociCell(lo: SIMD2<Float>, hi: SIMD2<Float>) -> Float {
        var g = Float.greatestFiniteMagnitude
        for f in foci {
            let q = simd_clamp(f.centre, lo, hi)
            g = min(g, f.cell(atDistance: simd_distance(q, f.centre)))
        }
        return min(g, 400)
    }

    /// The trampled-soil term from the disturbance mask (large where nobody walked).
    @inline(__always)
    static func trampledCell(_ p: SIMD2<Float>, layout: TerrainLayout) -> Float {
        let d = layout.disturbanceMap.sample(p)
        if d <= 0.01 { return .greatestFiniteMagnitude }
        return TMath.lerp(0.12, trampledCell, TMath.smoothstep(0.1, 0.3, d))
    }

    /// Desired mesh cell size at p.
    @inline(__always)
    static func cell(_ p: SIMD2<Float>, layout: TerrainLayout) -> Float {
        meshScale * min(fociCell(p), trampledCell(p, layout: layout), treadCell(p, layout: layout))
    }

    /// Small patches of genuinely fine terrain retain a few legible soles, rather
    /// than floating tread stamps on a coarse depression. Bound the total cost.
    static func treadFoci(prints: [Bootprint]) -> [Focus] {
        let field = PrintField(prints: prints)
        var chosen: [Focus] = []
        for pr in prints.filter({ !$0.pristine && $0.treadClarity > 0.45 }).sorted(by: { $0.random > $1.random }) {
            if chosen.contains(where: { simd_distance($0.centre, pr.centre) < 0.6 }) { continue }
            let own = pr.evaluate(pr.centre, footprint: 0.008)
            if own.cut > field.evaluate(pr.centre, footprint: 0.008).height + 0.001 { continue }
            chosen.append(Focus(centre: pr.centre, radius: 0.1, cell: 0.00625, slope: 0.4))
            if chosen.count == 8 { break }
        }
        return chosen
    }

    static func treadCell(_ p: SIMD2<Float>, layout: TerrainLayout) -> Float {
        var g = Float.greatestFiniteMagnitude
        for f in layout.treadFoci {
            let d = p - f.centre
            // Outside this box the ordinary ground is already finer.
            if abs(d.x) < 0.5 && abs(d.y) < 0.5 { g = min(g, f.cell(atDistance: simd_length(d))) }
        }
        return g
    }

    static func treadCell(lo: SIMD2<Float>, hi: SIMD2<Float>, layout: TerrainLayout) -> Float {
        var g = Float.greatestFiniteMagnitude
        for f in layout.treadFoci {
            let p = simd_clamp(f.centre, lo, hi)
            let d = p - f.centre
            if abs(d.x) < 0.5 && abs(d.y) < 0.5 { g = min(g, f.cell(atDistance: simd_length(d))) }
        }
        return g
    }

    /// Smallest rock worth placing at p: below this a pebble is a pixel or less from
    /// every camera, so the normal map carries it.
    static func rockMinimum(_ p: SIMD2<Float>) -> Float {
        max(0.022, 0.6 * fociCell(p))
    }
}
