import DemoKit
import Foundation
import Nightfall
import simd

/// What the city generator returns.
struct CityResult {
    /// Rendered as sprites by DistantLightsPass.
    var distantLights: [DistantLight] = []
    /// Not rendered; only splatted into the city emission map (e.g. lit facades that are geometry).
    var emissionOnlyLights: [DistantLight] = []
    /// Animated parts (aircraft), or nil.
    var runtime: ContentRuntime?
}

/// Los Angeles from the foot of the hills to the horizon.
///
/// Pipeline (all deterministic for a given seed, parallel by road / block / feature):
///   1. `RoadNetwork`: the named boulevards and avenues at the reference's offsets, freeways,
///      and the generated grid of four domains (central N–S grid, Westside, Downtown, Century City).
///   2. Lights along every road (`CityStreetLights`), at arterial crossings, inside blocks
///      (`CityBlockLights`), and at special places (`CityFeatures`).
///   3. Buildings (`CityBuildings`): low-rise blocks within 3.2 km as geometry, towers and
///      landmarks, mid-rise scatter; beacons on top.
///   4. Aircraft (`CityAircraft`), animated in `update`.
enum CityBuilder {
    /// The light set without any scene (also used by the tests).
    struct Lights {
        var network: RoadNetwork
        var list: CityLightList
    }

    static func generateLights(config: StahlConfig, terrain: TerrainModel) -> Lights {
        let network = RoadNetwork.build(era1960: config.era == .shulman1960)
        let mask = CityMask(terrain: terrain, network: network, era: config.era)
        let ctx = CityStreetLights.Context(mask: mask, terrain: terrain, era: config.era, seed: config.seed)

        // Roads: one task per road.
        let roads = network.roads
        var roadLights = [CityLightList](repeating: CityLightList(), count: roads.count)
        roadLights.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: roads.count) { i in
                base[i] = CityStreetLights.lights(for: roads[i], index: i, ctx: ctx)
            }
        }
        // Blocks: chunks of 256.
        let blocks = network.blocks
        let chunk = 256
        let blockTasks = (blocks.count + chunk - 1) / chunk
        var blockLights = [CityLightList](repeating: CityLightList(), count: blockTasks)
        blockLights.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: blockTasks) { t in
                var out = CityLightList()
                for i in (t * chunk)..<min(blocks.count, (t + 1) * chunk) {
                    out.append(CityBlockLights.lights(for: blocks[i], index: i, ctx: ctx))
                }
                base[t] = out
            }
        }
        let crossings = CityStreetLights.arterialCrossings(roads)
        let intersections = CityStreetLights.intersectionLights(crossings, ctx: ctx)
        let features = CityFeatures.all(ctx: ctx)

        var all = CityLightList()
        let total = roadLights.reduce(0) { $0 + $1.count } + blockLights.reduce(0) { $0 + $1.count }
            + intersections.count + features.reduce(0) { $0 + $1.count }
        all.lights.reserveCapacity(total)
        all.categories.reserveCapacity(total)
        for l in roadLights { all.append(l) }
        for l in blockLights { all.append(l) }
        all.append(intersections)
        for l in features { all.append(l) }
        return Lights(network: network, list: all)
    }

    static func build(scene: Scene, config: StahlConfig, terrain: TerrainModel, rng: ContentRNG) -> CityResult {
        _ = rng   // all randomness is hashed from config.seed so parallel generation is order-independent
        let t0 = Date()
        var lights = generateLights(config: config, terrain: terrain)
        let t1 = Date()
        let buildings = CityBuildings.build(scene: scene, network: lights.network, mask: CityMask(terrain: terrain, network: lights.network, era: config.era),
                                            terrain: terrain, config: config)
        lights.list.append(buildings.lights)
        let t2 = Date()
        let aircraft = CityAircraft.build(scene: scene, config: config)

        // Statistics.
        var counts = [Int](repeating: 0, count: CityLightCategory.allCases.count)
        for c in lights.list.categories { counts[Int(c.rawValue)] += 1 }
        let summary = CityLightCategory.allCases.filter { counts[Int($0.rawValue)] > 0 }
            .map { "\($0)=\(counts[Int($0.rawValue)])" }.joined(separator: " ")
        contentLog(String(format: "city: %d roads, %d blocks, %d lights (%.2f s), buildings %d tris (%.2f s); %@",
                          lights.network.roads.count, lights.network.blocks.count, lights.list.count, t1.timeIntervalSince(t0),
                          buildings.triangles, t2.timeIntervalSince(t1), summary))

        // Debug: STAHL_CITY_ONLY=streetLight,traffic keeps only the named categories (for judging one class at a time).
        if let only = ProcessInfo.processInfo.environment["STAHL_CITY_ONLY"] {
            let keep = Set(only.split(separator: ",").map(String.init))
            let kept = zip(lights.list.lights, lights.list.categories).filter { keep.contains("\($0.1)") }.map(\.0)
            contentLog("city: STAHL_CITY_ONLY=\(only) keeps \(kept.count) lights")
            return CityResult(distantLights: kept, emissionOnlyLights: buildings.emissionOnly, runtime: aircraft)
        }
        return CityResult(distantLights: lights.list.lights, emissionOnlyLights: buildings.emissionOnly, runtime: aircraft)
    }
}
