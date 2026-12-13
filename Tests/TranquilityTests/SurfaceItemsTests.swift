import DemoKit
import Nightfall
import simd
@testable import Tranquility
import XCTest

/// The things the crew left: positions against the reference (docs/reference/
/// apollo-11-tranquility-base.md, section 8), shapes that carry numbers (LRRR tilt and
/// cubes, PSEP panel span, cable length), resting on the ground, clear of the lander,
/// within budget and deterministic.
final class SurfaceItemsTests: XCTestCase {
    private static let built: (Scene, [ItemCluster]) = assemble(seed: TranquilityConfig().seed)

    private static func assemble(seed: UInt64) -> (Scene, [ItemCluster]) {
        let scene = Scene()
        var config = TranquilityConfig()
        config.seed = seed
        let clusters = SurfaceItems.assemble(scene: scene, config: config, terrain: .shared, rng: ContentRNG(seed: seed).fork("items"))
        return (scene, clusters)
    }

    private var scene: Scene { Self.built.0 }
    private var pieces: [ItemPiece] { Self.built.1.flatMap(\.pieces) }
    private let terrain = LunarTerrain.shared

    private func piece(_ name: String, file: StaticString = #filePath, line: UInt = #line) throws -> ItemPiece {
        try XCTUnwrap(pieces.first { $0.name == name }, "no piece \(name)", file: file, line: line)
    }

    private func material(_ name: String) throws -> MaterialID {
        MaterialID(try XCTUnwrap(scene.materials.firstIndex { $0.name == name }, "no material \(name)"))
    }

    private func vertices(_ p: ItemPiece, _ m: MaterialID? = nil) -> [SIMD3<Float>] {
        p.batch.parts.filter { m == nil || $0.key == m! }.flatMap { $0.value.vertices.map(\.position) }
    }

    private func horizontalCentre(_ v: [SIMD3<Float>]) -> SIMD2<Float> {
        var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
        for p in v { lo = simd_min(lo, SIMD2(p.x, p.z)); hi = simd_max(hi, SIMD2(p.x, p.z)) }
        return (lo + hi) / 2
    }

    // MARK: Positions

    func testLayoutMatchesReferenceTable() {
        XCTAssertEqual(simd_distance(ItemLayout.psep, SIMD2(-0.2, 28.5)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(ItemLayout.lrrr, SIMD2(-1.8, 21.5)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(ItemLayout.tv, SIMD2(-15.6, -19.0)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(ItemLayout.flagBase, SIMD2(-8.3, -6.8)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(ItemLayout.swc, SIMD2(-3.9, -7.1)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(ItemLayout.lrrrCover, SIMD2(1.15, 23.05)), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(ItemLayout.lrrrFitting, SIMD2(-1.15, 21.8)), 0, accuracy: 1e-5)
        // The TV is 24.5 m from the lander on bearing ~321°, the flag 10.7 m on ~310°.
        XCTAssertEqual(simd_length(ItemLayout.tv), 24.5, accuracy: 0.2)
        XCTAssertEqual(simd_length(ItemLayout.flagBase), 10.7, accuracy: 0.2)
    }

    func testGeometrySitsAtTheLayoutPositions() throws {
        let psep = horizontalCentre(vertices(try piece("psep")))
        XCTAssertLessThan(simd_distance(psep, ItemLayout.psep), 0.15, "PSEP at \(psep)")
        let lrrr = horizontalCentre(vertices(try piece("lrrr")))
        XCTAssertLessThan(simd_distance(lrrr, ItemLayout.lrrr), 0.1, "LRRR at \(lrrr)")
        // The tripod's feet surround the TV position; the camera body is over it.
        let tv = horizontalCentre(vertices(try piece("tv")).filter { $0.y - terrain.height(x: $0.x, z: $0.z) < 0.05 })
        XCTAssertLessThan(simd_distance(tv, ItemLayout.tv), 0.15, "tripod centred at \(tv)")
        // The flag staff's point lies at its hole; the SWC staff stands on its spot.
        let flag = vertices(try piece("flag"))
        let nearest = flag.map { simd_distance(SIMD2($0.x, $0.z), ItemLayout.flagBase) }.min() ?? .infinity
        XCTAssertLessThan(nearest, 0.08)
        let swc = vertices(try piece("swc")).filter { $0.y < terrain.height(x: $0.x, z: $0.z) + 0.5 }
        XCTAssertLessThan(simd_distance(horizontalCentre(swc), ItemLayout.swc), 0.03)
        // The SWC stands ~1.5 m tall.
        let swcTop = vertices(try piece("swc")).map(\.y).max()! - terrain.height(x: ItemLayout.swc.x, z: ItemLayout.swc.y)
        XCTAssertEqual(swcTop, 1.5, accuracy: 0.06)
    }

    func testFlagLiesOnTheGround() throws {
        let flag = try piece("flag")
        let c = IG.clearance(flag.batch, terrain)
        XCTAssertLessThan(c.max, 0.09, "the fallen flag stands no higher than its folds")
        // The staff reaches 2.35 m to the north-west of its hole (crossbar and cloth lie beside it).
        let P = ItemLayout.bearingVector(ItemLayout.flagFallBearing)
        let far = vertices(flag).map { simd_dot(SIMD2($0.x, $0.z) - ItemLayout.flagBase, P) }.max()!
        XCTAssertEqual(far, 2.4, accuracy: 0.08)
    }

    // MARK: Shapes that carry numbers

    func testLRRRTiltAndCubeCount() throws {
        let lrrr = try piece("lrrr")
        let cubeMat = try material("items.cornercube")
        let g = try XCTUnwrap(lrrr.batch.parts[cubeMat])
        // 100 corner cubes, 24 facets each.
        XCTAssertEqual(g.indices.count / 3, ItemLayout.lrrrCubeGrid * ItemLayout.lrrrCubeGrid * 24)
        XCTAssertEqual(ItemLayout.lrrrCubeGrid, 10)
        // The three cube faces' normals sum along the cube axis, which is the array normal.
        var sum = SIMD3<Float>.zero
        for i in stride(from: 0, to: g.indices.count, by: 3) {
            let a = g.vertices[Int(g.indices[i])].position, b = g.vertices[Int(g.indices[i + 1])].position, c = g.vertices[Int(g.indices[i + 2])].position
            sum += simd_normalize(simd_cross(b - a, c - a))
        }
        let n = simd_normalize(sum)
        let tilt = acos(n.y) * 180 / .pi
        XCTAssertEqual(tilt, ItemLayout.lrrrTilt, accuracy: 1.0, "array tilt")
        XCTAssertEqual(ItemLayout.lrrrTilt, 23.5, accuracy: 0.01)
        XCTAssertLessThan(n.x, -0.3, "the face looks west")
        XCTAssertLessThan(abs(n.z), 0.05, "aligned east–west")
    }

    func testPSEPPanelSpan() throws {
        let psep = try piece("psep")
        let cells = vertices(psep, try material("items.solarcell")).filter {
            abs($0.x - ItemLayout.psep.x) > 0.5   // the wings, not the dust detector's cells
        }
        let xs = cells.map(\.x), zs = cells.map(\.z)
        let span = xs.max()! - xs.min()!
        // Top edges 60 in apart, tilted outwards: the bottom edges 1.75 m (NASM, 20°) to 1.85 m
        // (photogrammetry, 30°) apart.
        let tilt = ItemLayout.psepPanelTilt * .pi / 180
        XCTAssertEqual(span, ItemLayout.psepPanelTopSeparation + 2 * ItemLayout.psepPanelWidth * sin(tilt), accuracy: 0.03)
        XCTAssertGreaterThanOrEqual(span, 1.74)
        XCTAssertLessThanOrEqual(span, 1.87, "outer edges of the two wings, E–W")
        XCTAssertEqual(zs.max()! - zs.min()!, 1.86, accuracy: 0.06, "wing length N–S")
        // Bottom edges sit 2.5 in above the soil, the tops near 0.35 m.
        let heights = cells.map { $0.y - terrain.height(x: $0.x, z: $0.z) }
        XCTAssertEqual(heights.min()!, 0.064, accuracy: 0.04)
        XCTAssertEqual(heights.max()!, 0.35, accuracy: 0.06)
    }

    private static let cable = TVCable(terrain: .shared)

    func testCableLengthAndEnds() {
        let path = Self.cable.path
        // 100 ft measured along the cable's 3D centre line as it lies on the actual ground.
        XCTAssertEqual(TVCable.length(path), ItemLayout.cableLength, accuracy: 0.05, "100 ft of cable")
        XCTAssertEqual(TVBuilder.cableLength(terrain), ItemLayout.cableLength, accuracy: 0.05)
        let first = path.first!, last = path.last!
        XCTAssertLessThan(simd_distance(SIMD2(first.x, first.z), ItemLayout.mesa), 0.05)
        XCTAssertEqual(first.y - terrain.height(x: first.x, z: first.z), ItemLayout.cableMESAHeight, accuracy: 0.05)
        XCTAssertLessThan(simd_distance(SIMD2(last.x, last.z), ItemLayout.tv), 0.3)
        XCTAssertEqual(last.y - terrain.height(x: ItemLayout.tv.x, z: ItemLayout.tv.y), ItemLayout.tvHeight, accuracy: 0.08)
        // Between the ends it lies on the soil: the coil's turns and the storage loops, nearly flat
        // (tipped up a few degrees; standing loops read as thin white rings), lift it off the soil
        // by a few centimetres at most.
        let lifts = Self.cable.lift
        XCTAssertGreaterThan(lifts.max()!, 0.02)
        XCTAssertLessThan(lifts.max()!, 0.08)
        // It passes north-east of the flag (the flag stays south-west of the route).
        let guide = ItemLayout.cableGuide
        let nearestToFlag = guide.min { simd_distance($0, ItemLayout.flagBase) < simd_distance($1, ItemLayout.flagBase) }!
        XCTAssertGreaterThan(nearestToFlag.x, ItemLayout.flagBase.x, "the cable runs east of the flag")
        XCTAssertGreaterThan(simd_distance(nearestToFlag, ItemLayout.flagBase), 1.0)
    }

    func testCableRestsOnTheGroundIn3D() {
        let c = Self.cable
        let r = ItemLayout.cableRadius
        // Never through the soil (nor through the drawn mesh, which stands above the exact
        // surface over prints), and mostly lying on it: it bridges hollows, it does not float.
        // Where neither a loop nor the coil's set lifts it (about half its length), it touches
        // down: only the spans over hollows stand off, and those by less than a centimetre.
        var flat = 0, touching = 0, near = 0, worst: Float = .infinity
        for (p, l) in zip(c.ground, c.lift) {
            let under = p.y - r - TVCable.restingGround(SIMD2(p.x, p.z), terrain)
            worst = min(worst, under)
            guard l < 0.003 else { continue }
            flat += 1
            if under < 0.004 { touching += 1 }
            if under < 0.012 { near += 1 }
        }
        XCTAssertGreaterThan(worst, -0.003, "the cable dips into the ground")
        XCTAssertGreaterThan(Float(flat) / Float(c.ground.count), 0.45, "the cable should mostly lie flat")
        XCTAssertGreaterThan(Float(touching) / Float(flat), 0.7, "the cable should rest on the soil")
        XCTAssertGreaterThan(Float(near) / Float(flat), 0.9, "the cable floats over the soil")
        // Spanning a hollow it stays within its bend: no kinks along the ground part.
        for i in stride(from: 2, to: c.ground.count, by: 1) where c.lift[i] < 0.003 && c.lift[i - 2] < 0.003 {
            let a = c.ground[i - 2], b = c.ground[i - 1], d = c.ground[i]
            let h = simd_distance(SIMD2(a.x, a.z), SIMD2(d.x, d.z))
            guard h > 0.015 else { continue }
            let sag = abs(b.y - (a.y + d.y) / 2)
            // 8 mm: the varied crater walls put one 7 mm bend under the cable near the far end.
            XCTAssertLessThan(sag, 0.008, "kink at \(b)")
        }
        // The solved route stays with the guide the terrain's scratch band follows.
        XCTAssertEqual(c.amplitude, ItemLayout.cableGuideAmplitude, accuracy: 0.06)
        let guide = ItemLayout.cableGuide
        for p in stride(from: 0, to: c.plan.count, by: 7).map({ c.plan[$0] }) {
            var d = Float.infinity
            for k in 1..<guide.count { d = min(d, ItemLayout.distance(p, segment: guide[k - 1], guide[k])) }
            XCTAssertLessThan(d, 0.4, "the cable strays from its scratch band at \(p)")
        }
    }

    // MARK: On the ground, clear of the lander

    func testEverythingRestsOnTheGround() {
        for p in pieces where !p.floating {
            let c = IG.clearance(p.batch, terrain)
            XCTAssertLessThanOrEqual(c.min, 0.03, "\(p.name) floats \(c.min) m above the soil")
            XCTAssertGreaterThanOrEqual(c.min, -0.10, "\(p.name) sinks \(-c.min) m into the soil")
        }
    }

    func testNothingInsideTheLanderFootprint() {
        for p in pieces where !p.touchesLander {
            for v in vertices(p) {
                let h = v.y - terrain.height(x: v.x, z: v.z)
                if ItemLayout.insideLander(SIMD2(v.x, v.z), height: h) {
                    XCTFail("\(p.name) reaches into the lander at (\(v.x), \(h), \(v.z))")
                    break
                }
            }
        }
    }

    func testFootprintsCoverTheObjectsAndDoNotOverlap() {
        let f = ItemLayout.footprints
        for i in f.indices {
            for j in f.indices where j > i {
                XCTAssertGreaterThan(simd_distance(f[i].centre, f[j].centre), f[i].radius + f[j].radius - 0.02,
                                     "\(f[i].name) and \(f[j].name) overlap")
            }
        }
        for fp in f {
            let covered = pieces.filter { $0.name == fp.name || $0.name == fp.name + ".rcu" }
            for p in covered {
                for v in vertices(p) where v.y - terrain.height(x: v.x, z: v.z) < 0.3 {
                    let d = simd_distance(SIMD2(v.x, v.z), fp.centre)
                    if d > fp.radius + 0.05 { XCTFail("\(p.name) extends \(d) m from its footprint centre (radius \(fp.radius))"); break }
                }
            }
        }
    }

    func testAllVerticesAreFinite() {
        // A NaN normal or position crashes the shadow-geometry split in the renderer.
        for p in pieces {
            for (_, g) in p.batch.parts {
                let bad = g.vertices.contains {
                    !($0.position.x.isFinite && $0.position.y.isFinite && $0.position.z.isFinite &&
                      $0.normal.x.isFinite && $0.normal.y.isFinite && $0.normal.z.isFinite)
                }
                XCTAssertFalse(bad, "non-finite vertex in \(p.name)")
            }
        }
    }

    func testCableKeepsClearOfTheObjects() {
        for fp in ItemLayout.footprints where fp.name != "tv" {
            let d = Self.cable.plan.map { simd_distance($0, fp.centre) }.min()!
            XCTAssertGreaterThan(d, fp.radius + ItemLayout.cableRadius, "the cable runs through \(fp.name)")
        }
    }

    func testFoilScraps() {
        let scraps = ItemLayout.foilScraps(seed: TranquilityConfig().seed)
        XCTAssertGreaterThanOrEqual(scraps.count, 30)
        XCTAssertLessThanOrEqual(scraps.count, 60)
        XCTAssertTrue(scraps.allSatisfy { $0.size >= 0.05 && $0.size <= 0.5 })
        XCTAssertGreaterThanOrEqual(scraps.filter { simd_length($0.centre) > 30 }.count, 5)
        XCTAssertLessThanOrEqual(scraps.map { simd_length($0.centre) }.max()!, 150)
        let within = scraps.filter { simd_length($0.centre) >= 10 && simd_length($0.centre) <= 30 }
        XCTAssertGreaterThanOrEqual(within.count, 20)
        // More to the east and west (the ascent path) than north and south.
        let ew = scraps.filter { abs($0.centre.x) > abs($0.centre.y) }.count
        XCTAssertGreaterThan(ew, scraps.count - ew)
    }

    // MARK: Fifty-seven years of dust

    /// White cloth and paint on the 1969 items are dull and visibly dusty: the upward faces under
    /// drifts and deposits (drawn as soil), the faces that looked at the ascent blast dirtier than
    /// those turned away, a soil skirt at the ground fading upward, cleaner cloth between the
    /// drifts; all well below the modern suits' fabric. Large flat faces get vertices for it first.
    func testWhiteThingsAreDustyAndDull() throws {
        let fabric = try material("items.fabric"), paint = try material("items.paint"), dust = try material("items.dust")
        XCTAssertEqual(scene.materials[dust.index].shadingModel, .regolith)
        // The weathering's idea of the cloth's albedo (ItemMaterials.weather) is its texture's mean.
        let texID = try XCTUnwrap(scene.materials[fabric.index].baseColorTexture)
        let tex = scene.textures[texID.index]
        guard case let .pixels(px) = tex.source else { return XCTFail("fabric texture has no pixels") }
        var sum: Float = 0
        let count = tex.width * tex.height
        for i in 0..<count { sum += ColorMath.srgbToLinear(Float(px[i * 4]) / 255) }
        let fabricBase: Float = 0.86
        XCTAssertEqual(sum / Float(count), fabricBase, accuracy: 0.03, "ItemMaterials.weather's fabric base")

        var up = SIMD3<Float>.zero, side = SIMD3<Float>.zero, nUp: Float = 0, nSide: Float = 0
        var toward: Float = 0, away: Float = 0, nToward: Float = 0, nAway: Float = 0
        var low: Float = 0, high: Float = 0, nLow: Float = 0, nHigh: Float = 0
        var deposits = 0, sideMax: Float = 0, lowestDeposit: Float = 1
        for p in pieces where p.name.hasPrefix("plss") || p.name.hasPrefix("bag") || p.name.hasPrefix("lrrr") {
            for (m, g) in p.batch.parts where m == fabric || m == paint || m == dust {
                let base: SIMD3<Float> = m == dust ? ItemWeather.depositAlbedo : SIMD3(repeating: m == fabric ? fabricBase : 0.92)
                if m == dust { deposits += g.indices.count / 3 }
                for v in g.vertices {
                    let h = v.position.y - terrain.height(x: v.position.x, z: v.position.z)
                    let c = ItemWeather.unpack(v.color)
                    let a = SIMD3(c.x, c.y, c.z) * base
                    if m == dust { lowestDeposit = min(lowestDeposit, v.normal.y) }
                    if h > 0.05 && v.normal.y > 0.85 { up += a; nUp += 1 }
                    guard m != dust, abs(v.normal.y) < 0.25 else { continue }
                    if h > 0.05 { side += a; nSide += 1; sideMax = max(sideMax, a.y) }
                    if h < 0.04 { low += a.y; nLow += 1 } else if h > 0.16 && h < 0.4 { high += a.y; nHigh += 1 }
                    let out = SIMD2(v.position.x, v.position.z)
                    let facing = -(v.normal.x * out.x + v.normal.z * out.y) / simd_length(out)
                    if h > 0.05 && facing > 0.6 { toward += a.y; nToward += 1 } else if h > 0.05 && facing < -0.6 { away += a.y; nAway += 1 }
                }
            }
        }
        for n in [nUp, nSide, nToward, nAway, nLow, nHigh] { XCTAssertGreaterThan(n, 300) }
        XCTAssertGreaterThan(deposits, 1000, "dust deposits drawn as soil")
        XCTAssertGreaterThan(lowestDeposit, ItemWeather.Deposit.upFrom, "deposits lie on upward faces")
        up /= nUp; side /= nSide
        // Clean Beta cloth is ~0.75 and the visitors' new suit fabric ~0.7: nothing old is near that.
        let visitors = Scene()
        _ = VisitorMaterials(scene: visitors, config: TranquilityConfig(), lampNits: 1, panelNits: 1)
        let suit = try XCTUnwrap(visitors.materials.first { $0.name == "visitor.fabric" }).baseColor.y
        XCTAssertLessThan(side.max(), 0.3, "sides: dulled white under dust")
        XCTAssertLessThan(side.max(), 0.45 * suit, "the old gear well below the suits")
        XCTAssertGreaterThan(sideMax, 0.25, "cleaner cloth shows between the drifts")
        XCTAssertLessThan(up.y, 0.92 * side.y, "upward faces darker with dust (and most of them soil)")
        XCTAssertGreaterThan(up.y, 0.1, "dust, not shadow")
        XCTAssertLessThan(toward / nToward, 0.92 * away / nAway, "the side the ascent blast hit is dirtier")
        XCTAssertLessThan(low / nLow, 0.8 * high / nHigh, "a soil skirt at the ground, fading upward")
        // Refinement: a 0.6 m quad becomes vertices every few centimetres, crack-free (shared midpoints).
        var quad = MeshGeometry()
        for (x, z) in [(0, 0), (0.6, 0), (0.6, 0.6), (0, 0.6)] as [(Float, Float)] {
            quad.vertices.append(Vertex(position: SIMD3(x, 0, z), normal: SIMD3(0, 1, 0), tangent: SIMD4(1, 0, 0, 1),
                                        uv0: SIMD2(x, z), color: 0xFFFF_FFFF))
        }
        quad.indices = [0, 2, 1, 0, 3, 2]
        let fine = ItemWeather.refined(quad, maxEdge: ItemWeather.filmVertexSpacing)
        var longest: Float = 0
        for t in stride(from: 0, to: fine.indices.count, by: 3) {
            let a = fine.vertices[Int(fine.indices[t])].position, b = fine.vertices[Int(fine.indices[t + 1])].position,
                c = fine.vertices[Int(fine.indices[t + 2])].position
            longest = max(longest, simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
            XCTAssertGreaterThan(simd_cross(b - a, c - a).y, 0, "winding kept")
        }
        // Vertices every 4 cm (the deposits' edges follow the dust's contour between them, so finer is smoother).
        XCTAssertLessThan(longest, 0.06)
        XCTAssertGreaterThanOrEqual(fine.indices.count / 3, 2 * 4 * 4 * 4 * 4)
        XCTAssertLessThanOrEqual(fine.indices.count / 3, 2 * 4 * 4 * 4 * 4 * 4)
    }

    /// Near the stage, where the ascent blast's dust came down, a top is under dust almost
    /// everywhere (seen up-sun, a white top between drifts shone beside the dark soil); far out
    /// the drifts still leave cleaner cloth between them, and sides keep their drifts everywhere.
    func testTopsNearTheStageUnderDust() {
        func stats(_ r: Float, _ n: SIMD3<Float>) -> (mean: Float, covered: Float) {
            var sum: Float = 0, covered: Float = 0, count: Float = 0
            for i in 0..<40 {
                for j in 0..<40 {
                    let a = Float(i) * 0.013, b = Float(j) * 0.017
                    let x = -r + a, z = 1.5 + b
                    let p = SIMD3(x, terrain.height(x: x, z: z) + 0.3, z)
                    let f = ItemWeather.filmCoverage(p, n, terrain: terrain, seed: 11).film
                    sum += f; count += 1
                    if f > 0.85 { covered += 1 }
                }
            }
            return (sum / count, covered / count)
        }
        let up = SIMD3<Float>(0, 1, 0), west = SIMD3<Float>(-1, 0, 0)
        let near = stats(6, up), far = stats(26, up), side = stats(6, west)
        XCTAssertGreaterThan(near.covered, 0.8, "a top by the stage is all but covered")
        XCTAssertLessThan(far.covered, near.covered - 0.08, "far out, cleaner cloth between the drifts")
        XCTAssertLessThan(side.covered, 0.8, "sides keep their drifts")
    }

    /// The TV cable has lain on the soil since 1969: where it lies on the ground its top is a
    /// deposit drawn as soil (it read as a clean white line up-sun), only on upward faces of the
    /// lying stretches, and its jacket is no lighter than a dusty grey.
    func testCableTopIsADeposit() throws {
        let cable = try piece("tv.cable")
        let dust = try material("items.dust"), jacket = try material("items.cable")
        let deposit = try XCTUnwrap(cable.batch.parts[dust], "a deposit on the cable")
        let film = try XCTUnwrap(cable.batch.parts[jacket])
        let nDeposit = deposit.indices.count / 3, nJacket = film.indices.count / 3
        XCTAssertGreaterThan(Float(nDeposit), 0.12 * Float(nDeposit + nJacket), "the lying cable's top under dust")
        for v in deposit.vertices {
            XCTAssertGreaterThan(v.normal.y, 0.25, "deposits on the top")
            let h = v.position.y - TVCable.restingGround(SIMD2(v.position.x, v.position.z), terrain)
            XCTAssertLessThan(h, 0.1, "on the lying stretches")
        }
        // Where its jacket still shows on top, a lying stretch is dustier than the hanging ends.
        var lying: Float = 0, nLying: Float = 0, hanging: Float = 0, nHanging: Float = 0
        for v in film.vertices where v.normal.y > 0.3 {
            let h = v.position.y - TVCable.restingGround(SIMD2(v.position.x, v.position.z), terrain)
            let c = ItemWeather.unpack(v.color).y
            if h < 0.02 { lying += c; nLying += 1 } else if h > 0.3 { hanging += c; nHanging += 1 }
        }
        XCTAssertGreaterThan(nHanging, 10)
        if nLying > 10 { XCTAssertLessThan(lying / nLying, 0.95 * hanging / nHanging, "lying stretches dustier") }
    }

    // MARK: Soft goods and small things on the soil

    /// The overshoes are bedded in the soil and meet it over a patch, not along a line (one lying on
    /// its side read as hovering).
    func testOvershoesLieInTheSoilWithAContactPatch() throws {
        for name in ["overshoe.1a", "overshoe.1b", "overshoe.2a", "overshoe.2b"] {
            let p = try piece(name)
            let c = IG.clearance(p.batch, terrain)
            XCTAssertLessThan(c.min, -0.008, "\(name) is not bedded in the soil")
            let near = vertices(p).filter { abs($0.y - terrain.height(x: $0.x, z: $0.z)) < 0.006 }
            XCTAssertGreaterThan(near.count, 40, "\(name) touches the soil at only \(near.count) vertices")
            // The patch has an extent in both directions, not a single edge.
            let xs = near.map(\.x), zs = near.map(\.z)
            let spread = min(xs.max()! - xs.min()!, zs.max()! - zs.min()!)
            XCTAssertGreaterThan(spread, 0.03, "\(name)'s contact is a line")
        }
    }

    /// The overshoes lie as an empty shoe comes to rest: on its sole or on its side, low on the soil,
    /// none stood on end on its tall heel shaft (sole up, one balanced on the shaft and cast a long
    /// straight-ended shadow). The strap and tongue lie on the upper's cloth.
    func testOvershoesRestLowAndTheirStrapsLieOnTheUpper() throws {
        for name in ["overshoe.1a", "overshoe.1b", "overshoe.2a", "overshoe.2b"] {
            XCTAssertNotEqual(ItemLayout.overshoePose(name), 2, "\(name) is sole up")
            // Upright an overshoe stands ~16 cm at its heel shaft; on end it stood over 20 cm.
            let c = IG.clearance(try piece(name).batch, terrain)
            XCTAssertLessThan(c.max, 0.19, "\(name) stands \(c.max) m tall")
        }
        // The buckled strap and the tongue lie on the cloth, following its folds across their width
        // (they were rigid boards whose edges stood off the slumped upper).
        let m = ItemMaterials(scene: Scene())
        var rng = ContentRNG(seed: 5)
        let shoe = JettisonBuilder.overshoe(m, rng: &rng).batch
        let cloth = try XCTUnwrap(shoe.parts[m.chromel]).vertices.map(\.position)
        for (name, id) in [("strap", m.webbing), ("tongue", m.fabric)] {
            let part = try XCTUnwrap(shoe.parts[id]).vertices.map(\.position)
            var gaps = part.map { p in cloth.reduce(Float.infinity) { min($0, simd_distance($1, p)) } }
            gaps.sort()
            // The strap's 5 mm lift and 3 mm thickness, the tongue's 3 mm, and the 2–3 mm cloth cells.
            let p90 = gaps[gaps.count * 9 / 10]
            XCTAssertLessThan(p90, name == "strap" ? 0.01 : 0.007, "the \(name) stands off the upper: 90 % within \(p90) m")
        }
    }

    /// What was thrown down has settled into the soil, 0.5–2 cm (a little more where a soft bag slumps
    /// into a hollow), so nothing floats on it.
    func testJettisonedThingsAreBeddedInTheSoil() throws {
        let names = ["overshoe.1a", "overshoe.1b", "overshoe.2a", "overshoe.2b", "lioh.1", "lioh.2", "lioh.container",
                     "bag.trash.1", "bag.trash.2", "bag.jettison", "tool.tongs", "tool.hammer", "tool.extension", "tool.scoop"]
        for name in names {
            let c = IG.clearance(try piece(name).batch, terrain)
            XCTAssertLessThan(c.min, -0.004, "\(name) sits on the soil, not in it")
            XCTAssertGreaterThan(c.min, -0.04, "\(name) is buried \(-c.min) m deep")
        }
    }

    /// The tongs and the hammer lie flat: along their whole length the shaft is on the soil. Propped
    /// on the T grip or the head, a shaft 6–8 cm up drew a grey stippled band (the screen-space contact
    /// shadow) on the soil under it.
    func testToolsLieFlatOnTheSoil() throws {
        for name in ["tool.tongs", "tool.hammer"] {
            var lowest: [SIMD2<Int32>: Float] = [:]
            for v in vertices(try piece(name)) {
                let k = SIMD2<Int32>((SIMD2(v.x, v.z) / 0.05).rounded(.down))
                lowest[k] = min(lowest[k] ?? .infinity, v.y - terrain.height(x: v.x, z: v.z))
            }
            let high = lowest.filter { $0.value > 0.03 }.count
            XCTAssertLessThan(Float(high), 0.1 * Float(lowest.count), "\(name): \(high) of \(lowest.count) 5 cm cells hang over the soil")
        }
    }

    /// The LRRR's carrying fitting lies across the sun, so it shows its own shadow, and is pressed into the soil.
    func testHockeyStickLiesAcrossTheSunInTheSoil() throws {
        var angle = abs(EASEPBuilder.hockeyStickBearing - 88.84).truncatingRemainder(dividingBy: 180)
        angle = min(angle, 180 - angle)
        XCTAssertGreaterThan(angle, 45, "the fitting lies along the light and hides its shadow under itself")
        XCTAssertLessThan(IG.clearance(try piece("lrrr.fitting").batch, terrain).min, -0.006)
    }

    /// Beta-cloth sacks fold softly: no sharp paper creases between neighbouring faces of the body
    /// (the gathered neck and the closed ends are tight by design and are left out).
    func testSacksFoldSoftly() throws {
        let fabric = try material("items.fabric")
        for name in ["bag.trash.1", "bag.trash.2", "bag.jettison"] {
            let g = try XCTUnwrap(try piece(name).batch.parts[fabric], name)
            // The sack's long axis: the principal direction of its footprint.
            let xz = g.vertices.map { SIMD2($0.position.x, $0.position.z) }
            let mean = xz.reduce(.zero, +) / Float(xz.count)
            var sxx: Float = 0, sxz: Float = 0, szz: Float = 0
            for q in xz { let d = q - mean; sxx += d.x * d.x; sxz += d.x * d.y; szz += d.y * d.y }
            let angle = 0.5 * atan2(2 * sxz, sxx - szz)
            let axis = SIMD2(cos(angle), sin(angle))
            let along = xz.map { simd_dot($0 - mean, axis) }
            let lo = along.min()!, hi = along.max()!, mid = (lo + hi) / 2
            var faces: [SIMD3<Float>] = []
            var edges: [SIMD2<UInt32>: [Int]] = [:]
            for t in stride(from: 0, to: g.indices.count - 2, by: 3) {
                let i = [g.indices[t], g.indices[t + 1], g.indices[t + 2]]
                guard i.allSatisfy({ abs(along[Int($0)] - mid) < 0.18 * (hi - lo) }) else { continue }
                let p = i.map { g.vertices[Int($0)].position }
                let n = simd_cross(p[1] - p[0], p[2] - p[0])
                guard simd_length(n) > 1e-12 else { continue }
                faces.append(simd_normalize(n))
                for (a, b) in [(i[0], i[1]), (i[1], i[2]), (i[2], i[0])] { edges[SIMD2(min(a, b), max(a, b)), default: []].append(faces.count - 1) }
            }
            var angles: [Float] = edges.values.filter { $0.count == 2 }.map {
                acos(min(1, max(-1, simd_dot(faces[$0[0]], faces[$0[1]])))) * 180 / .pi
            }
            angles.sort()
            XCTAssertGreaterThan(angles.count, 1000)
            let p95 = angles[angles.count * 95 / 100]
            // Now 11–14°; the old sharp creases gave 47–57°.
            XCTAssertLessThan(p95, 25, "\(name): 5 % of its folds turn by more than \(p95)°")
        }
    }

    /// The fallen cloth's folds are irregular, of mixed scale and direction: the hem ripples are
    /// spaced unevenly and slant their own ways, a few long drape folds cross the cloth at an angle,
    /// and many small crumples lie every way. (Evenly spaced identical sine ridges read as a
    /// corrugated sheet.)
    func testFlagFoldsAreIrregular() {
        var rng = ContentRNG(seed: 11)
        let folds = FlagBuilder.folds(W: 1.52, H: 0.91, rng: &rng)
        let hem = folds.filter(\.fromStart).sorted { $0.centre.x < $1.centre.x }
        XCTAssertGreaterThanOrEqual(hem.count, 5)
        let gaps = zip(hem.dropFirst(), hem).map { $0.centre.x - $1.centre.x }.filter { $0 > 0.02 }
        let mean = gaps.reduce(0, +) / Float(gaps.count)
        let sd = sqrt(gaps.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(gaps.count))
        XCTAssertGreaterThan(sd / mean, 0.2, "the hem's folds are evenly spaced")
        XCTAssertGreaterThan(Set(hem.map { Int(atan2($0.dir.y, $0.dir.x) * 20) }).count, 4, "the hem's folds all run one way")
        XCTAssertGreaterThan(Set(hem.map { Int($0.half * 30) }).count, 3, "the hem's folds are all one length")
        let long = folds.filter { !$0.fromStart && $0.half > 0.25 }
        XCTAssertGreaterThanOrEqual(long.count, 3, "no long drape folds")
        // Not along the stripes nor straight down the cloth.
        XCTAssertTrue(long.contains { abs($0.dir.x) > 0.25 && abs($0.dir.y) > 0.25 }, "no fold slants across the cloth")
        let small = folds.filter { !$0.fromStart && $0.half < 0.12 }
        XCTAssertGreaterThan(small.count, 30, "no crumples")
        var quadrants = Set<Int>()
        for f in small { quadrants.insert(Int((atan2(f.dir.y, f.dir.x) + .pi) / (.pi / 4)) % 4) }
        XCTAssertEqual(quadrants.count, 4, "the crumples all lie one way")
    }

    /// The folded-back corner is the thin cloth lying on the cloth it covers, not a raised slab, and
    /// soil drifted over the hems is drawn as the ground: the cloth reaches the soil's tone before
    /// the soil closes over it.
    func testFlagCornerLiesOnTheClothAndTheSoilJoinsTheGround() throws {
        let flag = try piece("flag")
        let cloth = try XCTUnwrap(flag.batch.parts[try material("items.flag")])
        let soil = try XCTUnwrap(flag.batch.parts[try material("items.dust")], "no soil over the hems")
        XCTAssertGreaterThan(soil.indices.count / 3, 50)
        // Cloth: where it has come down to the drawn ground under the drifted soil it is dusted to the
        // soil's tone; it keeps its colour where it lies clear.
        var near: [Float] = [], clear: [Float] = []
        var highest: Float = 0
        for v in cloth.vertices {
            let ground = max(terrain.height(x: v.position.x, z: v.position.z), terrain.height(x: v.position.x, z: v.position.z, footprint: 0.05))
            let c = ItemWeather.unpack(v.color)
            let k = (c.x + c.y + c.z) / 3
            let h = v.position.y - ground
            // (The cloth's edge, a thin wall standing on the soil round the hems, keeps its colour where
            // no soil drifted over it: only the cloth's face counts here.)
            guard abs(v.normal.y) > 0.5 else { continue }
            if h < 0.001 { near.append(k) } else if h > 0.008 { clear.append(k) }
            highest = max(highest, h)
        }
        XCTAssertGreaterThan(near.count, 20)
        let nearMean = near.reduce(0, +) / Float(near.count), clearMean = clear.reduce(0, +) / Float(clear.count)
        XCTAssertLessThan(nearMean, 0.6 * clearMean, "cloth meeting the soil keeps its colour: \(nearMean) vs \(clearMean)")
        // Thin nylon: nothing of the cloth stands as high as a slab would (folds up to ~3 cm, the bar 2 cm).
        XCTAssertLessThan(highest, 0.045)
    }

    /// The flag's wrinkles are isotropic in the cloth: no streaks along the stripes.
    func testFlagReliefIsNotStreaked() {
        XCTAssertGreaterThanOrEqual(ItemTextures.flagTextureWidth, 2048)
        var gu: Float = 0, gv: Float = 0
        let n = 240, e: Float = 0.002   // metres
        for j in 1..<n / 2 {
            for i in 1..<n {
                // Away from the packing folds, which are deliberately straight.
                let u = Float(i) / Float(n), v = Float(j) / Float(n / 2)
                if [0.25, 0.5, 0.75].contains(where: { abs(v - $0) < 0.03 }) || [0.25, 0.5, 0.75].contains(where: { abs(u - $0) < 0.02 }) { continue }
                let h = ItemTextures.flagHeight(u, v)
                gu += abs(ItemTextures.flagHeight(u + e / 1.52, v) - h)
                gv += abs(ItemTextures.flagHeight(u, v + e / 0.91) - h)
            }
        }
        XCTAssertEqual(gu / gv, 1, accuracy: 0.35, "relief slopes along and across the cloth differ: \(gu / gv)")
    }

    /// Thin nylon: the folds are narrow and sharp-crested with broad soft valleys (a Gaussian crest read
    /// as low blobby bumps); there are long drape folds, a few fallen over to one side, and pinches where
    /// short creases run out from one point.
    func testFlagFoldsAreNarrowSharpAndVaried() {
        // Sharper at the crest than a Gaussian of the same width, softer in its tails.
        XCTAssertLessThan(FlagBuilder.Fold.profile(0.3), exp(-0.09) - 0.15, "the crest is round")
        XCTAssertGreaterThan(FlagBuilder.Fold.profile(2), 1.5 * exp(-4), "the valleys are steep")
        var rng = ContentRNG(seed: 11)
        let folds = FlagBuilder.folds(W: 1.52, H: 0.91, rng: &rng)
        let long = folds.filter { !$0.fromStart && $0.half > 0.25 }
        XCTAssertGreaterThanOrEqual(long.count, 5)
        XCTAssertLessThan(long.map(\.width).max()!, 0.035, "the drape folds are broad")
        XCTAssertGreaterThanOrEqual(long.filter { abs($0.lean) > 0.65 }.count, 2, "no fold has fallen over")
        let hem = folds.filter { $0.fromStart && $0.half > 0.1 }
        XCTAssertLessThan(hem.map(\.width).max()!, 0.025, "the hem's ripples are broad")
        XCTAssertGreaterThanOrEqual(folds.filter { $0.fromStart && $0.half < 0.07 }.count, 9, "no pinches")
        XCTAssertGreaterThanOrEqual(FlagBuilder.clothColumns, 200, "too coarse a grid for narrow folds")
    }

    /// The fine dust on the cloth is a light-to-mid grey: away from the soil drifted over the hems it
    /// never takes the cloth below the dust's own tone (dark soil-toned patches inside the cloth read as
    /// black ink smears), and the dust's patches are soft-edged.
    func testFlagDustIsLightAndSoft() throws {
        let flag = try piece("flag")
        let cloth = try XCTUnwrap(flag.batch.parts[try material("items.flag")])
        func luma(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }
        var checked = 0
        for v in cloth.vertices {
            let ground = max(terrain.height(x: v.position.x, z: v.position.z), terrain.height(x: v.position.x, z: v.position.z, footprint: 0.05))
            guard v.position.y - ground > 0.004 else { continue }
            // Away from the free hems (the fly and the bottom), where the soil drifted over them is
            // allowed to take the cloth to its own tone before the ground closes over it.
            let edge = min((1 - v.uv0.x) * 1.52, (1 - v.uv0.y) * 0.91)
            guard edge > 1.25 * FlagBuilder.Dust.driftWidth else { continue }
            let d = ItemTextures.flagDesign(x: v.uv0.x * 1.52, y: v.uv0.y * 0.91, texel: 0.01)
            let design = simd_mix(simd_mix(ItemTextures.flagWhite, ItemTextures.flagRed, SIMD3(repeating: d.red)),
                                  ItemTextures.flagBlue, SIMD3(repeating: d.blue))
            let c = ItemWeather.unpack(v.color)
            let albedo = design * SIMD3(c.x, c.y, c.z)
            XCTAssertGreaterThan(luma(albedo), 0.6 * min(luma(design), FlagBuilder.Dust.albedo), "dust darker than the soil's fine dust")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 20_000)
        XCTAssertGreaterThanOrEqual(FlagBuilder.Dust.albedo, 0.28)
    }

    /// The top hem is a sleeve over the crossbar: lying on the bar, the cloth is lifted over it, so no
    /// part of the gold tube shows through (a thin gold line across the canton).
    func testFlagSleeveCoversTheBar() {
        let bar = FlagBuilder.Bar(start: SIMD3(0, 0.0065, 0), end: SIMD3(1, 0.0065, 0), radius: 0.0095, joint: 0.62, step: 0.0018)
        var g = MeshGeometry()
        for j in 0...40 {
            for i in 0...100 {
                g.vertices.append(Vertex(position: SIMD3(Float(i) / 100, 0.004, -0.03 + Float(j) * 0.0015), normal: SIMD3(0, 1, 0)))
            }
        }
        FlagBuilder.wrapBar(&g, bar, clothSide: SIMD2(0, 1))
        for v in g.vertices where v.position.x > 0.01 && v.position.x < 0.99 {
            let d = abs(v.position.z)
            let r = v.position.x < 0.62 ? bar.radius : bar.radius - bar.step
            if d < r { XCTAssertGreaterThan(v.position.y, 0.0065 + sqrt(r * r - d * d), "the bar pokes through at \(v.position)") }
        }
        // On the cloth's side it drapes off the bar, not straight down from its top: just past the bar's
        // side the cloth is still well above where it lies (4 mm), and it reaches the ground within a few
        // centimetres.
        let off = g.vertices.filter { $0.position.z > 0.012 && $0.position.z < 0.016 && $0.position.x > 0.3 && $0.position.x < 0.4 }
        XCTAssertFalse(off.isEmpty)
        XCTAssertTrue(off.allSatisfy { $0.position.y > 0.0052 }, "no drape off the bar")
        let down = g.vertices.filter { $0.position.z > 0.025 && $0.position.x > 0.3 && $0.position.x < 0.4 }
        XCTAssertTrue(down.allSatisfy { $0.position.y < 0.0045 }, "the cloth stands off the ground beyond the bar")
    }

    /// The cloth has an edge: a turned-down skirt round it (its thickness, a rounded hem), and here and
    /// there along the free edges it has curled a few millimetres off the soil, so it casts a contact
    /// shadow (lying flat everywhere it read as a decal).
    func testFlagEdgesHaveThicknessAndLiftInPlaces() throws {
        let flag = try piece("flag")
        let cloth = try XCTUnwrap(flag.batch.parts[try material("items.flag")])
        var steep = 0
        for t in stride(from: 0, to: cloth.indices.count - 2, by: 3) {
            let p = (0..<3).map { cloth.vertices[Int(cloth.indices[t + $0])].position }
            let n = simd_cross(p[1] - p[0], p[2] - p[0])
            if simd_length(n) > 1e-10 && abs(simd_normalize(n).y) < 0.35 { steep += 1 }
        }
        XCTAssertGreaterThan(steep, 400, "no thickness at the cloth's edges")
        XCTAssertLessThan(FlagBuilder.Dust.edgeWidth, 0.08)
        XCTAssertGreaterThanOrEqual(FlagBuilder.Hem.curl, 0.004, "the free edges lie flat everywhere")
    }

    // MARK: The flag's design

    /// Fifty five-pointed stars in nine offset rows (6, 5, 6, …), each with a point up; thirteen
    /// stripes, red at top and bottom; the canton over seven of them, 2/5 of the fly wide.
    func testFlagHasFiftyStarsAndThirteenStripes() {
        let W: Float = 1.52, H: Float = 0.91, texel: Float = 0.0005
        let dx = 0.4 * W / 12, dy = H * 7 / 13 / 10
        var stars = 0, perRow: [Int] = []
        for r in 1...9 {
            var n = 0
            for c in 1...11 {
                let s = ItemTextures.flagDesign(x: Float(c) * dx, y: Float(r) * dy, texel: texel).star
                if (c + r) % 2 == 0 { XCTAssertGreaterThan(s, 0.99, "star \(c),\(r)"); n += 1 } else { XCTAssertLessThan(s, 0.01, "gap \(c),\(r)") }
            }
            stars += n; perRow.append(n)
        }
        XCTAssertEqual(stars, 50)
        XCTAssertEqual(perRow, [6, 5, 6, 5, 6, 5, 6, 5, 6])
        // A star, not a dot: in along its points, out between them; one point up (−y on the cloth).
        let R: Float = 0.0616 * H / 2
        XCTAssertLessThan(ItemTextures.starDistance(SIMD2(0, 0.9 * R), radius: R), 0, "the upward point")
        XCTAssertGreaterThan(ItemTextures.starDistance(SIMD2(0, -0.9 * R), radius: R), 0, "between the lower points")
        XCTAssertGreaterThan(ItemTextures.starDistance(SIMD2(0.6 * R * sin(.pi / 5), 0.6 * R * cos(.pi / 5)), radius: R), 0,
                             "between two points at 0.6 R")
        XCTAssertLessThan(ItemTextures.starDistance(SIMD2(0.3 * R, 0.1 * R), radius: R), 0, "the body")
        let up = ItemTextures.flagDesign(x: 1 * dx, y: 1 * dy - 0.85 * R, texel: texel).star
        let down = ItemTextures.flagDesign(x: 1 * dx, y: 1 * dy + 0.85 * R, texel: texel).star
        XCTAssertGreaterThan(up, 0.9, "the point is up the hoist")
        XCTAssertLessThan(down, 0.1)
        // Stripes down the fly beyond the canton: red, white, … red.
        for k in 0..<13 {
            let red = ItemTextures.flagDesign(x: 1.2, y: (Float(k) + 0.5) * H / 13, texel: texel).red
            XCTAssertEqual(red, k % 2 == 0 ? 1 : 0, accuracy: 0.01, "stripe \(k)")
        }
        let canton = ItemTextures.flagDesign(x: 0.4 * W - 0.01, y: H * 7 / 13 - 0.01, texel: texel)
        XCTAssertEqual(canton.blue, 1, accuracy: 0.01)
        XCTAssertEqual(canton.red, 0, accuracy: 0.01, "no stripes in the canton")
        XCTAssertEqual(ItemTextures.flagDesign(x: 0.4 * W + 0.01, y: 0.1, texel: texel).blue, 0, accuracy: 0.01)
    }

    /// Bleached by 57 years of sun, but the design still reads: red is red, blue is blue, the white
    /// the lightest and well short of clean white; the cloth is whole (no alpha cut-outs, which
    /// drew a sawtooth comb along the hem) and the albedo is even (no blotches).
    func testFlagIsFadedButReadable() throws {
        let red = ItemTextures.flagRed, blue = ItemTextures.flagBlue, white = ItemTextures.flagWhite
        func luma(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }
        XCTAssertGreaterThan(red.x, 1.8 * red.y, "the red stripes are red")
        XCTAssertGreaterThan(blue.z, 1.4 * blue.x, "the canton is blue")
        XCTAssertGreaterThan(luma(white), 1.6 * luma(red), "white against red")
        XCTAssertGreaterThan(luma(white), 2.4 * luma(blue), "stars against the canton")
        XCTAssertLessThan(white.max(), 0.7, "faded, not clean white")
        let flag = try XCTUnwrap(scene.materials.first { $0.name == "items.flag" })
        XCTAssertNotEqual(flag.alphaMode, .mask)
        let tex = scene.textures[try XCTUnwrap(flag.baseColorTexture).index]
        guard case let .pixels(px) = tex.source else { return XCTFail("flag texture has no pixels") }
        // Every texel opaque; the white stripes (a band through the middle of the second, away
        // from the seams) vary by only a few per cent across the fly.
        var opaque = true
        for i in stride(from: 3, to: px.count, by: 4) where px[i] != 255 { opaque = false; break }
        XCTAssertTrue(opaque, "alpha cut-outs in the cloth")
        var values: [Float] = []
        let row = Int(1.5 / 13 * Float(tex.height))
        for x in stride(from: tex.width / 2, to: tex.width * 9 / 10, by: 4) {
            values.append(ColorMath.srgbToLinear(Float(px[(row * tex.width + x) * 4 + 1]) / 255))
        }
        let mean = values.reduce(0, +) / Float(values.count)
        let spread = values.map { abs($0 - mean) }.max()!
        XCTAssertLessThan(spread / mean, 0.12, "the white stripe is blotchy: ±\(spread / mean)")
    }

    /// The staff of the solar-wind collector is a 1-inch tube (at walk-through distance a thinner
    /// one fell under a pixel and drew a dashed line).
    func testSolarWindStaffIsAnInchThick() {
        XCTAssertGreaterThanOrEqual(2 * FlagBuilder.swcLowerRadius, 0.025)
        XCTAssertGreaterThanOrEqual(2 * FlagBuilder.swcUpperRadius, 0.022)
        XCTAssertLessThan(FlagBuilder.swcUpperRadius, FlagBuilder.swcLowerRadius, "the upper tube telescopes into the lower")
    }

    // MARK: Small props

    /// The LRRR's carrying cover lies on the soil: a thin tray bedded a few millimetres in, nowhere
    /// more than its own thickness and dish above the ground under it, soil banked against its rim,
    /// and evenly filmed (no deposits drawn as soil on it, which blotched it like a cow's hide).
    func testLRRRCoverLiesOnTheSoil() throws {
        let cover = try piece("lrrr.cover")
        let paint = try material("items.paint"), dust = try material("items.dust")
        let tray = try XCTUnwrap(cover.batch.parts[paint])
        var t = MeshBatch(); t.add(tray, paint)
        let c = IG.clearance(t, terrain)
        XCTAssertLessThan(c.min, -0.002, "the tray is not bedded in")
        XCTAssertLessThan(c.max, 0.035, "the tray stands clear of the ground")
        let skirt = try XCTUnwrap(cover.batch.parts[dust], "no soil banked against the rim")
        let lows = skirt.vertices.filter { $0.position.y - terrain.height(x: $0.position.x, z: $0.position.z) < 0.001 }
        XCTAssertGreaterThan(Float(lows.count), 0.1 * Float(skirt.vertices.count), "the skirt does not reach the ground")
        for v in skirt.vertices { XCTAssertLessThan(v.position.y - terrain.height(x: v.position.x, z: v.position.z), 0.012) }
        let tones = tray.vertices.map { ItemWeather.unpack($0.color).y }
        XCTAssertLessThan(tones.max()! - tones.min()!, 0.12 * tones.max()!, "the tray's tone is blotchy")
    }

    /// The TV cable's storage loops are uneven ovals, not drawn-with-compasses circles, and keep
    /// about a circle's length of cable.
    func testCableLoopsAreUneven() {
        var ratios: [Float] = []
        for key: Float in [2.1, 5.4, 9.2, 12.9, 16.6, 19.8] {
            let r: Float = 0.14, n = 720
            var along: [Float] = [], across: [Float] = [], length: Float = 0
            var last = ItemLayout.loopOffset(0, radius: r, key: key)
            for i in 0...n {
                let o = ItemLayout.loopOffset(Float(i) / Float(n) * 2 * .pi, radius: r, key: key)
                along.append(o.along); across.append(o.across)
                length += simd_distance(SIMD2(o.along, o.across), SIMD2(last.along, last.across))
                last = o
            }
            XCTAssertEqual(length / (2 * .pi * r), 1, accuracy: 0.12, "loop \(key) holds \(length) m of cable")
            ratios.append((along.max()! - along.min()!) / (across.max()! - across.min()!))
            // The radius wanders round the turn.
            var radii: [Float] = []
            for i in 0..<n {
                let o = ItemLayout.loopOffset(Float(i) / Float(n) * 2 * .pi, radius: r, key: key)
                radii.append(simd_length(SIMD2(o.along, o.across - r)))
            }
            XCTAssertGreaterThan(radii.max()! / radii.min()!, 1.12, "loop \(key) is a circle")
        }
        XCTAssertGreaterThan(ratios.map { abs($0 - 1) }.max()!, 0.08, "all the loops are round: \(ratios)")
    }

    /// The overshoes' uppers are Chromel-R metal cloth: metallic, a fine basket weave of ~1 mm
    /// yarns (at 2 mm the weave read as a coarse print in the close-up), the albedo's mean what the
    /// weathering assumes; blue silicone soles.
    func testOvershoeUppersAreWovenMetalCloth() throws {
        let chromel = try material("items.chromel")
        let mat = scene.materials[chromel.index]
        XCTAssertEqual(mat.metallic, 1)
        let tex = scene.textures[try XCTUnwrap(mat.baseColorTexture).index]
        guard case let .pixels(px) = tex.source else { return XCTFail("chromel texture has no pixels") }
        var sum: Float = 0, lo: Float = 1, hi: Float = 0
        for i in 0..<tex.width * tex.height {
            let l = ColorMath.srgbToLinear(Float(px[i * 4]) / 255)
            sum += l; lo = min(lo, l); hi = max(hi, l)
        }
        XCTAssertEqual(sum / Float(tex.width * tex.height), ItemTextures.chromelMean, accuracy: 0.04, "ItemTextures.chromelMean")
        XCTAssertGreaterThan(hi - lo, 0.1, "no weave in the albedo")
        let yarn = ItemTextures.chromelUVScale / ItemTextures.chromelCells / 2
        XCTAssertGreaterThan(yarn, 0.0007)
        XCTAssertLessThan(yarn, 0.0015)
        // The weave alternates: a cell's yarns run across its neighbours'.
        let a = (0..<20).map { ItemTextures.chromelWeave(Float($0) / 20 / ItemTextures.chromelCells, 0.5 / ItemTextures.chromelCells) }
        let b = (0..<20).map { ItemTextures.chromelWeave(Float($0) / 20 / ItemTextures.chromelCells, 1.5 / ItemTextures.chromelCells) }
        XCTAssertGreaterThan(a.max()! - a.min()!, 0.5, "yarns across u in one cell")
        XCTAssertLessThan(b.max()! - b.min()!, a.max()! - a.min()!, "and along u in the next")
        let sole = try XCTUnwrap(try piece("overshoe.1a").batch.parts[try material("items.rubber")])
        let c = sole.vertices.map { ItemWeather.unpack($0.color) }.reduce(SIMD4<Float>.zero, +) / Float(sole.vertices.count)
        // Dust is worked into the tread (the vertex colour mixes towards the soil), but the
        // silicone's blue still leads.
        XCTAssertGreaterThan(c.z, 1.04 * c.x, "the soles are blue: \(c)")
        XCTAssertGreaterThan(c.z, c.y, "the soles are blue: \(c)")
    }

    /// The Chromel-R weave covers the same patch of cloth per texel all over the upper: its uvs follow
    /// the cloth's arc length, so no triangle stretches the weave much more one way than the other (a
    /// projection streaked it across the toe cap like wrinkled foil).
    func testOvershoeWeaveIsEvenlyMapped() throws {
        let m = ItemMaterials(scene: Scene())
        var rng = ContentRNG(seed: 5)
        let shoe = JettisonBuilder.overshoe(m, rng: &rng).batch
        let upper = try XCTUnwrap(shoe.parts[m.chromel])
        var stretch: [Float] = [], density: [Float] = []
        for t in stride(from: 0, to: upper.indices.count - 2, by: 3) {
            let v = (0..<3).map { upper.vertices[Int(upper.indices[t + $0])] }
            let e1 = v[1].position - v[0].position, e2 = v[2].position - v[0].position
            let area = simd_length(simd_cross(e1, e2)) / 2
            guard area > 2e-6 else { continue }   // the closed heel and toe tips
            let d1 = v[1].uv0 - v[0].uv0, d2 = v[2].uv0 - v[0].uv0
            let uvArea = abs(d1.x * d2.y - d1.y * d2.x) / 2
            guard uvArea > 0 else { stretch.append(.infinity); continue }
            // Singular values of the map surface → uv, from its first fundamental form.
            let b1 = simd_normalize(e1), b2 = simd_normalize(e2 - b1 * simd_dot(e2, b1))
            let a = simd_float2x2(SIMD2(simd_dot(e1, b1), simd_dot(e1, b2)), SIMD2(simd_dot(e2, b1), simd_dot(e2, b2)))
            let u = simd_float2x2(d1, d2)
            let j = u * a.inverse
            let g = j.transpose * j
            let tr = g[0][0] + g[1][1], det = g[0][0] * g[1][1] - g[0][1] * g[1][0]
            let disc = sqrt(max(0, tr * tr / 4 - det))
            let s1 = sqrt(tr / 2 + disc), s2 = sqrt(max(1e-12, tr / 2 - disc))
            stretch.append(s1 / s2)
            density.append(sqrt(uvArea / area))
        }
        stretch.sort(); density.sort()
        XCTAssertGreaterThan(stretch.count, 10_000)
        XCTAssertLessThan(stretch[stretch.count * 9 / 10], 1.6, "the weave is stretched one way")
        XCTAssertLessThan(density[density.count * 95 / 100] / density[density.count * 5 / 100], 2.2, "the weave's scale varies over the upper")
        XCTAssertEqual(density[density.count / 2] * ItemTextures.chromelUVScale, 1, accuracy: 0.25, "the weave is not at its scale")
    }

    /// The loose strap lies on the soil, not through it, and is webbing with a thickness and rounded
    /// edges (smooth normals round it), not a flat paper ribbon.
    func testLooseStrapsLieOnTheSoil() throws {
        let webbing = try material("items.webbing")
        let chromel = try material("items.chromel")
        var straps = 0
        for name in ["overshoe.2a", "overshoe.2b", "overshoe.1a", "overshoe.1b"] {
            let shoe = try piece(name).batch
            guard let g = shoe.parts[webbing], let upper = shoe.parts[chromel] else { continue }
            // The loose part, off the shoe (its own straps and heel tab are pressed into the soil with it).
            var lo = SIMD2<Float>(repeating: .infinity), hi = SIMD2<Float>(repeating: -.infinity)
            for v in upper.vertices { lo = simd_min(lo, SIMD2(v.position.x, v.position.z)); hi = simd_max(hi, SIMD2(v.position.x, v.position.z)) }
            lo -= 0.01; hi += 0.01
            let loose = g.vertices.filter { v in
                let p = SIMD2(v.position.x, v.position.z)
                return p.x < lo.x || p.y < lo.y || p.x > hi.x || p.y > hi.y
            }
            guard !loose.isEmpty else { continue }
            straps += 1
            let below = loose.map { $0.position.y - terrain.height(x: $0.position.x, z: $0.position.z) }.min()!
            XCTAssertGreaterThan(below, -0.0012, "\(name)'s strap goes into the ground by \(-below) m")
        }
        XCTAssertGreaterThanOrEqual(straps, 1, "no loose strap")
        XCTAssertGreaterThanOrEqual(JettisonBuilder.Strap.thickness, 0.003)
        let band = JettisonBuilder.band([SIMD3(0, 0, 0), SIMD3(0, 0, 0.05), SIMD3(0, 0, 0.1)], normals: [SIMD3(0, 1, 0)], width: 0.025,
                                        thickness: 0.0032)
        // Round its edges the normals turn through every direction in the section, not four.
        let dirs = Set(band.vertices.map { Int((atan2($0.normal.y, $0.normal.x) + .pi) / (.pi / 8)) })
        XCTAssertGreaterThanOrEqual(dirs.count, 10, "the band has hard edges")
    }

    /// The overshoe's tread: blue-grey silicone, not a toy's blue; soil packed unevenly in the grooves,
    /// most of the way up in places and nearly empty in others, a film of it on the worn ribs.
    func testOvershoeTreadIsPackedWithSoil() throws {
        let m = ItemMaterials(scene: Scene())
        var rng = ContentRNG(seed: 5)
        let shoe = JettisonBuilder.overshoe(m, rng: &rng).batch
        let cake = try XCTUnwrap(shoe.parts[m.dust]).vertices.map(\.position.y)
        let mean = cake.reduce(0, +) / Float(cake.count)
        let sd = sqrt(cake.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(cake.count))
        // The grooves run from the sole's base (8 mm) to the ribs' crowns (0).
        XCTAssertLessThan(mean, 0.0045, "the grooves are mostly empty")
        XCTAssertGreaterThan(sd, 0.0012, "the soil is packed evenly")
        let rubber = try XCTUnwrap(shoe.parts[m.rubber]).vertices.map { ItemWeather.unpack($0.color) }
        let c = rubber.reduce(SIMD4<Float>.zero, +) / Float(rubber.count)
        XCTAssertLessThan(c.z, 1.35 * c.x, "the soles are a saturated blue: \(c)")
    }

    /// The blown-off foil scraps are crumpled film, not faceted mirrors: smooth shared normals and
    /// a rough, dusty sheen (faceted, mirror-smooth scraps drew clusters of glitter on the ground, and
    /// at roughness 0.6 those lying square to the sun still flashed white in the up-sun views).
    func testFoilScrapsAreSmoothAndSatin() throws {
        for name in ["items.foil.gold", "items.foil.silver", "items.foil.aged", "items.foil.inconel"] {
            let mat = try XCTUnwrap(scene.materials.first { $0.name == name })
            XCTAssertGreaterThanOrEqual(mat.roughness, 0.95, name)
            XCTAssertLessThanOrEqual(mat.metallic, 0.35, name)
            XCTAssertLessThanOrEqual(mat.normalScale, 0.3, name)
        }
        var vertices = 0, corners = 0
        for p in pieces where p.name.hasPrefix("foil.") {
            for g in p.batch.parts.values { vertices += g.vertices.count; corners += g.indices.count }
        }
        XCTAssertGreaterThan(corners, 0)
        XCTAssertLessThan(Float(vertices), 0.5 * Float(corners), "the scraps are faceted (a vertex per corner)")
    }

    // MARK: Scene, budget, determinism

    func testSceneValidatesWithinBudget() throws {
        let scene = try TranquilityScene().makeScene()
        try scene.validate()
        let items = scene.instances.filter { $0.name.hasPrefix("items.") }
        XCTAssertGreaterThanOrEqual(items.count, 4)
        let draws = items.reduce(0) { $0 + scene.meshes[$1.mesh.index].submeshes.count }
        XCTAssertLessThanOrEqual(draws, 70, "draw calls")
        let tris = items.reduce(0) { $0 + scene.meshes[$1.mesh.index].triangleCount }
        XCTAssertGreaterThan(tris, 100_000)
        XCTAssertLessThan(tris, 1_100_000, "triangle budget")
        for inst in items {
            XCTAssertEqual(inst.flags, InstanceFlags.default, "static, shadowed, ray traced: \(inst.name)")
        }
        for name in ["easep", "psep", "lrrr", "lrrr-cubes", "flag", "tv-cable", "tv", "jettison", "plss", "foil"] {
            XCTAssertNotNil(TranquilityCameras.all[name], "camera \(name)")
        }
    }

    func testDeterministicForAFixedSeed() {
        let a = Self.assemble(seed: 7).1.flatMap(\.pieces), b = Self.assemble(seed: 7).1.flatMap(\.pieces)
        XCTAssertEqual(a.count, b.count)
        for (pa, pb) in zip(a, b) {
            XCTAssertEqual(pa.name, pb.name)
            let sa = pa.batch.order.reduce(SIMD3<Float>.zero) { $0 + pa.batch.parts[$1]!.vertices.reduce(.zero) { $0 + $1.position } }
            let sb = pb.batch.order.reduce(SIMD3<Float>.zero) { $0 + pb.batch.parts[$1]!.vertices.reduce(.zero) { $0 + $1.position } }
            XCTAssertEqual(sa, sb, pa.name)
        }
    }
}
