import Foundation
import simd

/// Measurements of a person in a surface suit (metres). The figure is built in
/// its own frame: origin on the ground between the feet, +Y up, +Z the way it
/// faces, +X its left hand side.
struct SuitBody: Sendable {
    /// Ankle joint above the bottom of the sole.
    var ankleHeight: Float = 0.125
    var shin: Float = 0.44
    var thigh: Float = 0.45
    /// Hip joints either side of the middle.
    var hipHalfWidth: Float = 0.105
    var waistAboveHips: Float = 0.13
    var shouldersAboveWaist: Float = 0.37
    var shoulderHalfWidth: Float = 0.232
    var upperArm: Float = 0.30
    var forearm: Float = 0.27
    /// Centre of the helmet above the shoulder line, and its outer radius.
    var helmetAboveShoulders: Float = 0.215
    var helmetRadius: Float = 0.195

    static let standard = SuitBody()

    /// Height of the hip joints with straight legs.
    var hipHeight: Float { ankleHeight + shin + thigh }
}

/// A pose as data: where the feet stand and a handful of joint angles
/// (degrees). The legs are solved from the feet (two-bone IK with the knee
/// pointing over the toes), so the boots stay planted whatever the crouch and
/// lean; the trunk, head and arms are forward kinematics.
struct SuitPose: Sendable {
    struct Foot: Sendable {
        /// Ground point under the ankle, in the figure frame.
        var x: Float
        var z: Float
        /// Toe-out (degrees, positive turns the toes away from the body's middle).
        var toeOut: Float
    }

    struct Arm: Sendable {
        /// Shoulder: raise forwards (flexion) and sideways (abduction), and the
        /// upper arm's rotation about its own axis (positive turns the elbow outwards).
        var flexion: Float
        var abduction: Float
        var twist: Float
        /// Elbow bend (0 = straight).
        var elbow: Float
        /// Forearm rotation (positive turns the palm backwards) and wrist bend (positive towards the palm).
        var pronation: Float
        var wristFlex: Float
        /// Finger curl 0 (flat) ... 1 (fist).
        var grip: Float
    }

    var leftFoot: Foot
    var rightFoot: Foot
    /// How far the hips sit below their straight-legged height (knee bend).
    var crouch: Float
    /// Pelvis offset over the feet (x, z), for weight shift.
    var hipShift: SIMD2<Float>
    var hipYaw: Float
    /// Pelvis roll (positive drops the right hip: weight on the left leg).
    var hipRoll: Float
    /// Forward lean of the trunk, split between the hips and the waist bearing.
    var lean: Float
    /// Upper torso turn and side bend at the waist bearing.
    var twist: Float
    var sideBend: Float
    var leftArm: Arm
    var rightArm: Arm

    /// The companion: standing still and looking, weight a little on the left
    /// leg, the trunk tipped forward the way a backpack makes a suited person
    /// stand, arms hanging away from the suit with the elbows soft, the right
    /// hand half raised as if about to point.
    static let looking = SuitPose(
        leftFoot: Foot(x: 0.16, z: 0.12, toeOut: 9),
        rightFoot: Foot(x: -0.15, z: -0.1, toeOut: 22),
        crouch: 0.03,
        hipShift: SIMD2(-0.03, 0.055),
        hipYaw: -9,
        hipRoll: -3,
        lean: 12,
        twist: 11,
        sideBend: 2,
        leftArm: Arm(flexion: 4, abduction: 17, twist: 8, elbow: 22, pronation: 12, wristFlex: 10, grip: 0.5),
        rightArm: Arm(flexion: 16, abduction: 14, twist: -4, elbow: 42, pronation: 28, wristFlex: 12, grip: 0.45))

    /// The photographer: feet apart, both hands at the camera on the chest.
    static let photographing = SuitPose(
        leftFoot: Foot(x: 0.17, z: 0.03, toeOut: 12),
        rightFoot: Foot(x: -0.17, z: -0.03, toeOut: 12),
        crouch: 0.04,
        hipShift: .zero,
        hipYaw: 0,
        hipRoll: 0,
        lean: 7,
        twist: 0,
        sideBend: 0,
        leftArm: Arm(flexion: 20, abduction: 24, twist: 18, elbow: 100, pronation: 0, wristFlex: 0, grip: 0.4),
        rightArm: Arm(flexion: 20, abduction: 24, twist: 18, elbow: 100, pronation: 0, wristFlex: 0, grip: 0.4))
}

/// The posed skeleton: joint positions and the frames the parts are built in,
/// all in the figure frame.
struct SuitSkeleton {
    struct Leg {
        var hip: SIMD3<Float>
        var knee: SIMD3<Float>
        var ankle: SIMD3<Float>
        /// Ground frame of the boot: origin on the ground under the ankle, +Z the toes, +Y the ground normal.
        var foot: simd_float4x4
        /// Knee hinge axis (the leg bends about it), pointing to the figure's left.
        var hinge: SIMD3<Float>
    }

    struct Arm {
        var side: Float
        var shoulder: SIMD3<Float>
        var elbow: SIMD3<Float>
        var wrist: SIMD3<Float>
        var upper: simd_quatf
        var fore: simd_quatf
        /// Hand frame: origin at the wrist, -Y along the hand. Built for a left
        /// hand; the right one includes the mirror (see `handMatrix`).
        var hand: simd_quatf
        var grip: Float

        /// Matrix for geometry modelled as a left hand: palm towards -X, thumb towards +Z.
        var handMatrix: simd_float4x4 {
            let m = simd_float4x4(translation: wrist) * simd_float4x4(hand)
            return side > 0 ? m : m * simd_float4x4(diagonal: SIMD4(-1, 1, 1, 1))
        }
    }

    var body: SuitBody
    var pelvis: simd_float4x4
    var chest: simd_float4x4
    var left: Leg
    var right: Leg
    var leftArm: Arm
    var rightArm: Arm

    /// Centre of the helmet.
    var helmetCentre: SIMD3<Float> { chest.transformPoint(SIMD3(0, body.helmetAboveShoulders, 0.03)) }

    /// Solves `pose` for `body`. `ground(x, z)` is the height of the ground in
    /// the figure frame and `normal(x, z)` its normal; the boots rest on it.
    init(body: SuitBody, pose: SuitPose, sink: Float = 0.015,
         ground: (Float, Float) -> Float, normal: (Float, Float) -> SIMD3<Float>) {
        self.body = body
        let feetY = 0.5 * (ground(pose.leftFoot.x, pose.leftFoot.z) + ground(pose.rightFoot.x, pose.rightFoot.z))
        let pelvisOrigin = SIMD3(pose.hipShift.x, feetY - sink + body.hipHeight - pose.crouch, pose.hipShift.y)
        let pelvisRot = Self.ry(pose.hipYaw) * Self.rz(-pose.hipRoll) * Self.rx(pose.lean * 0.45)
        let pelvisM = simd_float4x4(translation: pelvisOrigin) * simd_float4x4(pelvisRot)
        let waist = pelvisM.transformPoint(SIMD3(0, body.waistAboveHips, 0))
        let chestRot = pelvisRot * Self.rx(pose.lean * 0.55) * Self.ry(pose.twist) * Self.rz(pose.sideBend)
        let chestOrigin = waist + chestRot.act(SIMD3(0, body.shouldersAboveWaist, 0))
        let chestM = simd_float4x4(translation: chestOrigin) * simd_float4x4(chestRot)
        pelvis = pelvisM
        chest = chestM

        func leg(_ foot: SuitPose.Foot, side: Float) -> Leg {
            let hip = pelvisM.transformPoint(SIMD3(side * body.hipHalfWidth, 0, 0))
            let gy = ground(foot.x, foot.z) - sink
            let yaw = Self.ry(side * foot.toeOut)
            // Boot frame: the yaw, then tipped onto the ground's slope.
            let n = normal(foot.x, foot.z)
            let tip = simd_quatf(from: SIMD3(0, 1, 0), to: simd_normalize(n))
            let footRot = tip * yaw
            let footM = simd_float4x4(translation: SIMD3(foot.x, gy, foot.z)) * simd_float4x4(footRot)
            let ankle = footM.transformPoint(SIMD3(0, body.ankleHeight, 0))
            // Two-bone IK, the knee towards the toes.
            var d = ankle - hip
            let len = min(simd_length(d), body.thigh + body.shin - 1e-3)
            d = simd_normalize(d)
            let pole = footRot.act(SIMD3(0, 0, 1))
            let perp = simd_normalize(pole - d * simd_dot(pole, d))
            let a = (body.thigh * body.thigh - body.shin * body.shin + len * len) / (2 * len)
            let h = sqrt(max(0, body.thigh * body.thigh - a * a))
            let knee = hip + d * a + perp * h
            let hinge = simd_normalize(simd_cross(perp, d))   // left-pointing when the knee is forward
            return Leg(hip: hip, knee: knee, ankle: hip + d * len, foot: footM, hinge: hinge)
        }
        left = leg(pose.leftFoot, side: 1)
        right = leg(pose.rightFoot, side: -1)

        func arm(_ p: SuitPose.Arm, side s: Float) -> Arm {
            let shoulder = chestM.transformPoint(SIMD3(s * body.shoulderHalfWidth, -0.035, -0.01))
            let upper = chestRot * Self.rx(-p.flexion) * Self.rz(s * p.abduction) * Self.ry(-s * p.twist)
            let elbow = shoulder + upper.act(SIMD3(0, -body.upperArm, 0))
            let fore = upper * Self.rx(-p.elbow)
            let wrist = elbow + fore.act(SIMD3(0, -body.forearm, 0))
            let hand = fore * Self.ry(-s * p.pronation) * Self.rz(-s * p.wristFlex)
            return Arm(side: s, shoulder: shoulder, elbow: elbow, wrist: wrist, upper: upper, fore: fore, hand: hand,
                       grip: p.grip)
        }
        leftArm = arm(pose.leftArm, side: 1)
        rightArm = arm(pose.rightArm, side: -1)
    }

    static func rx(_ deg: Float) -> simd_quatf { simd_quatf(angle: deg * .pi / 180, axis: SIMD3(1, 0, 0)) }
    static func ry(_ deg: Float) -> simd_quatf { simd_quatf(angle: deg * .pi / 180, axis: SIMD3(0, 1, 0)) }
    static func rz(_ deg: Float) -> simd_quatf { simd_quatf(angle: deg * .pi / 180, axis: SIMD3(0, 0, 1)) }
}
