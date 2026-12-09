import DemoKit
import Foundation
import Nightfall
import simd

/// Viewpoints for judging the ground. The Hasselblad ones use a 39 mm lens on the
/// 36 mm-wide sensor, matching the 60 mm Biogon's 49° on the 55 mm square frame.
/// Each camera's foreground has a fine-mesh focus in `TerrainDetail.foci`.
enum TerrainCameras {
    static var all: [String: Camera] {
        var c: [String: Camera] = [:]
        // AS11-40-5878: one fresh right-boot print on pristine soil, looking down, the print centred
        // (the camera stands 1/tan 65° south of `Traverses.famousPrint`, so the axis meets its middle),
        // stopped down so the whole print, heel to toe, is sharp.
        let print = Traverses.famousPrint
        c["ground.bootprint"] = aimed(print.x, print.y + 1.0 / tan(65 * Float.pi / 180), 1.0, 0, -65, 39, 11, 1.0 / 60, 160,
                                      1.0 / sin(65 * Float.pi / 180))
        // Eye level over the trampled core: down-sun (the opposition surge), up-sun, cross-sun.
        c["ground.downsun"] = aimed(-2.8, -3.6, 1.6, 266, -14, 35, 11, 1.0 / 250, 160, 4)
        c["ground.upsun"] = aimed(-8.8, -3.9, 1.6, 88, -16, 35, 5.6, 1.0 / 250, 160, 4)
        c["ground.crosssun"] = aimed(-5.8, -0.6, 1.6, 356, -15, 35, 8, 1.0 / 250, 160, 4)
        // AS11-40-5903's foreground: trampled soil beyond the +Y strut.
        c["ground.visor"] = aimed(-3.4, -4.1, 1.3, 57, -10, 39, 8, 1.0 / 250, 160, 4)
        // AS11-40-5961: from Little West's WSW rim back to the lander, down-sun.
        c["ground.littlewest"] = aimed(56.1, 8.6, 1.3, 279, -2, 39, 11, 1.0 / 250, 160, 15)
        // Double Crater from the ladder side.
        c["ground.double"] = aimed(-6.0, 2.2, 1.6, 241, -6, 30, 8, 1.0 / 250, 160, 10)
        // A rock close-up at 1 m (gt7, 0.7 m, east-south-east of the stage), cross-sun.
        c["ground.rock"] = aimed(5.3, 3.4, 0.8, 0, -32, 39, 11, 1.0 / 250, 160, 1.2)
        // Low and grazing along Armstrong's run, up-sun towards Little West.
        c["ground.run"] = aimed(28.0, 9.6, 0.6, 92, -9, 30, 5.6, 1.0 / 250, 160, 5)
        // Today's visitor's own prints, looking back along them from the stop.
        c["ground.visitor"] = aimed(9.6, 12.4, 1.6, 112, -22, 35, 8, 1.0 / 250, 160, 4)
        // The site from 100 m up, nearly vertical, sun from the east: tracks and the blast halo as LROC sees them.
        c["ground.lroc"] = aimed(18, 0, 100, 0, -89, 35, 8, 1.0 / 250, 160, 100)
        // Oblique from 40 m over the south-east.
        c["ground.oblique"] = aimed(40, 50, 40, 318, -32, 35, 8, 1.0 / 250, 160, 60)
        return c
    }

    private static func aimed(_ x: Float, _ z: Float, _ height: Float, _ bearing: Float, _ pitch: Float, _ focal: Float,
                      _ aperture: Float, _ shutter: Float, _ iso: Float, _ focus: Float) -> Camera {
        TranquilityCameras.aimed(x: x, z: z, height: height, bearing: bearing, pitch: pitch, focal: focal, aperture: aperture,
                                 shutter: shutter, iso: iso, focus: focus)
    }
}
