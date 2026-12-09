import Foundation
import Nightfall
import simd

/// The shape of the ground: the one source of truth for heights. Every
/// generator that puts something on the surface asks this model, so objects
/// stay on the ground whatever the terrain mesh resolution is.
///
/// FIRST VERSION (scaffold): the local slope under the lander, the mapped
/// craters as simple bowls and the Moon's curvature. The terrain generator
/// refines it (crater population, rims, undulation, the scoured dish under the
/// engine); the two functions below are the stable interface.
struct LunarTerrain: Sendable {
    struct Crater: Sendable {
        var centre: SIMD2<Float>
        var diameter: Float
        var depth: Float
        /// Rim height above the surroundings (m).
        var rim: Float
    }

    static let shared = LunarTerrain()

    /// Mapped craters (reference 3.6).
    let craters: [Crater] = [
        Crater(centre: SIMD2(68, -2), diameter: 33, depth: 4, rim: 0.9),        // Little West
        Crater(centre: SIMD2(-19.3, 9.6), diameter: 13, depth: 1.0, rim: 0.3),  // Double Crater, west
        Crater(centre: SIMD2(-7.4, 12.9), diameter: 11.5, depth: 0.9, rim: 0.15), // Double Crater, east
        Crater(centre: SIMD2(-2.6, -16.8), diameter: 8, depth: 0.7, rim: 0.2),
        Crater(centre: SIMD2(22.2, 0.7), diameter: 6.5, depth: 0.7, rim: 0.2),
        Crater(centre: SIMD2(7.2, 10.3), diameter: 3, depth: 0.4, rim: 0.1),
        Crater(centre: SIMD2(3.6, -5.5), diameter: 4.4, depth: 0.3, rim: 0.05),
        Crater(centre: SIMD2(-14.5, -24.5), diameter: 5.3, depth: 0.7, rim: 0.18),
        Crater(centre: SIMD2(-21.2, -21.5), diameter: 3.5, depth: 0.45, rim: 0.12),
        Crater(centre: SIMD2(12.5, 31.9), diameter: 6.4, depth: 0.8, rim: 0.2),
        Crater(centre: SIMD2(527, 126), diameter: 175, depth: 30, rim: 6),      // West Crater
    ]

    /// Height (m) of the surface at world (x, z), including the curvature drop.
    func height(x: Float, z: Float) -> Float {
        let p = SIMD2(x, z)
        let d = simd_length(p)
        // The ground under the lander rises to the west at 4.4°; the slope is local.
        var y = -0.077 * x * (1 - smoothstep(10, 30, d))
        for c in craters {
            let r = simd_distance(p, c.centre) / (0.5 * c.diameter)
            if r < 1 {
                y += -c.depth * (1 - r * r) + c.rim * r * r
            } else if r < 2.5 {
                y += c.rim * pow(max(0, (2.5 - r) / 1.5), 3)
            }
        }
        return y - Site.curvatureDrop(distance: d)
    }

    /// Unit surface normal at (x, z).
    func normal(x: Float, z: Float) -> SIMD3<Float> {
        let e: Float = 0.05
        let dx = height(x: x + e, z: z) - height(x: x - e, z: z)
        let dz = height(x: x, z: z + e) - height(x: x, z: z - e)
        return simd_normalize(SIMD3(-dx, 2 * e, -dz))
    }

    /// The point on the surface at (x, z).
    func point(x: Float, z: Float) -> SIMD3<Float> { SIMD3(x, height(x: x, z: z), z) }

    private func smoothstep(_ a: Float, _ b: Float, _ v: Float) -> Float {
        let t = min(max((v - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }
}
