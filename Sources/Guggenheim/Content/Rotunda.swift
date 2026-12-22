import Foundation
import simd

/// The rotunda's measurements and the functions every generator shares.
///
/// World frame: origin at the centre of the rotunda floor, +Y up, X east,
/// Z south, metres. Angles are measured from +X towards -Z (counter-clockwise
/// seen from above), so the ramp climbs with the angle and a visitor going up
/// has the void on their left. `theta` is an angle in [0, 2π); `total` is the
/// angle counted from the foot of the ramp, 0 ... `turns` · 2π.
///
/// The numbers follow Wright's building loosely: six turns of a ramp round a
/// void about 17.5 m across, an outer wall that leans outwards so the ramp
/// gets deeper as it climbs, bays between radial web walls every 30°, and one
/// bay where the ramp swells into the void in front of the lift core.
enum Rotunda {
    static let turns = 6
    /// Rise of the ramp per turn.
    static let pitch: Float = 3.35
    static let slab: Float = 0.40
    static let parapetHeight: Float = 0.95
    static let parapetThickness: Float = 0.28
    static let voidRadius: Float = 8.8
    /// The outer wall's radius at the floor, and how much it gains per metre of height.
    static let wallRadiusAtGround: Float = 13.6
    static let wallLean: Float = 0.19
    /// Flat ceiling over the top turn.
    static let ceilingY: Float = Float(turns) * pitch + 3.2
    static let bays = 12
    static let bayAngle: Float = 2 * .pi / Float(bays)
    /// The lift core stands at this angle; the ramp swells into the void in front of it.
    static let coreAngle: Float = .pi
    /// The bay boundary the core stands on.
    static let coreBay = 6
    static let coreHalfWidth: Float = 2.75
    static let coreFaceRadius: Float = 10.9
    static let bulgeDepth: Float = 2.4
    static let bulgeHalfAngle: Float = 32 * .pi / 180
    /// Under the first turn the ground floor is solid up to this angle; from here to the
    /// foot of the ramp it is the entrance, open to the rotunda.
    static let entranceStart: Float = 300 * .pi / 180
    static let webThickness: Float = 0.4
    /// Share of the ramp's depth a web wall takes, from the outer wall inwards.
    static let webShare: Float = 0.52

    static let totalEnd: Float = Float(turns) * 2 * .pi

    static func radial(_ theta: Float) -> SIMD3<Float> { SIMD3(cos(theta), 0, -sin(theta)) }
    /// Unit vector along increasing angle (the way up the ramp).
    static func tangent(_ theta: Float) -> SIMD3<Float> { SIMD3(-sin(theta), 0, -cos(theta)) }
    static func point(r: Float, theta: Float, y: Float) -> SIMD3<Float> { SIMD3(r * cos(theta), y, -r * sin(theta)) }
    /// Angle of a plan point (x, z), in [0, 2π).
    static func angle(of p: SIMD2<Float>) -> Float {
        let a = atan2(-p.y, p.x)
        return a < 0 ? a + 2 * .pi : a
    }

    /// Height of the ramp's floor at `total` radians from its foot.
    static func rampY(_ total: Float) -> Float { pitch * total / (2 * .pi) }

    /// Radius of the void's edge (the outer face of the parapet) at an angle.
    static func voidEdge(_ theta: Float) -> Float {
        var d = (theta - coreAngle).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi }
        if d < -.pi { d += 2 * .pi }
        guard abs(d) < bulgeHalfAngle else { return voidRadius }
        let c = cos(0.5 * .pi * d / bulgeHalfAngle)
        return voidRadius - bulgeDepth * c * c
    }

    /// Radius of the outer wall's inner face at a height.
    static func wallRadius(_ y: Float) -> Float { wallRadiusAtGround + wallLean * y }
    /// Unit vector up the leaning wall, and its normal into the room, at an angle.
    static func wallUp(_ theta: Float) -> SIMD3<Float> { simd_normalize(radial(theta) * wallLean + SIMD3(0, 1, 0)) }
    static func wallNormal(_ theta: Float) -> SIMD3<Float> { simd_normalize(-radial(theta) + SIMD3(0, wallLean, 0)) }

    /// Ceiling height over the ramp floor at `total`: the underside of the next turn, or the flat ceiling.
    static func ceilingY(over total: Float) -> Float {
        total >= totalEnd - 2 * .pi ? ceilingY : rampY(total) + pitch - slab
    }

    /// Inner end of a web wall standing on the floor at height `y`.
    static func webInnerRadius(_ y: Float) -> Float {
        let outer = wallRadius(y)
        return outer - webShare * (outer - voidRadius - parapetThickness)
    }

    /// The angle a bay's work hangs at. The two bays beside the lift core are
    /// narrower, so their middles move away from it.
    static func bayCentre(_ bay: Int) -> Float {
        switch bay {
        case 5: return 160 * .pi / 180
        case 6: return 200 * .pi / 180
        default: return (Float(bay) + 0.5) * bayAngle
        }
    }
}
