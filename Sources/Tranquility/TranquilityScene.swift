import DemoKit
import Foundation
import Nightfall
import simd

/// Tranquility Base: the Apollo 11 landing site in Mare Tranquillitatis, as a
/// visitor would find it today.
///
/// World frame: see `Site` (X east, Z south, Y up, origin under the descent
/// stage). Built from docs/reference/apollo-11-tranquility-base.md by four generators:
///   - `TerrainBuilder`: the regolith from the lander to the horizon, craters, rocks, tracks.
///   - `LanderBuilder`: the descent stage of "Eagle".
///   - `SurfaceItems`: the flag, the TV camera, the experiments and what the crew threw out.
///   - `VisitorsBuilder`: us, standing at a respectful distance, and our lights at night.
///   - `SkyBuilder`: the sun, the Earth and the stars over an airless world.
struct TranquilityScene: SceneProvider {
    let name = "Tranquility Base — Apollo 11"
    let defaultCamera = TranquilityCameras.defaultName
    let config: TranquilityConfig

    init(config: TranquilityConfig = .fromEnvironment()) {
        self.config = config
    }

    var cameras: [String: Camera] { TranquilityCameras.all(for: config.time) }
    var flythroughStops: [Camera] { TranquilityCameras.flythrough }
    var benchmarkCameras: [String] { ["hero", "lander.ladder", "easep", "ground.bootprint", "overview"] }

    func look(forCamera name: String) -> CameraLook { TranquilityCameras.look(for: name) }

    func configure(settings: inout RenderSettings) { SkyBuilder.configure(settings: &settings, config: config) }

    /// On foot round the site (`TranquilityWalk`): the same map by day and by night.
    func makeWalkWorld() -> WalkWorld? { timed("walk map") { TranquilityWalk.world(terrain: .shared) } }

    func makeScene() throws -> Scene {
        let t0 = Date()
        let scene = Scene()
        let rng = ContentRNG(seed: config.seed)
        let terrain = LunarTerrain.shared

        timed("terrain") { TerrainBuilder.build(scene: scene, config: config, terrain: terrain, rng: rng.fork("terrain")) }
        timed("lander") { LanderBuilder.build(scene: scene, config: config, terrain: terrain, rng: rng.fork("lander")) }
        timed("items") { SurfaceItems.build(scene: scene, config: config, terrain: terrain, rng: rng.fork("items")) }
        timed("visitors") { VisitorsBuilder.build(scene: scene, config: config, terrain: terrain, rng: rng.fork("visitors")) }
        SkyBuilder.apply(to: scene, config: config)

        let tris = scene.meshes.reduce(0) { $0 + $1.triangleCount }
        contentLog(String(format: "built in %.2f s: %d meshes, %d instances, %.2f M triangles, %d area lights, %d textures",
                          Date().timeIntervalSince(t0), scene.meshes.count, scene.instances.count,
                          Double(tris) / 1e6, scene.areaLights.count, scene.textures.count))
        return scene
    }
}
