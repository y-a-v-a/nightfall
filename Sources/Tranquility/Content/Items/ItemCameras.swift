import DemoKit
import Foundation
import Nightfall
import simd

/// Viewpoints on the things the crew left. Positions in the site frame; heights above
/// the ground there. Several follow the Hasselblad frames of reference 6.2.
enum ItemCameras {
    typealias C = TranquilityCameras

    /// A camera `height` above the ground at `eye`, aimed at `target` (x, z) `targetHeight`
    /// above the ground there.
    static func look(from eye: SIMD2<Float>, height: Float, at target: SIMD2<Float>, targetHeight: Float = 0,
                     focal: Float = 35, aperture: Float = 8, shutter: Float = 1.0 / 250) -> Camera {
        let t = LunarTerrain.shared
        let e = t.point(x: eye.x, z: eye.y) + SIMD3(0, height, 0)
        let g = t.point(x: target.x, z: target.y) + SIMD3(0, targetHeight, 0)
        let d = g - e
        let bearing = atan2(d.x, -d.z) * 180 / .pi
        let pitch = atan2(d.y, simd_length(SIMD2(d.x, d.z))) * 180 / .pi
        return C.aimed(x: eye.x, z: eye.y, height: height, bearing: bearing, pitch: pitch, focal: focal,
                       aperture: aperture, shutter: shutter, focus: simd_length(d))
    }

    static var all: [String: Camera] {
        var cams: [String: Camera] = [:]
        let L = ItemLayout.self
        // AS11-40-5949: the PSEP from the south with the LRRR, the lander and our companion beyond, the
        // four spread across the frame (a 30 mm aimed further west left half of it empty soil).
        cams["easep"] = C.aimed(x: 0.5, z: 36, height: 1.3, bearing: 356, pitch: -5, focal: 38, focus: 7)
        // The PSEP close up from the south-east, the sun from the right.
        cams["psep"] = look(from: SIMD2(1.5, 30.9), height: 1.25, at: L.psep, targetHeight: 0.2, focal: 35)
        // AS11-40-5952: the LRRR 3 m away, looking north-north-east.
        cams["lrrr"] = look(from: SIMD2(-4.1, 24.5), height: 1.3, at: L.lrrr, targetHeight: 0.18, focal: 45)
        // Down onto the array's face from the west: the 100 sockets.
        cams["lrrr-cubes"] = look(from: L.lrrr + SIMD2(-0.75, 0.1), height: 0.95, at: L.lrrr + SIMD2(0, 0.0), targetHeight: 0.24, focal: 50)
        // The fallen flag from the south, the sun from the right.
        let flagMid = L.flagBase + L.bearingVector(L.flagFallBearing) * 1.35 + L.bearingVector(L.flagCrossbarBearing) * 0.45
        cams["flag"] = look(from: flagMid + SIMD2(0.6, 2.9), height: 1.6, at: flagMid, focal: 30)
        // The cloth close up: the faded canton and stripes, the weave, the folded fly corner. Half a stop under
        // the sunlit f/8 (the cloth is three times the soil's albedo; at f/8 its white stripes ran into the
        // tone curve's shoulder and took the faded red with them to pink), as f/11 at 1/180 s for the depth
        // of field (at f/9.5 the soil in front of the cloth was a blur).
        let flagTop = L.flagBase + L.bearingVector(L.flagFallBearing) * (L.flagStaffLength + 0.02)
        let flyCorner = flagTop + L.bearingVector(L.flagCrossbarBearing) * 1.0 - L.bearingVector(L.flagFallBearing) * 0.7
        cams["flag.close"] = look(from: flyCorner + SIMD2(0.35, 1.0), height: 0.75, at: flyCorner, focal: 35, aperture: 11,
                                 shutter: 1.0 / 180)
        // From behind the TV camera along the cable to the lander.
        cams["tv-cable"] = look(from: L.tv + L.bearingVector(L.tvBearing + 180) * 0.9 + SIMD2(0.12, 0), height: 1.62,
                                at: SIMD2(0, 0), targetHeight: 0.6, focal: 28)
        // The TV camera itself on its tripod, from in front and to the side.
        cams["tv"] = look(from: L.tv + L.bearingVector(L.tvBearing + 35) * 1.7, height: 1.45, at: L.tv, targetHeight: 1.1, focal: 45)
        // Cable loops on the soil.
        cams["cable-loops"] = look(from: SIMD2(-4.4, -5.0), height: 0.95, at: SIMD2(-5.8, -6.3), focal: 30)
        // The pile thrown out of the hatch, west of the ladder, looking east at the lander. It all lies in
        // the stage's shadow, lit only by the sunlit ground: exposed four stops over the sunlit f/8 at
        // 1/250 s (this f/5.6 at 1/125 s and the shadow side's two stops, `TranquilityCameras.look`), the
        // pile reads and the sunlit soil beyond stays short of white (at two stops over, the shadow
        // was black across half the frame).
        cams["jettison"] = look(from: SIMD2(-11.2, 2.8), height: 1.6, at: SIMD2(-5.8, 1.2), targetHeight: 0.1, focal: 30,
                                aperture: 5.6, shutter: 1.0 / 125)
        // One PLSS close up.
        let plss = L.item("plss.2").position
        cams["plss"] = look(from: plss + SIMD2(0.45, 1.3), height: 0.9, at: plss, targetHeight: 0.14, focal: 40)
        // The sunlit edge of the pile from the north, looking south and down out of the stage's shadow
        // onto the sunlit soil beyond it: a LiOH canister and the LEC's loops on the left, a trash bag on
        // the right, a PLSS on its side at the lower right; the sun from the left, shadows falling
        // right. (From the south, looking north into the stage's shadow, the top half of the frame was
        // black.)
        cams["jettison.sun"] = look(from: SIMD2(-6.0, 0.9), height: 1.4, at: SIMD2(-6.0, 3.3), targetHeight: 0.05, focal: 28)
        // The second pair of overshoes, thrown out past the edge of the stage's shadow onto the sunlit soil,
        // low and close from the north-north-west with the sun from the left: one on its side showing its
        // dusty tread, one on its sole with its creased upper and a strap trailing, among the prints, the
        // shadow's edge behind. f/11 at 1/60 s, a stop over the sunlit f/8 at 1/250 s for the dark soles.
        // (The first pair, at the ladder deep in the shadow, wanted f/2.8 at 1/15 s: the depth of field
        // took the soil in front of them to a blur, and lit only by the ground the soil had no relief.)
        cams["overshoes"] = look(from: SIMD2(-9.55, 2.15), height: 0.55, at: SIMD2(-8.95, 3.35), targetHeight: 0.04, focal: 40,
                                 aperture: 11, shutter: 1.0 / 60)
        // The cameras and tools by the MESA.
        cams["mesa-tools"] = look(from: SIMD2(-6.0, -4.9), height: 1.45, at: SIMD2(-3.7, -2.3), focal: 30)
        // The tongs and the gnomon close up from the east, looking down into the band of sun between the
        // strut shadows: the frame is mostly the sunlit soil they lie on (looking south-west at a lower
        // angle, the far ground in the stage’s shadow made half the frame black). Exposed a stop and a half
        // over the sunlit f/8 at 1/250 s for the bright aluminium's darker sides and the shadows' fill: at two
        // stops over, the sunlit soil, looking down-sun into its brightest phase, came out a beige-white like
        // plaster or snow.
        cams["tools.close"] = look(from: SIMD2(-3.3, -2.0), height: 1.2, at: SIMD2(-4.85, -2.55), targetHeight: 0.0, focal: 38,
                                   aperture: 5.6, shutter: 1.0 / 180)
        // A foil scrap close up.
        cams["foil"] = foilCamera()
        return cams
    }

    /// The largest amber Kapton scrap within 30 m, seen up-sun from 1 m west of it so its
    /// facets catch the low sun.
    static func foilCamera() -> Camera {
        let scraps = ItemLayout.foilScraps(seed: TranquilityConfig().seed)
        let near = scraps.filter { simd_length($0.centre) < 30 && $0.kind == .kapton }
        guard let s = near.max(by: { $0.size < $1.size }) else {
            return C.aimed(x: -12, z: 3, height: 0.7, bearing: 90, pitch: -40, focal: 40, focus: 1)
        }
        return look(from: s.centre + SIMD2(-0.7 - s.size * 1.5, 0.15), height: 0.35 + s.size * 0.9, at: s.centre, focal: 40)
    }
}
