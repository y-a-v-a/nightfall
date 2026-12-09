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
        cams["earthrise"] = aimed(x: 5, z: -1, height: 1.3, bearing: 273, pitch: 40, focal: 28)
        cams["overview"] = aimed(x: 45, z: 45, height: 30, bearing: 315, pitch: -25)
        cams.merge(ItemCameras.all) { current, _ in current }
        cams.merge(LanderCameras.all) { a, _ in a }
        cams.merge(VisitorCameras.all) { current, _ in current }
        cams.merge(TerrainCameras.all) { current, _ in current }
        return cams
    }

    static var flythrough: [Camera] {
        [all["hero"]!, aimed(x: -18, z: 5, bearing: 75, pitch: 0), all["overview"]!]
    }

    static func look(for name: String) -> CameraLook { CameraLook() }
}
