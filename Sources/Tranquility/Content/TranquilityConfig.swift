import Foundation
import Nightfall
import simd

/// The lighting the site is shown in.
enum SiteTime: String, CaseIterable, Sendable {
    /// The morning of the moonwalk, 21 July 1969 02:56 UTC: the sun 14° up in
    /// the east, a gibbous Earth high in the west, a black sky.
    case day
    /// Two weeks later in the lunar night: no sun, a nearly full Earth lighting
    /// the plain (about 13 lux, bluish), stars, and the visitors' work lights.
    case night
}

/// Selects a variant of the scene, from environment variables so the registry
/// stays one line: `TRANQ_TIME=day|night`, `TRANQ_SUN=<elevation in degrees>`,
/// `TRANQ_SEED=<int>`, `TRANQ_DEBUG_DIR=<dir>` (generators write debug images there).
struct TranquilityConfig: Sendable {
    var seed: UInt64 = 19_690_720
    var time: SiteTime = .day
    /// Sun elevation (degrees) for `.day`; 14.09 at the first step.
    var sunElevation: Float = 14.09
    var debugDirectory: String?

    static func fromEnvironment() -> TranquilityConfig {
        var c = TranquilityConfig()
        let env = ProcessInfo.processInfo.environment
        if let t = env["TRANQ_TIME"], let time = SiteTime(rawValue: t) { c.time = time }
        if let s = env["TRANQ_SUN"], let v = Float(s), v > 0, v <= 90 { c.sunElevation = v }
        if let s = env["TRANQ_SEED"], let v = UInt64(s) { c.seed = v }
        if let d = env["TRANQ_DEBUG_DIR"], !d.isEmpty { c.debugDirectory = d }
        return c
    }

    /// Unit vector towards the sun (azimuth 88.84°, almost due east). Below the horizon at night.
    var sunDirection: SIMD3<Float> {
        Site.sky(azimuth: 88.84, elevation: time == .day ? sunElevation : -40)
    }

    /// Unit vector towards the Earth: 59° up in the west. It hardly moves in the lunar sky.
    var earthDirection: SIMD3<Float> { Site.sky(azimuth: 272.96, elevation: 59.09) }

    func debugPath(_ file: String) -> String? {
        guard let dir = debugDirectory else { return nil }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return (dir as NSString).appendingPathComponent(file)
    }
}
