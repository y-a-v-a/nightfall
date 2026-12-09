import DemoKit
import Foundation
import Nightfall
import simd

/// Views for checking the descent stage (world frame: X east, Z south; bearings
/// from north). The sun is 14° up in the east, so the ladder (WSW) and the MESA
/// (NW) are in the stage's own shadow: those views open up to the exposure the
/// crew used for shadowed subjects (f/5.6 at 1/60 s, reference 6.1).
enum LanderCameras {
    /// A camera `distance` m from the point (x, z) on compass `bearing`, looking back at it
    /// with the target `targetHeight` m above the ground there.
    static func around(x: Float = 0, z: Float = 0, bearing: Float, distance: Float, height: Float = 1.6, targetHeight: Float = 1.9,
                       focal: Float = 35, shaded: Bool = false) -> Camera {
        let p = Site.position(bearing: bearing, distance: distance)
        let cx = x + p.x, cz = z + p.y
        let eye = LunarTerrain.shared.height(x: cx, z: cz) + height
        let target = LunarTerrain.shared.height(x: x, z: z) + targetHeight
        let pitch = atan2(target - eye, distance) * 180 / .pi
        let look = (bearing + 180).truncatingRemainder(dividingBy: 360)
        return TranquilityCameras.aimed(x: cx, z: cz, height: height, bearing: look, pitch: pitch, focal: focal,
                                        aperture: shaded ? 5.6 : 8, shutter: shaded ? 1.0 / 60 : 1.0 / 250, focus: distance)
    }

    static var all: [String: Camera] {
        var c: [String: Camera] = [:]
        // The ladder leg and the plaque from the west-south-west (the +Z pad is at (−4.14, 0.98)).
        c["lander.ladder"] = around(x: -3.2, z: 0.75, bearing: 248, distance: 5.5, height: 1.5, targetHeight: 1.8, shaded: true)
        c["lander.plaque"] = TranquilityCameras.aimed(x: -4.35, z: 1.05, height: 1.35, bearing: 76.7, pitch: 4, focal: 50,
                                                      aperture: 5.6, shutter: 1.0 / 60, focus: 0.9)
        // Footpad close-ups: the north (+Y) pad down-sun with its probe; the ladder pad.
        c["lander.pad"] = around(x: -0.98, z: -4.14, bearing: 60, distance: 2.2, height: 1.1, targetHeight: 0.1, focal: 35)
        c["lander.pad.ladder"] = around(x: -4.14, z: 0.98, bearing: 215, distance: 2.0, height: 1.0, targetHeight: 0.15, shaded: true)
        // Equipment bays.
        c["lander.mesa"] = around(x: -1.65, z: -1.02, bearing: 301.7, distance: 5.5, height: 1.5, targetHeight: 1.5, shaded: true)
        c["lander.seq"] = TranquilityCameras.aimed(x: 11.9, z: 6.2, height: 1.3, bearing: 303, pitch: 3, focal: 50, focus: 13)
        c["lander.seq.close"] = around(x: 1.65, z: 1.02, bearing: 122, distance: 4.5, height: 1.5, targetHeight: 1.8)
        // Three-quarter views from the four diagonals.
        c["lander.ne"] = around(bearing: 45, distance: 11, targetHeight: 1.7)
        c["lander.se"] = around(bearing: 135, distance: 11, targetHeight: 1.7)
        c["lander.sw"] = around(bearing: 225, distance: 11, targetHeight: 1.7, shaded: true)
        c["lander.nw"] = around(bearing: 315, distance: 11, targetHeight: 1.7, shaded: true)
        // The top deck from above, and under the stage towards the engine bell.
        c["lander.deck"] = around(bearing: 110, distance: 4.5, height: 7.5, targetHeight: 3.2, focal: 28)
        c["lander.under"] = around(bearing: 100, distance: 3.6, height: 0.45, targetHeight: 0.95, focal: 24)
        // Down-sun hero, like AS11-40-5927 but closer.
        c["lander.hero"] = around(bearing: 112, distance: 9, height: 1.4, targetHeight: 1.9, focal: 35)
        return c
    }
}
