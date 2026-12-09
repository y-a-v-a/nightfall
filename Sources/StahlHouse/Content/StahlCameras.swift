import DemoKit
import Foundation
import Nightfall
import simd

/// Named viewpoints of the `stahl` scene. Positions are given in the house
/// (reference) frame and converted with `Site.world`. Every preset carries a
/// real exposure; EV100 = log2(N² / t · 100 / ISO) is noted beside each.
enum StahlCameras {
    static let defaultName = "shulman"

    /// The flythrough path (`SceneProvider.flythroughStops`): the terrace, across the pool,
    /// the glass corner of the living room, then up and out over the city.
    static let flythrough = ["terrace", "pool", "shulman", "interior", "house", "aerial"]

    /// The cameras `--bench` times by default: every real view (not the views for checking
    /// the model).
    static let benchmark = ["shulman", "pool", "interior", "terrace", "house", "aerial", "grid", "skyline"]

    /// White balance (K) each camera is rendered at (applied through `look(for:)`). The
    /// renderer's default is 6500 K; hero cameras use 3200-3800 K so incandescent reads
    /// warm-neutral and the city keeps its mix of 2700 K, 4000 K and sodium.
    /// Views of the city alone use 4600 K: the city-lit haze is a warm ~3000 K mix, and at
    /// 3800 K it turned a flat mauve-grey; at 4600 K it stays the warm brown-grey of night
    /// photographs of the basin. The terrace sits between (pool and city in one frame).
    /// `--set whiteBalance=<K>` still overrides it.
    static let whiteBalance: [String: Float] = [
        "shulman": 3400, "terrace": 4000, "pool": 3600, "interior": 3300, "house": 3600,
        "skyline": 4600, "grid": 4600, "aerial": 4600, "hills": 4600, "overview": 4600,
    ]

    /// The per-shot presentation settings of a named camera.
    static func look(for name: String) -> CameraLook {
        var look = CameraLook()
        look.whiteBalance = whiteBalance[name]
        if name == "shulman" {
            // Shulman's frame is a double exposure (reference 3): the city exposed for minutes with
            // the room dark, then the room lit by flash. One extra stop on everything beyond ~40 m
            // gives the print's balance: the room in the mid-tones, the city bright, and the haze
            // band over the horizon luminous instead of three stops under middle grey.
            look.farExposure = 1.0
            look.farExposureStart = 40
            look.farExposureEnd = 400
        }
        return look
    }

    /// How exposures were chosen: a photographer meters the lit interior and the lamp-lit
    /// terrace, not the sky. EV100 2.5-3 puts the interior ceiling about a stop over middle
    /// grey (middle grey = 0.216 * 2^EV nits: 1.2 nits at EV 2.5, 1.7 nits at EV 3), floors and
    /// furniture in the mid-tones and shadows, the night sky 5+ stops under, and the city
    /// as crisp points well above middle grey.
    /// Views of the city alone (skyline, grid, aerial) have no lit room to meter, so they are
    /// exposed like night cityscapes, about EV100 1.5-2: the city-lit haze at the horizon
    /// (~0.2 nits, a Bortle 9 horizon) then sits ~2 stops under middle grey and reads as a
    /// glowing band instead of black. The terrace splits the difference (pool lamp in frame).

    /// Camera at reference-frame `eye`, looking along compass `bearing` (degrees) with `pitch` (degrees, + up).
    static func aimed(eye: SIMD3<Float>, bearing: Float, pitch: Float, focal: Float,
                      sensor: SIMD2<Float> = SIMD2(36, 24), aperture: Float, shutter: Float, iso: Float,
                      focus: Float) -> Camera {
        var c = Camera(position: Site.world(eye))
        c.setYawPitch(yaw: -bearing * .pi / 180, pitch: pitch * .pi / 180)
        c.focalLength = focal
        c.sensorSize = sensor
        c.aperture = aperture
        c.shutter = shutter
        c.iso = iso
        c.focusDistance = focus
        c.nearPlane = 0.05
        return c
    }

    /// Camera at reference-frame `eye` looking at reference-frame `target`.
    static func looking(eye: SIMD3<Float>, at target: SIMD3<Float>, focal: Float, aperture: Float, shutter: Float,
                        iso: Float, focus: Float? = nil) -> Camera {
        var c = Camera.lookingAt(eye: Site.world(eye), target: Site.world(target))
        c.focalLength = focal
        c.aperture = aperture
        c.shutter = shutter
        c.iso = iso
        c.focusDistance = focus ?? simd_distance(eye, target)
        return c
    }

    static var all: [String: Camera] {
        var cams: [String: Camera] = [:]

        // Shulman, 9 May 1960 (reference 3): X −0.3, Y 1.43, Z 9.6 on the west terrace beside the
        // kitchen, heading 175°, level, 66° horizontal field of view: a 4×5 view camera (sheet
        // image area 120 × 96 mm) with a 92 mm lens at f/32, which keeps everything from ~1.3 m
        // to infinity sharp, as in the print. Shulman's 7-minute exposure (EV100 1.3) went with a
        // flash for the interior and film reciprocity failure. One modern exposure of this scene
        // is 3 minutes: f/32, 180 s, ISO 100 → EV100 = log2(1024 / 180) ≈ 2.5. (If a motion-blur pass ever
        // reads `shutter`, clamp it; this is a still photograph of a static scene.)
        // Eye at X −0.12 instead of the reference's −0.3: 18 cm east puts the nearest column
        // (grid 0 / 12.19, 2.6 m away) 2.3° right of the axis, as in the print, instead of
        // 1.6° left; everything beyond 10 m moves by under 1°, so the solved framing holds.
        cams["shulman"] = aimed(eye: SIMD3(-0.12, 1.43, 9.6), bearing: 175, pitch: 0, focal: 92,
                                sensor: SIMD2(120, 96), aperture: 32, shutter: 180, iso: 100, focus: 12)

        // Standing on the entry walk by the pool, looking south over the water to the city.
        // 24 mm, f/4, 1/2 s, ISO 800: EV100 = log2(16 · 2 / 8) = 2.0.
        cams["terrace"] = aimed(eye: SIMD3(-8.2, 1.65, 7.6), bearing: 188, pitch: -7, focal: 24,
                                aperture: 4, shutter: 1.0 / 2, iso: 800, focus: 8)

        // Low over the pool's west block, looking back north-east at both wings and their reflection.
        // 20 mm, f/4, 1/3 s, ISO 800: EV100 = log2(16 · 3 / 8) ≈ 2.6.
        cams["pool"] = looking(eye: SIMD3(-12.4, 0.32, 15.4), at: SIMD3(-1.5, 1.4, 8.0), focal: 20,
                               aperture: 4, shutter: 1.0 / 3, iso: 800)

        // Inside the living room by the fireplace planter, looking out through the south-west glass corner.
        // 24 mm, f/2.8, 1/4 s, ISO 400: EV100 = log2(7.84 · 4 / 4) ≈ 2.97 (the room is lit).
        cams["interior"] = aimed(eye: SIMD3(5.2, 1.3, 15.0), bearing: 214, pitch: -4, focal: 24,
                                 aperture: 2.8, shutter: 1.0 / 4, iso: 400, focus: 5)

        // Downtown from the pool terrace's south edge: Wilshire Grand at bearing 118.9°, 11.6 km,
        // its top 0.9° above level. 200 mm, f/5.6, 2 s, ISO 400: EV100 = log2(31.4 / 8) ≈ 1.97.
        cams["skyline"] = aimed(eye: SIMD3(0.2, 1.6, 17.2), bearing: 117.5, pitch: -0.6, focal: 200,
                                aperture: 5.6, shutter: 2, iso: 400, focus: 11_000)

        // Straight down N. Sweetzer Ave (X ≈ +15, due south): the avenue's lights converge at the horizon.
        // 135 mm from the east edge of the living wing's roof line. f/4, 1 s, ISO 400: EV100 = 2.0;
        // the blocks between the boulevards stay dark, the haze over them glows.
        cams["grid"] = aimed(eye: SIMD3(12.0, 1.7, 22.0), bearing: 180.2, pitch: -2.4, focal: 135,
                             aperture: 4, shutter: 1, iso: 400, focus: 3000)

        // A drone over the hillside north-west of the house, looking south-east (bearing 147°).
        // The house and its lit pool sit in the lower right, cantilevered over the basin; the
        // north-south boulevards (La Cienega, Fairfax, La Brea) run to their vanishing point at
        // bearing 180°, 33° right of centre; Downtown (Wilshire Grand at 118.9°, 11.6 km) stands
        // on the horizon at the left edge, 28° left. 24 mm: 74° across, enough for both.
        // f/2.8, 2/3 s, ISO 400: EV100 = log2(7.84 · 1.5 / 4) ≈ 1.56.
        cams["aerial"] = aimed(eye: SIMD3(-29, 33, -39), bearing: 147, pitch: -15, focal: 24,
                               aperture: 2.8, shutter: 2.0 / 3, iso: 400, focus: 55)

        // Three-quarter exterior of the whole house from the pool side (south-west, a little above the terrace).
        // 24 mm, f/4, 1/3 s, ISO 1600: EV100 = log2(16 · 3 / 16) ≈ 1.6 (outside; the house glows).
        cams["house"] = looking(eye: SIMD3(-24, 5.5, 27), at: SIMD3(-4, 1.0, 8.5), focal: 24,
                                aperture: 4, shutter: 1.0 / 3, iso: 1600)

        // Debug: from the living wing's east edge across the hillside and its neighbours (east-south-east).
        // 35 mm, f/2.8, 1/4 s, ISO 1600: EV100 ≈ 0.97.
        cams["hills"] = aimed(eye: SIMD3(7.5, 1.7, 12), bearing: 112, pitch: -9, focal: 35,
                              aperture: 2.8, shutter: 1.0 / 4, iso: 1600, focus: 200)

        // Debug: under the cantilevered living room, looking up at its concrete beams.
        cams["cantilever"] = looking(eye: SIMD3(-6, -4, 40), at: SIMD3(2, -0.5, 18), focal: 24,
                                     aperture: 2.8, shutter: 1.0 / 4, iso: 1600)
        // Debug: straight down on the house plan (50 mm from 120 m).
        cams["plan"] = looking(eye: SIMD3(-6, 120, 10), at: SIMD3(-6, 0, 10.01), focal: 50,
                               aperture: 4, shutter: 1.0 / 4, iso: 1600)
        // Debug: any viewpoint from DBG_EYE / DBG_AT ("x,y,z" in the house frame) and DBG_F (mm).
        let env = ProcessInfo.processInfo.environment
        func vec(_ s: String?) -> SIMD3<Float>? {
            guard let p = s?.split(separator: ",").compactMap({ Float($0) }), p.count == 3 else { return nil }
            return SIMD3(p[0], p[1], p[2])
        }
        if let eye = vec(env["DBG_EYE"]), let at = vec(env["DBG_AT"]) {
            cams["debug"] = looking(eye: eye, at: at, focal: Float(env["DBG_F"] ?? "") ?? 24,
                                    aperture: 2.8, shutter: 1.0 / 4, iso: 1600)
        }

        // High and far, for checking the layout of the city and terrain. 24 mm, f/2.8, 1 s, ISO 800:
        // EV100 = log2(7.84 / 8) ≈ −0.03.
        cams["overview"] = looking(eye: SIMD3(6000, 22000, -9000), at: SIMD3(0, -240, 14000), focal: 24,
                                   aperture: 2.8, shutter: 1, iso: 800, focus: 20000)
        return cams
    }
}
