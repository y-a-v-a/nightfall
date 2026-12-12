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
        // The Earth through a 400 mm lens (its 1.9° fill two thirds of the frame's height), exposed for
        // its sunlit clouds with the brightest tops just short of white (f/8 at 1/320 s; at f/11 the
        // last third of the day side sank into the black and the terminator read as a fade), aimed a
        // little above its centre so the lit gibbous (the top) sits in the middle.
        cams["earth"] = aimed(x: 6, z: -1, bearing: 272.96, pitch: 59.09 + 0.3, focal: 400, aperture: 8, shutter: 1.0 / 320,
                              focus: 1000)
        // The Earth above the descent stage (after AS11-40-5924, which has the ascent stage under it; that
        // left in 1969). The Earth stands 59° up, so the stage can only be under it from within ~3 m:
        // low by the north-east corner, outside the octagon, looking west along the north face through
        // a 95 mm lens. The north leg's primary strut, its gold foil in full sun, climbs from the lower
        // middle to the deck edge, and the Earth (a sixth of the frame's height) stands in the black sky
        // above and right of where it meets the stage, the strut's blanket bundle (finely meshed: it
        // stands against the sky) under it. Nothing of the body nearer than ~2.7 m: from 0.2 m further
        // south the NE quad's foil filled the left edge 2 m off, out of focus and smeared.
        // Focused at 4 m and stopped down to f/22 (1/30 s, the same exposure as f/8 at 1/250 s, right
        // for the sunlit foil and the Earth's clouds) so the strut 3.3 m off and the Earth share the
        // least blur. (Before that: low beside the east face, the Earth over the gap between two quads,
        // the lower half close-up blanket bundles at the deck's corners, out of focus.)
        cams["earthrise"] = aimed(x: 1.72, z: -2.62, height: 0.2, bearing: 272.4, pitch: 55.3, focal: 95, aperture: 22,
                                  shutter: 1.0 / 30, focus: 4.0)
        cams["overview"] = aimed(x: 45, z: 45, height: 30, bearing: 315, pitch: -25)
        cams.merge(regraded) { current, _ in current }
        cams.merge(ItemCameras.all) { current, _ in current }
        cams.merge(LanderCameras.all) { a, _ in a }
        cams.merge(VisitorCameras.all) { current, _ in current }
        cams.merge(TerrainCameras.all) { current, _ in current }
        return cams
    }

    /// Gallery views of the ground, re-framed and re-exposed from `TerrainCameras` (these win the merge).
    /// The eye-level stations, round which `TerrainDetail` puts its finest mesh, are unchanged; the
    /// orbital view only moves its centre.
    static var regraded: [String: Camera] {
        var c: [String: Camera] = [:]
        // Up-sun over the trampled core, the horizon in the frame and the sun just above the frame: the stage's
        // leg and pad against the light, their long shadows and those of every print and clod running at
        // us. Into the sun nothing is lit face-on, so it gets two stops over the f/5.6 at 1/250 s it had.
        c["ground.upsun"] = aimed(x: -8.8, z: -3.9, bearing: 88, pitch: -9, focal: 35, aperture: 4, shutter: 1.0 / 125, focus: 6)
        // AS11-40-5961's station on Little West's rim, back to the site through a 100 mm lens. The hero
        // stop's photographer is drawn only as a shadow (`VisitorsBuilder`); from out here it would lie on
        // the ground beside the camera case with nobody casting it, a black cut-out. This framing keeps it
        // out: it ends 1° beyond the left edge, the companion 3° inside it.
        c["ground.littlewest"] = aimed(x: 56.1, z: 8.6, height: 1.3, bearing: 280.5, pitch: -0.6, focal: 100, aperture: 11, focus: 56)
        // The site from 100 m, nearly vertical, as the Lunar Reconnaissance Orbiter sees it: the stage, the
        // traverses and the experiments in the left half, Little West filling the right; exposed for the
        // sunlit mare (a stop and a third over 1/250 s, so it is not a dim grey).
        c["ground.lroc"] = aimed(x: 22, z: 8, height: 100, bearing: 0, pitch: -89, focal: 35, aperture: 8, shutter: 1.0 / 100, focus: 100)
        return c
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
        // A frame that is all in the stage's shadow is lit only by sunlight the soil has already
        // reflected once, so it has the soil's own brown in it twice: on daylight balance the shadowed
        // regolith came out as brown clay. Balanced towards that light it is the grey of the sunlit soil
        // again: 4,900 K. (The full correction for the mare's albedo, 0.095 : 0.085 : 0.072, about
        // 4,300 K, turned soil and overshoes blue: part of the light comes off the stage's white and silver.)
        if inShadowLight.contains(name) { look.whiteBalance = shadowLightBalance }
        return look
    }

    /// Cameras whose subject is in shadow: the west face of the stage, what lies in its shadow, and the
    /// retroreflector, which faces away from the morning sun.
    static let shadowSide: Set<String> = ["lander.ladder", "lander.pad.ladder", "jettison", "lrrr"]

    /// Cameras with nothing sunlit in the frame (white balance for light reflected by the soil).
    static let inShadowLight: Set<String> = ["overshoes"]
    static let shadowLightBalance: Float = 4900
}
