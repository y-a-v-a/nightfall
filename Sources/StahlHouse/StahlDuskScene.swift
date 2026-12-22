import DemoKit
import Foundation
import Nightfall
import simd

/// The Stahl House at dusk: the night scene with the sun low in the west-north-west,
/// so it lights the house, casts the cascaded shadows and colours the haze
/// (`Environment.directionalLight`). Everything else (house, city, lights,
/// cameras) is the night scene's. `--scene stahl-dusk`.
struct StahlDuskScene: SceneProvider {
    let name = "Stahl House — Los Angeles at dusk"
    private let night = StahlScene()

    /// Sun position: 9 May in Los Angeles, about half an hour before sunset.
    static let sunAzimuth: Float = 292
    static let sunAltitude: Float = 5
    /// Sun illuminance at the top of the atmosphere (lux).
    static let sunIlluminance: Float = 128_000
    /// Sky light from a clear dusk sky (horizontal irradiance about 3000 lux),
    /// as irradiance / pi: the fallback for GI rays that miss and for glass and water.
    static let ambient = SIMD3<Float>(0.8, 0.9, 1.1) * (3000 / Float.pi / Float.pi)
    /// The night cameras are exposed for moonlight; dusk needs about this many stops less.
    static let exposureStops: Float = -10

    var defaultCamera: String { night.defaultCamera }

    var cameras: [String: Camera] {
        night.cameras.mapValues { c in
            var c = c
            c.exposureCompensation += Self.exposureStops
            return c
        }
    }

    /// The night's path and benchmark list: the stops' positions and directions are the same.
    var flythroughStops: [Camera] { night.flythroughStops }
    var benchmarkCameras: [String] { night.benchmarkCameras }

    func look(forCamera name: String) -> CameraLook {
        var look = night.look(forCamera: name)
        // Daylight white balance instead of the night's warm-light balance.
        look.whiteBalance = 5600
        return look
    }

    func makeScene() throws -> Scene {
        let scene = try night.makeScene()
        scene.environment.sunDirection = StahlEnvironment.direction(azimuth: Self.sunAzimuth, altitude: Self.sunAltitude)
        scene.environment.sunIlluminance = Self.sunIlluminance
        scene.environment.ambient = Self.ambient
        return scene
    }

    func update(scene: Scene, time: Double) {
        night.update(scene: scene, time: time)
    }

    /// The same house to walk in.
    func makeWalkWorld() -> WalkWorld? { night.makeWalkWorld() }
}
