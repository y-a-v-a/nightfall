import Foundation
import simd

/// Dimensions of the descent stage (reference section 4) in the lander build
/// frame: +X towards the ladder (the LM's +Z, "forward"), +Y up (the LM's +X),
/// +Z towards the LM pilot's side (the LM's +Y, the "north" footpad); origin on
/// the ground under the engine. `Site.landerToWorld` applies heading and tilt.
///
/// Quads in this frame (reference 4.1, counter-clockwise from above in the LM frame):
///   I   = LM +Z/−Y = build (+X, −Z)   "UNITED STATES", stowed S-band antenna
///   II  = LM −Y/−Z = build (−X, −Z)   scientific equipment (SEQ) bay
///   III = LM −Z/+Y = build (−X, +Z)   no crew equipment
///   IV  = LM +Y/+Z = build (+X, +Z)   MESA
enum LanderLayout {
    // MARK: Body

    /// Distance of the four axial faces (beam ends, 81 in) from the centre.
    static let beamEnd: Float = 81 * 0.0254
    /// Half width of an axial face (the five equal 54 in compartments → 27 in).
    static let halfAxialFace: Float = 27 * 0.0254
    /// Lower and upper deck heights above the ground (decks 65 in apart).
    static let lowerDeck: Float = 1.55
    static let upperDeck: Float = 3.20
    /// The octagon's corners (x, z), starting at the +X face's −Z corner and going round
    /// towards +Z. Face k runs from corner k to corner k + 1.
    static let octagon: [SIMD2<Float>] = {
        let a = halfAxialFace, b = beamEnd
        return [SIMD2(b, -a), SIMD2(b, a), SIMD2(a, b), SIMD2(-a, b),
                SIMD2(-b, a), SIMD2(-b, -a), SIMD2(-a, -b), SIMD2(a, -b)]
    }()

    /// Outward normal of face k. Even k: axial faces (+X, +Z, −X, −Z); odd k: the quads (IV, III, II, I).
    static func faceNormal(_ k: Int) -> SIMD3<Float> {
        let a = octagon[k], b = octagon[(k + 1) % 8]
        let m = (a + b) * 0.5
        let n = simd_normalize(m)
        return SIMD3(n.x, 0, n.y)
    }

    enum Face: Int, CaseIterable {
        case forward = 0      // +X  (LM +Z, ladder, WSW)
        case quadIV = 1       // +X/+Z (MESA, NW)
        case north = 2        // +Z  (LM +Y, NNW)
        case quadIII = 3      // −X/+Z (NE)
        case aft = 4          // −X  (LM −Z, ENE)
        case quadII = 5       // −X/−Z (SEQ bay, SE)
        case south = 6        // −Z  (LM −Y, SSE)
        case quadI = 7        // +X/−Z (UNITED STATES, SW)
    }

    /// Distance of the diagonal (quad) faces from the centre (1.94 m).
    static var quadFaceDistance: Float { simd_length((octagon[1] + octagon[2]) * 0.5) }
    /// Width of a quad face (1.94 m).
    static var quadFaceWidth: Float { simd_distance(octagon[1], octagon[2]) }
    /// Width across the corners (≈ 4.34 m).
    static var acrossCorners: Float { 2 * simd_length(octagon[0]) }

    // MARK: Landing gear

    enum Leg: Int, CaseIterable {
        case forward = 0   // +X, the ladder leg (LM +Z, "west")
        case north = 1     // +Z (LM +Y)
        case aft = 2       // −X (LM −Z, "east")
        case south = 3     // −Z (LM −Y)

        /// Outward horizontal direction of the leg.
        var radial: SIMD3<Float> {
            switch self {
            case .forward: return SIMD3(1, 0, 0)
            case .north: return SIMD3(0, 0, 1)
            case .aft: return SIMD3(-1, 0, 0)
            case .south: return SIMD3(0, 0, -1)
            }
        }

        /// Horizontal direction 90° counter-clockwise from `radial` seen from above.
        var tangent: SIMD3<Float> { simd_cross(SIMD3(0, 1, 0), radial) }

        /// The lunar-surface sensing probe: on every pad but the ladder pad.
        var hasProbe: Bool { self != .forward }

        var name: String {
            switch self {
            case .forward: return "+Z"
            case .north: return "+Y"
            case .aft: return "-Z"
            case .south: return "-Y"
            }
        }
    }

    /// Footpad centres lie on a circle of this radius (31 ft across the pads' outer edges).
    static let padCircle: Float = 4.25
    static let padDiameter: Float = 37 * 0.0254
    /// Height of the top of the dish's rolled rim above its bottom.
    static let padRimHeight: Float = 0.113
    /// Ball joint above the pad bottom.
    static let ballJointHeight: Float = 0.25
    /// Penetration of the pad bottom into the soil (25–75 mm in the reference): the soil line runs
    /// round the curve of the dish's bowl. (At 4 cm, under a pad with a steep side, it stood on
    /// the ground.)
    static let padPenetration: Float = 0.06

    /// Top of the primary strut (the outrigger's outboard end): radius and height.
    static let strutTopRadius: Float = 2.40
    static let strutTopHeight: Float = 2.90
    /// Primary strut diameters with their blanket: outer cylinder and lower (piston) section.
    static let upperStrutDiameter: Float = 0.145
    static let lowerStrutDiameter: Float = 0.11
    /// Length of the outer cylinder from the strut top; the secondary struts meet the primary
    /// strut at its lower end (≈ 1.2 m above the ground).
    static let outerCylinderLength: Float = 2.05
    /// Inboard ends of the secondary struts (the deployment truss), relative to the leg:
    /// radial distance, height, ± tangential offset.
    static let secondaryInboard = SIMD3<Float>(1.95, 1.42, 0.95)

    static func strutTop(_ leg: Leg) -> SIMD3<Float> {
        leg.radial * strutTopRadius + SIMD3(0, strutTopHeight, 0)
    }

    /// The nominal pad bottom centre: `padPenetration` below the build frame's ground plane, so a
    /// stage standing on ground that matches its tilt needs no strut adjustment.
    static func nominalPadBottom(_ leg: Leg) -> SIMD3<Float> { leg.radial * padCircle - SIMD3(0, padPenetration, 0) }

    // MARK: Ladder, porch, plaque

    static let rungCount = 9
    /// Rung spacing along the rails (9 in).
    static let rungSpacing: Float = 9 * 0.0254
    /// Rail centres 20 in apart.
    static let railSpacing: Float = 20 * 0.0254
    /// Height of the first rung above the ground ("about 3 ft or maybe 3½ ft" above the pad).
    static let firstRungHeight: Float = 1.0
    /// The ladder stands this far out from the strut axis (perpendicular to the strut).
    static let ladderStandoff: Float = 0.15

    /// Porch: 32 in wide × 45 in deep, top surface height, inner edge on the forward face.
    static let porchWidth: Float = 32 * 0.0254
    static let porchDepth: Float = 45 * 0.0254
    static let porchHeight: Float = 3.10

    /// Plaque: 9 × 7⅝ in, 1/16 in thick (portrait: 229 mm tall, 194 mm wide).
    static let plaqueHeight: Float = 9 * 0.0254
    static let plaqueWidth: Float = 7.625 * 0.0254

    // MARK: Engine

    static let nozzleExitDiameter: Float = 59 * 0.0254
    /// Exit plane height above the ground (18–20 in clearance).
    static let nozzleExitHeight: Float = 0.48

    // MARK: Fitted landing gear

    /// One leg after fitting its pad to the terrain.
    struct LegFit {
        var leg: Leg
        /// Pad bottom centre and the pad's up axis (the local ground normal), build frame.
        var padBottom: SIMD3<Float>
        var padUp: SIMD3<Float>
        /// Ball joint (lower end of the primary strut) and the fixed strut top, build frame.
        var ballJoint: SIMD3<Float>
        var strutTop: SIMD3<Float>
        /// How far the pad moved along the strut from its nominal place (+ = extended, − = stroked), m.
        var shift: Float
        /// World-space pad bottom and the ground height there.
        var worldPadBottom: SIMD3<Float>
        var ground: Float

        /// Unit vector along the strut from the ball joint up to the top.
        var strutAxis: SIMD3<Float> { simd_normalize(strutTop - ballJoint) }
        var strutLength: Float { simd_distance(strutTop, ballJoint) }
        /// Lower end of the outer cylinder (collar where the secondary struts attach).
        var collar: SIMD3<Float> { strutTop - strutAxis * LanderLayout.outerCylinderLength }
        /// A point at `height` above the ground (build y) on the strut axis.
        func strutPoint(atHeight y: Float) -> SIMD3<Float> {
            let a = strutAxis
            return ballJoint + a * ((y - ballJoint.y) / a.y)
        }
        /// Penetration of the pad bottom below the ground (m, positive = below).
        var penetration: Float { ground - worldPadBottom.y }
    }

    /// Places each pad on the terrain: the pad bottom sits `penetration` below the ground at its
    /// world position, the pad tilts to the local ground normal (it rides on a ball joint), and the
    /// pad moves along its strut (the telescoping lower section) to get there. `heightAt(x, z)` is
    /// the world terrain height; `normalAt` the world normal.
    static func fitLegs(heightAt: (Float, Float) -> Float, normalAt: (Float, Float) -> SIMD3<Float>,
                        toWorld: simd_float4x4, penetration: Float = padPenetration) -> [LegFit] {
        let r3 = simd_float3x3(SIMD3(toWorld.columns.0.x, toWorld.columns.0.y, toWorld.columns.0.z),
                               SIMD3(toWorld.columns.1.x, toWorld.columns.1.y, toWorld.columns.1.z),
                               SIMD3(toWorld.columns.2.x, toWorld.columns.2.y, toWorld.columns.2.z))
        let toBuild = r3.transpose
        let t = SIMD3(toWorld.columns.3.x, toWorld.columns.3.y, toWorld.columns.3.z)
        func world(_ p: SIMD3<Float>) -> SIMD3<Float> { r3 * p + t }
        return Leg.allCases.map { leg in
            let top = strutTop(leg)
            let nominalBottom = nominalPadBottom(leg)
            let nominalJoint = nominalBottom + SIMD3(0, ballJointHeight, 0)
            let down = simd_normalize(nominalJoint - top)
            var shift: Float = 0
            var up = SIMD3<Float>(0, 1, 0)
            var bottom = nominalBottom
            for _ in 0..<6 {
                // The joint slides along the strut; the pad hangs below it along the ground normal.
                let joint = nominalJoint + down * shift
                let wj = world(joint)
                let n = normalAt(wj.x, wj.z)
                up = simd_normalize(toBuild * n)
                bottom = joint - up * ballJointHeight
                let wb = world(bottom)
                let target = heightAt(wb.x, wb.z) - penetration
                let dy = target - wb.y
                let rate = (r3 * down).y   // world height change per metre of shift
                shift += dy / rate
            }
            let joint = nominalJoint + down * shift
            bottom = joint - up * ballJointHeight
            let wb = world(bottom)
            return LegFit(leg: leg, padBottom: bottom, padUp: up, ballJoint: joint, strutTop: top, shift: shift,
                          worldPadBottom: wb, ground: heightAt(wb.x, wb.z))
        }
    }

    /// Rung centres (on the ladder's centre line) for a fitted forward leg, bottom first.
    static func rungCentres(_ fit: LegFit) -> [SIMD3<Float>] {
        let frame = ladderFrame(fit)
        // First rung at `firstRungHeight` above the ground at the ladder.
        let t0 = (firstRungHeight - frame.origin.y) / frame.along.y
        return (0..<rungCount).map { frame.origin + frame.along * (t0 + Float($0) * rungSpacing) }
    }

    /// The ladder's frame: a point on its centre line at the ball-joint end, the unit vector up along
    /// the rails, the outward normal of the ladder plane and the unit vector across the rungs.
    static func ladderFrame(_ fit: LegFit) -> (origin: SIMD3<Float>, along: SIMD3<Float>, out: SIMD3<Float>, across: SIMD3<Float>) {
        let along = fit.strutAxis
        let across = fit.leg.tangent
        let out = simd_normalize(simd_cross(across, along))   // points away from the stage, slightly up
        return (fit.ballJoint + out * ladderStandoff, along, out, across)
    }
}
