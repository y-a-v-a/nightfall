import Foundation
import Nightfall
import simd

/// Street-lighting era of the city (reference 4.4).
enum LightingEra: String, CaseIterable, Sendable {
    /// Today: City of LA LED at 4000 K, LA County 2700 K, West Hollywood ~3000 K,
    /// with a minority of older sodium and metal-halide lamps left in the mix.
    case led
    /// 1975–2010: high-pressure sodium (~95 % of City lights), amber.
    case sodium
    /// Shulman's 1960: incandescent and new mercury vapour, far fewer lights,
    /// no Century City or Downtown high-rises (City Hall only).
    case shulman1960 = "1960"
}

/// Night preset for the environment.
enum NightPreset: String, CaseIterable, Sendable {
    /// Clear-but-hazy LA night, ~20 km visibility, near-full moon (the Shulman night).
    case clear
    /// Darker, hazier night: no moon, ~9 km visibility, a thin city-lit marine layer.
    case hazy
}

/// Everything that selects a variant of the scene. Chosen with environment
/// variables so the registry can stay one line: `STAHL_ERA=led|sodium|1960`,
/// `STAHL_NIGHT=clear|hazy`, `STAHL_SEED=<int>`. `STAHL_DEBUG_DIR=<dir>` makes the
/// generators write debug images (maps, plan views) there.
struct StahlConfig: Sendable {
    var seed: UInt64 = 19_600_509
    var era: LightingEra = .led
    var night: NightPreset = .clear
    var debugDirectory: String?

    static func fromEnvironment() -> StahlConfig {
        var c = StahlConfig()
        let env = ProcessInfo.processInfo.environment
        if let e = env["STAHL_ERA"], let era = LightingEra(rawValue: e) { c.era = era }
        if let n = env["STAHL_NIGHT"], let night = NightPreset(rawValue: n) { c.night = night }
        if let s = env["STAHL_SEED"], let v = UInt64(s) { c.seed = v }
        if let d = env["STAHL_DEBUG_DIR"], !d.isEmpty { c.debugDirectory = d }
        return c
    }

    /// Modern high-rises (Century City, the Downtown skyline above City Hall) exist.
    var hasModernSkyline: Bool { era != .shulman1960 }

    func debugPath(_ file: String) -> String? {
        guard let dir = debugDirectory else { return nil }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return (dir as NSString).appendingPathComponent(file)
    }
}

/// Something built by a generator that animates every frame.
protocol ContentRuntime: AnyObject {
    func update(scene: Scene, time: Double)
}

/// Writes a line to stderr (generation timings and notes; stdout is kept for the harness).
func contentLog(_ message: String) {
    FileHandle.standardError.write(("stahl: " + message + "\n").data(using: .utf8)!)
}

/// Times a block and logs it.
func timed<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
    let t0 = Date()
    let r = try body()
    contentLog(String(format: "%@ %.2f s", label, Date().timeIntervalSince(t0)))
    return r
}
