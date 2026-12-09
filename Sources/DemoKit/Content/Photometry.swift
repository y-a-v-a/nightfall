import Nightfall
import simd

/// Photometric reference values used across the content, in one place so the
/// assumptions are visible. Intensities in candela, luminance in nits.
package enum Photometry {
    /// Luminous intensity (cd) of an isotropic source of `lumens`.
    package static func isotropicCandela(lumens: Float) -> Float { lumens / (4 * .pi) }

    /// Luminance (nits) of a diffuse sphere of `radius` emitting `lumens`
    /// (Lambertian sphere: Φ = 4π² r² L).
    package static func sphereLuminance(lumens: Float, radius: Float) -> Float {
        lumens / (4 * .pi * .pi * radius * radius)
    }

    /// Luminance (nits) of a one-sided Lambertian rectangle/disk of `area` m² emitting `lumens` (Φ = π A L).
    package static func panelLuminance(lumens: Float, area: Float) -> Float {
        lumens / (.pi * area)
    }

    // Colour temperatures (linear, max channel 1).
    package static let incandescent2700 = ColorMath.blackbody(kelvin: 2700)
    package static let warm2850 = ColorMath.blackbody(kelvin: 2850)
    package static let warm3000 = ColorMath.blackbody(kelvin: 3000)
    package static let led4000 = ColorMath.blackbody(kelvin: 4000)
    package static let cool5000 = ColorMath.blackbody(kelvin: 5000)
    /// High-pressure sodium: ~2050 K with the characteristic orange; a little
    /// greener than a black body of the same CCT.
    package static let sodium = SIMD3<Float>(1.0, 0.42, 0.08)
    /// Mercury vapour: blue-green-white.
    package static let mercury = SIMD3<Float>(0.62, 0.86, 1.0)
}
