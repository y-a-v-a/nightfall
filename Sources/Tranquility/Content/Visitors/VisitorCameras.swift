import DemoKit
import Foundation
import Nightfall
import simd

/// Viewpoints on the visitors (merged into `TranquilityCameras.all`).
enum VisitorCameras {
    static var all: [String: Camera] {
        let c = VisitorLayout.companion
        let facing = VisitorLayout.companionBearing
        func at(_ bearing: Float, _ distance: Float) -> SIMD2<Float> {
            c + Site.position(bearing: bearing, distance: distance)
        }
        var cams: [String: Camera] = [:]

        // The companion from 3 m, behind his right shoulder, the descent stage beyond him.
        let a = at(facing + 145, 3.3)
        cams["visitor-companion"] = TranquilityCameras.aimed(x: a.x, z: a.y, height: 1.25,
                                                             bearing: VisitorLayout.bearing(from: a, to: c) + 12,
                                                             pitch: -2, aperture: 11, focus: 3.3)

        // A full-length portrait from his right front, the sun raking across him (for judging the figure).
        let f = at(facing + 70, 4.8)
        cams["visitor-portrait"] = TranquilityCameras.aimed(x: f.x, z: f.y, height: 1.1,
                                                            bearing: VisitorLayout.bearing(from: f, to: c), pitch: -3,
                                                            focal: 35, aperture: 11, focus: 4.8)

        // The visor from 1.4 m, nearly in front of him: the stage, the ground, our stake and his own long
        // shadow in the gold, and the sun's glint at its right edge (the sun is behind his right
        // shoulder). The camera stands on the line from the photographer through his helmet, so the
        // photographer, 5.5 m behind him, is hidden by him rather than peering round his shoulder. (He
        // cannot be in the reflection: the visor shows what lies in front of the companion.)
        let helmet = VisitorsBuilder.companionHelmet
        let v = at(VisitorLayout.bearing(from: VisitorLayout.photographerStand, to: c), 1.4)
        let eye = SIMD3(v.x, helmet.y, v.y)
        cams["visitor-visor"] = aimed(eye: eye, target: helmet, focal: 70, aperture: 11)

        // Down-Sun from where the photographer stands: our own long shadow on the ground ahead, the camera at
        // eye height so the antisolar point (where the regolith's opposition surge peaks) lies on the head's
        // shadow, 3° above the middle of a 28 mm frame. The surge here is broad, not a tight halo: in the
        // picture (8-bit values) the soil 3° from that point is ~8 % brighter than 7° out and half as bright
        // again as 23° out, so with room round it the head sits in a soft glow fading towards the edges.
        // The photographer is drawn now, so the camera is not in his head but a hand's breadth in front of
        // his visor, straight down-Sun of the helmet: the head's shadow still falls on the antisolar point
        // (the camera is 0.26 m nearer it than the helmet's centre, along the light), and nothing of him is
        // in front of the lens (his left shoulder and the arms at the chest are behind it and below the frame).
        let h = VisitorsBuilder.photographerHelmet
        let p = SIMD2(h.x, h.z) + Site.position(bearing: shadowBearing, distance: 0.26)
        cams["visitor-shadow"] = TranquilityCameras.aimed(x: p.x, z: p.y, height: VisitorLayout.photographerCameraHeight + 0.25,
                                                          bearing: shadowBearing, pitch: -17, focal: 28, aperture: 11, focus: 6)

        // Night: the stage under the work lights and the earthlight, from the east, exposed at about EV100 2
        // (f/2.8, 1/2 s, ISO 400).
        cams["visitor-night"] = TranquilityCameras.aimed(x: 12.5, z: 14.5, height: 1.6, bearing: 313, pitch: -2, focal: 24,
                                                         aperture: 2.8, shutter: 0.5, iso: 400, focus: 12)
        return cams
    }

    /// Straight down-sun: the sun's azimuth (`TranquilityConfig.sunDirection`) plus 180°.
    static let shadowBearing: Float = 268.84

    /// A camera at `eye` looking at `target`, through `TranquilityCameras.aimed` (so it shares its optics and exposure).
    static func aimed(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float, aperture: Float) -> Camera {
        let d = target - eye
        let bearing = VisitorLayout.bearing(from: SIMD2(eye.x, eye.z), to: SIMD2(target.x, target.z))
        let pitch = atan2(d.y, simd_length(SIMD2(d.x, d.z))) * 180 / .pi
        let height = eye.y - LunarTerrain.shared.height(x: eye.x, z: eye.z)
        return TranquilityCameras.aimed(x: eye.x, z: eye.z, height: height, bearing: bearing, pitch: pitch, focal: focal,
                                        aperture: aperture, focus: simd_length(d))
    }
}
