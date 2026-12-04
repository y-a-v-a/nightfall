import Foundation
import Nightfall
import simd

/// World placement of the Stahl House site and helpers for the reference's
/// coordinate conventions (docs/reference/stahl-house-and-la.md).
///
/// World frame used by the whole `stahl` scene:
///   - +X = east, +Z = south, +Y = up, metres (right-handed, same axes as the reference).
///   - **World Y is height above sea level.** The house floor (reference Y = 0)
///     sits at Y = 240, so city ground is simply `elevation` and the sea is Y = 0.
///     Sky, fog and cloud altitudes can therefore be read directly from Y.
///   - The reference origin (north-west corner of the living wing's column
///     grid) is at world (0, 240, 0). The house is treated as aligned to true
///     north (the real 1° rotation is ignored, as the reference recommends).
enum Site {
    /// Finished floor of the house above sea level (m). Reference section 1: "Use 240 m".
    static let floorElevation: Float = 240

    /// World position of the reference origin.
    static let origin = SIMD3<Float>(0, floorElevation, 0)

    /// Reference (house) frame to world: a pure translation.
    static let houseToWorld = simd_float4x4(translation: origin)

    /// A point in the reference frame (X east, Y up from the floor, Z south) in world space.
    static func world(_ p: SIMD3<Float>) -> SIMD3<Float> { p + origin }
    static func world(_ x: Float, _ y: Float, _ z: Float) -> SIMD3<Float> { SIMD3(x, y, z) + origin }

    /// Horizontal unit direction for a compass bearing (degrees true, clockwise from north).
    static func direction(bearing degrees: Float) -> SIMD3<Float> {
        let b = degrees * .pi / 180
        return SIMD3(sin(b), 0, -cos(b))
    }

    /// World XZ of a point at `bearing` (degrees) and `distance` (m) from the house origin.
    static func xz(bearing degrees: Float, distance: Float) -> SIMD2<Float> {
        let b = degrees * .pi / 180
        return SIMD2(distance * sin(b), -distance * cos(b))
    }

    /// Compass bearing (degrees, 0..<360) of a world XZ point seen from the origin.
    static func bearing(of p: SIMD2<Float>) -> Float {
        var b = atan2(p.x, -p.y) * 180 / .pi
        if b < 0 { b += 360 }
        return b
    }
}

/// Photometric reference values used across the content, in one place so the
/// assumptions are visible. Intensities in candela, luminance in nits.
enum Photometry {
    /// Luminous intensity (cd) of an isotropic source of `lumens`.
    static func isotropicCandela(lumens: Float) -> Float { lumens / (4 * .pi) }

    /// Luminance (nits) of a diffuse sphere of `radius` emitting `lumens`
    /// (Lambertian sphere: Φ = 4π² r² L).
    static func sphereLuminance(lumens: Float, radius: Float) -> Float {
        lumens / (4 * .pi * .pi * radius * radius)
    }

    /// Luminance (nits) of a one-sided Lambertian rectangle/disk of `area` m² emitting `lumens` (Φ = π A L).
    static func panelLuminance(lumens: Float, area: Float) -> Float {
        lumens / (.pi * area)
    }

    // Colour temperatures (linear, max channel 1).
    static let incandescent2700 = ColorMath.blackbody(kelvin: 2700)
    static let warm2850 = ColorMath.blackbody(kelvin: 2850)
    static let warm3000 = ColorMath.blackbody(kelvin: 3000)
    static let led4000 = ColorMath.blackbody(kelvin: 4000)
    static let cool5000 = ColorMath.blackbody(kelvin: 5000)
    /// High-pressure sodium: ~2050 K with the characteristic orange; a little
    /// greener than a black body of the same CCT.
    static let sodium = SIMD3<Float>(1.0, 0.42, 0.08)
    /// Mercury vapour: blue-green-white.
    static let mercury = SIMD3<Float>(0.62, 0.86, 1.0)
}
