import DemoKit
import Metal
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
        XCTAssertLessThan(m.roughness, 0.82, "a fabric sheen on the cushions' crowns")
        XCTAssertGreaterThan(m.roughness, 0.7, "not crumpled silver")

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
    /// along its pinned borders, swelling 1-3 cm between them (a flat stitched blanket, not 3-5 cm
    /// upholstery cushions), long along the rows.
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
        // Distinct dimples: between two neighbours in a row the sheet rises again (a cushion), where
        // dimples half a pitch long had merged into a trough along the row.
        var between = 0
        for a in q.standoffs {
            for b in q.standoffs where b.x > a.x && b.x - a.x < 0.36 && abs(b.y - a.y) < 0.05 {
                let m = (a + b) / 2
                guard m.x > 0.15, m.x < size.x - 0.15 else { continue }
                XCTAssertGreaterThan(q.height(m.x, m.y), 0.006, "a cushion between the standoffs at \(m)")
                between += 1
            }
        }
        XCTAssertGreaterThan(between, 0)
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
        XCTAssertGreaterThan(p95, 0.01, "pillows of a centimetre or two")
        XCTAssertLessThan(p95, 0.035, "not upholstery cushions")
        XCTAssertGreaterThan(p95 - p10, 0.008, "relief, not a lifted flat sheet")
        XCTAssertGreaterThan(tiltV, 0.8 * tiltU, "cushions, but not tilting sideways much more than up and down (the night lamp rakes them from the side)")
        for u in stride(from: Float(0), through: size.x, by: 0.05) {
            XCTAssertLessThan(q.height(u, 0), 0.001, "pinned at the stud rows")
            XCTAssertLessThan(q.height(u, size.y), 0.001)
        }
    }

    /// A quilted black panel on a face: pillowing off the face, its outer ends loose and wavy (the
    /// outline is not a ruled rectangle), the mesh within its budget.
    func testBlackPanelGeometry() throws {
        let scene = Scene()
        let ground = LanderGround(toWorld: Site.landerToWorld, heightAt: { LunarTerrain.shared.height(x: $0, z: $1) })
        var kit = LanderKit(materials: LanderMaterials(scene: scene), rng: ContentRNG(seed: 5), ground: ground)
        let f = FaceFrame(LanderLayout.Face.quadIII.rawValue)
        let u = Float(-0.03)...(f.width + 0.03), y = LanderBody.blackSplit...LanderBody.sideTop
        LanderBody.panel(&kit, f, .black, u: u, y: y, style: .black, out: 0.006)
        let g = [kit.m.black, kit.m.quilt, kit.m.dusty].compactMap { kit.batch.parts[$0] }
        let verts = g.flatMap(\.vertices).map(\.position)
        let tris = g.reduce(0) { $0 + $1.indices.count / 3 }
        let area = (u.upperBound - u.lowerBound) * (y.upperBound - y.lowerBound)
        XCTAssertNotNil(kit.batch.parts[kit.m.quilt], "the quilted strips in the stitched material")
        XCTAssertLessThan(Float(tris) / area, 5000, "triangles per square metre")
        XCTAssertGreaterThan(Float(tris) / area, 2000, "fine enough for 15 cm dimples")
        let off = verts.map { simd_dot($0 - f.a, f.n) }
        XCTAssertGreaterThan(off.max() ?? 0, 0.02, "pillows stand off the face")
        XCTAssertLessThan(off.max() ?? 1, 0.09)
        // The outer ends: their offsets vary along the edge (loose, waving), by a centimetre or more.
        let end = zip(verts, off).filter { simd_dot($0.0 - f.a, f.eu) < u.lowerBound + 0.005 }.map(\.1)
        XCTAssertGreaterThan(end.count, 10)
        XCTAssertGreaterThan((end.max() ?? 0) - (end.min() ?? 0), 0.01, "the outline is not a ruled line")
        // Every seam taped in grey fabric (it reads as a line from the hero views), standing on the strips.
        let tape = try XCTUnwrap(kit.batch.parts[kit.m.cloth], "seam tape")
        XCTAssertGreaterThan(tape.indices.count, 0)
        for v in tape.vertices { XCTAssertGreaterThan(simd_dot(v.position - f.a, f.n), 0.015) }
    }

    // MARK: Films

    private func kit(seed: UInt64 = 7) -> (Scene, LanderKit) {
        let scene = Scene()
        let ground = LanderGround(toWorld: Site.landerToWorld, heightAt: { LunarTerrain.shared.height(x: $0, z: $1) })
        return (scene, LanderKit(materials: LanderMaterials(scene: scene), rng: ContentRNG(seed: seed), ground: ground))
    }

    /// A sheet of gold film: smooth-shaded (shared vertices), its geometry only gently buckled
    /// (the crinkle is in the normal map), one film colour over the sheet.
    func testFilmSheetsSmoothGentleAndOneColour() throws {
        var (_, k) = kit()
        let f = FaceFrame(LanderLayout.Face.north.rawValue)
        LanderBody.panel(&k, f, .gold, u: 0...0.7, y: 1.6...2.3, style: .foil)
        let g = try XCTUnwrap(k.batch.parts[k.m.gold])
        XCTAssertLessThan(Float(g.vertices.count), 0.4 * Float(g.indices.count), "indexed, smooth-shaded")
        // Vertex normals against the face's normal: buckles, no spikes.
        var tilts = g.vertices.map { acos(min(1, abs(simd_dot($0.normal, f.n)))) * 180 / .pi }
        tilts.sort()
        XCTAssertLessThan(tilts[tilts.count * 95 / 100], 20, "95 % of the film within 20° of the face")
        XCTAssertGreaterThan(tilts[tilts.count / 2], 1.5, "still buckled, not a flat plate")
        // One colour per sheet: the vertex tints vary by a couple of per cent at most.
        let lum = g.vertices.map { v -> Float in
            Float(v.color & 0xFF) + Float((v.color >> 8) & 0xFF) + Float((v.color >> 16) & 0xFF)
        }
        let mu = lum.reduce(0, +) / Float(lum.count)
        let sd = sqrt(lum.reduce(0) { $0 + ($1 - mu) * ($1 - mu) } / Float(lum.count))
        XCTAssertLessThan(sd / mu, 0.02)
    }

    /// Each film panel has its own crinkle scale (and turn): the map's texels per metre differ from
    /// panel to panel by up to e^±0.4, so the stage does not read as one repeated texture.
    func testFilmPanelsVaryTheirCrinkleScale() throws {
        let s = LanderKit.filmStyle(.amber, .foil)
        XCTAssertEqual(s.uvScaleJitter, LanderKit.filmScaleJitter)
        XCTAssertGreaterThan(s.uvScaleJitter, 0.2)
        XCTAssertEqual(LanderKit.filmStyle(.black, .foil).uvScaleJitter, Blanket.Style.foil.uvScaleJitter, "the quilts keep their stitch grid")
        // Six panels in a row on one face: uv length per metre along the face, panel by panel.
        var scales: [Float] = []
        for k in 0..<6 {
            var (_, kt) = kit(seed: UInt64(30 + k))
            let f = FaceFrame(LanderLayout.Face.north.rawValue)
            LanderBody.panel(&kt, f, .amber, u: 0...0.6, y: 1.6...2.2, style: .foil)
            let g = try XCTUnwrap(kt.batch.parts[kt.m.amber])
            var best: Float = 0
            for t in stride(from: 0, to: g.indices.count, by: 3) {
                let a = g.vertices[Int(g.indices[t])], b = g.vertices[Int(g.indices[t + 1])]
                let dp = simd_distance(a.position, b.position)
                guard dp > 0.005 else { continue }
                best = max(best, simd_distance(a.uv0, b.uv0) / dp)
            }
            scales.append(best)
        }
        print("film uv per metre by panel: \(scales)")
        XCTAssertGreaterThan(scales.max()! / scales.min()!, 1.15, "every panel crinkled at one scale")
    }

    /// The footpads' rims and the probes are dull, dusty aluminium, not chrome: the rim a clean
    /// bright ring round each pad, a probe lying in the sun a white rod.
    func testRimsAndProbesDull() throws {
        let (scene, _) = kit()
        let rim = try XCTUnwrap(scene.materials.first { $0.name == "lander.pad.rim" })
        XCTAssertLessThan(rim.metallic, 0.7, "not polished metal")
        XCTAssertGreaterThan(rim.roughness, 0.5, "scuffed by the soil")
        XCTAssertLessThan(rim.baseColor.max(), 0.55)
    }

    /// Settled dust only on the top deck: on the pads and ledges a per-facet split of film and soil
    /// read as camouflage.
    func testDustOnlyOnTheDeck() throws {
        let (scene, _) = build()
        let stage = try XCTUnwrap(scene.instances.first { $0.name == "lander.stage" })
        let mesh = scene.meshes[stage.mesh.index]
        let dusty = try XCTUnwrap(scene.materials.firstIndex { $0.name == "lander.dusty" })
        var count = 0
        for sm in mesh.submeshes where sm.material.index == dusty {
            for i in sm.indexStart..<(sm.indexStart + sm.indexCount) {
                XCTAssertGreaterThan(mesh.vertices[Int(mesh.indices[i])].position.y, LanderLayout.upperDeck - 0.3)
                count += 1
            }
        }
        XCTAssertGreaterThan(count, 0, "the deck still carries some")
    }

    /// The foil's roughness is Toksvig-filtered: glossy where the crumple is resolved (thin
    /// metallised film glints; the old satin 0.32 over soft wrinkles read as paper), wider in the
    /// mips that average the facets away, so distant film shows a sheen instead of sparkling.
    func testFoilRoughnessFiltered() throws {
        XCTAssertEqual(LanderTextures.toksvig(meanNormalLength: 1, alpha2: pow(0.2, 4)), 0.2, accuracy: 1e-4)
        XCTAssertGreaterThan(LanderTextures.toksvig(meanNormalLength: 0.98, alpha2: pow(0.2, 4)), 0.35)
        let maps = LanderTextures.foilMaps(size: 256)
        guard case .texture(let t) = maps.orm.source else { throw XCTSkip("no Metal device: unfiltered ORM") }
        XCTAssertEqual(t.width, 256)
        XCTAssertEqual(maps.normal.width, t.width, "the mips of the normals and the roughness line up")
        func meanRoughness(_ level: Int) -> Float {
            let w = max(1, t.width >> level)
            var px = [UInt8](repeating: 0, count: w * w * 4)
            t.getBytes(&px, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, w), mipmapLevel: level)
            return stride(from: 1, to: px.count, by: 4).reduce(Float(0)) { $0 + Float(px[$1]) / 255 } / Float(w * w)
        }
        let r0 = meanRoughness(0), r3 = meanRoughness(3), r6 = meanRoughness(6)
        print("foil roughness mip 0/3/6: \(r0) \(r3) \(r6)")
        XCTAssertGreaterThan(r0, 0.15, "a gloss, not a mirror of the sky and the ground")
        // (0.36: the film's own lobe is 0.24-0.32, so a shaded panel does not flip between
        // mirroring the black sky and the bright ground at every degree of its billows.)
        XCTAssertLessThan(r0, 0.36, "glossy film where the crumple is resolved: crisp glints")
        XCTAssertGreaterThan(r3, r0)
        XCTAssertGreaterThan(r6, r3)
        XCTAssertLessThan(r6, 0.6, "a sheen far off, not flat paint")
    }

    /// The film is crumpled into flat facets a few centimetres across between sharp creases, tilted
    /// a few degrees every which way: the tone breaks up at the crinkle's scale (no blotches 10-30
    /// cm across, which in shade mirrored the black sky or the bright ground), and the slope is
    /// nearly constant across a facet and jumps at a crease (planar facets throw crisp glints;
    /// soft Gaussian wrinkles shaded like paper or cloth).
    func testFoilCrumpledInFacets() {
        let n = 512
        let slope = LanderTextures.foilSlopeField(n: n)
        var sx: Float = 0, sy: Float = 0
        var mags: [Float] = []
        for g in slope { sx += g.x * g.x; sy += g.y * g.y; mags.append(simd_length(g)) }
        let count = Float(slope.count)
        let rmsX = sqrt(sx / count), rmsY = sqrt(sy / count)
        mags.sort()
        let p99 = mags[mags.count * 99 / 100]
        print("foil slopes RMS u \(rmsX) v \(rmsY), 99th percentile \(p99)")
        XCTAssertGreaterThan(min(rmsX, rmsY), 0.04, "crumpled, not a flat sheet")
        XCTAssertLessThan(max(rmsX, rmsY), 0.16, "a few degrees, not crushed paper")
        XCTAssertLessThan(p99, 0.4, "no steep facets (99 % within ~22°)")
        // Short-range: 10 cm apart the tilts have little in common (no broad blotches).
        let lag = Int(0.1 / LanderTextures.foilRepeat * Float(n))
        var c10: Float = 0
        for y in 0..<n {
            for x in 0..<n {
                let g = slope[y * n + x]
                c10 += simd_dot(g, slope[((y + lag) % n) * n + (x + lag) % n])
            }
        }
        c10 /= sx + sy
        print("foil tilt correlation at 10 cm: \(c10)")
        XCTAssertLessThan(abs(c10), 0.25, "the tone breaks up within a few centimetres")
        // Facets: from one texel (2 mm) to the next the tilt mostly holds; at the creases it jumps.
        var steps: [Float] = []
        for y in 0..<n {
            for x in 0..<n { steps.append(simd_length(slope[y * n + (x + 1) % n] - slope[y * n + x])) }
        }
        steps.sort()
        let median = steps[steps.count / 2], p995 = steps[steps.count * 995 / 1000]
        print("foil tilt steps median \(median), 99.5th percentile \(p995)")
        XCTAssertGreaterThan(p995, 4 * median, "flat facets between sharp creases")
        XCTAssertGreaterThan(LanderTextures.foilFolds.filter(\.sharp).count, 3, "a few long sharp creases")
    }

    /// The black film round the secondary struts is thin and wrinkled (the wrapped films' maps
    /// under a semi-gloss), not the blankets' matte lobe: in the plaque view's shade those struts read as
    /// flat black shapes.
    func testBlackStrutWrapCrinkled() throws {
        let (scene, fresh) = kit()
        var k = fresh
        k.wrap(.black, from: SIMD3(0, 1, 0), to: SIMD3(1, 1, 0), radius: 0.033)
        XCTAssertNotNil(k.batch.parts[k.m.blackWrap])
        XCTAssertNil(k.batch.parts[k.m.black])
        let m = try XCTUnwrap(scene.materials.first { $0.name == "lander.wrap.black" })
        XCTAssertNotNil(m.normalTexture)
        XCTAssertLessThan(m.baseColor.max(), 0.05, "black")
        XCTAssertLessThan(m.roughness * LanderTextures.wrapFilmGloss, 0.45, "a sheen on the wrinkles")
    }

    /// Gold and silver film round a strut is pulled taut in long glossy wrinkles along the tube
    /// (`LanderTextures.wrapFilmMaps`), not the panels' crumple with its dark creases (cork, on a
    /// strut): its normal map tilts round the tube (across the wrinkles) more than along it.
    func testStrutFilmWrappedInLongWrinkles() throws {
        let (scene, fresh) = kit()
        var k = fresh
        k.wrap(.gold, from: SIMD3(0, 1, 0), to: SIMD3(1, 1, 0), radius: 0.07)
        k.wrap(.silver, from: SIMD3(0, 2, 0), to: SIMD3(1, 2, 0), radius: 0.07)
        XCTAssertNotNil(k.batch.parts[k.m.goldWrap])
        XCTAssertNotNil(k.batch.parts[k.m.silverWrap])
        XCTAssertNil(k.batch.parts[k.m.gold], "not the panels' crumpled foil")
        let m = try XCTUnwrap(scene.materials.first { $0.name == "lander.wrap.gold" })
        XCTAssertNotNil(m.normalTexture)
        XCTAssertNil(m.baseColorTexture, "no dark crumple creases")
        let maps = LanderTextures.wrapFilmMaps(size: 256)
        guard case .pixels(let px) = maps.normal.source else { throw XCTSkip("normal map not in memory") }
        var su: Float = 0, sv: Float = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let x = Float(px[i]) / 255 * 2 - 1, y = Float(px[i + 1]) / 255 * 2 - 1
            su += x * x; sv += y * y
        }
        let n = Float(px.count / 4)
        let tiltU = sqrt(su / n), tiltV = sqrt(sv / n)
        print("strut film: RMS tilt round the tube \(tiltU), along it \(tiltV)")
        XCTAssertGreaterThan(tiltU, 1.5 * tiltV, "wrinkles along the tube")
        XCTAssertGreaterThan(tiltU, 0.03, "wrinkled")
        XCTAssertLessThan(tiltU, 0.15, "taut, not crumpled")
    }

    /// The porch's handrails are dull and darker than the ladder's bright aluminium: against the
    /// sun they showed as white neon tubes.
    func testHandrailsDull() throws {
        let (scene, _) = kit()
        let rail = try XCTUnwrap(scene.materials.first { $0.name == "lander.rail" })
        let alu = try XCTUnwrap(scene.materials.first { $0.name == "lander.aluminium" })
        XCTAssertLessThan(rail.baseColor.x, 0.6 * alu.baseColor.x)
        guard case .pixels(let px) = LanderTextures.railORM(size: 32).source else { throw XCTSkip("ORM not in memory") }
        let r = stride(from: 1, to: px.count, by: 4).map { Float(px[$0]) / 255 }
        XCTAssertGreaterThan(r.reduce(0, +) / Float(r.count) * rail.roughness, 0.45, "rough")
    }

    /// The outrigger's black blanket is one rounded, sagging sleeve, not four flat skins meeting at
    /// hard edges (a box of flat black triangles from under it at earthrise): its normals turn
    /// through every direction round the truss.
    func testOutriggerShroudIsASleeve() throws {
        let (_, fresh) = kit()
        var k = fresh
        let a = SIMD3<Float>(2, 3, 0), b = SIMD3<Float>(3.5, 2.6, 0)
        let t = SIMD3<Float>(0, 0, 1)
        LanderBody.shroud(&k, face: (a + SIMD3(0, 0.25, 0) - t * 0.3, a + SIMD3(0, 0.25, 0) + t * 0.3,
                                      a - SIMD3(0, 0.25, 0) - t * 0.3, a - SIMD3(0, 0.25, 0) + t * 0.3),
                          tip: (b + SIMD3(0, 0.09, 0) - t * 0.09, b + SIMD3(0, 0.09, 0) + t * 0.09,
                                b - SIMD3(0, 0.09, 0) - t * 0.09, b - SIMD3(0, 0.09, 0) + t * 0.09))
        let g = try XCTUnwrap(k.batch.parts[k.m.black])
        // Normals round the middle of the sleeve, binned by angle about its axis.
        let axis = simd_normalize(b - a)
        var bins = [Int](repeating: 0, count: 16)
        for v in g.vertices {
            let s = simd_dot(v.position - a, axis) / simd_distance(a, b)
            guard s > 0.3, s < 0.7 else { continue }
            let n = v.normal - axis * simd_dot(v.normal, axis)
            guard simd_length(n) > 0.3 else { continue }
            let up = SIMD3<Float>(0, 1, 0) - axis * axis.y
            let ang = atan2(simd_dot(n, t), simd_dot(n, simd_normalize(up)))
            bins[min(15, Int((ang + .pi) / (2 * .pi) * 16))] += 1
        }
        print("shroud normal bins: \(bins)")
        XCTAssertEqual(bins.filter { $0 == 0 }.count, 0, "normals in every direction round the sleeve: no flat sides")
    }

    /// The foil's colour darkens down its creases (a fold reflects less light out), a little.
    func testFoilDarkerInTheCreases() throws {
        let maps = LanderTextures.foilMaps(size: 256)
        guard case .pixels(let px) = maps.albedo.source else { throw XCTSkip("albedo not in memory") }
        let values = stride(from: 1, to: px.count, by: 4).map { ColorMath.srgbToLinear(Float(px[$0]) / 255) }.sorted()
        let p5 = values[values.count / 20], p50 = values[values.count / 2]
        print("foil albedo 5th percentile \(p5) median \(p50)")
        XCTAssertLessThan(p5, 0.85 * p50, "darker down the creases")
        XCTAssertGreaterThan(p50, 0.8, "the film itself stays bright")
    }

    /// A footpad is a shallow dish pressed into the soil: its bowl curves up from the middle to a
    /// rounded rim a hand's breadth high, the cover dips inside the rim and rises to the socket
    /// (not a flat-topped drum on a 17 cm wall), and it sits 5-7 cm deep.
    func testFootpadIsASunkenDish() throws {
        XCTAssertEqual(LanderLayout.padPenetration, 0.06, accuracy: 0.01)
        let (_, r) = build()
        let fit = try XCTUnwrap(r.legs.first { $0.leg == .north })
        var (_, k) = kit()
        LanderGear.footpad(&k, fit)
        let m = LanderGear.padFrame(fit).inverse
        func local(_ g: MeshGeometry?) -> [SIMD3<Float>] {
            (g?.vertices ?? []).map { m.transformPoint($0.position) }
        }
        let shell = local(k.batch.parts[k.m.rim]), cover = local(k.batch.parts[k.m.padFilm])
        XCTAssertFalse(shell.isEmpty)
        XCTAssertFalse(cover.isEmpty)
        let R = LanderLayout.padDiameter / 2
        func radius(_ p: SIMD3<Float>) -> Float { simd_length(SIMD2(p.x, p.z)) }
        // The bowl rises steadily: lower at 0.3 m than at 0.42 m than at the rim.
        func shellHeight(near r0: Float) -> Float {
            let ys = shell.filter { abs(radius($0) - r0) < 0.01 }.map(\.y)
            return ys.min() ?? .nan
        }
        XCTAssertLessThan(shellHeight(near: 0.3), shellHeight(near: 0.42) - 0.015, "a bowl, not a flat bottom")
        XCTAssertLessThan(shellHeight(near: 0.42), shellHeight(near: R - 0.004) - 0.015)
        XCTAssertLessThan(shell.map(\.y).max() ?? 1, 0.13, "a low rim")
        XCTAssertLessThan(shell.map(radius).max() ?? 1, R + 0.012)
        // The cover: lower just inside the rim than at the rim's top, rising to the socket.
        let rim = shell.filter { radius($0) > R - 0.015 }.map(\.y).max() ?? 0
        let dish = cover.filter { abs(radius($0) - 0.4) < 0.015 }.map(\.y)
        let middle = cover.filter { radius($0) < 0.15 }.map(\.y)
        XCTAssertLessThan(dish.max() ?? 1, rim - 0.005, "the cover dips inside the rim: a dish")
        XCTAssertGreaterThan(middle.min() ?? 0, (dish.max() ?? 1) + 0.04, "a low cone up to the socket")

        // The lip is round and smooth: no gap of more than 2.5° between its vertices round the pad
        // (the crumpled foil rim showed a sawtooth outline).
        let lipAngles = Set(shell.filter { radius($0) > R + 0.002 }.map { Int((atan2($0.z, $0.x) * 180 / .pi * 10).rounded()) })
            .sorted()
        XCTAssertGreaterThan(lipAngles.count, 120)
        let gaps = zip(lipAngles, lipAngles.dropFirst()).map { Float($1 - $0) / 10 }
        XCTAssertLessThan(gaps.max() ?? 360, 2.5, "a round lip")
        // The film is crumpled in the geometry too, a few millimetres (the maps carry the rest).
        let ring = cover.filter { abs(radius($0) - 0.36) < 0.009 }.map(\.y)
        XCTAssertGreaterThan((ring.max() ?? 0) - (ring.min() ?? 0), 0.003, "folds in the film, not a lathe")
        // One sheet of film: no second ring lapped over it, no separate soil layer (alpha-tested
        // soil made hard painted islands, the lap a ring line).
        XCTAssertEqual(k.batch.parts.keys.filter { [k.m.rim, k.m.padFilm, k.m.darkMetal, k.m.aluminium].contains($0) == false }.count, 0)
        // Soil heaped against the inside of the rim on the side the pad slid to: the cover rises
        // there, near the lip, above the other side.
        let side = LanderTextures.padDustSide
        let heap = LanderTextures.padHeap(SIMD2(cos(side), sin(side)) * 0.44)
        let across = LanderTextures.padHeap(-SIMD2(cos(side), sin(side)) * 0.44)
        XCTAssertGreaterThan(heap, 0.8)
        XCTAssertLessThan(across, 0.05)
        // Down-range (world +z, where the terrain's skid mound is) in the pad's frame.
        let s4 = Site.landerToWorld.inverse * SIMD4<Float>(0, 0, 1, 0)
        let f = LanderGear.padFrame(fit)
        let south = SIMD3(s4.x, s4.y, s4.z)
        let down = atan2(simd_dot(south, SIMD3(f.columns.2.x, f.columns.2.y, f.columns.2.z)),
                         simd_dot(south, SIMD3(f.columns.0.x, f.columns.0.y, f.columns.0.z)))
        func lipHeight(towards a: Float) -> Float {
            let ys = cover.filter {
                var d = atan2($0.z, $0.x) - a
                d -= 2 * .pi * (d / (2 * .pi)).rounded()
                return abs(radius($0) - 0.43) < 0.007 && abs(d) < 0.3
            }.map(\.y)
            return ys.reduce(0, +) / Float(max(ys.count, 1))
        }
        XCTAssertGreaterThan(lipHeight(towards: down), lipHeight(towards: down + .pi) + 0.008,
                             "soil heaped inside the rim down-range")
        // Where the terrain's skid mound (`SiteFeatures`) buries the lip: on the down-range side.
        let lipTop = (k.batch.parts[k.m.rim]?.vertices ?? []).map(\.position).filter { m.transformPoint($0).y > 0.113 }
        let buried = lipTop.filter { $0.y < k.ground.y($0.x, $0.z) }
        let buriedAngles = buried.map { p -> Float in
            let q = m.transformPoint(p)
            var d = atan2(q.z, q.x) - down
            d -= 2 * .pi * (d / (2 * .pi)).rounded()
            return abs(d)
        }
        print("pad lip top buried: \(buried.count) of \(lipTop.count), up to \(buriedAngles.max() ?? 0) rad from down-range")
    }

    /// The soil on a pad top (`LanderTextures.padDust`, `padDustCover`) is a blend over the film,
    /// not islands: heavy towards the rim where the soil splashed over it, the film mostly clear
    /// round the socket, thinning out gradually (much of the outer ring part-covered, not all
    /// or nothing). The film is glossy crumpled metal, steep enough to glint, like the struts'
    /// wraps; the soil, matte, non-metallic and grey.
    func testFootpadDustedNotPainted() throws {
        var innerCover: Float = 0, outerCover: Float = 0, partial = 0, n = 0
        for i in 0..<180 {
            for j in 0..<12 {
                let th = Float(i) / 180 * 2 * .pi
                let p0 = SIMD2(cos(th), sin(th))
                let ri = 0.11 + 0.14 * (Float(j) + 0.5) / 12, ro = 0.36 + 0.09 * (Float(j) + 0.5) / 12
                innerCover += LanderTextures.padDustCover(LanderTextures.padDust(p0 * ri, cavity: 0))
                let c = LanderTextures.padDustCover(LanderTextures.padDust(p0 * ro, cavity: 0))
                outerCover += c
                if c > 0.1 && c < 0.9 { partial += 1 }
                n += 1
            }
        }
        innerCover /= Float(n)
        outerCover /= Float(n)
        let soft = Float(partial) / Float(n)
        print("pad soil cover: inner \(innerCover), outer \(outerCover), part-covered \(soft)")
        XCTAssertLessThan(innerCover, 0.12, "the film round the socket mostly clear")
        XCTAssertGreaterThan(outerCover, 0.35, "heavy towards the rim")
        XCTAssertLessThan(outerCover, 0.85, "but the gold still shows there in places")
        XCTAssertGreaterThan(soft, 0.25, "a gradual blend, not islands with edges")
        // The film's crumple: steep facets (RMS slope over 0.2, ~11°) where it is clean.
        var s2: Float = 0, m = 0
        let e: Float = 0.0005
        for i in 0..<4000 {
            let a = Float(i) * 2.399963, r = 0.12 + 0.12 * Float(i % 97) / 97
            let p = SIMD2(cos(a), sin(a)) * r
            let gx = (LanderTextures.padHeight(p + SIMD2(e, 0)) - LanderTextures.padHeight(p - SIMD2(e, 0))) / (2 * e)
            let gy = (LanderTextures.padHeight(p + SIMD2(0, e)) - LanderTextures.padHeight(p - SIMD2(0, e))) / (2 * e)
            s2 += gx * gx + gy * gy
            m += 1
        }
        let rms = (s2 / Float(m)).squareRoot()
        print("pad film RMS slope \(rms)")
        XCTAssertGreaterThan(rms, 0.2, "crumpled steeply enough to glint")
        XCTAssertLessThan(rms, 0.6)
        let scene = Scene()
        _ = LanderMaterials(scene: scene)
        XCTAssertNil(scene.materials.first { $0.name == "lander.pad.dust" }, "no alpha-tested soil layer")
        let film = try XCTUnwrap(scene.materials.first { $0.name == "lander.pad.film" })
        XCTAssertEqual(film.shadingModel, .defaultLit, "metallised film, not matte paint")
        XCTAssertEqual(film.alphaMode, .opaque)
        XCTAssertGreaterThan(film.metallic, 0.9)
        let soil = LanderTextures.padSoil
        XCTAssertLessThan(abs(soil.x - soil.z) / soil.x, 0.15, "grey, not mustard")
    }

    /// The blanket bundles over the corners and fittings are wrapped and taped, irregular and
    /// angular-soft: flat-ish sides and a few folds, not radial lobes round a ball (gourds).
    func testBundlesWrappedNotGourds() {
        for seed in [UInt64(3), 17, 4242] {
            let r = SIMD3<Float>(0.15, 0.12, 0.13)
            let b = BlanketBundle(centre: .zero, radii: r, axis: SIMD3(0, 1, 0), seed: seed)
            // Round the girth just above the belt: few bumps (the old pleats made 7-11 lobes).
            let v = b.size.y * min(b.belt + 0.2, 0.8)
            let n = 240
            let radius = (0..<n).map { i -> Float in
                let p = b.point(Float(i) / Float(n) * b.size.x, v)
                return simd_length(SIMD2(p.x, p.z))
            }
            let mean = radius.reduce(0, +) / Float(n)
            var peaks = 0
            for i in 0..<n {
                let window = (-6...6).map { radius[(i + $0 + n) % n] }
                if radius[i] == window.max()! && radius[i] > window.min()! + 0.002 { peaks += 1 }
            }
            XCTAssertLessThanOrEqual(peaks, 6, "a few corners and folds, not a ring of pleats (seed \(seed))")
            XCTAssertGreaterThan((radius.max()! - radius.min()!) / mean, 0.12, "not round (seed \(seed))")
            // Flat-ish sides: over much of the surface the normal hardly turns across 3 cm.
            let base = b.surface(out: 0)
            var flat = 0, total = 0
            for j in 2..<18 {
                for i in 0..<40 {
                    let u = Float(i) / 40 * b.size.x, vv = Float(j) / 20 * b.size.y
                    let n0 = base(u, vv).1, n1 = base(u + 0.03, vv).1, n2 = base(u, vv + 0.03).1
                    total += 1
                    if simd_dot(n0, n1) > cos(0.1) && simd_dot(n0, n2) > cos(0.1) { flat += 1 }
                }
            }
            // A ball of these radii scores ~0 (its normal turns ~0.2 rad over 3 cm).
            XCTAssertGreaterThan(Float(flat) / Float(total), 0.08, "flat facets (seed \(seed))")
        }
        // Built: the blanket and its tapes.
        var (_, k) = kit()
        k.bundle(.black, centre: SIMD3(0, 3.2, 0), radii: SIMD3(0.15, 0.12, 0.13))
        XCTAssertNotNil(k.batch.parts[k.m.quilt], "a stitched blanket")
        XCTAssertGreaterThan(k.batch.parts[k.m.cloth]?.indices.count ?? 0, 100, "taped")
    }

    /// The quilt: standoffs on a regular staggered lattice, the stitching (texture and valleys)
    /// running between diagonal neighbours, the quilted sheet in the stitched material with its
    /// uvs on the lattice.
    func testQuiltStitchedOnTheLattice() throws {
        let size = SIMD2<Float>(1.2, 0.78)
        let q = Pillows(size: size, style: Blanket.Style.black, pinned: .all, seed: 9)
        XCTAssertGreaterThan(q.rowCount, 1)
        for p in q.standoffs {
            let l = q.lattice(p.x, p.y)
            XCTAssertEqual(l.y, l.y.rounded(), accuracy: 1e-3, "on a row")
            let parity: Float = Int(l.y.rounded()) % 2 == 0 ? 0 : 0.5
            XCTAssertEqual(l.x - parity, (l.x - parity).rounded(), accuracy: 1e-3, "staggered, no jitter")
            XCTAssertLessThan(q.stitchDistance(p.x, p.y), 1e-3, "the stitching meets the standoffs")
        }
        // Between two diagonal neighbours the stitching pulls a valley: lower than the cushion
        // centre between two row neighbours.
        var valley: [Float] = [], crown: [Float] = []
        for a in q.standoffs {
            for b in q.standoffs where b.y > a.y && abs(b.x - a.x - q.pitch / 2) < 1e-3 && b.y - a.y < 0.3 {
                let m = (a + b) / 2
                XCTAssertLessThan(q.stitchDistance(m.x, m.y), 1e-3)
                valley.append(q.height(m.x, m.y))
            }
            for b in q.standoffs where abs(b.y - a.y) < 1e-3 && abs(b.x - a.x - q.pitch) < 1e-3 {
                crown.append(q.height((a.x + b.x) / 2, a.y + 0.0))
            }
        }
        XCTAssertFalse(valley.isEmpty)
        XCTAssertFalse(crown.isEmpty)
        XCTAssertLessThan(valley.reduce(0, +) / Float(valley.count), 0.8 * crown.reduce(0, +) / Float(crown.count),
                          "stitched valleys between the diamonds")

        // The texture: thread a shade lighter than the film along the stitch lines (a faint line,
        // not the pale lattice of tufted upholstery), black film between, and no buttons at
        // the tie-downs (they read as tufted upholstery).
        let maps = LanderTextures.quiltMaps(size: 256)
        guard case .pixels(let px) = maps.albedo.source else { throw XCTSkip("albedo not in memory") }
        func albedo(_ s: Float, _ t: Float) -> Float {
            let x = min(255, Int(s * 256)), y = min(255, Int(t * 256))
            return ColorMath.srgbToLinear(Float(px[(y * 256 + x) * 4 + 1]) / 255)
        }
        for tie in [SIMD2<Float>(0, 0), SIMD2(0.5, 0), SIMD2(0.25, 0.5), SIMD2(0.75, 0.5)] {
            let g = LanderTextures.quiltGeometry(tie.x + 0.004, tie.y + 0.004)
            XCTAssertLessThan(g.tie, 0.003)
            XCTAssertLessThan(albedo(tie.x + 0.006, tie.y + 0.006), 0.06, "no button at \(tie)")
        }
        // The stitching as sewn: wandering off the ruled lattice by up to ~8 mm (a ruled grid read
        // as CG), the thread showing plainly in places and hardly at all in others.
        var film: [Float] = [], line: [Float] = [], wander: Float = 0
        for y in 0..<256 {
            for x in 0..<256 {
                let s = (Float(x) + 0.5) / 256, t = (Float(y) + 0.5) / 256
                let g = LanderTextures.quiltSewnGeometry(s, t)
                if g.stitch > 0.012 && g.tie > 0.05 { film.append(albedo(s, t)) }
                if g.stitch < 0.0005 && g.tie > 0.02 {
                    line.append(albedo(s, t))
                    wander = max(wander, LanderTextures.quiltGeometry(s, t).stitch)
                }
            }
        }
        let filmMean = film.reduce(0, +) / Float(film.count)
        XCTAssertLessThan(filmMean, 0.035, "black film")
        line.sort()
        print("quilt film \(filmMean), thread 25th/75th percentile \(line[line.count / 4]) / \(line[line.count * 3 / 4]), wander \(wander)")
        XCTAssertGreaterThan(line[line.count * 3 / 4], 1.05 * filmMean, "thread along the stitch lines")
        XCTAssertLessThan(line[line.count * 3 / 4], 0.045, "a faint line, not a pale lattice")
        XCTAssertGreaterThan(wander, 0.004, "sewn by hand, not ruled")

        // A quilted sheet's uvs follow the lattice: the tile repeats every two pitches. (One
        // sheet: the body's panels are cut into strips at their seams.)
        var (_, k) = kit()
        _ = k.sheet(.black, size: size, style: .black, base: { u, v in (SIMD3(u, v, 0), SIMD3(0, 0, 1)) })
        let g = try XCTUnwrap(k.batch.parts[k.m.quilt])
        let us = g.vertices.map(\.uv0.x)
        let span = (us.max() ?? 0) - (us.min() ?? 0)
        XCTAssertEqual(span, 1.2 / (2 * LanderTextures.quiltLattice.pitch), accuracy: 0.6, "one tile per two pitches")
    }

    /// The plaque's hemispheres are clean coastline engravings (thin lines, nothing filled in),
    /// not mottled noise.
    func testPlaqueHemispheresAreOutlines() {
        let w = 512, h = 604
        var mask = [Float](repeating: 0, count: w * h)
        LanderTextures.addHemispheres(&mask, width: w, height: h)
        for hemi in LanderTextures.hemispheres(width: w, height: h) {
            var inside = 0, engraved = 0, grey = 0
            for y in 0..<h {
                for x in 0..<w where simd_distance(SIMD2(Float(x) + 0.5, Float(y) + 0.5), hemi.centre) < hemi.radius * 0.97 {
                    inside += 1
                    let m = mask[y * w + x]
                    if m > 0.5 { engraved += 1 } else if m > 0.08 { grey += 1 }
                }
            }
            let f = Float(engraved) / Float(inside)
            XCTAssertGreaterThan(f, 0.01, "the coastlines are there")
            XCTAssertLessThan(f, 0.12, "lines, not filled land")
            XCTAssertLessThan(grey, engraved, "crisp lines: little half-tone")
        }
        // Inland Brazil (10° S, 55° W) on the western hemisphere: land, but not engraved.
        let west = LanderTextures.hemispheres(width: w, height: h)[0]
        let lat: Float = -10 * .pi / 180, dl = (-55 - west.longitude) * .pi / 180
        let q = SIMD2(cos(lat) * sin(dl), -sin(lat))
        let p = west.centre + q * west.radius
        XCTAssertTrue(EarthTexture.isLand(latitude: -10, longitude: -55))
        XCTAssertLessThan(mask[Int(p.y) * w + Int(p.x)], 0.05, "no fill inside the continents")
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
        // The quilted black blankets added ~39 k triangles to the 551 k stage, the taped bundles,
        // the MESA's covers, its hinge and hanging beta-cloth covers, the pad rings and the strut
        // bands' rounded edges a few more (747 k). The pad tops are now crumpled film meshes, 160
        // segments in 1.2 cm rings, in place of the old foil-sheet tops: net +7 k, 754 k.
        // Budget 800 k.
        XCTAssertLessThanOrEqual(tris, 800_000, "blanket and pad geometry within its budget")
        print("lander.stage triangles: \(tris)")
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
