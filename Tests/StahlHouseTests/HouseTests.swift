import DemoKit
import Nightfall
import simd
@testable import StahlHouse
import XCTest

final class HouseTests: XCTestCase {
    private func build() -> Scene {
        let scene = Scene()
        _ = HouseBuilder.build(scene: scene, config: StahlConfig(), rng: ContentRNG(seed: 1))
        return scene
    }

    /// World-space bounds of the named instance's mesh, in the reference frame (floor = 0).
    private func bounds(_ scene: Scene, _ name: String) -> AABB? {
        guard let inst = scene.instances.first(where: { $0.name == name }) else { return nil }
        let b = scene.meshes[inst.mesh.index].bounds.transformed(by: inst.transform)
        return AABB(min: b.min - Site.origin, max: b.max - Site.origin)
    }

    func testDeterministic() {
        let a = build(), b = build()
        XCTAssertEqual(a.meshes.count, b.meshes.count)
        for (ma, mb) in zip(a.meshes, b.meshes) {
            XCTAssertEqual(ma.vertices.count, mb.vertices.count, ma.name)
            XCTAssertEqual(ma.indices, mb.indices, ma.name)
            let sa = ma.vertices.reduce(SIMD3<Float>.zero) { $0 + $1.position }
            let sb = mb.vertices.reduce(SIMD3<Float>.zero) { $0 + $1.position }
            XCTAssertEqual(sa, sb, ma.name)
        }
        XCTAssertEqual(a.areaLights.count, b.areaLights.count)
    }

    func testCountsWithinBudget() throws {
        let scene = build()
        try scene.validate()
        let names = Set(scene.instances.map(\.name))
        for n in ["house.structure", "house.site", "house.interior", "house.glass", "house.emitters", "house.flames"] {
            XCTAssertTrue(names.contains(n), n)
        }
        let draws = scene.instances.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
        // ~46 today: one draw per material per instance (props and fire added brass, char, embers,
        // succulent, concrete and vinyl).
        XCTAssertLessThanOrEqual(draws, 52)
        XCTAssertGreaterThanOrEqual(scene.areaLights.count, 12)
        XCTAssertLessThanOrEqual(scene.areaLights.count, 25)
        let tris = scene.meshes.reduce(0) { $0 + $1.triangleCount }
        XCTAssertGreaterThan(tris, 30_000)
        XCTAssertLessThan(tris, 2_000_000)
        XCTAssertEqual(scene.waterSurfaces.count, 1)
        // Glass is forward shaded and kept out of shadow maps and the ray-tracing scene.
        let glass = try XCTUnwrap(scene.instances.first { $0.name == "house.glass" })
        XCTAssertFalse(glass.flags.contains(.rayTraced))
        XCTAssertTrue(scene.meshes[glass.mesh.index].submeshes.allSatisfy { scene.materials[$0.material.index].shadingModel == .glass })
    }

    func testFrameOnTheGrid() {
        for (p, _) in HouseStructure.columnPositions {
            XCTAssertTrue(HouseLayout.xLines.contains { abs($0 - p.x) < 1e-3 }, "column x \(p.x)")
            XCTAssertTrue(HouseLayout.zLines.contains { abs($0 - p.y) < 1e-3 }, "column z \(p.y)")
        }
        XCTAssertEqual(HouseLayout.bay, 20 * 0.3048, accuracy: 1e-4)
        XCTAssertEqual(HouseLayout.glassHead, 2.44, accuracy: 1e-6)
        XCTAssertEqual(HouseLayout.ceiling, 2.745, accuracy: 1e-3)
        // Every beam runs on a column line.
        for (a, b) in HouseStructure.beamLines {
            if abs(a.x - b.x) < 1e-4 { XCTAssertTrue(HouseLayout.xLines.contains { abs($0 - a.x) < 1e-3 }) }
            else { XCTAssertTrue(HouseLayout.zLines.contains { abs($0 - a.y) < 1e-3 }) }
        }
    }

    func testRoofExtentsAndHeights() throws {
        let scene = build()
        let s = try XCTUnwrap(bounds(scene, "house.structure"))
        // Roof outline (reference 2.4): X −18.29 → +6.71, Z 0 → 23.47, plus the 12 mm fascia
        // (the west edge moved out to −18.40 to cover the carport column; see HouseLayout).
        XCTAssertEqual(s.min.x, -18.40, accuracy: 0.05)
        XCTAssertEqual(s.max.x, 6.71, accuracy: 0.05)
        XCTAssertEqual(s.max.z, 23.47, accuracy: 0.05)
        XCTAssertEqual(s.min.z, -0.10, accuracy: 0.05)
        // Top of the roof ~2.95 m (fascia gravel stop slightly above); the flue stack rises above that.
        XCTAssertGreaterThan(s.max.y, 2.95)
        XCTAssertEqual(s.min.y, -0.002, accuracy: 0.01)
    }

    func testGlassPanes() {
        let panes = HouseGlazing.panes()
        // Two panels per bay, one in each half bay and in the narrow east bay by the core.
        XCTAssertEqual(panes.count, 17)
        for (c, w, h) in panes {
            XCTAssertLessThan(c.y + h / 2, HouseLayout.glassHead)
            XCTAssertGreaterThan(h, 2.1)
            XCTAssertGreaterThan(w, 0.75)   // the narrow fixed pane beside the NE core is ~0.8 m
            XCTAssertLessThan(w, 3.1)
        }
    }

    func testPool() throws {
        XCTAssertEqual(HouseLayout.poolDepth(HouseLayout.deepPoint), 2.74, accuracy: 1e-4)
        XCTAssertEqual(HouseLayout.poolDepth(SIMD2(-1.8, 10.5)), 0.61, accuracy: 0.02)
        let scene = build()
        let site = try XCTUnwrap(bounds(scene, "house.site"))
        // Deepest pool floor: water level −0.15 minus 2.74 m (and the wall's 2 cm overlap).
        XCTAssertEqual(site.min.y, HouseLayout.waterLevel - HouseLayout.deepDepth - 0.02, accuracy: 0.05)
        // The pool sits inside the terrain's pool hole and the pad.
        for r in HouseLayout.waterRects {
            XCTAssertGreaterThanOrEqual(r.min.x - HouseLayout.lip, TerrainModel.poolHoleMin.x)
            XCTAssertLessThanOrEqual(r.max.x + HouseLayout.lip, TerrainModel.poolHoleMax.x)
            XCTAssertGreaterThanOrEqual(r.min.y - HouseLayout.lip, TerrainModel.poolHoleMin.y)
            XCTAssertLessThanOrEqual(r.max.y + HouseLayout.lip, TerrainModel.poolHoleMax.y)
        }
        XCTAssertEqual(HouseLayout.padMin, TerrainModel.padMin)
        XCTAssertEqual(HouseLayout.padMax, TerrainModel.padMax)
    }

    func testLights() {
        let scene = build()
        let spheres = scene.areaLights.filter { if case .sphere(let r) = $0.shape { return r == HouseLayout.globeRadius }; return false }
        XCTAssertEqual(spheres.count, 3)
        for l in spheres {
            XCTAssertEqual(l.transform.translation.y, Site.floorElevation + HouseLayout.globeCentreY, accuracy: 1e-3)
            XCTAssertEqual(l.shadowMode, .cached)
            // ~1,700 lm from a 0.25 m opal sphere.
            XCTAssertEqual(l.luminance, 1700 / (4 * .pi * .pi * 0.0625), accuracy: 1)
        }
        XCTAssertEqual(scene.areaLights.filter { if case .rect = $0.shape { return true }; return false }.count, 1)
        XCTAssertNotNil(scene.areaLights.first { if case .rect = $0.shape { return $0.texture != nil }; return false })
    }

    func testFireFlickerStaysNearOne() {
        for i in 0..<200 {
            let f = HouseRuntime.flicker(Double(i) * 0.037)
            XCTAssertGreaterThan(f, 0.6)
            XCTAssertLessThan(f, 1.4)
        }
    }
}
