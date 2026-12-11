import DemoKit
import Nightfall
import simd
@testable import Tranquility
import XCTest

/// The descent stage: dimensions from reference section 7, pads on the ground,
/// budgets and determinism.
final class LanderTests: XCTestCase {
    private func build(seed: UInt64 = 1) -> (Scene, LanderBuilder.Result) {
        let scene = Scene()
        let r = LanderBuilder.make(scene: scene, config: TranquilityConfig(), terrain: .shared, rng: ContentRNG(seed: seed))
        return (scene, r)
    }

    private func world(_ p: SIMD3<Float>) -> SIMD3<Float> {
        let w = Site.landerToWorld * SIMD4(p, 1)
        return SIMD3(w.x, w.y, w.z)
    }

    // MARK: Dimensions

    func testBodyDimensions() {
        // 27 in half axial face, beam ends 81 in from the centre.
        XCTAssertEqual(LanderLayout.halfAxialFace * 2, 1.372, accuracy: 0.005)
        XCTAssertEqual(LanderLayout.beamEnd, 2.057, accuracy: 0.005)
        XCTAssertEqual(LanderLayout.octagon.count, 8)
        XCTAssertEqual(LanderLayout.upperDeck, 3.2, accuracy: 0.05)
        // Width across opposite axial faces is 2 × beamEnd (the octagon's axial faces sit at the beam ends).
        for k in stride(from: 0, to: 8, by: 2) {
            let n3 = LanderLayout.faceNormal(k), n = SIMD2(n3.x, n3.z)
            let a = LanderLayout.octagon[k], b = LanderLayout.octagon[(k + 1) % 8]
            XCTAssertEqual(simd_dot((a + b) * 0.5, n), LanderLayout.beamEnd, accuracy: 0.01)
            XCTAssertEqual(simd_distance(a, b), 1.372, accuracy: 0.01)
        }
    }

    func testPadPositions() {
        let (_, r) = build()
        XCTAssertEqual(r.legs.count, 4)
        // Reference 7: pad centres on a 4.25 m circle, +Z at bearing 256.7°.
        let expected: [String: SIMD2<Float>] = ["+Z": SIMD2(-4.14, 0.98), "-Z": SIMD2(4.14, -0.98),
                                                "+Y": SIMD2(-0.98, -4.14), "-Y": SIMD2(0.98, 4.14)]
        for l in r.legs {
            let horizontal = SIMD2(l.padBottom.x, l.padBottom.z)
            XCTAssertEqual(simd_length(horizontal), LanderLayout.padCircle, accuracy: 0.08, l.leg.name)
            let e = try? XCTUnwrap(expected[l.leg.name])
            let w = SIMD2(l.worldPadBottom.x, l.worldPadBottom.z)
            XCTAssertLessThan(simd_distance(w, e ?? .zero), 0.35, "\(l.leg.name) at \(w)")
        }
        XCTAssertEqual(LanderLayout.padDiameter, 0.94, accuracy: 0.005)
        // Across the extended gear: 9.45 m between the outer edges of opposite pads.
        let pad = Dictionary(uniqueKeysWithValues: r.legs.map { ($0.leg.name, SIMD2($0.padBottom.x, $0.padBottom.z)) })
        XCTAssertEqual(simd_distance(pad["+Z"]!, pad["-Z"]!) + LanderLayout.padDiameter, 9.45, accuracy: 0.1)
        XCTAssertEqual(simd_distance(pad["+Y"]!, pad["-Y"]!) + LanderLayout.padDiameter, 9.45, accuracy: 0.1)
        XCTAssertEqual(r.legs.filter { $0.leg.hasProbe }.count, 3)
        XCTAssertFalse(r.legs.first { $0.leg == .forward }!.leg.hasProbe)
    }

    /// Every pad sits in the ground: the centre 4 cm (±3 cm) below the surface, inside the
    /// 2–8 cm band of reference 4, and no point of the pad bottom floats above it.
    func testPadsOnTheGround() {
        let (_, r) = build()
        let terrain = LunarTerrain.shared
        for l in r.legs {
            XCTAssertEqual(l.penetration, LanderLayout.padPenetration, accuracy: 0.03, l.leg.name)
            XCTAssertGreaterThanOrEqual(l.penetration, 0.02, l.leg.name)
            XCTAssertLessThanOrEqual(l.penetration, 0.08, l.leg.name)
            // Points on the bottom disc (pad radius minus the upturned rim).
            let (t, b) = Shapes.basis(l.padUp)
            for k in 0..<12 {
                let a = Float(k) / 12 * 2 * .pi
                let p = world(l.padBottom + (t * cos(a) + b * sin(a)) * 0.3)
                let depth = terrain.height(x: p.x, z: p.z) - p.y
                XCTAssertGreaterThan(depth, -0.03, "\(l.leg.name) pad floats \(-depth) m at \(k)")
                XCTAssertLessThan(depth, 0.11, "\(l.leg.name) pad buried \(depth) m at \(k)")
            }
            // The strut slid by a few centimetres at most.
            XCTAssertLessThan(abs(l.shift), 0.25, l.leg.name)
        }
    }

    func testLadder() throws {
        let (_, r) = build()
        let fit = try XCTUnwrap(r.legs.first { $0.leg == .forward })
        let rungs = LanderLayout.rungCentres(fit)
        XCTAssertEqual(rungs.count, 9)
        XCTAssertEqual(LanderLayout.rungSpacing, 0.2286, accuracy: 0.001)
        for i in 1..<rungs.count {
            XCTAssertEqual(simd_distance(rungs[i], rungs[i - 1]), 0.2286, accuracy: 0.002)
        }
        // First rung about 1 m above the ground (0.9–1.07 m, reference 7).
        let terrain = LunarTerrain.shared
        let w = world(rungs[0])
        XCTAssertEqual(w.y - terrain.height(x: w.x, z: w.z), 1.0, accuracy: 0.12)
        XCTAssertEqual(LanderLayout.railSpacing, 0.508, accuracy: 0.002)
    }

    /// Nozzle exit 18–20 in above the ground, by shadow measurement (reference 7); the terrain
    /// may add a scoured dish of up to 0.15 m under it.
    func testBellClearance() {
        let terrain = LunarTerrain.shared
        let r = LanderLayout.nozzleExitDiameter / 2
        XCTAssertEqual(r * 2, 1.499, accuracy: 0.01)
        var lowest = Float.greatestFiniteMagnitude
        for k in 0..<24 {
            let a = Float(k) / 24 * 2 * .pi
            let p = world(SIMD3(r * cos(a), LanderLayout.nozzleExitHeight, r * sin(a)))
            lowest = min(lowest, p.y - terrain.height(x: p.x, z: p.z))
        }
        XCTAssertGreaterThan(lowest, 0.3)
        XCTAssertLessThan(lowest, 0.7)
    }

    // MARK: Black blankets

    /// The black film's folds are in its tone (they hold under any light), soft now that the pillows
    /// are geometry, and its normal-map relief is shallow (no blotches under a raking lamp): darker
    /// valleys, faintly paler ridges, mostly across the panel; the film stays black and a touch warm.
    func testBlackBlanketFoldsInTheTone() throws {
        let (scene, _) = build()
        let m = try XCTUnwrap(scene.materials.first { $0.name == "lander.blanket.black" })
        XCTAssertNotNil(m.baseColorTexture)
        XCTAssertLessThanOrEqual(m.normalScale, 0.3)
        let mean = m.baseColor * LanderTextures.blackAlbedoMean
        XCTAssertLessThan(mean.max(), 0.035, "black beside the soil")
        XCTAssertGreaterThan(mean.min(), 0.01)
        XCTAssertGreaterThan(mean.x, mean.z, "neutral to warm, not slate blue")

        let tone = LanderTextures.blackTone
        let top = try XCTUnwrap(tone.logk.max())
        let k = tone.logk.map { exp($0 - top) }
        let mu = k.reduce(0, +) / Float(k.count)
        let sd = sqrt(k.reduce(0) { $0 + ($1 - mu) * ($1 - mu) } / Float(k.count))
        XCTAssertEqual(mu, LanderTextures.blackAlbedoMean, accuracy: 1e-4)
        XCTAssertGreaterThan(sd / mu, 0.2, "the folds show in the tone")
        XCTAssertLessThan(sd / mu, 0.45, "soft: no scratch-like lines")
        XCTAssertLessThan(m.roughness, 0.9, "a sheen on the pillows' crowns")
        XCTAssertGreaterThan(m.roughness, 0.8, "not crumpled silver")

        // Along each fold's crease (its middle half), valleys darker than ridges.
        let n = tone.n
        var valley: Float = 0, ridge: Float = 0, nv: Float = 0, nr: Float = 0, across = 0
        for f in LanderTextures.blackFolds.folds {
            if abs(f.t.y) < sin(20 * Float.pi / 180) { across += 1 }
            for s in stride(from: Float(-0.5), through: 0.5, by: 0.1) {
                var p = f.c + f.t * f.halfLength * s
                p -= SIMD2(floor(p.x), floor(p.y))
                let l = tone.logk[min(n - 1, Int(p.y * Float(n))) * n + min(n - 1, Int(p.x * Float(n)))]
                if f.amp < 0 { valley += l; nv += 1 } else { ridge += l; nr += 1 }
            }
        }
        XCTAssertLessThan(valley / nv, ridge / nr - 0.6)
        XCTAssertGreaterThan(Float(across), 0.6 * Float(LanderTextures.blackFolds.folds.count), "mostly across the panel")
    }

    /// The quilting of the black blanket: standoffs 15-40 cm apart, the sheet held at each and
    /// along its pinned borders, pillowing 2-5 cm between them, long along the rows.
    func testBlackBlanketPillows() {
        let size = SIMD2<Float>(0.6, 0.78)
        let q = Pillows(size: size, style: Blanket.Style.black, pinned: .all, seed: 3)
        XCTAssertGreaterThanOrEqual(q.standoffs.count, 4)
        for (i, a) in q.standoffs.enumerated() {
            let nearest = q.standoffs.enumerated().filter { $0.offset != i }.map { simd_distance($0.element, a) }.min() ?? 1
            XCTAssertGreaterThan(nearest, 0.12)
            XCTAssertLessThan(nearest, 0.4, "standoffs 15-40 cm apart")
            XCTAssertLessThan(q.height(a.x, a.y), 0.006, "held down at a standoff")
        }
        var hs: [Float] = []
        var tiltU: Float = 0, tiltV: Float = 0
        let e: Float = 0.01
        for j in 1..<39 {
            for i in 1..<30 {
                let u = Float(i) * 0.02, v = Float(j) * 0.02
                hs.append(q.height(u, v))
                tiltU += abs(q.height(u + e, v) - q.height(u - e, v))
                tiltV += abs(q.height(u, v + e) - q.height(u, v - e))
            }
        }
        hs.sort()
        let p95 = hs[hs.count * 95 / 100], p10 = hs[hs.count / 10]
        XCTAssertGreaterThan(p95, 0.02, "pillows of a few centimetres")
        XCTAssertLessThan(p95, 0.05)
        XCTAssertGreaterThan(p95 - p10, 0.015, "relief, not a lifted flat sheet")
        XCTAssertGreaterThan(tiltV, 1.2 * tiltU, "long along the rows: tilting up and down more than sideways")
        for u in stride(from: Float(0), through: size.x, by: 0.05) {
            XCTAssertLessThan(q.height(u, 0), 0.001, "pinned at the stud rows")
            XCTAssertLessThan(q.height(u, size.y), 0.001)
        }
    }

    /// A quilted black panel on a face: pillowing off the face, its outer ends loose and wavy (the
    /// outline is not a ruled rectangle), the mesh within its budget.
    func testBlackPanelGeometry() {
        let scene = Scene()
        let ground = LanderGround(toWorld: Site.landerToWorld, heightAt: { LunarTerrain.shared.height(x: $0, z: $1) })
        var kit = LanderKit(materials: LanderMaterials(scene: scene), rng: ContentRNG(seed: 5), ground: ground)
        let f = FaceFrame(LanderLayout.Face.quadIII.rawValue)
        let u = Float(-0.03)...(f.width + 0.03), y = LanderBody.blackSplit...LanderBody.sideTop
        LanderBody.panel(&kit, f, .black, u: u, y: y, style: .black, out: 0.006)
        let g = [kit.m.black, kit.m.dusty].compactMap { kit.batch.parts[$0] }
        let verts = g.flatMap(\.vertices).map(\.position)
        let tris = g.reduce(0) { $0 + $1.indices.count / 3 }
        let area = (u.upperBound - u.lowerBound) * (y.upperBound - y.lowerBound)
        XCTAssertLessThan(Float(tris) / area, 5000, "triangles per square metre")
        XCTAssertGreaterThan(Float(tris) / area, 2000, "fine enough for 15 cm dimples")
        let off = verts.map { simd_dot($0 - f.a, f.n) }
        XCTAssertGreaterThan(off.max() ?? 0, 0.03, "pillows stand off the face")
        XCTAssertLessThan(off.max() ?? 1, 0.09)
        // The outer ends: their offsets vary along the edge (loose, waving), by a centimetre or more.
        let end = zip(verts, off).filter { simd_dot($0.0 - f.a, f.eu) < u.lowerBound + 0.005 }.map(\.1)
        XCTAssertGreaterThan(end.count, 10)
        XCTAssertGreaterThan((end.max() ?? 0) - (end.min() ?? 0), 0.01, "the outline is not a ruled line")
    }

    // MARK: Scene

    func testValidatesAndBudgets() throws {
        let (scene, r) = build()
        try scene.validate()
        let names = scene.instances.map(\.name)
        XCTAssertEqual(names, ["lander.stage"])
        let tris = scene.meshes.reduce(0) { $0 + $1.triangleCount }
        XCTAssertEqual(tris, r.triangles)
        XCTAssertGreaterThan(tris, 200_000)
        XCTAssertLessThanOrEqual(tris, 1_500_000)
        // The quilted black blankets added ~39 k triangles to the 551 k stage; keep them under 60 k.
        XCTAssertLessThanOrEqual(tris, 611_000, "blanket geometry within its budget")
        let draws = scene.instances.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
        XCTAssertGreaterThanOrEqual(draws, 5)
        XCTAssertLessThanOrEqual(draws, 40)
        XCTAssertTrue(scene.areaLights.isEmpty, "the stage carries no lights")
        for inst in scene.instances {
            XCTAssertTrue(inst.flags.contains(.isStatic), inst.name)
            XCTAssertTrue(inst.flags.contains(.rayTraced), inst.name)
        }
        let stage = try XCTUnwrap(scene.instances.first { $0.name == "lander.stage" })
        XCTAssertTrue(stage.flags.contains(.castsShadow))
        // The highest parts are the RCS plume deflectors (≈ 0.75 m above the 3.2 m deck); the lowest
        // the probe tips lying on the ground beyond the pads, where the terrain falls away.
        let b = scene.meshes[stage.mesh.index].bounds
        XCTAssertEqual(b.max.y, 3.95, accuracy: 0.2)
        XCTAssertGreaterThan(b.min.y, -0.45)
        XCTAssertLessThan(b.min.y, 0)
    }

    func testDeterministic() {
        let (a, _) = build(), (b, _) = build()
        XCTAssertEqual(a.meshes.count, b.meshes.count)
        for (ma, mb) in zip(a.meshes, b.meshes) {
            XCTAssertEqual(ma.vertices.count, mb.vertices.count, ma.name)
            XCTAssertEqual(ma.indices, mb.indices, ma.name)
            let sa = ma.vertices.reduce(SIMD3<Float>.zero) { $0 + $1.position }
            let sb = mb.vertices.reduce(SIMD3<Float>.zero) { $0 + $1.position }
            XCTAssertEqual(sa, sb, ma.name)
        }
    }

    func testCamerasMerged() {
        for name in ["lander.ladder", "lander.plaque", "lander.pad", "lander.mesa", "lander.seq",
                     "lander.ne", "lander.se", "lander.sw", "lander.nw", "lander.deck", "lander.under"] {
            XCTAssertNotNil(LanderCameras.all[name], name)
            XCTAssertNotNil(TranquilityCameras.all[name], name)
        }
    }
}
