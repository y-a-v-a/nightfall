import DemoKit
import Foundation
import Nightfall
import simd

/// The rotunda of the Guggenheim Museum in New York after closing time, with
/// an exhibition in the manner of Dan Flavin as its only light: a pair of
/// coloured fluorescent tubes in every bay of the ramp, a pink column from the
/// floor to the dome, and three works on the ground floor.
///
/// World frame and measurements: `Rotunda`. Built by two generators:
///   - `RotundaBuilder`: the ramp, walls, lift core, ground floor and dome.
///   - `Exhibition` / `FlavinBuilder`: the fixtures, their tubes and their light.
struct GuggenheimScene: SceneProvider {
    let name = "Guggenheim — fluorescent light"
    let defaultCamera = GuggenheimCameras.defaultName

    var cameras: [String: Camera] { GuggenheimCameras.all }
    var flythroughStops: [Camera] { GuggenheimCameras.flythrough }
    var benchmarkCameras: [String] { ["rotunda", "spiral", "ramp", "across", "top"] }

    func look(forCamera name: String) -> CameraLook { GuggenheimCameras.look(for: name) }

    func configure(settings: inout RenderSettings) {
        // No sun or moon reaches the room: nothing for the cascades to do.
        settings.shadows.maxDistance = 60
    }

    func makeWalkWorld() -> WalkWorld? { GuggenheimWalk.world(exhibition: Exhibition.build()) }

    func makeScene() throws -> Scene {
        let t0 = Date()
        let scene = Scene()
        let materials = RotundaBuilder.makeMaterials(scene: scene)
        timed("rotunda") { RotundaBuilder.build(scene: scene, materials: materials) }
        timed("exhibition") { Exhibition.build().add(to: scene) }

        // Night, and a closed room: no sky light, no haze, nothing but the tubes.
        var env = Environment.airless(planetRadius: 6_360_000)
        env.stars.luminance = 0
        scene.environment = env

        let tris = scene.meshes.reduce(0) { $0 + $1.triangleCount }
        contentLog(String(format: "built in %.2f s: %d meshes, %d instances, %.2f M triangles, %d area lights, %d textures",
                          Date().timeIntervalSince(t0), scene.meshes.count, scene.instances.count,
                          Double(tris) / 1e6, scene.areaLights.count, scene.textures.count))
        return scene
    }
}
