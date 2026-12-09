import DemoKit
import Foundation
import Nightfall
import simd

/// Tranquility Base: the Apollo 11 landing site in Mare Tranquillitatis,
/// 20 July 1969.
///
/// PLACEHOLDER content that proves the DemoKit shell works for a second app:
/// a flat grey plain, a 4 m box where the lunar module will stand, and the
/// morning sun low in the east. No air: a black sky, no fog, no clouds.
///
/// World frame: +X east, +Z south, +Y up, metres; the origin is the landing point.
struct TranquilityScene: SceneProvider {
    let name = "Tranquility Base — Apollo 11"
    let defaultCamera = "hero"

    /// The sun stands 14° above the eastern horizon.
    static let sunElevation: Float = 14
    /// Sunlight at the Moon (lux); with no air this is also what reaches the ground.
    static let sunIlluminance: Float = 128_000
    /// Plain size (m) and the lunar module stand-in's edge (m).
    static let groundSize: Float = 200
    static let boxSize: Float = 4

    var cameras: [String: Camera] {
        [
            "hero": Self.camera(eye: SIMD3(12, 1.7, 14), target: SIMD3(0, 1.5, 0), focal: 35),
            "overview": Self.camera(eye: SIMD3(60, 45, 60), target: SIMD3(0, 0, 0), focal: 35),
        ]
    }

    /// Hero, round to the west of the box (into the sun), then up to the overview.
    var flythroughStops: [Camera] {
        let c = cameras
        return [c["hero"]!, Self.camera(eye: SIMD3(-20, 1.2, 6), target: SIMD3(0, 2, 0), focal: 35), c["overview"]!]
    }

    /// Daylight exposure: f/8, 1/250 s, ISO 100 (EV100 ≈ 14, close to "sunny 16").
    static func camera(eye: SIMD3<Float>, target: SIMD3<Float>, focal: Float) -> Camera {
        var c = Camera.lookingAt(eye: eye, target: target)
        c.focalLength = focal
        c.aperture = 8
        c.shutter = 1.0 / 250.0
        c.iso = 100
        c.focusDistance = simd_distance(eye, target)
        return c
    }

    func makeScene() throws -> Scene {
        let scene = Scene()
        let regolith = scene.add(Material(name: "regolith", baseColor: SIMD3(0.12, 0.12, 0.12), roughness: 0.95))
        let standIn = scene.add(Material(name: "lunar module stand-in", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))

        let ground = MeshBuilder.plane(size: SIMD2(Self.groundSize, Self.groundSize), segments: SIMD2(8, 8))
        scene.addInstance(of: scene.add(ground.mesh(name: "ground", material: regolith)), name: "ground")
        let box = MeshBuilder.box(size: SIMD3(repeating: Self.boxSize))
        scene.addInstance(of: scene.add(box.mesh(name: "lunar module", material: standIn)),
                          transform: simd_float4x4(translation: SIMD3(0, Self.boxSize / 2, 0)), name: "lunar module")

        var env = Environment()
        let h = Self.sunElevation * .pi / 180
        env.sunDirection = SIMD3(cos(h), sin(h), 0)   // due east
        env.sunIlluminance = Self.sunIlluminance
        env.moon.illuminance = 0
        env.atmosphere.rayleighScale = 0
        env.atmosphere.mieScale = 0
        env.atmosphere.ozoneScale = 0
        env.atmosphere.skyGlow = .zero
        env.clouds.coverage = 0
        env.fog.density = 0
        env.ambient = .zero
        scene.environment = env
        return scene
    }
}
