import DemoKit
import Nightfall
import simd

/// Named viewpoints and the flythrough up the ramp.
enum GuggenheimCameras {
    static let defaultName = "rotunda"
    static let eyeHeight: Float = 1.62

    /// A point at eye height over the ramp: `degrees` round from the foot of the ramp on `turn`,
    /// `inset` metres from the parapet's inner face.
    static func onRamp(turn: Int, degrees: Float, inset: Float, height: Float = eyeHeight) -> SIMD3<Float> {
        let theta = degrees * .pi / 180
        let total = Float(turn) * 2 * .pi + theta
        return Rotunda.point(r: Rotunda.voidEdge(theta) + Rotunda.parapetThickness + inset, theta: theta, y: Rotunda.rampY(total) + height)
    }

    static func polar(r: Float, degrees: Float, y: Float) -> SIMD3<Float> { Rotunda.point(r: r, theta: degrees * .pi / 180, y: y) }

    private static func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float, stops: Float = 0) -> Camera {
        var c = Camera.lookingAt(eye: eye, target: target)
        c.focalLength = focal
        c.aperture = 5.6
        c.iso = 400
        c.shutter = 1.0 / 40.0
        c.exposureCompensation = stops
        c.focusDistance = simd_length(target - eye)
        return c
    }

    static let all: [String: Camera] = [
        // Coming in from the entrance: the column, the ground floor works, the bays above.
        "rotunda": camera(eye: polar(r: 10.6, degrees: 335, y: eyeHeight), target: SIMD3(0, 3.6, 0), focal: 16),
        // From the floor up the bands of the ramp to the dome.
        "spiral": camera(eye: polar(r: 7.6, degrees: 328, y: 1.55), target: SIMD3(-1.5, 9.5, -0.5), focal: 15),
        // Lying on the floor beside the column, looking up into the dome.
        "up": camera(eye: SIMD3(2.6, 0.5, 2.2), target: SIMD3(0.4, 27, 0.3), focal: 13),
        // Walking up the third turn.
        "ramp": camera(eye: onRamp(turn: 2, degrees: 18, inset: 0.8), target: onRamp(turn: 2, degrees: 70, inset: 3.2, height: 1.45), focal: 17),
        // At the parapet, across the void.
        "across": camera(eye: onRamp(turn: 3, degrees: 80, inset: 0.5), target: polar(r: 12, degrees: 262, y: 9.5), focal: 20),
        // One bay's work, straight on.
        "bay": camera(eye: onRamp(turn: 1, degrees: 75, inset: 0.6, height: 1.5), target: polar(r: 14.2, degrees: 75, y: 5.6), focal: 24),
        // From the top of the ramp down into the void.
        "top": camera(eye: onRamp(turn: 5, degrees: 300, inset: -0.35, height: 2.3), target: SIMD3(-1.0, 1.0, 0.6), focal: 14),
        // The ground floor works.
        "monument": camera(eye: polar(r: 3.6, degrees: 280, y: 1.5), target: polar(r: 8.6, degrees: 262, y: 1.35), focal: 24),
        "barrier": camera(eye: polar(r: 3.2, degrees: 150, y: 1.45), target: polar(r: 5.4, degrees: 55, y: 0.8), focal: 22),
    ]

    static func look(for name: String) -> CameraLook {
        CameraLook(whiteBalance: 5200)
    }

    /// In from the entrance, across the floor, up the ramp to the top, then
    /// over the parapet and down through the void, back to the door.
    static let flythrough: [Camera] = walkedStops + descentStops

    /// The stops a visitor could stand at: the ground floor and the ramp.
    static let walkedStops: [Camera] = {
        var stops: [Camera] = []
        stops.append(camera(eye: polar(r: 11, degrees: 332, y: 1.6), target: SIMD3(0, 4, 0), focal: 18))
        stops.append(camera(eye: polar(r: 5, degrees: 300, y: 1.6), target: SIMD3(0, 9, 0), focal: 18))
        stops.append(camera(eye: polar(r: 4.5, degrees: 20, y: 1.6), target: polar(r: 9, degrees: 120, y: 3), focal: 18))
        // Up the ramp: a stop every 60°, looking ahead and a little into the void.
        var degrees: Float = 15
        while degrees <= Float(Rotunda.turns) * 360 - 30 {
            let turn = Int(degrees / 360), d = degrees - Float(turn) * 360
            let ahead = degrees + 55
            let aTurn = min(Rotunda.turns - 1, Int(ahead / 360)), ad = ahead - Float(aTurn) * 360
            stops.append(camera(eye: onRamp(turn: turn, degrees: d, inset: 1.1), target: onRamp(turn: aTurn, degrees: ad, inset: 0.2, height: 1.2), focal: 18))
            degrees += 60
        }
        return stops
    }()

    /// Down the middle of the void, beside the column.
    static let descentStops: [Camera] = [
        camera(eye: polar(r: 5.5, degrees: 325, y: Rotunda.rampY(Rotunda.totalEnd) + 1.7), target: SIMD3(0, 12, 0), focal: 18),
        camera(eye: polar(r: 4.0, degrees: 300, y: 12), target: SIMD3(-1, 4, 0.5), focal: 18),
        camera(eye: polar(r: 5.0, degrees: 325, y: 2.0), target: SIMD3(0, 2.4, 0), focal: 18),
    ]
}
