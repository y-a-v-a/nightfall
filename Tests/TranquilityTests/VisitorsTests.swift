import DemoKit
import Nightfall
import simd
@testable import Tranquility
import XCTest

/// The visitors: the companion's build and footing, the photographer out of his own pictures,
/// the night lights, the distances kept from the 1969 site, budgets.
final class VisitorsTests: XCTestCase {
    private func config(_ time: SiteTime) -> TranquilityConfig {
        var c = TranquilityConfig()
        c.time = time
        return c
    }

    /// A scene with only the visitors in it.
    private func visitorsScene(_ time: SiteTime) -> Scene {
        let scene = Scene()
        let c = config(time)
        VisitorsBuilder.build(scene: scene, config: c, terrain: .shared, rng: ContentRNG(seed: c.seed).fork("visitors"))
        return scene
    }

    private func instance(_ scene: Scene, named name: String) throws -> Instance {
        try XCTUnwrap(scene.instances.first { $0.name == name }, "no instance '\(name)'")
    }

    private func worldBounds(_ scene: Scene, _ inst: Instance) -> AABB {
        scene.meshes[inst.mesh.index].bounds.transformed(by: inst.transform)
    }

    // MARK: The companion

    func testCompanionIsAboutOnePointNineMetresTall() throws {
        let scene = visitorsScene(.day)
        let b = worldBounds(scene, try instance(scene, named: "visitor companion"))
        let ground = LunarTerrain.shared.height(x: VisitorLayout.companion.x, z: VisitorLayout.companion.y)
        let height = b.max.y - ground
        XCTAssertGreaterThan(height, 1.84, "suited figure too short: \(height) m")
        XCTAssertLessThan(height, 1.95, "suited figure too tall: \(height) m")
        // Standing, not sprawled: the figure fits in a 1.3 m square (it stands diagonally).
        XCTAssertLessThan(b.max.x - b.min.x, 1.3)
        XCTAssertLessThan(b.max.z - b.min.z, 1.3)
    }

    func testBothBootsRestOnTheGroundSunkACentimetreOrTwo() throws {
        let scene = Scene()
        let m = VisitorMaterials(scene: scene, config: config(.day), lampNits: 1, panelNits: 1)
        let (sk, place) = VisitorsBuilder.companionSkeleton()
        let figure = SuitFigure.build(sk, detail: .full, m: m)
        XCTAssertEqual(figure.soles.count, 2)
        for sole in figure.soles {
            let w = place.transformPoint(sole)
            let sink = LunarTerrain.shared.height(x: w.x, z: w.z) - w.y
            XCTAssertGreaterThan(sink, 0.008, "boot floats: \(sink) m into the ground")
            XCTAssertLessThan(sink, 0.025, "boot buried: \(sink) m into the ground")
        }
        // The lowest point of the figure is a boot sole, within the same band.
        let b = worldBounds(scene, Instance(mesh: scene.add(try XCTUnwrap(figure.batch.mesh(name: "f"))), transform: place))
        let lowest = figure.soles.map { place.transformPoint($0) }.map { LunarTerrain.shared.height(x: $0.x, z: $0.z) }.min()!
        XCTAssertGreaterThan(b.min.y, lowest - 0.04)
        // Both feet carry the figure: the ankles are apart and under the body.
        XCTAssertGreaterThan(simd_distance(sk.left.ankle, sk.right.ankle), 0.2)
        let hips = 0.5 * (sk.left.hip + sk.right.hip)
        XCTAssertLessThan(simd_length(SIMD2(hips.x, hips.z)), 0.15)
    }

    func testCompanionLooksAtTheDescentStage() {
        let (sk, place) = VisitorsBuilder.companionSkeleton()
        let forward = simd_normalize(place.transformDirection(sk.chest.transformDirection(SIMD3(0, 0, 1))))
        let toStage = simd_normalize(SIMD3(0, 0, 0) - place.translation)
        let flat = simd_normalize(SIMD2(forward.x, forward.z))
        XCTAssertGreaterThan(simd_dot(flat, simd_normalize(SIMD2(toStage.x, toStage.z))), cos(15 * Float.pi / 180))
    }

    // MARK: The photographer

    /// The photographer is drawn (a shadow with nobody casting it lay across the wide views), standing
    /// just behind the hero camera, and neither of the pictures taken from where he stands (the hero
    /// and the down-Sun shadow picture) sees any of him: both cameras are outside his helmet, and no
    /// vertex of his figure falls in their frames.
    func testPhotographerIsDrawnButOutOfHisOwnPictures() throws {
        let scene = visitorsScene(.day)
        let p = try instance(scene, named: "visitor photographer")
        XCTAssertEqual(p.flags, .default, "drawn, in the shadow maps and seen by rays (the visor)")
        let b = worldBounds(scene, p)
        let centre = 0.5 * (b.min + b.max)
        XCTAssertLessThan(simd_distance(SIMD2(centre.x, centre.z), VisitorLayout.photographer), 0.6)
        let ground = LunarTerrain.shared.height(x: VisitorLayout.photographerStand.x, z: VisitorLayout.photographerStand.y)
        XCTAssertEqual(b.max.y - ground, 1.9, accuracy: 0.08, "a standing suited figure")
        let mesh = scene.meshes[p.mesh.index]
        let helmet = VisitorsBuilder.photographerHelmet
        for name in ["hero", "visitor-shadow"] {
            let c = try XCTUnwrap(TranquilityCameras.all[name])
            XCTAssertGreaterThan(simd_distance(c.position, helmet), SuitBody.standard.helmetRadius + 0.05,
                                 "\(name): the camera is in the photographer's helmet")
            var seen = 0
            for v in mesh.vertices {
                let w = p.transform.transformPoint(v.position)
                let d = w - c.position
                let z = simd_dot(d, c.forward)
                guard z > c.nearPlane else { continue }
                let f = SIMD2(simd_dot(d, c.right) / z / (18 / c.focalLength), simd_dot(d, c.up) / z / (10.125 / c.focalLength))
                if max(abs(f.x), abs(f.y)) < 1.02 { seen += 1 }
            }
            XCTAssertEqual(seen, 0, "\(name) sees \(seen) vertices of the photographer")
        }
        // The visor close-up looks along the line from the photographer through the companion's
        // helmet, so the companion hides him (he stood peering round the companion's shoulder).
        let visor = try XCTUnwrap(TranquilityCameras.all["visitor-visor"])
        let toCompanion = simd_normalize(SIMD2(VisitorsBuilder.companionHelmet.x, VisitorsBuilder.companionHelmet.z)
                                         - SIMD2(visor.position.x, visor.position.z))
        let toPhotographer = simd_normalize(SIMD2(helmet.x, helmet.z) - SIMD2(visor.position.x, visor.position.z))
        XCTAssertGreaterThan(simd_dot(toCompanion, toPhotographer), cos(2 * Float.pi / 180),
                             "the photographer shows beside the companion in the visor close-up")
    }

    /// The photographer holds a camera at his chest, in front of him, about where the Hasselblad rode
    /// on its chest bracket (1.1-1.4 m up; his figure's wrists put it at about 1.17 m).
    func testPhotographerHoldsACameraAtHisChest() throws {
        let scene = Scene()
        let m = VisitorMaterials(scene: scene, config: config(.day), lampNits: 1, panelNits: 1)
        let (sk, place) = VisitorsBuilder.photographerSkeleton()
        let figure = SuitFigure.build(sk, detail: .full, m: m, camera: true)
        let cam = try XCTUnwrap(figure.camera)
        let w = place.transformPoint(cam)
        let ground = LunarTerrain.shared.height(x: w.x, z: w.z)
        XCTAssertEqual(w.y - ground, 1.25, accuracy: 0.15)
        XCTAssertGreaterThan(cam.z, 0.2, "the camera is not in front of the chest")
    }

    // MARK: Lights

    func testDayHasNoAreaLights() {
        XCTAssertTrue(visitorsScene(.day).areaLights.isEmpty)
    }

    func testNightLightsAreSane() throws {
        let scene = visitorsScene(.night)
        XCTAssertEqual(scene.areaLights.count, 4, "two work lights and two helmet lamps")
        var panels = 0
        for light in scene.areaLights {
            XCTAssertGreaterThan(light.luminance, 1_000)
            XCTAssertLessThan(light.luminance, 1e7)
            XCTAssertGreaterThanOrEqual(light.range, 15)
            XCTAssertLessThanOrEqual(light.range, 80)
            XCTAssertNotEqual(light.shadowMode, .none)
            XCTAssertFalse(light.volumetric, "no air to scatter in")
            if case .rect(let w, let h) = light.shape {
                panels += 1
                XCTAssertEqual(w, 0.30, accuracy: 1e-4)
                XCTAssertEqual(h, 0.20, accuracy: 1e-4)
                // Lumens of a Lambertian panel: pi L A. "A few thousand".
                let lumens = Float.pi * light.luminance * light.area
                XCTAssertGreaterThan(lumens, 2_000)
                XCTAssertLessThan(lumens, 10_000)
                // Illuminance on the stage at the aim point: a few to a few tens of lux.
                let p = light.transform.translation
                let fwd = -simd_normalize(light.transform.columns.2.xyz)
                let d = VisitorLayout.aimPoint - p
                let lux = light.peakIntensity * max(0, simd_dot(fwd, simd_normalize(d))) / simd_length_squared(d)
                XCTAssertGreaterThan(lux, 3, "panel at \(p) gives \(lux) lx on the stage")
                XCTAssertLessThan(lux, 40)
                XCTAssertGreaterThan(simd_dot(fwd, simd_normalize(d)), 0.99, "panel not aimed at the stage")
                XCTAssertLessThan(simd_length(d), light.range * 0.5, "the stage sits in the range window's fade")
            }
        }
        XCTAssertEqual(panels, 2)
        XCTAssertTrue(visitorsScene(.night).areaLights.allSatisfy { $0.color.x > 0.9 })
    }

    // MARK: Respect for the site

    /// Object table positions (reference section 8) that are points on the ground.
    private let objectTable: [(String, SIMD2<Float>)] = [
        ("footpad +Z", SIMD2(-4.14, 0.98)), ("footpad -Z", SIMD2(4.14, -0.98)),
        ("footpad +Y", SIMD2(-0.98, -4.14)), ("footpad -Y", SIMD2(0.98, 4.14)),
        ("ladder", SIMD2(-3.1, 0.74)), ("porch", SIMD2(-2.53, 0.6)), ("MESA", SIMD2(-2.1, -1.3)),
        ("flag", SIMD2(-8.3, -6.8)), ("SWC", SIMD2(-3.9, -7.1)), ("TV camera", SIMD2(-15.6, -19.0)),
        ("PSEP", SIMD2(-0.2, 28.5)), ("LRRR", SIMD2(-1.8, 21.5)), ("LRRR cover", SIMD2(1.15, 23.05)),
        ("LRRR fitting", SIMD2(-1.15, 21.8)), ("Hasselblad", SIMD2(-3, -1)), ("IVA camera", SIMD2(-5.5, 1)),
        ("ALSCC", SIMD2(-4, -0.5)), ("PLSS 1", SIMD2(-5.5, 0.5)), ("PLSS 2", SIMD2(-6.5, 2.0)),
        ("jettison bag", SIMD2(-1.0, 2.1)), ("memorial packet", SIMD2(-5, 0.5)), ("Kapton cover", SIMD2(4.0, -0.6)),
        ("contingency sampler", SIMD2(-4.5, 1.5)),
    ]

    /// Craters of the object table: centre and radius.
    private let craters: [(String, SIMD2<Float>, Float)] = [
        ("Little West", SIMD2(68, -2), 16.5), ("Double Crater W", SIMD2(-19.3, 9.6), 7),
        ("Double Crater E", SIMD2(-7.4, 12.9), 6.5), ("West Crater", SIMD2(527, 126), 90),
    ]

    /// Where we put things, with the radius of what stands there.
    private var placements: [(String, SIMD2<Float>, Float)] {
        var p: [(String, SIMD2<Float>, Float)] = [
            ("companion", VisitorLayout.companion, 0.4), ("photographer", VisitorLayout.photographerStand, 0.4),
            ("camera case", VisitorLayout.cameraCase, 0.3), ("stake", VisitorLayout.stake, 0.2),
        ]
        for (i, l) in VisitorLayout.workLights.enumerated() { p.append(("work light \(i)", l, 0.65)) }
        return p
    }

    func testEverythingKeepsTwoMetresFromTheObjectTable() {
        for (what, p, r) in placements {
            // The descent stage: 4.34 m across corners.
            XCTAssertGreaterThan(simd_length(p) - r, 2.17 + 2, "\(what) too close to the descent stage")
            for (item, q) in objectTable {
                XCTAssertGreaterThan(simd_distance(p, q) - r, 2, "\(what) within 2 m of the \(item)")
            }
            for (name, c, radius) in craters {
                XCTAssertGreaterThan(simd_distance(p, c) - r, radius, "\(what) inside \(name)")
            }
        }
    }

    func testEverythingStaysOffThe1969Tracks() {
        // Reference 5.9 as shapes: the trampled core round the LM (15 m E-W x 20 m N-S, centred 3 m NW),
        // the path to the TV, the path to the EASEP, Armstrong's run to Little West and back.
        func segment(_ p: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
            let ab = b - a
            let t = min(max(simd_dot(p - a, ab) / max(simd_length_squared(ab), 1e-9), 0), 1)
            return simd_distance(p, a + ab * t)
        }
        let bands: [(String, SIMD2<Float>, SIMD2<Float>, Float)] = [
            ("TV path", SIMD2(-2.1, -1.3), SIMD2(-15.6, -19.0), 1.5),
            ("EASEP path", SIMD2(3, 3), SIMD2(-1.8, 21.5), 1.5),
            ("PSEP patch", SIMD2(-1.8, 21.5), SIMD2(-0.2, 28.5), 4),
            ("run out", SIMD2(10, 5), SIMD2(17, 10.1), 1),
            ("run out", SIMD2(17, 10.1), SIMD2(56.1, 8.6), 1),
            ("run back", SIMD2(56.1, 8.6), SIMD2(34, 9), 1),
            ("run back", SIMD2(34, 9), SIMD2(10, 5), 1),
            ("run start", SIMD2(4, 2), SIMD2(10, 5), 1),
            ("Armstrong's SEQ photo station", SIMD2(11.9, 6.2), SIMD2(11.9, 6.2), 0.8),
        ]
        for (what, p, r) in placements {
            let e = (p - SIMD2(-2.1, -2.1)) / SIMD2(7.5, 10)
            XCTAssertGreaterThan(simd_length(e), 1.15, "\(what) on the trampled ground round the LM")
            for (name, a, b, half) in bands {
                XCTAssertGreaterThan(segment(p, a, b) - r, half + 0.4, "\(what) on the \(name)")
            }
        }
    }

    // MARK: Cloth

    /// The suit is cloth, not a moulding: the backpack is a woven cover (fabric over most of its
    /// surface, a hard cap on top), the torso and the brief are folded, the fabric carries creases in
    /// its normal map and the hard parts a scuffed paint; dust is graded up the legs.
    func testSuitReadsAsClothNotPlastic() throws {
        let scene = Scene()
        let m = VisitorMaterials(scene: scene, config: config(.day), lampNits: 1, panelNits: 1)
        let (sk, _) = VisitorsBuilder.companionSkeleton()
        let figure = SuitFigure.build(sk, detail: .full, m: m)
        let fabric = try XCTUnwrap(figure.batch.parts[m.fabric]), hard = try XCTUnwrap(figure.batch.parts[m.hard])
        // The backpack's box, in the figure frame.
        let inv = sk.chest.inverse
        func inPack(_ p: SIMD3<Float>) -> Bool {
            let q = inv.transformPoint(p)
            return abs(q.x) < 0.24 && q.y > -0.58 && q.y < 0.03 && q.z > -0.43 && q.z < -0.14
        }
        let packCloth = fabric.vertices.filter { inPack($0.position) }.count
        let packHard = hard.vertices.filter { inPack($0.position) }.count
        XCTAssertGreaterThan(packCloth, 3 * packHard, "the backpack is a hard box: \(packCloth) cloth, \(packHard) hard vertices")
        // Folds over the torso cloth: neighbouring vertices of the brief/torso region deviate from a smooth box.
        let normals = fabric.vertices.filter { v in
            let q = inv.transformPoint(v.position)
            return abs(q.x) < 0.2 && q.y > -0.3 && q.y < 0.0 && q.z > 0.12
        }.map(\.normal)
        XCTAssertGreaterThan(normals.count, 100)
        let mean = simd_normalize(normals.reduce(.zero, +))
        let spread = normals.map { 1 - simd_dot($0, mean) }.reduce(0, +) / Float(normals.count)
        XCTAssertGreaterThan(spread, 0.01, "the chest's cloth is as smooth as a moulding")
        // Creases in the fabric's relief, scuffs in the paint.
        var lo = Float.infinity, hi = -Float.infinity
        for i in 0..<64 { let h = VisitorMaterials.weaveHeight(Float(i) / 64, 0.37); lo = min(lo, h); hi = max(hi, h) }
        XCTAssertGreaterThan(hi - lo, 0.0008, "no creases in the cloth's relief")
        XCTAssertNotNil(scene.materials[m.hard.index].normalTexture, "the hard parts are clean plastic")
        // Dust graded up the legs: the shins dustier than the thighs, the thighs than the chest.
        let shin = SuitFigure.dustAmount(SIMD3(0, 0.4, 0), sk, seed: 3), thigh = SuitFigure.dustAmount(SIMD3(0, 0.8, 0), sk, seed: 3)
        let chest = SuitFigure.dustAmount(SIMD3(0, 1.4, 0), sk, seed: 3)
        XCTAssertGreaterThan(shin, thigh)
        XCTAssertGreaterThan(thigh, chest)
        XCTAssertGreaterThan(shin, 0.6)
    }

    /// The helmet shell is smooth paint: its relief is a few microns of fine peel and hairline scratches
    /// (at 50–60 µm it shaded as hammered dents along the terminator). The garment is sewn from panels
    /// that take the cloth at their own scale and grain, the weave itself shows (threads over and
    /// under), the limbs' big folds are sharp-crested, and the shoulder caps have stitched seams.
    func testHelmetIsSmoothAndTheGarmentIsSewnFromPanels() throws {
        XCTAssertLessThan(abs(VisitorMaterials.scuffRelief(peel: 1, scratch: 0)), 0.00001)
        XCTAssertLessThan(abs(VisitorMaterials.scuffRelief(peel: 0, scratch: 1)), 0.00002)
        let panels: [SuitFigure.Panel] = [.leftLeg, .rightLeg, .arm, .brief, .torso, .pack, .shoulder]
        XCTAssertGreaterThanOrEqual(Set(panels.map { "\($0.scale) \($0.angle)" }).count, 5, "one texture over every panel")
        // Over and under: a thread's crown in one cell is a gap in the next.
        let t: Float = 160
        let a = VisitorMaterials.plainWeave(0.5 / t, 0.05 / t, threads: t), b = VisitorMaterials.plainWeave(1.5 / t, 0.05 / t, threads: t)
        XCTAssertGreaterThan(abs(a - b), 0.3, "no weave")
        // A ridge: a narrow crest well above its mean, a broad valley a little below it.
        let samples = (0..<360).map { SuitFigure.ridge(sin(Float($0) * .pi / 180)) }
        XCTAssertEqual(samples.reduce(0, +) / 360, 0, accuracy: 0.03)
        XCTAssertGreaterThan(samples.max()!, 1)
        XCTAssertGreaterThan(Float(samples.filter { $0 < 0 }.count) / 360, 0.6, "the folds are not narrow")
        // The shoulder caps' seams: cords with darker stitches along them.
        let cord = SuitFigure.stitchedCord((0...40).map { SIMD3(Float($0) * 0.002, 0, 0) }, radius: 0.0017)
        let tones = cord.vertices.map { ItemWeather.unpack($0.color).x }
        XCTAssertGreaterThan(tones.max()! - tones.min()!, 0.15, "no stitches")
    }

    // MARK: Budgets, validity, determinism

    func testBudgets() {
        for time in SiteTime.allCases {
            let scene = visitorsScene(time)
            let tris = scene.meshes.reduce(0) { $0 + $1.triangleCount }
            // 325 k (was 300 k): the backpack's cloth cover, the torso's and brief's folds and the
            // padded shoulder caps are geometry (they shape the silhouette and shade themselves,
            // which a normal map cannot), about 8 k triangles a figure.
            XCTAssertLessThan(tris, 325_000, "\(time): \(tris) triangles")
            let draws = scene.instances.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
            // 21: the photographer is a second full figure now (one draw per material, as the
            // companion), not a one-draw shadow caster.
            XCTAssertLessThanOrEqual(draws, 21, "\(time): \(draws) draws")
            XCTAssertLessThanOrEqual(scene.instances.count, 4)
        }
    }

    func testSceneValidatesDayAndNight() throws {
        for time in SiteTime.allCases {
            let scene = try TranquilityScene(config: config(time)).makeScene()
            XCTAssertNoThrow(try scene.validate(), "\(time)")
        }
    }

    func testCamerasAreListed() {
        let all = TranquilityCameras.all
        for name in ["visitor-companion", "visitor-visor", "visitor-shadow", "visitor-night"] {
            XCTAssertNotNil(all[name], name)
        }
    }

    /// Our shadow picture looks straight down-sun with the antisolar point (the peak of the soil's
    /// opposition surge, which falls on the head's shadow from eye height) just above the middle,
    /// and a wide enough lens to show the glow fade round it.
    func testShadowCameraCentresTheAntisolarPoint() throws {
        let c = try XCTUnwrap(TranquilityCameras.all["visitor-shadow"])
        let antisolar = -TranquilityConfig().sunDirection
        let x = simd_dot(antisolar, c.right) / simd_dot(antisolar, c.forward) / (18 / c.focalLength)
        let y = simd_dot(antisolar, c.up) / simd_dot(antisolar, c.forward) / (10.125 / c.focalLength)
        XCTAssertEqual(x, 0, accuracy: 0.05)
        XCTAssertGreaterThan(y, 0)
        XCTAssertLessThan(y, 0.4)
        XCTAssertLessThanOrEqual(c.focalLength, 30)
        let ground = LunarTerrain.shared.height(x: c.position.x, z: c.position.z)
        XCTAssertEqual(c.position.y - ground, 1.57, accuracy: 0.1, "the camera is at eye height")
    }

    func testDeterministic() {
        let a = visitorsScene(.night), b = visitorsScene(.night)
        XCTAssertEqual(a.meshes.count, b.meshes.count)
        for (ma, mb) in zip(a.meshes, b.meshes) {
            XCTAssertEqual(ma.vertices.count, mb.vertices.count)
            XCTAssertEqual(ma.indices, mb.indices)
            XCTAssertTrue(zip(ma.vertices, mb.vertices).allSatisfy { $0.position == $1.position && $0.color == $1.color })
        }
        XCTAssertEqual(a.areaLights.map(\.transform.translation), b.areaLights.map(\.transform.translation))
    }
}
