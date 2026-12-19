import DemoKit
import Foundation
import Nightfall
import simd

/// The Stahl House (Case Study House #22) and Los Angeles at night.
///
/// World frame: see `Site` (X east, Z south, Y = metres above sea level; the
/// reference origin is at (0, 240, 0)). Built from
/// docs/reference/stahl-house-and-la.md by four generators:
///   - `HouseBuilder`: the house, pool, terraces, interior, its lights (reference frame → world).
///   - `TerrainBuilder`: the ground from the house to the horizon, vegetation, the
///     neighbouring hillside houses and hill streets (0–1.5 km).
///   - `CityBuilder`: Los Angeles from the foot of the hills to the horizon: roads, distant
///     lights, buildings, aircraft.
///   - `CityEmissionMap`: the top-down emission map that drives sky glow and fog, from all lights.
struct StahlScene: SceneProvider {
    let name = "Stahl House — Los Angeles at night"
    let defaultCamera = StahlCameras.defaultName
    let config: StahlConfig

    /// Holds the animated parts between `makeScene` and `update` (the provider is a value type).
    private final class State {
        var runtimes: [ContentRuntime] = []
    }
    private let state = State()

    init(config: StahlConfig = .fromEnvironment()) {
        self.config = config
    }

    var cameras: [String: Camera] { StahlCameras.all }

    func look(forCamera name: String) -> CameraLook { StahlCameras.look(for: name) }

    var flythroughStops: [Camera] {
        let all = cameras
        return StahlCameras.flythrough.compactMap { all[$0] }
    }

    var benchmarkCameras: [String] { StahlCameras.benchmark }

    func makeScene() throws -> Scene {
        let t0 = Date()
        let scene = Scene()
        let rng = ContentRNG(seed: config.seed)
        let terrain = TerrainModel.shared

        let house = timed("house") { HouseBuilder.build(scene: scene, config: config, rng: rng.fork("house")) }
        let ground = timed("terrain") { TerrainBuilder.build(scene: scene, config: config, terrain: terrain, rng: rng.fork("terrain")) }
        let city = timed("city") { CityBuilder.build(scene: scene, config: config, terrain: terrain, rng: rng.fork("city")) }

        var lights = city.distantLights
        lights.append(contentsOf: ground.distantLights)
        scene.distantLights = lights

        scene.environment = StahlEnvironment.make(config.night, era: config.era)
        timed("emission map") {
            CityEmissionMap.apply(to: scene, lights: lights, extra: ground.emissionOnlyLights + city.emissionOnlyLights,
                                  config: config)
        }
        state.runtimes = [house.runtime, city.runtime].compactMap { $0 }

        let tris = scene.meshes.reduce(0) { $0 + $1.triangleCount }
        let draws = scene.instances.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
        contentLog(String(format: "built in %.2f s: %d meshes, %d instances, %d submesh draws (max), %.2f M triangles, %d area lights, %d distant lights, %d textures",
                          Date().timeIntervalSince(t0), scene.meshes.count, scene.instances.count, draws,
                          Double(tris) / 1e6, scene.areaLights.count, scene.distantLights.count, scene.textures.count))
        return scene
    }

    /// On foot: the terraces, the pool's edge, the living room and the bedrooms (`HouseWalk`).
    func makeWalkWorld() -> WalkWorld? { HouseWalk.makeWorld() }

    func update(scene: Scene, time: Double) {
        // `--set freeze=1`: everything held at time 0, stars steady.
        let t = contentAnimationFrozen ? 0 : time
        if contentAnimationFrozen { scene.environment.stars.twinkle = 0 }
        for r in state.runtimes { r.update(scene: scene, time: t) }
    }
}
