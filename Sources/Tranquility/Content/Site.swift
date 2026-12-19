import Foundation
import Nightfall
import simd

/// The frame of the Tranquility scene and the facts every generator shares
/// (docs/reference/apollo-11-tranquility-base.md, "Coordinate frame").
///
/// World: +X east, +Y up, +Z south, metres. The origin is the centre of the
/// descent stage projected on the ground (under the engine bell), y = 0 there.
/// Bearings are compass degrees, clockwise from north.
enum Site {
    /// Mean radius of the Moon (m). The horizon is 2.4 km away at eye height.
    static let moonRadius: Float = 1_737_400
    static let gravity: Float = 1.62

    /// Bearing the lunar module's +Z axis (hatch, porch, ladder) faces: 13.3° south of west.
    static let landerHeading: Float = 256.7
    /// Tilt of the lander's vertical axis (degrees) and the bearing its top leans towards.
    /// The gear barely stroked, so this is the slope of the ground under the pads.
    static let landerTilt: Float = 4.43
    static let landerTiltBearing: Float = 83

    /// Horizontal unit vector along compass `bearing` (degrees).
    static func direction(bearing: Float) -> SIMD3<Float> {
        let b = bearing * .pi / 180
        return SIMD3(sin(b), 0, -cos(b))
    }

    /// Ground position (x, z) at `distance` metres along `bearing` from the origin.
    static func position(bearing: Float, distance: Float) -> SIMD2<Float> {
        let d = direction(bearing: bearing)
        return SIMD2(d.x, d.z) * distance
    }

    /// Unit vector towards a point in the sky at compass `azimuth` and `elevation` (degrees).
    static func sky(azimuth: Float, elevation: Float) -> SIMD3<Float> {
        let a = azimuth * .pi / 180, h = elevation * .pi / 180
        return SIMD3(cos(h) * sin(a), sin(h), -cos(h) * cos(a))
    }

    /// How far the Moon's surface has dropped below the tangent plane at the
    /// origin, `distance` metres away: d² / 2R (0.29 m at 1 km, 1.8 m at 2.5 km).
    static func curvatureDrop(distance: Float) -> Float {
        distance * distance / (2 * moonRadius)
    }

    /// The lander's build frame → world. Lander parts are modelled in a local
    /// frame: +X towards the ladder (the LM's +Z, "forward"), +Y up (the LM's
    /// +X), +Z towards the LM pilot's side (the LM's +Y, the "north" footpad);
    /// origin on the ground under the engine. This matrix applies the landed
    /// heading and tilt.
    static let landerToWorld: simd_float4x4 = {
        let forward = direction(bearing: landerHeading)
        let side = direction(bearing: landerHeading + 90)
        let yaw = simd_float4x4(columns: (SIMD4(forward, 0), SIMD4(0, 1, 0, 0), SIMD4(side, 0), SIMD4(0, 0, 0, 1)))
        // Tilt: rotate about the horizontal axis at right angles to the lean direction.
        let lean = direction(bearing: landerTiltBearing)
        let axis = simd_normalize(simd_cross(SIMD3(0, 1, 0), lean))
        let tilt = simd_float4x4(simd_quatf(angle: landerTilt * .pi / 180, axis: axis))
        return tilt * yaw
    }()

    /// A lander-frame point in world space.
    static func world(lander p: SIMD3<Float>) -> SIMD3<Float> {
        let w = landerToWorld * SIMD4(p, 1)
        return SIMD3(w.x, w.y, w.z)
    }
}
