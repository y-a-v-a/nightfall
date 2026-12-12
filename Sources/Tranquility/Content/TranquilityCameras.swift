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
        // left in 1969). The Earth stands 59° up, so the stage can only be under it from close by and
        // low: here 2.7 m out from the aft face, the one the morning sun falls on, looking west and up
        // through a 45 mm lens. The face's amber foil in full sun, the black quilted blankets of the
        // quads either side and the aft leg's gold strut climbing to the deck fill the lower half; the
        // Earth stands in the black sky just above the deck's edge. f/16 at 1/60 s, the same exposure
        // as f/8 at 1/250 s (right for the sunlit foil and the Earth's clouds), focused at 5 m so the
        // stage and the Earth are both sharp. (Before: a 95 mm lens from the north-east corner, the
        // Earth a sixth of the frame's height but the frame almost all black sky, a strut and a
        // blanket bundle under it; the stage cannot fill a long lens's frame below the Earth.)
        cams["earthrise"] = aimed(x: 4.75, z: -0.15, height: 0.3, bearing: 273.5, pitch: 51, focal: 45, aperture: 16,
                                  shutter: 1.0 / 60, focus: 5.0)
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

    /// A walk round the site at a respectful distance, clockwise on the map: from where we arrived,
    /// out to the east for the stage and our companion, up-sun past our work light in the north-east,
    /// to the TV camera, the fallen flag and the ladder side in the west, and back by the experiments
    /// in the south.
    ///
    /// The view never swings through down-sun. There the soil is flat and bright, and the regolith's
    /// opposition surge peaks at the antisolar point, 14° under the horizon, as a bright smudge on the
    /// ground with no shadow of ours in it to explain it (the old loop looked west at the stage from
    /// the east side and panned through it twice in its first quarter minute). Every stop looks at
    /// least 35° off it, and since the path interpolates the view the short way round, no two
    /// neighbours lie either side of it; where a turn passes the sun's azimuth instead, the view is
    /// pitched down so the sun stays above the frame.
    ///
    /// The path crosses the hero stop sideways (its neighbours lie east and west-south-west of it), so
    /// it never passes through the photographer standing just behind that camera.
    static var flythrough: [Camera] {
        let lander = SIMD2<Float>(0, 0)
        return [
            all["hero"]!,
            // Out to the east: the stage and our companion again, wider, lit from behind our right.
            looking(x: 18.5, z: 13.5, at: lander, targetHeight: 1.8),
            // Up-sun past our work light in the north-east, the sun just off the frame's left, Little
            // West's rim beyond: long shadows running at us, the tripod against the light.
            looking(x: 3.5, z: -9, at: VisitorLayout.workLights[1], targetHeight: 0.6),
            looking(x: -14.5, z: -12.5, at: SIMD2(-15.6, -19), targetHeight: 0.8), // the TV camera, cross-sun
            looking(x: -9.5, z: -1.5, height: 1.3, at: SIMD2(-8.3, -6.8), targetHeight: 0.1),   // the fallen flag, cross-sun
            looking(x: -16, z: 4, at: lander, targetHeight: 1.8),                  // up-sun, the ladder side
            looking(x: -9, z: 20, at: lander, targetHeight: 1.8),
            // The EASEP from the south, Eagle beyond it; then in to the retroreflector.
            looking(x: 4, z: 35, at: SIMD2(-1, 18), targetHeight: 0.6),
            looking(x: 2.5, z: 25.5, height: 1.2, at: SIMD2(-1.8, 21.5), targetHeight: 0.3),
        ]
    }

    /// Straight down-sun (compass degrees): the antisolar point's bearing.
    static let antisolarBearing: Float = 268.84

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
