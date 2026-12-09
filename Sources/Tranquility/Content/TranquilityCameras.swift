import DemoKit
import Foundation
import Nightfall
import simd

/// Named viewpoints. Eye heights are above the ground at that spot.
/// Daylight exposure follows the Hasselblad practice on the surface (reference 6.1).
enum TranquilityCameras {
    static let defaultName = "hero"

    /// Camera `height` metres above the ground at (x, z), looking along compass `bearing` with `pitch` (degrees, + up).
    static func aimed(x: Float, z: Float, height: Float = 1.6, bearing: Float, pitch: Float, focal: Float = 35,
                      aperture: Float = 8, shutter: Float = 1.0 / 250, iso: Float = 160, focus: Float = 10) -> Camera {
        var c = Camera(position: LunarTerrain.shared.point(x: x, z: z) + SIMD3(0, height, 0))
        c.setYawPitch(yaw: -bearing * .pi / 180, pitch: pitch * .pi / 180)
        c.focalLength = focal
        c.aperture = aperture
        c.shutter = shutter
        c.iso = iso
        c.focusDistance = focus
        c.nearPlane = 0.05
        return c
    }

    static var all: [String: Camera] {
        var cams: [String: Camera] = [:]
        cams["hero"] = aimed(x: 9, z: 12, bearing: 323, pitch: -3)
        // The Earth through a 250 mm lens, exposed for its sunlit clouds.
        cams["earth"] = aimed(x: 6, z: -1, bearing: 272.96, pitch: 59.09, focal: 250, aperture: 11)
        // The Earth above the deck of the descent stage (the AS11-40-5924 view).
        cams["earthrise"] = aimed(x: 4.6, z: -0.6, height: 0.5, bearing: 273, pitch: 43, focal: 20)
        cams["overview"] = aimed(x: 45, z: 45, height: 30, bearing: 315, pitch: -25)
        cams.merge(ItemCameras.all) { current, _ in current }
        cams.merge(LanderCameras.all) { a, _ in a }
        cams.merge(VisitorCameras.all) { current, _ in current }
        cams.merge(TerrainCameras.all) { current, _ in current }
        return cams
    }

    /// The cameras for a time of day. At night every daylight camera is re-exposed for
    /// earthlight: f/2, 1/2 s, ISO 400 (EV100 1), about 13 stops more than on the sunlit surface.
    static func all(for time: SiteTime) -> [String: Camera] {
        guard time == .night else { return all }
        return all.mapValues { camera in
            guard camera.shutter < 0.1 else { return camera }   // already a night camera
            var c = camera
            c.aperture = 2
            c.shutter = 0.5
            c.iso = 400
            return c
        }
    }

    /// A camera at (x, z) looking at a point `targetHeight` above the ground at `target`.
    static func looking(x: Float, z: Float, height: Float = 1.6, at target: SIMD2<Float>, targetHeight: Float = 1.6,
                        focal: Float = 28) -> Camera {
        let eye = LunarTerrain.shared.point(x: x, z: z) + SIMD3(0, height, 0)
        let aim = LunarTerrain.shared.point(x: target.x, z: target.y) + SIMD3(0, targetHeight, 0)
        let d = aim - eye
        let bearing = atan2(d.x, -d.z) * 180 / .pi
        let pitch = atan2(d.y, simd_length(SIMD2(d.x, d.z))) * 180 / .pi
        return aimed(x: x, z: z, height: height, bearing: bearing, pitch: pitch, focal: focal,
                     focus: simd_length(d))
    }

    /// A walk round the site, anticlockwise at a respectful distance: from where we arrived, past the
    /// experiments in the south, round the west side by the flag and the TV camera, and back along the north.
    static var flythrough: [Camera] {
        let lander = SIMD2<Float>(0, 0)
        return [
            all["hero"]!,
            // South along the east side, the sun on our left, never looking straight down-sun
            // (there the ground is flat and bright, as it was for the crew).
            looking(x: 9, z: 19, at: SIMD2(-1, 27), targetHeight: 0.4),            // the EASEP ahead
            looking(x: 2.5, z: 25.5, height: 1.2, at: SIMD2(-1.8, 21.5), targetHeight: 0.3),   // the retroreflector
            looking(x: 3, z: 34, at: lander, targetHeight: 1.8, focal: 35),        // back to Eagle over the seismometer
            looking(x: -9, z: 20, at: lander, targetHeight: 1.8),
            looking(x: -16, z: 4, at: lander, targetHeight: 1.8),                  // up-sun, the ladder side
            looking(x: -9.5, z: -1.5, height: 1.3, at: SIMD2(-8.3, -6.8), targetHeight: 0.1),   // the fallen flag, cross-sun
            looking(x: -14.5, z: -12.5, at: SIMD2(-15.6, -19), targetHeight: 0.8), // the TV camera, cross-sun
            looking(x: -3, z: -15, at: lander, targetHeight: 1.8),
            looking(x: 11, z: -9, at: lander, targetHeight: 1.8),
            looking(x: 14, z: 3, at: lander, targetHeight: 2.0),
        ]
    }

    /// Daylight film: 5,500 K, a slight vignette and a little grain.
    static func look(for name: String) -> CameraLook {
        var look = CameraLook(whiteBalance: 5500, vignette: 0.15, grain: 0.06)
        // The ladder side faces west and is in shadow all morning, lit only by the ground. The crew
        // opened up for it (f/5.6 and slower, reference 6.1); so do we.
        if shadowSide.contains(name) { look.exposureCompensation = 2 }
        return look
    }

    /// Cameras whose subject is in shadow: the west face of the stage, what lies in its shadow, and the
    /// retroreflector, which faces away from the morning sun.
    static let shadowSide: Set<String> = ["lander.ladder", "lander.pad.ladder", "jettison", "lrrr"]
}
