import DemoKit
import Nightfall
import simd
@testable import StahlHouse
import XCTest

final class HillsTests: XCTestCase {
    let terrain = TerrainModel.shared

    func testHillRoadsDeterministicAndInZone() {
        let a = HillRoads.generate(terrain: terrain, seed: 7)
        let b = HillRoads.generate(terrain: terrain, seed: 7)
        XCTAssertEqual(a.count, b.count)
        XCTAssertEqual(a.map(\.points.count), b.map(\.points.count))
        XCTAssertGreaterThan(a.count, 15)
        XCTAssertEqual(a.first?.name, "woods-drive")
        for road in a.dropFirst() {
            for p in road.points {
                XCTAssertLessThan(simd_length(SIMD2(p.x, p.z)), HillRoads.zoneRadius)
                XCTAssertGreaterThan(simd_distance(SIMD2(p.x, p.z), HillRoads.siteCenter), HillRoads.siteClearance - 1)
            }
        }
    }

    func testRoadCutFlattensTerrain() {
        let roads = HillRoads.generate(terrain: terrain, seed: 7)
        let index = RoadIndex(roads: roads)
        let road = roads[3]
        let p = road.points[road.points.count / 2]
        let adjusted = index.adjust(p.x, p.z, terrain.height(p.x, p.z))
        XCTAssertEqual(adjusted, p.y - 0.15, accuracy: 0.05)
    }

    func testNeighbourhoodBuild() {
        let scene = Scene()
        let config = StahlConfig()
        let rng = ContentRNG(seed: config.seed)
        let result = TerrainBuilder.build(scene: scene, config: config, terrain: terrain, rng: rng)
        let scene2 = Scene()
        let result2 = TerrainBuilder.build(scene: scene2, config: config, terrain: terrain, rng: rng)
        // Deterministic.
        XCTAssertEqual(result.distantLights.count, result2.distantLights.count)
        XCTAssertEqual(scene.meshes.map(\.triangleCount), scene2.meshes.map(\.triangleCount))
        // Counts in sensible ranges: street lamps, porch lights and cars on ~40 km of hill streets.
        XCTAssertGreaterThan(result.distantLights.count, 500)
        XCTAssertLessThan(result.distantLights.count, 6000)
        // Few draws: terrain bands × sectors plus three hillside meshes.
        let draws = scene.instances.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
        XCTAssertLessThan(draws, 110)
        // Nothing lit on the house pad, all lights near the ground they stand on.
        for l in result.distantLights {
            let p = l.position
            let onPad = p.x > TerrainModel.padMin.x && p.x < TerrainModel.padMax.x && p.z > TerrainModel.padMin.y && p.z < TerrainModel.padMax.y
            XCTAssertFalse(onPad)
            XCTAssertLessThan(abs(p.y - terrain.height(p.x, p.z)), 25, "light at \(p), \(l.intensity) cd, size \(l.size)")
        }
        XCTAssertNoThrow(try scene.validate())
    }

    func testVegetationPrimitivesFaceOutward() {
        let blob = Vegetation.blob(center: SIMD3(1, 2, 3), radius: 2, seed: 5)
        for t in stride(from: 0, to: blob.indices.count, by: 3) {
            let a = blob.vertices[Int(blob.indices[t])].position, b = blob.vertices[Int(blob.indices[t + 1])].position
            let c = blob.vertices[Int(blob.indices[t + 2])].position
            let n = simd_cross(b - a, c - a)
            XCTAssertGreaterThanOrEqual(simd_dot(n, (a + b + c) / 3 - SIMD3(1, 2, 3)), -1e-4)
        }
        let box = Shapes.chamferedBox(size: SIMD3(1, 0.5, 2), chamfer: 0.05)
        XCTAssertEqual(box.indices.count / 3, 6 * 2 + 12 * 2 + 8)
        for t in stride(from: 0, to: box.indices.count, by: 3) {
            let a = box.vertices[Int(box.indices[t])].position, b = box.vertices[Int(box.indices[t + 1])].position
            let c = box.vertices[Int(box.indices[t + 2])].position
            XCTAssertGreaterThan(simd_dot(simd_cross(b - a, c - a), (a + b + c) / 3), 0)
        }
    }
}
