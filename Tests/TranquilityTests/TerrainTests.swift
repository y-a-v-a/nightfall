@testable import DemoKit
import Nightfall
import simd
@testable import Tranquility
import XCTest

/// The ground of Tranquility Base: height model, craters, prints, site map, rocks, mesh.
final class TerrainTests: XCTestCase {
    private let terrain = LunarTerrain.shared
    private var layout: TerrainLayout { terrain.layout }

    // MARK: Height model

    /// The local surface rises ~4.4° to the west (−x) within 8 m of the lander.
    func testLocalSlopeRisesWest() {
        // Least-squares plane through smoothed heights (no prints) on a grid within 8 m.
        var sxx: Float = 0, sxz: Float = 0, szz: Float = 0, sxh: Float = 0, szh: Float = 0, sh: Float = 0, n: Float = 0
        var pts: [(Float, Float, Float)] = []
        for i in -8...8 {
            for j in -8...8 {
                let x = Float(i), z = Float(j)
                guard x * x + z * z <= 64 else { continue }
                pts.append((x, z, terrain.bedHeight(x: x, z: z, footprint: 0.6)))
            }
        }
        for (x, z, h) in pts { sh += h; n += 1; _ = (x, z) }
        let mh = sh / n
        for (x, z, h) in pts {
            sxx += x * x; sxz += x * z; szz += z * z; sxh += x * (h - mh); szh += z * (h - mh)
        }
        let det = sxx * szz - sxz * sxz
        let gx = (sxh * szz - szh * sxz) / det
        let gz = (szh * sxx - sxh * sxz) / det
        let degrees = atan(-gx) * 180 / .pi
        XCTAssertEqual(degrees, 4.4, accuracy: 1.2, "slope towards the west")
        XCTAssertLessThan(abs(gz), 0.04, "little north-south tilt")
    }

    /// Little West: ~33 m across and ~4 m deep with a flat floor; Double Crater: two ~12-14 m components ~1 m deep.
    func testMappedCraters() throws {
        func crater(_ name: String) throws -> MappedCrater {
            try XCTUnwrap(terrain.mappedCraters.first { $0.name == name }, name)
        }
        // Rim to floor: the mean over directions of the highest point near the rim, minus the lowest floor point.
        func relief(_ c: MappedCrater) -> (depth: Float, floorFlat: Float) {
            var rims: [Float] = []
            for k in 0..<16 {
                let a = Float(k) / 16 * 2 * .pi
                var rim = -Float.greatestFiniteMagnitude
                for s in stride(from: Float(0.8), through: 1.2, by: 0.05) {
                    let p = c.centre + SIMD2(cos(a), sin(a)) * c.radii * s
                    rim = max(rim, terrain.bedHeight(x: p.x, z: p.y, footprint: 0.5))
                }
                rims.append(rim)
            }
            var inner: [Float] = []
            for k in 0..<8 {
                let a = Float(k) / 8 * 2 * .pi
                for s: Float in [0, 0.1, 0.2] {
                    let p = c.centre + SIMD2(cos(a), sin(a)) * c.radii * s
                    inner.append(terrain.bedHeight(x: p.x, z: p.y, footprint: 0.5))
                }
            }
            let rim = rims.reduce(0, +) / Float(rims.count)
            return (rim - inner.min()!, inner.max()! - inner.min()!)
        }
        let lw = try crater("Little West")
        XCTAssertEqual(lw.diameter, 35, accuracy: 4, "Little West diameter")
        XCTAssertEqual(simd_distance(lw.centre, SIMD2(68, -2)), 0, accuracy: 4)
        let lwRelief = relief(lw)
        XCTAssertEqual(lwRelief.depth, 4.6, accuracy: 1.3, "Little West rim to floor")
        XCTAssertLessThan(lwRelief.floorFlat, 0.8, "Little West has a flat floor")

        let doubles = terrain.mappedCraters.filter { $0.name.hasPrefix("Double") && $0.diameter > 8 }
        XCTAssertEqual(doubles.count, 2, "Double Crater's two components")
        for d in doubles {
            XCTAssertEqual(d.diameter, 13, accuracy: 2, d.name)
            XCTAssertEqual(relief(d).depth, 1.1, accuracy: 0.6, "\(d.name) depth")
        }
        // Overlapping: the components' rims cross.
        let gap = simd_distance(doubles[0].centre, doubles[1].centre)
        XCTAssertLessThan(gap, 0.5 * (doubles[0].diameter + doubles[1].diameter))
    }

    /// The seeded population follows N(>D) ≈ 0.034 D⁻² per m² in a 300 m tile, within a factor of two
    /// (the octaves below 10 m are thinned to 60-85 %, `CraterPopulation.keep`, so they sit at the low side).
    func testCraterSizeFrequency() {
        let lo = SIMD2<Float>(400, -700), hi = lo + SIMD2(300, 300)
        let craters = terrain.population.craters(in: lo, hi, minOctave: 4)
        for d: Float in [1.5, 3, 6, 12] {
            let observed = Float(craters.filter { 2 * $0.radius >= d }.count)
            let expected = CraterPopulation.coefficient / (d * d) * 300 * 300
            XCTAssertGreaterThan(observed, expected * 0.5, "N(>\(d) m)")
            XCTAssertLessThan(observed, expected * 2.0, "N(>\(d) m)")
        }
        // A range of sizes and states, not one-size dimples.
        let sizes = craters.map { 2 * $0.radius }
        XCTAssertGreaterThan(sizes.max()! / sizes.min()!, 20)
        let fresh = craters.filter { $0.freshness > 0.7 }.count
        XCTAssertGreaterThan(fresh, 0)
        XCTAssertLessThan(Float(fresh) / Float(craters.count), 0.25)
    }

    /// The drop below the tangent plane: d²/2R, 0.29 m at 1 km and 1.66 m at 2.4 km.
    func testCurvatureDrop() {
        for (d, expected) in [(Float(1000), Float(0.288)), (2400, 1.658)] {
            let p = SIMD2<Float>(d * 0.6, -d * 0.8)
            let flat = terrain.sample(p, footprint: 1, curvature: false).height
            let curved = terrain.sample(p, footprint: 1).height
            XCTAssertEqual(flat - curved, expected, accuracy: 0.01, "at \(d) m")
            XCTAssertEqual(Site.curvatureDrop(distance: d), expected, accuracy: 0.01)
        }
    }

    /// Height is continuous (no steps) except at print walls.
    func testHeightContinuity() {
        var rng = SplitMix(seed: 7)
        var worst: Float = 0
        for _ in 0..<4000 {
            let p = SIMD2(rng.unit() * 400 - 200, rng.unit() * 400 - 200)
            let e: Float = 0.002
            let a = terrain.sample(p, footprint: 0.01, prints: false).height
            let b = terrain.sample(p + SIMD2(e, 0), footprint: 0.01, prints: false).height
            worst = max(worst, abs(a - b) / e)
        }
        XCTAssertLessThan(worst, 4, "steepest gradient over 2 mm without prints (a step would be ~1000)")
        // Along a line through the core, at mesh footprint, no jumps larger than a print wall.
        var prev = terrain.height(x: -30, z: 3)
        var jumps = 0
        for i in 1...6000 {
            let x = -30 + Float(i) * 0.01
            let h = terrain.height(x: x, z: 3)
            if abs(h - prev) > 0.035 { jumps += 1 }
            prev = h
        }
        XCTAssertEqual(jumps, 0)
    }

    /// No random crater of 0.6 m or more reaches a footpad's circle.
    func testPadsFreeOfLargeCraters() {
        for pad in LunarTerrain.footpads {
            let craters = terrain.population.craters(in: pad - 30, pad + 30)
            for c in craters where 2 * c.radius >= 0.6 {
                XCTAssertGreaterThan(simd_distance(c.centre, pad), SiteFeatures.padRadius + c.radius,
                                     "crater of \(2 * c.radius) m under the pad at \(pad)")
            }
        }
    }

    // MARK: Prints and tracks

    /// 33 × 15 cm prints with ~11 ribs, 0.3-3 cm deep and near-vertical walls.
    func testBootprintDimensions() throws {
        let path = try XCTUnwrap(layout.path(named: "bootprint photographs"))
        let print = try XCTUnwrap(layout.prints(of: path).first { simd_distance($0.centre, Traverses.famousPrint) < 0.01 })
        let fwd = SIMD2<Float>(cos(print.heading), sin(print.heading))
        let side = SIMD2<Float>(-fwd.y, fwd.x)
        func extent(_ dir: SIMD2<Float>) -> Float {
            var inside: [Float] = []
            for i in -300...300 {
                let t = Float(i) * 0.001
                if print.evaluate(print.centre + dir * t, footprint: 0.001).inside > 0.5 { inside.append(t) }
            }
            return inside.max()! - inside.min()!
        }
        XCTAssertEqual(extent(fwd), Bootprint.length, accuracy: 0.03, "length")
        XCTAssertEqual(extent(side), Bootprint.width, accuracy: 0.025, "width")

        // Ribs: count upward crossings of the tread's mid level along the centre line, inside the margin.
        var profile: [Float] = []
        for i in -150...150 {
            profile.append(print.evaluate(print.centre + fwd * (Float(i) * 0.001), footprint: 0.001).cut)
        }
        let core = Array(profile[30...270])
        let mid = (core.min()! + core.max()!) * 0.5
        var crests = 0
        for i in 1..<core.count where core[i - 1] < mid && core[i] >= mid { crests += 1 }
        XCTAssertTrue((9...13).contains(crests), "\(crests) ribs")

        let depth = -profile.min()!
        XCTAssertGreaterThan(depth, 0.003)
        XCTAssertLessThan(depth, 0.03)
        // The wall: most of the depth within 1.5 cm across the edge.
        var steepest: Float = 0
        for i in 0..<240 {
            let t = Float(i) * 0.0005
            let a = print.evaluate(print.centre + side * t, footprint: 0.001).cut
            let b = print.evaluate(print.centre + side * (t + 0.003), footprint: 0.001).cut
            steepest = max(steepest, abs(b - a) / 0.003)
        }
        XCTAssertGreaterThan(steepest, 1.2, "walls steeper than ~50°")

        // Every print's depth within 0.3-3 cm.
        for p in layout.prints {
            XCTAssertGreaterThanOrEqual(p.depth, 0.003)
            XCTAssertLessThanOrEqual(p.depth, 0.03)
        }
    }

    func testPowderRimHasNoCrustRing() {
        let pr = Bootprint(centre: .zero, heading: 0, foot: .right, sole: .apollo, depth: 0.017, random: 0.37)
        var lip: Float = 0
        for x in -18...18 {
            for z in -16...16 {
                let q = SIMD2<Float>(Float(x) * 0.01, Float(z) * 0.01)
                let e = pr.evaluate(q, footprint: 0.001)
                // The outline wanders by up to ~2 cm per print now, and its bank reaches up to ~4 cm.
                if pr.outline(pr.local(q)) > 0.075 {
                    XCTAssertEqual(e.raised, 0, "no polygonal slabs outside the narrow rim")
                }
                lip = max(lip, e.raised)
            }
        }
        let nearby = terrain.population.craters(in: Traverses.famousPrint - 1, Traverses.famousPrint + 1)
        XCTAssertTrue(nearby.allSatisfy { simd_distance($0.centre, Traverses.famousPrint) >= 0.55 + $0.radius * 1.3 })
        XCTAssertGreaterThan(lip, 0.001)
        XCTAssertLessThan(lip, 0.006)
    }

    func testCraterInnerWallLightingAndEjecta() {
        let c = CraterPopulation.makeCrater(centre: .zero, diameter: 8, kind: 0.02, a: 0.7, b: 0.6, c: 0.3, e: 0.8)
        let shape = c.shape
        XCTAssertLessThan(shape.profile(0), -0.5)
        XCTAssertGreaterThan(shape.profile(1), 0.05, "raised rim")
        let slope = (shape.profile(0.75) - shape.profile(0.65)) / (0.1 * c.radius)
        let sun = SIMD3<Float>(cos(14 * .pi / 180), sin(14 * .pi / 180), 0)
        let sunSide = simd_normalize(SIMD3<Float>(-slope, 1, 0))
        let opposite = simd_normalize(SIMD3<Float>(slope, 1, 0))
        XCTAssertLessThan(simd_dot(sunSide, sun), 0, "sun-side inner wall is shadowed")
        XCTAssertGreaterThan(simd_dot(opposite, sun), 0.5, "opposite inner wall faces the sun")
        var clump: Float = 0
        for k in 0..<100 {
            let a = Float(k) * 2 * .pi / 100
            let q = SIMD2<Float>(cos(a), sin(a)) * 1.2
            clump = max(clump, CraterPopulation.ejecta(q, r: 1.2, radius: c.radius, freshness: 1, footprint: 0.02))
            XCTAssertEqual(CraterPopulation.ejecta(q, r: 1.2, radius: c.radius, freshness: 0.1, footprint: 0.02), 0)
        }
        XCTAssertGreaterThan(clump, 0.001)
    }

    func testCraterMorphologyVariesWithinEachAge() {
        for kind: Float in [0.02, 0.25, 0.8] {
            let shapes = (0..<24).map { i in
                let u = Float(i) / 23
                return CraterPopulation.makeCrater(centre: .zero, diameter: 4, kind: kind,
                                                  a: u, b: 1 - u, c: u, e: u).shape
            }
            XCTAssertGreaterThan(shapes.map(\.wallPower).max()! - shapes.map(\.wallPower).min()!, 0.7)
            XCTAssertGreaterThan(shapes.map(\.depth).max()! - shapes.map(\.depth).min()!, 0.09)
            XCTAssertGreaterThan(shapes.map(\.floor).max()! - shapes.map(\.floor).min()!, 0.1)
            for shape in shapes {
                XCTAssertEqual(shape.profile(shape.reach), 0)
                XCTAssertEqual(shape.profile(0), -shape.depth, accuracy: 0.02)
                XCTAssertLessThan(abs(shape.profile(shape.reach - 0.0001)), 0.001)
            }
        }
        let small = terrain.mappedCraters.filter { $0.diameter < 9 && $0.freshness > 0.5 }
        XCTAssertGreaterThan(small.map { $0.shape.wallPower }.max()! - small.map { $0.shape.wallPower }.min()!, 0.4)
    }

    func testCoarseFragmentsKeepShoulders() {
        for index in 0..<RockScatter.shapeCount {
            let g = RockMeshes.geometry(RockMeshes.shape(index), subdivisions: 0, kind: .basalt, colorScale: 0.25)
            XCTAssertGreaterThanOrEqual(g.indices.count / 3, 18, "coarse samples must not collapse onto one apex")
            XCTAssertTrue(g.vertices.allSatisfy { $0.position.x.isFinite && $0.normal.y.isFinite })
        }
    }

    func testTreadIsSoleMaskedAndSparse() throws {
        let hero = try XCTUnwrap(layout.prints.first { $0.pristine })
        XCTAssertEqual(hero.treadClarity, 1)
        XCTAssertEqual(layout.treadFoci.count, 8)
        for f in layout.treadFoci {
            XCTAssertEqual(TerrainDetail.cell(f.centre, layout: layout), f.cell * TerrainDetail.meshScale, accuracy: 0.0001)
        }
        let clear = layout.prints.filter { $0.treadClarity > 0.35 }.count
        let fraction = Float(clear) / Float(layout.prints.count)
        XCTAssertGreaterThan(fraction, 0.015)
        XCTAssertLessThan(fraction, 0.2, "churned soil retains only a minority of clear soles")
        for heading: Float in [0, 0.7, 2.4, -1.6] {
            var pr = hero
            pr.centre = SIMD2(3.2, -7.1)
            pr.heading = heading
            for x in -22...22 {
                for y in -15...15 {
                    let p = pr.centre + SIMD2<Float>(Float(x), Float(y)) * 0.01
                    let q = pr.soleCoordinates(p)
                    let s = pr.outline(q)
                    let rib = pr.tread(q, s, footprint: 0.003)
                    if s >= -Bootprint.margin { XCTAssertEqual(rib, 0) }
                    if rib > 0 { XCTAssertGreaterThan(pr.evaluate(p, footprint: 0.003).inside, 0.99) }
                }
            }
        }
        var overlapping = [hero, hero]
        overlapping[0].pristine = false
        overlapping[1].pristine = false
        Traverses.wearTreads(&overlapping)
        XCTAssertGreaterThan(overlapping[0].treadWear, overlapping[1].treadWear + 0.4)
        var old = hero
        old.pristine = false
        old.softening = 0.9
        XCTAssertLessThan(old.treadClarity, 0.01)
        old.softening = 0
        old.depth = 0.005
        XCTAssertEqual(old.treadClarity, 0)
        print("Terrain prints: \(layout.prints.count), clear tread: \(clear) (\(fraction))")
    }

    /// Tread belongs to the terrain itself; no disconnected stamps above coarse triangles.
    func testNoDetachedTreadStamps() throws {
        let pr = try XCTUnwrap(layout.prints.first { $0.pristine })
        let tree = TerrainQuadtree(rootLevel: 12, quads: 32, baseCell: TerrainDetail.baseCell) { _, _ in 0.025 }
        let tile = try XCTUnwrap(tree.leaf(atLattice: Int(floor(pr.centre.x / tree.baseCell)) + tree.half,
                                         Int(floor(pr.centre.y / tree.baseCell)) + tree.half))
        let gen = TerrainMeshGenerator(terrain: terrain, tree: tree, cellAt: { _ in 0.025 })
        let mesh = gen.build(tile, skirts: false)
        XCTAssertEqual(mesh.geometry.vertices.count, mesh.surfaceCount)
        XCTAssertEqual(mesh.geometry.indices.count, tree.quads * tree.quads * 6)
    }

    /// Prints the mesh cannot carry ribs for show their sole in the tread atlas: most of those near
    /// the site legible (fresh, worn), the rest smeared or churned rather than plain smooth pills.
    func testTreadDecalsNearTheSite() {
        let near = layout.prints.filter { simd_length($0.centre) < 40 && !$0.pristine }
        var counts: [TreadTextures.Style: Int] = [:]
        for p in near { counts[p.style, default: 0] += 1 }
        let legible = (counts[.crisp] ?? 0) + (counts[.worn] ?? 0) + (counts[.modern] ?? 0)
        let share = Float(legible) / Float(near.count)
        print("Tread decal styles near the site: \(counts.sorted { $0.key.rawValue < $1.key.rawValue }.map { "\($0.key): \($0.value)" }), legible \(share)")
        XCTAssertGreaterThan(share, 0.35, "a good share of the prints show ribs")
        XCTAssertLessThan(share, 0.9, "the trampled core is churned and smeared too")
        XCTAssertGreaterThan(counts[.crisp] ?? 0, 150)
        XCTAssertGreaterThan(counts[.smeared] ?? 0, 100)
        XCTAssertGreaterThan(counts[.churned] ?? 0, 100)
        // Every style has a cell; prints of one style spread over its columns.
        for p in near.prefix(400) {
            let c = TreadTextures.cell(for: p)
            XCTAssertEqual(TreadTextures.style(column: c.column, row: c.row), p.style)
        }
        XCTAssertGreaterThan(Set(near.prefix(400).map { TreadTextures.cell(for: $0).column }).count, 3)
    }

    /// The decal triangles are the terrain's own: the same triangles, moved into the tread part, each
    /// wholly on one print's floor with uvs inside that print's atlas cell.
    func testTreadDecalTriangles() throws {
        let decals = TreadDecals(field: terrain.printField, treadFoci: layout.treadFoci)
        let tree = TerrainQuadtree(rootLevel: 12, quads: 32, baseCell: TerrainDetail.baseCell) { _, _ in 0.025 }
        var plain = TerrainMeshGenerator(terrain: terrain, tree: tree, cellAt: { _ in 0.025 })
        var decalled = plain
        decalled.decals = decals
        plain.decals = nil
        var treadTriangles = 0
        // Tiles in the trampled core (MESA, bulk sample).
        for centre in [SIMD2<Float>(-2.9, -1.9), SIMD2(-4.3, -3.6)] {
            let tile = try XCTUnwrap(tree.leaf(atLattice: Int(floor(centre.x / tree.baseCell)) + tree.half,
                                               Int(floor(centre.y / tree.baseCell)) + tree.half))
            let a = plain.build(tile, skirts: false), b = decalled.build(tile, skirts: false)
            XCTAssertTrue(a.tread.indices.isEmpty)
            XCTAssertEqual(a.geometry.indices.count, b.geometry.indices.count + b.tread.indices.count, "no triangle added or lost")
            treadTriangles += b.tread.indices.count / 3
            for t in stride(from: 0, to: b.tread.indices.count, by: 3) {
                let vs = (0..<3).map { b.tread.vertices[Int(b.tread.indices[t + $0])] }
                let owners = vs.map { decals.owner(SIMD2($0.position.x, $0.position.z)) }
                XCTAssertTrue(owners[0] >= 0 && owners.allSatisfy { $0 == owners[0] })
                let cell = TreadTextures.cell(for: terrain.printField.prints[Int(owners[0])])
                for v in vs {
                    XCTAssertEqual(Int(v.uv0.x * Float(TreadTextures.columns)), cell.column)
                    XCTAssertEqual(Int(v.uv0.y * Float(TreadTextures.rows)), cell.row)
                }
            }
        }
        XCTAssertGreaterThan(treadTriangles, 500, "the print floors of the trampled core")
    }

    /// The atlas: plain soil at every cell's border (no rib bleeds into a neighbour's mip), relief
    /// that falls from fresh to churned soles.
    func testTreadAtlas() {
        func relief(_ style: TreadTextures.Style) -> Float {
            var lo = Float.greatestFiniteMagnitude, hi = -lo
            for i in 0..<60 {
                let h = TreadTextures.texel(u: -0.06 + Float(i) * 0.002, t: 0.01, style: style, seed: 3).height
                lo = min(lo, h); hi = max(hi, h)
            }
            return hi - lo
        }
        XCTAssertGreaterThan(relief(.crisp), 0.0022)
        XCTAssertGreaterThan(relief(.modern), 0.0015)
        XCTAssertGreaterThan(relief(.crisp), relief(.smeared))
        XCTAssertGreaterThan(relief(.smeared), relief(.churned) * 0.8)
        // The bars are not machined: each stands to its own height and sharpness, some broken.
        var peaks: [Float] = []
        for bar in 0..<8 {
            var best = -Float.greatestFiniteMagnitude
            for i in 0..<25 {
                let u = -0.1 + Float(bar) * Bootprint.ribPitch + Float(i) * 0.001
                best = max(best, TreadTextures.texel(u: u, t: 0.015, style: .crisp, seed: 3).height)
            }
            peaks.append(best)
        }
        let mean = peaks.reduce(0, +) / Float(peaks.count)
        let sd = sqrt(peaks.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(peaks.count))
        print("Crisp tread bar peaks (mm): \(peaks.map { $0 * 1000 })")
        XCTAssertGreaterThan(sd / mean, 0.12, "uneven bars")
        for style in TreadTextures.Style.allCases {
            for k in 0..<40 {
                let u = -0.2 + Float(k) * 0.01
                XCTAssertLessThan(abs(TreadTextures.texel(u: u, t: 0.099, style: style, seed: 3).height), 0.0005)
                XCTAssertLessThan(abs(TreadTextures.texel(u: 0.199, t: -0.1 + Float(k) * 0.005, style: style, seed: 3).height), 0.0005)
            }
        }
    }

    /// Walking steps of 0.39 ± 0.08 m alternate feet; the lope's strides are about a metre.
    func testPrintContactVariationAndPartialTread() {
        let ps = layout.prints.filter { !$0.pristine && $0.sole == .apollo }
        XCTAssertGreaterThan(ps.filter { abs($0.partial) > 0.9 }.count, ps.count / 5)
        XCTAssertGreaterThan(ps.map(\.lengthScale).max()! - ps.map(\.lengthScale).min()!, 0.14)
        var full = Bootprint(centre: .zero, heading: 0, foot: .right, sole: .apollo, depth: 0.016)
        full.random = 0.99
        var toe = full
        toe.partial = 0.95
        let heel = SIMD2<Float>(-0.09, 0)
        let front = SIMD2<Float>(0.09, 0)
        XCTAssertLessThan(abs(toe.evaluate(heel, footprint: 0.003).cut), abs(full.evaluate(heel, footprint: 0.003).cut) * 0.3)
        XCTAssertGreaterThan(abs(toe.evaluate(front, footprint: 0.003).cut), abs(full.evaluate(front, footprint: 0.003).cut) * 0.95)
        for pr in ps.prefix(100) {
            for x: Float in [-0.12, 0, 0.12] {
                let c = cos(pr.heading), s = sin(pr.heading)
                let p = pr.centre + SIMD2(x * c, x * s)
                let effect = pr.evaluate(p, footprint: 0.003)
                XCTAssertLessThanOrEqual(effect.cut, 0)
                XCTAssertGreaterThanOrEqual(effect.cut, -0.06)
            }
        }
    }

    /// Prints along a walk are not one stamp repeated: each is turned its own way about the line of
    /// walk (left and right toes out to opposite sides, a wandering heading, the odd pivot), and
    /// pressed to its own depth, wall and bank.
    func testPrintsAlongAWalkVary() {
        var residuals: [Float] = [], left: [Float] = [], right: [Float] = []
        var sameFootTurns = 0, sameFootPairs = 0
        var depths: [Float] = [], walls: [Float] = [], rims: [Float] = []
        for path in layout.paths where path.gait == .walk && path.name.hasPrefix("core") {
            let ps = Array(layout.prints(of: path))
            guard ps.count > 6 else { continue }
            for k in 1..<(ps.count - 1) {
                let dir = ps[k + 1].centre - ps[k - 1].centre
                guard simd_length(dir) > 0.4 else { continue }
                var r = ps[k].heading - atan2(dir.y, dir.x)
                r = atan2(sin(r), cos(r))
                residuals.append(r)
                if ps[k].foot == .left { left.append(r) } else { right.append(r) }
                if k >= 2 && ps[k - 2].foot == ps[k].foot {
                    sameFootPairs += 1
                    let d = ps[k].heading - ps[k - 2].heading
                    if abs(atan2(sin(d), cos(d))) > 0.087 { sameFootTurns += 1 }
                }
            }
            depths += ps.map(\.depth); walls += ps.map(\.wall); rims += ps.map(\.rim)
        }
        func mean(_ a: [Float]) -> Float { a.reduce(0, +) / Float(max(a.count, 1)) }
        func sd(_ a: [Float]) -> Float { let m = mean(a); return sqrt(mean(a.map { ($0 - m) * ($0 - m) })) }
        print("Walk prints: heading about the path sd \(sd(residuals)) rad, toe-out left \(mean(left)) right \(mean(right)), "
              + "same foot turned > 5° \(Float(sameFootTurns) / Float(sameFootPairs)), depth cv \(sd(depths) / mean(depths))")
        XCTAssertGreaterThan(residuals.count, 200)
        XCTAssertGreaterThan(sd(residuals), 0.12, "headings scatter by more than 7° about the line of walk")
        XCTAssertLessThan(sd(residuals), 0.4, "but still walk along it")
        XCTAssertGreaterThan(abs(mean(left) - mean(right)), 0.08, "left and right toes turn out to opposite sides")
        XCTAssertGreaterThan(Float(sameFootTurns) / Float(sameFootPairs), 0.5, "successive prints of one foot are turned differently")
        XCTAssertGreaterThan(sd(depths) / mean(depths), 0.25, "own depth")
        XCTAssertGreaterThan(walls.max()! / walls.min()!, 2.5, "crisp and crumbled walls")
        XCTAssertGreaterThan(rims.max()! / rims.min()!, 4, "rimless and heaped prints")
        XCTAssertGreaterThan(layout.prints.filter { $0.drag > 0 }.count, layout.prints.count / 20, "some soles slid")
    }

    /// Where two prints overlap the later one cuts the earlier: inside its floor the earlier rim and
    /// ribs are pressed flat (only part of the older hollow remains), and the later print owns the
    /// tread decal there. Order matters; it is not the lower of two interleaved floors.
    func testLaterPrintCutsEarlier() {
        var a = Bootprint(centre: .zero, heading: 0, foot: .right, sole: .apollo, depth: 0.012, random: 0.61)
        a.rim = 1.3
        var b = Bootprint(centre: SIMD2(0.11, 0.06), heading: 0.5, foot: .right, sole: .apollo, depth: 0.009, random: 0.23)
        b.rim = 1
        let ab = PrintField(prints: [a, b]), ba = PrintField(prints: [b, a]), onlyA = PrintField(prints: [a])
        var checked = 0, flattened = 0, differs = 0
        for x in -30...40 {
            for z in -20...30 {
                let p = SIMD2<Float>(Float(x), Float(z)) * 0.006
                let eb = b.evaluate(p, footprint: 0.003)
                guard eb.inside >= 1, eb.cut < -0.002 else { continue }
                checked += 1
                let h = ab.evaluate(p, footprint: 0.003).height
                let under = onlyA.evaluate(p, footprint: 0.003).height
                XCTAssertEqual(h, eb.cut + PrintField.underlying * min(under, 0), accuracy: 1e-5, "the later floor, over part of the older hollow")
                if a.evaluate(p, footprint: 0.003).raised > 0.0004 {
                    flattened += 1
                    XCTAssertLessThan(h, 0, "the earlier rim is pressed flat inside the later print")
                }
                if abs(h - ba.evaluate(p, footprint: 0.003).height) > 0.001 { differs += 1 }
                if let d = ab.dominant(p) { XCTAssertEqual(d.index, 1, "the later print owns the floor") }
            }
        }
        XCTAssertGreaterThan(checked, 100)
        XCTAssertGreaterThan(flattened, 3)
        XCTAssertGreaterThan(differs, checked / 10, "which print came last matters")
    }

    /// The bank round a print is low and broken into clods with gaps, uneven round the outline and
    /// from print to print: not a smooth extruded bead.
    func testPrintRimsAreBrokenClods() {
        var heights: [Float] = []
        var peaks: [Float] = []
        for (k, random) in [Float(0.12), 0.37, 0.58, 0.81].enumerated() {
            var pr = Bootprint(centre: .zero, heading: 0, foot: k % 2 == 0 ? .left : .right, sole: .apollo, depth: 0.014, random: random)
            pr.rim = 1
            var ring: [Float] = []
            for i in 0..<720 {
                let a = Float(i) / 720 * 2 * .pi
                let dir = SIMD2<Float>(cos(a), sin(a))
                // The highest bank along this ray, just outside the wall.
                var best: Float = 0
                for j in 0..<60 {
                    let t = Float(j) * 0.004
                    let p = dir * t
                    let e = pr.evaluate(p, footprint: 0.003)
                    if e.inside < 0.05 { best = max(best, e.raised) }
                }
                ring.append(best)
            }
            heights += ring
            peaks.append(ring.max()!)
            let m = ring.reduce(0, +) / Float(ring.count)
            let sd = sqrt(ring.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Float(ring.count))
            let gaps = Float(ring.filter { $0 < 0.25 * ring.max()! }.count) / Float(ring.count)
            print("Print rim \(random): mean \(m * 1000) mm, max \(ring.max()! * 1000) mm, cv \(sd / m), gaps \(gaps)")
            XCTAssertGreaterThan(sd / m, 0.4, "uneven round the outline")
            XCTAssertGreaterThan(gaps, 0.08, "with collapsed stretches")
            XCTAssertLessThan(ring.max()!, 0.35 * pr.depth, "low")
        }
        XCTAssertGreaterThan(peaks.max()! / peaks.min()!, 1.2, "each print its own bank")
    }

    func testGait() throws {
        var steps: [Float] = []
        var alternating = 0, pairs = 0
        for path in layout.paths where path.gait == .walk && path.name.hasPrefix("core") {
            let ps = Array(layout.prints(of: path))
            guard ps.count > 4 else { continue }
            for k in 1..<ps.count {
                steps.append(simd_distance(ps[k].centre, ps[k - 1].centre))
                pairs += 1
                if ps[k].foot != ps[k - 1].foot { alternating += 1 }
            }
        }
        XCTAssertGreaterThan(steps.count, 200)
        let sorted = steps.sorted()
        let median = sorted[sorted.count / 2]
        XCTAssertEqual(median, 0.39, accuracy: 0.1, "median step")
        XCTAssertGreaterThan(Float(alternating) / Float(pairs), 0.8, "left and right boots alternate")

        let run = try XCTUnwrap(layout.path(named: "run to Little West"))
        let ps = Array(layout.prints(of: run))
        var strides: [Float] = []
        for k in 1..<ps.count { strides.append(simd_distance(ps[k].centre, ps[k - 1].centre)) }
        let runMedian = strides.sorted()[strides.count / 2]
        XCTAssertGreaterThan(runMedian, 0.6, "loping strides")
        XCTAssertLessThan(runMedian, 1.4)
        let feet = Set(layout.prints.map(\.foot))
        XCTAssertEqual(feet.count, 2)
    }

    /// The run is a single line out to Little West's WSW rim and back.
    func testRunReachesLittleWest() throws {
        let lw = try XCTUnwrap(terrain.mappedCraters.first { $0.name == "Little West" })
        let out = Array(layout.prints(of: try XCTUnwrap(layout.path(named: "run to Little West"))))
        let back = Array(layout.prints(of: try XCTUnwrap(layout.path(named: "run back"))))
        let far = try XCTUnwrap(out.max { $0.centre.x < $1.centre.x })
        XCTAssertEqual(lw.normalisedDistance(far.centre), 1.05, accuracy: 0.2, "the run ends at the rim")
        XCTAssertGreaterThan(far.centre.x, 50)
        let farBack = try XCTUnwrap(back.max { $0.centre.x < $1.centre.x })
        XCTAssertLessThan(simd_distance(farBack.centre, far.centre), 4, "the return starts at the rim")
        let home = try XCTUnwrap(back.min { $0.centre.x < $1.centre.x })
        XCTAssertLessThan(home.centre.x, 12, "and returns to the lander")
        // A single line: halfway out, no other prints within 1 m of the run besides the run itself.
        let mid = SIMD2<Float>(36, 9.6)
        let near = layout.prints.filter { simd_distance($0.centre, mid) < 1.5 }.count
        XCTAssertLessThan(near, 6)
    }

    /// The modern visitor's prints come in from the ESE and stop at about (+9, +12).
    func testVisitorPath() throws {
        let path = try XCTUnwrap(layout.path(named: "visitor"))
        let ps = Array(layout.prints(of: path))
        XCTAssertTrue(ps.allSatisfy { $0.sole == .modern })
        XCTAssertGreaterThan(ps.count, 60)
        XCTAssertLessThan(simd_distance(ps.last!.centre, Traverses.visitorStop), 0.5)
        XCTAssertEqual(layout.modernPath.first!.x, 50.5, accuracy: 0.1)
        XCTAssertFalse(layout.prints.filter { $0.sole == .modern }.isEmpty)
        XCTAssertEqual(layout.prints.filter { $0.sole == .modern }.count, ps.count)
    }

    /// Trampled soil is darker, the engine-swept zone brighter, in the site map.
    func testSiteMapAlbedo() {
        var trampled: [Float] = [], swept: [Float] = [], pristine: [Float] = []
        var rng = SplitMix(seed: 11)
        for _ in 0..<20000 {
            let p = SIMD2(rng.unit() * 80 - 40, rng.unit() * 80 - 40)
            let r = simd_length(p)
            let d = layout.disturbance(x: p.x, z: p.y)
            let m = layout.siteMap(p)
            if d > 0.6 && r > 5 && r < 12 { trampled.append(m) }
            if d < 0.05 && r > 2.5 && r < 5 { swept.append(m) }
            if d < 0.02 && r > 30 { pristine.append(m) }
        }
        func mean(_ a: [Float]) -> Float { a.reduce(0, +) / Float(max(a.count, 1)) }
        XCTAssertGreaterThan(trampled.count, 50)
        XCTAssertGreaterThan(swept.count, 20)
        XCTAssertLessThan(mean(trampled), mean(pristine) * 0.9, "trampled soil is darker")
        XCTAssertGreaterThan(mean(swept), mean(pristine) * 1.05, "the swept zone is brighter")
        // The soil colour: about (0.095, 0.085, 0.072), never saturated.
        let a = terrain.albedo(x: 200, z: -150)
        XCTAssertEqual(a.x, 0.095, accuracy: 0.03)
        XCTAssertGreaterThan(a.x, a.y)
        XCTAssertGreaterThan(a.y, a.z)
        XCTAssertLessThan(a.max() / a.min(), 1.6)
    }

    // MARK: Rocks

    /// Secondary relief varies within a fracture face and chips its boundary, while keeping
    /// the primary fracture planes. Coarse meshes do not alias detail they cannot resolve.
    func testRockSecondaryRelief() {
        var s = RockMeshes.shape(0)
        s.planes = [SIMD4(1, 0, 0, 0.5), SIMD4(-1, 0, 0, 0.5),
                    SIMD4(0, 1, 0, 0.5), SIMD4(0, -1, 0, 0.5),
                    SIMD4(0, 0, 1, 0.5), SIMD4(0, 0, -1, 0.5)]
        var face: [Float] = [], edge: [Float] = []
        for i in 0...40 {
            let x = Float(i) / 40 - 0.5
            let p = SIMD3<Float>(x, 0.5, 0)
            let a = RockMeshes.surfaceRelief(s, at: p, step: 0.033)
            XCTAssertEqual(a, RockMeshes.surfaceRelief(s, at: p, step: 0.033))
            XCTAssertLessThan(abs(a), 0.04, "millimetres to centimetres, not a new silhouette")
            XCTAssertEqual(RockMeshes.surfaceRelief(s, at: p, step: 0.263), 0)
            if abs(x) < 0.3 { face.append(a) }
            edge.append(RockMeshes.surfaceRelief(s, at: SIMD3(x, 0.5, 0.5), step: 0.033))
        }
        XCTAssertGreaterThan(face.max()! - face.min()!, 0.002, "relief across the face")
        XCTAssertGreaterThan(edge.max()! - edge.min()!, 0.003, "varying chips along the edge")
        XCTAssertLessThan(edge.reduce(0, +) / Float(edge.count), face.reduce(0, +) / Float(face.count) - 0.003,
                          "wear removes more stone at fracture boundaries")
    }

    /// Worn fragments lose the box corners as real curved mass, rather than
    /// merely smoothing the normals of an otherwise planar slab.
    func testWornRockCornersLoseStone() {
        var shape = RockMeshes.shape(0)
        shape.planes = [SIMD4(1, 0, 0, 0.5), SIMD4(-1, 0, 0, 0.5),
                        SIMD4(0, 1, 0, 0.5), SIMD4(0, -1, 0, 0.5),
                        SIMD4(0, 0, 1, 0.5), SIMD4(0, 0, -1, 0.5)]
        shape.rounding = 0
        shape.pits = []; shape.scoops = []
        let direction = simd_normalize(SIMD3<Float>(1, 1, 1))
        func support(_ s: RockMeshes.Shape) -> Float {
            RockMeshes.geometry(s, subdivisions: 4, kind: .basalt, colorScale: 0.25)
                .vertices.map { simd_dot($0.position, direction) }.max()!
        }
        shape.angular = true
        let angular = support(shape)
        shape.angular = false
        let worn = support(shape)
        XCTAssertLessThan(worn, angular - 0.025, "rounded corners remove actual geometry")
        XCTAssertGreaterThan(worn, 0.7, "retain the block's bulk")
    }

    /// Mesh generation stays seeded and within the existing icosphere budget, including the
    /// coarse meshes used for thousands of merged fragments. No extra tessellation for chips.
    func testRockGeometryBudgetAndDeterminism() {
        var triangles = 0
        for index in 0..<RockScatter.shapeCount {
            let s = RockMeshes.shape(index)
            let again = RockMeshes.shape(index)
            XCTAssertEqual(s.planes, again.planes)
            XCTAssertEqual(s.scoops, again.scoops)
            for sub in 0...(index < 3 ? 5 : 3) {
                let a = RockMeshes.geometry(s, subdivisions: sub, kind: .basalt, colorScale: 0.25)
                let b = RockMeshes.geometry(again, subdivisions: sub, kind: .basalt, colorScale: 0.25)
                XCTAssertEqual(a.indices, b.indices)
                XCTAssertEqual(a.vertices.map(\.position), b.vertices.map(\.position))
                XCTAssertEqual(a.vertices.map(\.normal), b.vertices.map(\.normal))
                XCTAssertEqual(a.vertices.map(\.color), b.vertices.map(\.color))
                XCTAssertLessThanOrEqual(a.indices.count / 3, 20 * (1 << (2 * sub)))
                XCTAssertGreaterThan(a.indices.count, 0)
                for v in a.vertices {
                    XCTAssertTrue(v.normal.x.isFinite && v.normal.y.isFinite && v.normal.z.isFinite)
                    XCTAssertLessThanOrEqual(v.position.max(), 0.50001)
                    XCTAssertGreaterThanOrEqual(v.position.min(), -0.50001)
                }
                triangles += a.indices.count / 3
            }
        }
        print("Rock shape library, including close LOD samples: \(triangles) triangles")
    }

    /// Exercise the actual builder, including shared LOD-0 meshes, merged pebbles and banks.
    /// The baseline had 2,915,395 triangles here, within the roughly 14.9 M triangle scene.
    func testRockSceneTriangleBudget() {
        let scene = Scene()
        let materials = TerrainBuilder.Materials(scene: scene, textures: RegolithTextures.make(size: 64))
        var stats = TerrainBuilder.Stats()
        TerrainBuilder.buildRocks(scene: scene, terrain: terrain, materials: materials, stats: &stats)
        let triangles = stats.rockMeshTriangles + stats.pebbleTriangles
        print("Rock scene LOD 0: \(triangles) triangles, delta \(triangles - 3_019_433)")
        XCTAssertLessThan(triangles, 3_200_000, "round soil banks add less than 181 k to the baseline rock allocation")
        XCTAssertGreaterThan(stats.rockInstances, 600)
    }

    /// The mapped rocks are present, resting on the ground and partly buried.
    func testMappedRocksResting() {
        let mapped = layout.mappedRocks
        XCTAssertGreaterThanOrEqual(mapped.count, 25)
        for name in ["gt7", "b"] {
            XCTAssertNotNil(mapped.first { $0.name == name }, name)
        }
        XCTAssertGreaterThanOrEqual(mapped.filter { $0.name?.hasPrefix("Little West block") ?? false }.count, 8, "the block pile in Little West")
        for r in mapped where r.kind != .glass {
            let h = RockMeshes.restingHeights(r, terrain: terrain)
            XCTAssertLessThan(h.bottom, h.ground, "\(r.name!) is partly buried")
            XCTAssertGreaterThan(h.top, h.ground + 0.3 * r.size.y, "\(r.name!) stands out of the ground")
        }
        // The seeded population: a steep size distribution from pebbles to metre blocks.
        let core = layout.rocks.filter { simd_length($0.position) < 6 && $0.name == nil }
        let small = core.filter { $0.diameter < 0.05 }.count
        let fist = core.filter { $0.diameter >= 0.2 }.count
        XCTAssertGreaterThan(small, 10 * max(fist, 1), "pebbles outnumber fist-sized rocks")
        XCTAssertGreaterThan(layout.rocks.filter { $0.diameter >= 1 }.count, 10, "metre blocks")
        XCTAssertGreaterThan(layout.rocks.filter { $0.kind == .glass }.count, 0, "glass blebs")
    }

    /// The seeded rocks: many small and few large (the power law), gathered in clusters with bare
    /// stretches between, every one sunk into the soil and none floating.
    func testRockPopulationClumpedAndBuried() {
        let population = layout.rocks.filter { $0.name == nil && $0.kind != .glass }
        // Size law in open ground 30-150 m out, where every rock over 0.25 m is placed.
        let open = population.filter { simd_length($0.position) > 30 && simd_length($0.position) < 150 }
        let over25 = open.filter { $0.diameter >= 0.25 }.count, over100 = open.filter { $0.diameter >= 1 }.count
        let slope = log(Float(over25) / Float(max(over100, 1))) / log(4)
        print("Rocks 30-150 m out: \(over25) ≥ 0.25 m, \(over100) ≥ 1 m, cumulative slope \(slope)")
        // The law's own slope is 2.52; West Crater's rays and apron add blocks (flattening it) and
        // no boulders sit on the walls of the mapped craters.
        XCTAssertGreaterThan(slope, 1.3)
        XCTAssertLessThan(slope, 3.4)
        // Clumping: counts of the ≥ 12 cm rocks in 5 m cells, 15-80 m out, are over-dispersed.
        var cells: [SIMD2<Int32>: Int] = [:]
        for j in -16..<16 { for i in -16..<16 {
            let c = SIMD2<Float>(Float(i) + 0.5, Float(j) + 0.5) * 5
            if simd_length(c) > 15 && simd_length(c) < 80 { cells[SIMD2(Int32(i), Int32(j))] = 0 }
        } }
        for r in population where r.diameter >= 0.12 {
            let k = SIMD2<Int32>(Int32(floor(r.position.x / 5)), Int32(floor(r.position.y / 5)))
            if cells[k] != nil { cells[k]! += 1 }
        }
        let counts = cells.values.map(Float.init)
        let mean = counts.reduce(0, +) / Float(counts.count)
        let variance = counts.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(counts.count)
        let empty = Float(counts.filter { $0 == 0 }.count) / Float(counts.count)
        print("Rocks ≥ 12 cm per 5 m cell: mean \(mean), variance/mean \(variance / mean), empty \(empty)")
        XCTAssertGreaterThan(variance / mean, 2, "clusters, not an even scatter (Poisson would be 1)")
        XCTAssertGreaterThan(empty, 0.15, "bare stretches")
        // The clumping field keeps the overall density (mean about 1).
        var sum: Float = 0
        for j in 0..<200 { for i in 0..<200 { sum += RockScatter.clumping(SIMD2(Float(i) * 1.7 - 170, Float(j) * 1.7 - 170)) } }
        print("Mean clumping \(sum / 40_000)")
        XCTAssertEqual(sum / 40_000, 1, accuracy: 0.15)
        // Sunk into the soil: the base under the bed, the top above it, for every rock near the site.
        var checked = 0
        for r in population where simd_length(r.position) < 60 && r.diameter >= 0.05 {
            XCTAssertGreaterThanOrEqual(r.burial, 0.3)
            let h = RockMeshes.restingHeights(r, terrain: terrain)
            XCTAssertLessThan(h.bottom, h.ground - 0.25 * r.size.y, "sunk, not set down on the soil")
            XCTAssertGreaterThan(h.top, h.ground)
            checked += 1
            if checked == 600 { break }
        }
        XCTAssertEqual(checked, 600)
    }

    /// Within one 5 m patch the rocks are of visibly mixed sizes (the power law: many pebbles and a
    /// few fist- or head-sized blocks) and crowd into knots with bare ground between.
    func testRockSizeMixWithinAPatch() {
        var ratios: [Float] = [], knots: [Float] = []
        let rocks = layout.rocks.filter { $0.name == nil && $0.kind != .glass && simd_length($0.position) < 70 }
        var grid: [SIMD2<Int32>: [RockPlacement]] = [:]
        for r in rocks { grid[SIMD2(Int32(floor(r.position.x / 5)), Int32(floor(r.position.y / 5))), default: []].append(r) }
        for (_, patch) in grid where patch.count >= 25 {
            let d = patch.map(\.diameter).sorted()
            ratios.append(d.last! / d[d.count / 2])
            // Knots: the share of the patch's rocks in its most crowded 1 m² cell versus an even spread.
            var cells: [SIMD2<Int32>: Int] = [:]
            for r in patch { cells[SIMD2(Int32(floor(r.position.x)), Int32(floor(r.position.y))), default: 0] += 1 }
            knots.append(Float(cells.values.max()!) / (Float(patch.count) / 25))
        }
        let sorted = ratios.sorted(), k = knots.sorted()
        print("Rock patches: \(ratios.count), largest/median diameter median \(sorted[sorted.count / 2]), crowding median \(k[k.count / 2])")
        XCTAssertGreaterThan(ratios.count, 20)
        XCTAssertGreaterThan(sorted[sorted.count / 2], 3, "a few big blocks among many pebbles in most patches")
        XCTAssertGreaterThan(k[k.count / 2], 4, "knots of rocks, not an even sowing")
    }

    /// Fragments are blocks, not pyramids or shards: the mesh fills a good part of its box at every
    /// mesh resolution a camera sees (a tetrahedron fills 1/6, a pyramid 1/3, an ellipsoid 0.52).
    /// Blocks with tapering flanks and a tilted top fill a little under 0.4.
    func testRockShapesAreBlocky() {
        func fill(_ g: MeshGeometry) -> Float {
            var volume: Float = 0
            for t in stride(from: 0, to: g.indices.count, by: 3) {
                let a = g.vertices[Int(g.indices[t])].position, b = g.vertices[Int(g.indices[t + 1])].position
                let c = g.vertices[Int(g.indices[t + 2])].position
                volume += simd_dot(a, simd_cross(b, c)) / 6
            }
            return abs(volume)      // the geometry spans the unit box
        }
        var fills: [Float] = []
        for index in 0..<RockScatter.shapeCount {
            let s = RockMeshes.shape(index)
            for sub in 1...2 {
                let m = RockMeshes.geometry(RockMeshes.merged(s, subdivisions: sub), subdivisions: sub, kind: .basalt, colorScale: 0.25)
                fills.append(fill(m))
                print("Rock \(index) sub \(sub) fill \(fill(m))")
                XCTAssertGreaterThan(fill(m), 0.38, "merged shape \(index) at subdivision \(sub)")
            }
            let big = fill(RockMeshes.geometry(s, subdivisions: 4, kind: .basalt, colorScale: 0.25))
            fills.append(big)
            XCTAssertGreaterThan(big, 0.36, "instanced shape \(index)")
        }
        print("Rock fill of the bounding box: \(fills.min()!) ... \(fills.max()!), mean \(fills.reduce(0, +) / Float(fills.count))")
    }

    /// Dusty dark stone at every LOD: no pale close-up or brightness jump when switching meshes.
    /// The low-resolution meshes retain irregular outlines.
    func testRockLooksAtADistance() {
        func meanAlbedo(_ g: MeshGeometry) -> SIMD3<Float> {
            var sum = SIMD3<Float>.zero
            for v in g.vertices {
                // packRGBA8: linear, r in the low byte.
                let c = SIMD3<Float>(Float(v.color & 0xFF), Float((v.color >> 8) & 0xFF), Float((v.color >> 16) & 0xFF)) / 255
                sum += c * TerrainBuilder.Materials.rockColorScale
            }
            return sum / Float(max(g.vertices.count, 1))
        }
        let soil = terrain.albedo(x: 200, z: -150)
        let mare: Float = 0.095            // the mare soil's red albedo, untrodden
        let look = TerrainBuilder.RockLook.self
        for index in [0, 3, 4, 11] {
            let s = RockMeshes.shape(index)
            let nearMesh = RockMeshes.geometry(s, subdivisions: 4, kind: .basalt, colorScale: TerrainBuilder.Materials.rockColorScale,
                                               tone: look.blockTone, dust: look.blockDust, lumps: look.blockLumps, topDust: look.blockTopDust)
            let near = meanAlbedo(nearMesh)
            let far = meanAlbedo(RockMeshes.geometry(s, subdivisions: 2, kind: .basalt, colorScale: TerrainBuilder.Materials.rockColorScale,
                                                     tone: look.lodTone[2], erosion: look.lodErosion[2], dust: look.lodDust[2],
                                                     lumps: look.blockLumps, topDust: look.blockTopDust))
            let smallMesh = RockMeshes.geometry(RockMeshes.merged(s, subdivisions: 2), subdivisions: 2, kind: .basalt,
                                                colorScale: TerrainBuilder.Materials.rockColorScale,
                                                tone: look.smallTone, erosion: look.smallErosion[index % 3], dust: look.smallDust,
                                                lumps: look.smallLumps, topDust: look.blockTopDust, crease: look.smallCrease)
            let small = meanAlbedo(smallMesh)
            XCTAssertEqual(far.x, near.x, accuracy: 0.012, "shape \(index): stable LOD albedo")
            // The dust mantle (shaded as soil) has the soil's albedo; the bare stone (Lambertian) a little
            // over half of it, so that cross-sun its lit faces are two to three times as bright as the
            // soil, and down-sun a little darker. Under the soil's model at 0.6 of the soil's albedo
            // the rocks were black flakes.
            for (name, g) in [("near", nearMesh), ("small", smallMesh)] {
                let (dusty, bare) = RockMeshes.mantle(g)
                XCTAssertFalse(dusty.indices.isEmpty, "shape \(index) \(name): a dust mantle")
                XCTAssertFalse(bare.indices.isEmpty, "shape \(index) \(name): bare flanks")
                let d = meanAlbedo(dusty), b = meanAlbedo(bare)
                print("Rock \(index) \(name): dust mantle \(d.x / mare) of the soil, bare stone \(b.x / mare)")
                XCTAssertEqual(d.x / mare, 1, accuracy: 0.2, "shape \(index) \(name): the mantle is soil")
                XCTAssertGreaterThan(b.x / mare, 0.42, "shape \(index) \(name): stone, not black")
                XCTAssertLessThan(b.x / mare, 0.8, "shape \(index) \(name): Lambertian stone this bright would glare cross-sun")
            }
            print("Rock \(index), mean red albedo / soil: near \(near.x / soil.x), far \(far.x / soil.x), small \(small.x / soil.x)")
            // Warm like the soil, not a blue-grey chip.
            XCTAssertGreaterThan(small.x / max(small.z, 1e-4), 1.1)
        }
        // Bare stone shades as stone (Lambertian: the face turned to the low sun is lit), the dust
        // mantle as soil.
        let scene = Scene()
        let materials = TerrainBuilder.Materials(scene: scene, textures: RegolithTextures.make(size: 64))
        XCTAssertEqual(scene.materials[materials.rock.index].shadingModel, .defaultLit)
        XCTAssertEqual(scene.materials[materials.rockVesicular.index].shadingModel, .defaultLit)
        XCTAssertEqual(scene.materials[materials.rockDust.index].shadingModel, .regolith)
        // The small rocks' coarse meshes are smooth-shaded lumps, not cut gems: neighbouring
        // vertex normals on one rock differ less than its face normals do.
        let pebble = RockMeshes.geometry(RockMeshes.merged(RockMeshes.shape(5), subdivisions: 1), subdivisions: 1, kind: .basalt,
                                         colorScale: 0.25, crease: look.smallCrease)
        let facets = RockMeshes.geometry(RockMeshes.merged(RockMeshes.shape(5), subdivisions: 1), subdivisions: 1, kind: .basalt,
                                         colorScale: 0.25)
        XCTAssertLessThan(pebble.vertices.count, facets.vertices.count, "shared normals: fewer split vertices")
        // Swelling: a coarse mesh with lumps is not a convex polytope (some vertex lies inside the
        // hull of the plain one by several per cent).
        let s = RockMeshes.shape(2)
        let plain = RockMeshes.geometry(s, subdivisions: 2, kind: .basalt, colorScale: 0.25)
        let lumpy = RockMeshes.geometry(s, subdivisions: 2, kind: .basalt, colorScale: 0.25, lumps: look.smallLumps)
        var moved: Float = 0
        for (a, b) in zip(plain.vertices, lumpy.vertices) { moved = max(moved, simd_distance(a.position, b.position)) }
        XCTAssertGreaterThan(moved, 0.03, "lumps change the outline")
    }

    /// gt7 and gt8 by the stage are old boulders: about half buried, their tops under dust of the
    /// soil's tone, their steep sides a stone darker than the soil (so the sides turned to the low
    /// sun are not pale blocks), with worn fracture edges.
    func testBouldersByTheStage() {
        let boulders = layout.mappedRocks.filter { $0.boulder }
        XCTAssertEqual(Set(boulders.compactMap { $0.name?.split(separator: " ").first.map(String.init) }), ["gt7", "gt8"])
        let look = TerrainBuilder.RockLook.self
        let scale = TerrainBuilder.Materials.rockColorScale
        for r in boulders {
            XCTAssertGreaterThanOrEqual(r.burial, 0.45, "\(r.name!) is about half buried")
            let s = RockMeshes.boulder(RockMeshes.shape(r.shape))
            let g = RockMeshes.geometry(s, subdivisions: 4, kind: r.kind, colorScale: scale, tone: look.boulderTone,
                                        lumps: look.boulderLumps, topDust: look.boulderTopDust, knobs: look.boulderKnobs)
            var top = SIMD3<Float>.zero, side = SIMD3<Float>.zero
            var nt: Float = 0, ns: Float = 0
            for v in g.vertices {
                let c = SIMD3<Float>(Float(v.color & 0xFF), Float((v.color >> 8) & 0xFF), Float((v.color >> 16) & 0xFF)) / 255 * scale
                if v.normal.y > 0.9 { top += c; nt += 1 } else if abs(v.normal.y) < 0.3 && v.position.y > -0.1 { side += c; ns += 1 }
            }
            top /= max(nt, 1); side /= max(ns, 1)
            XCTAssertEqual(top.x, RockMeshes.settledDust.x, accuracy: 0.02, "\(r.name!): dust on top")
            XCTAssertLessThan(side.x, 1.25 * RockMeshes.cleanAlbedo(r.kind).x, "\(r.name!): stone on the sides, a little dust")
            XCTAssertGreaterThan(side.x, 0.7 * RockMeshes.cleanAlbedo(r.kind).x, "\(r.name!): not black")
            XCTAssertLessThan(side.x, top.x, "\(r.name!): the dust mantle on top is lighter than the flanks")
        }
        XCTAssertLessThan(RockMeshes.boulder(RockMeshes.shape(0)).rounding, 0.05, "light wear preserves fracture shoulders")
    }

    /// Upward faces carry settled soil; steep fractures expose darker stone. Both the mapped
    /// fragments and the boulders keep sharp changes of normal along some exposed shoulders.
    func testRockDustAndFractures() {
        let look = TerrainBuilder.RockLook.self
        for index in [0, 1, 2, 3, 4, 11] {
            for kind: RockKind in [.basalt, .vesicular, .speckled, .breccia] {
                for boulder in [false, true] {
                    let shape = RockMeshes.shape(index)
                    let g = RockMeshes.geometry(boulder ? RockMeshes.boulder(shape) : shape,
                        subdivisions: 3, kind: kind, colorScale: 0.25,
                        tone: boulder ? look.boulderTone : look.blockTone,
                        dust: boulder ? 0 : look.blockDust,
                        lumps: boulder ? look.boulderLumps : look.blockLumps,
                        topDust: boulder ? look.boulderTopDust : look.blockTopDust,
                        knobs: boulder ? look.boulderKnobs : 0)
                    var tops: [Float] = [], sides: [Float] = []
                    var normals: [SIMD3<Float>: [SIMD3<Float>]] = [:]
                    for v in g.vertices where v.position.y > -0.1 {
                        let red = Float(v.color & 0xFF) / 255 * 0.25
                        if v.normal.y > 0.9 { tops.append(red) }
                        if abs(v.normal.y) < 0.4 { sides.append(red) }
                        normals[v.position, default: []].append(v.normal)
                    }
                    XCTAssertFalse(tops.isEmpty)
                    XCTAssertFalse(sides.isEmpty)
                    let top = tops.reduce(0, +) / Float(max(1, tops.count))
                    let side = sides.reduce(0, +) / Float(max(1, sides.count))
                    XCTAssertGreaterThan(top, side * 1.03, "settled dust on upward faces")
                    // Bare Lambertian stone, a little over half the soil's albedo (see `cleanAlbedo`).
                    XCTAssertLessThan(side, 0.08, "steep fractures: clean stone")
                    XCTAssertGreaterThan(side, 0.035, "steep fractures: not black")
                    let creases = normals.values.filter { ns in
                        ns.contains { a in ns.contains { simd_dot(a, $0) < 0.8 } }
                    }.count
                    if shape.angular {
                        XCTAssertGreaterThan(creases, 3, "exposed rocky shoulders: shape \(index), \(kind), boulder \(boulder)")
                    }
                }
            }
        }
        for r in layout.mappedRocks where r.name == "gt9" || r.name == "gt10" {
            XCTAssertGreaterThanOrEqual(r.burial, 0.35)
        }
        XCTAssertTrue(layout.rocks.filter { $0.name == nil && $0.kind != .glass }.allSatisfy { $0.burial >= 0.24 })
    }

    /// Each rock of 8 cm or more near the site gets a soil fillet ring: its inner edge up against the
    /// rock above the bed, its outer edge just under the ground, in the soil's albedo.
    func testRockFillets() {
        let rocks = layout.rocks.filter { RockFillet.wanted($0) && simd_length($0.position) < 40 }
        XCTAssertGreaterThan(rocks.count, 50)
        var checked = 0
        for r in rocks.prefix(40) {
            let m = RockMeshes.transform(r, terrain: terrain)
            let unit = RockMeshes.geometry(RockMeshes.shape(r.shape % RockScatter.shapeCount), subdivisions: RockFillet.subdivisions(r), kind: r.kind, colorScale: 0.25)
            guard let g = RockFillet.ring(r, rock: unit, transform: m, terrain: terrain) else { continue }
            checked += 1
            let n = RockFillet.segments(r)
            XCTAssertEqual(g.vertices.count, 4 * n)
            XCTAssertEqual(g.indices.count, 18 * n)
            if checked == 1 {
                let again = RockFillet.ring(r, rock: unit, transform: m, terrain: terrain)!
                XCTAssertEqual(g.vertices.map(\.position), again.vertices.map(\.position))
                XCTAssertEqual(g.vertices.map(\.normal), again.vertices.map(\.normal))
                XCTAssertEqual(g.vertices.map(\.color), again.vertices.map(\.color))
                let heights = g.vertices.prefix(n).map { $0.position.y }
                XCTAssertGreaterThan(heights.max()! - heights.min()!, r.filletHeight * 0.02,
                                     "a noisy contact line, not a level collar")
            }
            let bed = terrain.bedHeight(x: r.position.x, z: r.position.y, footprint: max(0.01, r.radius * 0.3))
            for k in 0..<n {
                let inner = g.vertices[k].position, outer = g.vertices[3 * n + k].position
                XCTAssertGreaterThan(inner.y, bed, "inner edge up the rock's side")
                XCTAssertLessThan(inner.y, bed + 0.5 * r.size.y, "never over the rock")
                XCTAssertLessThan(outer.y, terrain.height(x: outer.x, z: outer.z, footprint: 0.02), "outer edge under the rendered ground")
                XCTAssertLessThan(simd_distance(SIMD2(outer.x, outer.z), r.position), 1.6 * r.diameter + 0.1, "stays near the rock")
                let p = g.vertices[k]
                let albedo = Float(p.color & 0xFF) / 255 * TerrainMeshGenerator.albedoScale
                XCTAssertEqual(albedo, terrain.albedo(x: p.position.x, z: p.position.z).x,
                               accuracy: TerrainMeshGenerator.albedoScale / 255, "same soil albedo")
            }
            for t in stride(from: 0, to: g.indices.count, by: 3) {
                let a = g.vertices[Int(g.indices[t])].position, b = g.vertices[Int(g.indices[t + 1])].position
                let c = g.vertices[Int(g.indices[t + 2])].position
                XCTAssertGreaterThanOrEqual(simd_cross(b - a, c - a).y, 0, "faces up")
            }
        }
        XCTAssertGreaterThan(checked, 30)
        let budget = layout.rocks.filter { RockFillet.wanted($0) }.reduce(0) { $0 + 6 * RockFillet.segments($1) }
        XCTAssertLessThan(budget, 300_000, "all contact banks together stay below two percent of scene triangles")
    }

    func testFilletRimBlendsIntoSoil() throws {
        let r = try XCTUnwrap(layout.rocks.first { RockFillet.wanted($0) && $0.diameter < 0.2 })
        XCTAssertGreaterThanOrEqual(RockFillet.segments(r), 24)
        let rock = RockMeshes.geometry(RockMeshes.shape(r.shape % RockScatter.shapeCount),
                                      subdivisions: RockFillet.subdivisions(r), kind: r.kind, colorScale: 0.25)
        let g = try XCTUnwrap(RockFillet.ring(r, rock: rock, transform: RockMeshes.transform(r, terrain: terrain), terrain: terrain))
        for v in g.vertices.suffix(RockFillet.segments(r)) {
            let p = SIMD2(v.position.x, v.position.z)
            XCTAssertEqual(v.position.y, terrain.sample(p, footprint: 0.02).height - 0.0005, accuracy: 1e-5)
            let e: Float = 0.02
            let n = simd_normalize(SIMD3<Float>(
                terrain.sample(p - SIMD2(e, 0), footprint: e).height - terrain.sample(p + SIMD2(e, 0), footprint: e).height,
                2 * e,
                terrain.sample(p - SIMD2(0, e), footprint: e).height - terrain.sample(p + SIMD2(0, e), footprint: e).height))
            XCTAssertGreaterThan(simd_dot(v.normal, n), 0.999)
            XCTAssertEqual(Float(v.color & 255) / 255 * TerrainMeshGenerator.albedoScale,
                           terrain.albedo(x: p.x, z: p.y).x, accuracy: TerrainMeshGenerator.albedoScale / 255)
        }
    }

    /// Broad facets can cross the soil with no vertices anywhere near it. The skirt must follow
    /// their intersection, rather than a guessed footprint that protrudes beside the rock.
    func testFilletContactBetweenVertices() throws {
        let r = try XCTUnwrap(layout.mappedRocks.first { $0.name == "gt7" })
        let bed = terrain.bedHeight(x: r.position.x, z: r.position.y, footprint: max(0.01, r.radius * 0.3))
        var m = simd_float4x4(diagonal: SIMD4(r.size.x, r.size.y, r.size.z, 1))
        m.columns.3 = SIMD4(r.position.x, bed + (0.5 - r.burial) * r.size.y, r.position.y, 1)
        var rock = MeshGeometry()
        for y: Float in [-0.5, 0.5] {
            for z: Float in [-0.1, 0.1] {
                for x: Float in [-0.2, 0.2] {
                    rock.vertices.append(Vertex(position: SIMD3(x * (1 - 0.4 * y), y, z), normal: SIMD3(0, 1, 0),
                                                tangent: SIMD4(1, 0, 0, 1), uv0: .zero))
                }
            }
        }
        rock.indices = [0, 1, 3, 0, 3, 2, 4, 6, 7, 4, 7, 5,
                        0, 4, 5, 0, 5, 1, 2, 3, 7, 2, 7, 6,
                        0, 2, 6, 0, 6, 4, 1, 5, 7, 1, 7, 3]
        let ring = try XCTUnwrap(RockFillet.ring(r, rock: rock, transform: m, terrain: terrain))
        let n = RockFillet.segments(r)
        for k in 0..<n {
            let a = Float(k) / Float(n) * 2 * .pi
            let p = ring.vertices[k].position
            let localY = (p.y - m.columns.3.y) / r.size.y
            let reach = min(0.2 * (1 - 0.4 * localY) * r.size.x / max(abs(cos(a)), 1e-6),
                            0.1 * r.size.z / max(abs(sin(a)), 1e-6))
            XCTAssertEqual(simd_distance(SIMD2(p.x, p.z), r.position), 0.97 * reach, accuracy: 1e-5)
            for row in 1...2 {
                let p = ring.vertices[row * n + k].position
                let localY = (p.y - m.columns.3.y) / r.size.y
                let lowerReach = min(0.2 * (1 - 0.4 * localY) * r.size.x / max(abs(cos(a)), 1e-6),
                                     0.1 * r.size.z / max(abs(sin(a)), 1e-6))
                XCTAssertGreaterThan(simd_distance(SIMD2(p.x, p.z), r.position), lowerReach,
                                     "the bank emerges outside a base that flares below the upper contact")
            }
        }
        // With the same broad facets entirely off the contact plane, there is no skirt.
        // In particular a buried rock must not leave a little artificial soil cone behind.
        for offset: Float in [-2, 2] {
            var away = m
            away.columns.3.y += offset
            XCTAssertNil(RockFillet.ring(r, rock: rock, transform: away, terrain: terrain))
        }
    }

    // MARK: Mesh

    /// Tiles next to a coarser neighbour put their edge vertices on the neighbour's edge: no cracks.
    func testNoCracksBetweenLevels() throws {
        let layout = self.layout
        let tree = TerrainBuilder.renderQuadtree(layout: layout)
        let gen = TerrainMeshGenerator(terrain: terrain, tree: tree, cellAt: { TerrainDetail.cell($0, layout: layout) })
        let q = tree.quads
        // Leaves within 80 m whose level differs from a neighbour.
        var checked = 0
        var worst: Float = 0
        let candidates = tree.leaves.filter { t in
            let (lo, hi) = tree.bounds(t)
            return simd_length((lo + hi) * 0.5) < 80 && tree.coarseSides(t).contains(true)
        }
        XCTAssertGreaterThan(candidates.count, 20)
        for t in candidates.enumerated().filter({ $0.offset % max(1, candidates.count / 24) == 0 }).map(\.element) {
            let fine = gen.build(t, skirts: false)
            let s = tree.span(t.level), ox = t.i * s, oz = t.j * s
            let step = 1 << t.level
            let sides = tree.coarseSides(t)
            for side in 0..<4 where sides[side] {
                // Lattice point just outside the side's middle → the coarser neighbour.
                let mid = s / 2
                let probe: (Int, Int) = [(ox - 1, oz + mid), (ox + s, oz + mid), (ox + mid, oz - 1), (ox + mid, oz + s)][side]
                guard let nb = tree.leaf(atLattice: probe.0, probe.1), nb.level == t.level + 1 else { continue }
                let coarse = gen.build(nb, skirts: false)
                var coarseEdge: [SIMD2<Int>: Float] = [:]
                let ns = tree.span(nb.level), nox = nb.i * ns, noz = nb.j * ns, nstep = 1 << nb.level
                for b in 0...q {
                    for a in 0...q where a == 0 || a == q || b == 0 || b == q {
                        let v = coarse.geometry.vertices[b * (q + 1) + a].position
                        coarseEdge[SIMD2(nox + a * nstep, noz + b * nstep)] = v.y
                    }
                }
                for k in 0...q {
                    let (a, b): (Int, Int) = [(0, k), (q, k), (k, 0), (k, q)][side]
                    let v = fine.geometry.vertices[b * (q + 1) + a].position
                    let key = SIMD2(ox + a * step, oz + b * step)
                    let expected: Float
                    if let y = coarseEdge[key] {
                        expected = y
                    } else {
                        let along = side < 2 ? SIMD2(0, step) : SIMD2(step, 0)
                        guard let y0 = coarseEdge[key &- along], let y1 = coarseEdge[key &+ along] else { continue }
                        expected = (y0 + y1) * 0.5
                    }
                    worst = max(worst, abs(v.y - expected))
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 200)
        XCTAssertLessThan(worst, 1e-4, "edge mismatch (m)")
    }

    /// The mesh reaches past the horizon for eyes up to 30 m, and stays within the triangle budget.
    func testCoverageAndBudget() {
        let tree = TerrainBuilder.renderQuadtree(layout: layout)
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for t in tree.leaves {
            let b = tree.bounds(t)
            lo = simd_min(lo, b.0)
            hi = simd_max(hi, b.1)
        }
        // Horizon distance for a 30 m eye: sqrt(2 R h) ≈ 10.2 km; the root covers at least that.
        let horizon = sqrt(2 * Site.moonRadius * 30)
        XCTAssertGreaterThan(-lo.x, horizon)
        XCTAssertGreaterThan(hi.y, horizon)
        let triangles = tree.leaves.count * tree.quads * tree.quads * 2
        XCTAssertLessThan(triangles, 11_000_000, "ground triangle budget")
        XCTAssertLessThan(tree.cellSize(tree.leaves.map(\.level).min()!), 0.004 * TerrainDetail.meshScale, "millimetre cells at the famous print")
        XCTAssertLessThanOrEqual(TerrainDetail.cell(SIMD2(-4, -3), layout: layout), 0.026 * TerrainDetail.meshScale, "2.5 cm cells in the trampled core")
    }

    func testReleaseTerrainTriangleBudget() {
        let tree = TerrainBuilder.renderQuadtree(layout: layout, meshScale: 1)
        // Two triangles per quad plus two per skirt segment, exactly as built.
        let triangles = tree.leaves.count * (2 * tree.quads * tree.quads + 8 * tree.quads)
        print("Release ground allocation: \(triangles) triangles, \(tree.leaves.count) tiles")
        // Baseline: 10,861,056. Moving contacts and fine tread patches get less
        // than 1% more ground; together with the banks this stays inside +3%. The 1.25 cm patches
        // under the overshoes' and the flag's close-ups (their soil was mush at 2.5 and 6 cm) add
        // about 3% more: 11.19 M, 22.0 ms on the bench.
        XCTAssertLessThan(triangles, 11_250_000)
    }

    /// The fine ray-tracing ground round the companion (what his visor reflects) follows the rendered
    /// ground closely: rays that hit it are lit through the sun's shadow map, drawn from that ground.
    func testVisorGround() {
        let groups = TerrainBuilder.visorGround(terrain: terrain)
        var deviations: [Float] = []
        var triangles = 0, farthest: Float = 0, inShadow = 0
        let sun = TranquilityConfig().sunDirection
        for g in groups {
            XCTAssertTrue(g.near.indices.isEmpty)
            triangles += g.mid.indices.count / 3
            for v in g.mid.vertices {
                let p = SIMD2(v.position.x, v.position.z)
                farthest = max(farthest, simd_distance(p, VisitorLayout.companion))
                deviations.append(v.position.y - terrain.sample(p, footprint: 0.01).height)
            }
            for t in stride(from: 0, to: g.mid.indices.count, by: 3) {
                let c = (0..<3).reduce(SIMD3<Float>.zero) { $0 + g.mid.vertices[Int(g.mid.indices[t + $1])].position } / 3
                if TerrainBuilder.inStageShadow(SIMD2(c.x, c.z), sun: sun) { inShadow += 1 }
            }
        }
        // 12 m and at most a cell (up to ~20 cm, 4x coarser in debug builds) past it: whole tiles reached
        // ~7 m further, into the jettison pile in the stage's shadow, where the GI rays leaving the
        // prints' floors started under it and the prints came out black.
        XCTAssertLessThan(farthest, 12 + 0.21 * TerrainDetail.meshScale * 1.42, "only round the companion")
        XCTAssertEqual(inShadow, 0, "none of it in the stage's shadow")
        XCTAssertTrue(TerrainBuilder.inStageShadow(SIMD2(-6.3, -0.4), sun: sun), "the overshoes lie in the stage's shadow")
        XCTAssertFalse(TerrainBuilder.inStageShadow(VisitorLayout.companion, sun: sun), "the companion stands in the sun")
        XCTAssertGreaterThan(triangles, 10_000)
        XCTAssertLessThan(triangles, 400_000, "ray-tracing budget")
        deviations.sort()
        let median = deviations[deviations.count / 2]
        XCTAssertEqual(median, 0.002, accuracy: 0.002 * TerrainDetail.meshScale, "lifted 2 mm")
        XCTAssertGreaterThan(deviations[deviations.count / 20], -0.006 * TerrainDetail.meshScale, "rarely below the shadow map's bias")
    }

    /// Distinguish the low-sun shadow grid from degenerate terrain at the two
    /// reported craters. This uses the film camera and the place's shadow settings.
    func testCraterMeshAndShadowSampling() throws {
        let tree = TerrainQuadtree(rootLevel: TerrainDetail.rootLevel, quads: TerrainDetail.quads,
                                  baseCell: TerrainDetail.baseCell) { lo, hi in
            1.25 * TerrainDetail.fociCell(lo: lo, hi: hi)
        }
        let generator = TerrainMeshGenerator(terrain: terrain, tree: tree, cellAt: { TerrainDetail.fociCell($0) })
        for p in [SIMD2<Float>(84, -3), SIMD2(-14.5, -24.5)] {
            let tile = try XCTUnwrap(tree.leaf(atLattice: Int(floor(p.x / tree.baseCell)) + tree.half,
                                             Int(floor(p.y / tree.baseCell)) + tree.half))
            let g = generator.build(tile, skirts: false).geometry
            for k in stride(from: 0, to: g.indices.count, by: 3) {
                let a = g.vertices[Int(g.indices[k])].position
                let b = g.vertices[Int(g.indices[k + 1])].position
                let c = g.vertices[Int(g.indices[k + 2])].position
                let cross = simd_cross(b - a, c - a)
                XCTAssertGreaterThan(cross.y, 0)
                XCTAssertTrue(cross.x.isFinite && cross.z.isFinite)
            }
            print("Crater mesh at \(p): cells no larger than \(tree.cellSize(tile.level)) m")
        }
        let fly = Flythrough.camera(keys: TranquilityCameras.flythrough,
                                    start: TranquilityCameras.all["hero"]!, at: 51)
        for crater in terrain.mappedCraters where crater.diameter < 20 {
            let p = terrain.point(x: crater.centre.x, z: crater.centre.y)
            let clip = fly.projectionMatrix(aspect: 16 / 9) * fly.viewMatrix * SIMD4(p, 1)
            if clip.w > 0 {
                let x = (0.5 + 0.5 * clip.x / clip.w) * 1280
                let y = (0.5 - 0.5 * clip.y / clip.w) * 720
                if x > -1000 && x < 2280 && y > -400 && y < 1200 {
                    print("Fly 51 crater \(crater.name): pixel (\(x), \(y))")
                }
            }
        }
        let camera = try XCTUnwrap(TranquilityCameras.all["ground.lroc"])
        var settings = RenderSettings.preset(.film)
        SkyBuilder.configure(settings: &settings, config: TranquilityConfig())
        let sun = TranquilityConfig().sunDirection
        let theta = try XCTUnwrap(terrain.mappedCraters.first { $0.name == "θ" })
        let floor = terrain.point(x: theta.centre.x, z: theta.centre.y) + SIMD3<Float>(0, 0.03, 0)
        let blocker = stride(from: Float(0.1), through: 6, by: 0.05).first { distance in
            let ray = floor + sun * distance
            return terrain.sample(SIMD2(ray.x, ray.z), footprint: 0.02, prints: false, fillets: false).height > ray.y
        }
        XCTAssertNotNil(blocker, "the theta floor is shadowed by its own wall without rocks or fillets")
        if let blocker {
            XCTAssertGreaterThan(blocker, 0.5)
            XCTAssertLessThan(blocker, 3.2)
            print("Theta floor sun ray meets its own wall after \(blocker) m")
        }
        let cascades = CascadeFitting.fit(cameraView: camera.viewMatrix,
            tanHalfFovY: tan(camera.verticalFOV(aspect: 16 / 9) * 0.5), aspect: 16 / 9,
            near: camera.nearPlane, maxDistance: settings.shadows.maxDistance,
            count: settings.shadows.cascadeCount, resolution: settings.shadows.cascadeResolution,
            towardsLight: sun, casterBounds: AABB(min: SIMD3(repeating: -14000), max: SIMD3(repeating: 14000)),
            splitLambda: settings.shadows.splitLambda)
        let cascade = try XCTUnwrap(cascades.first { $0.splitFar >= 100 })
        let alongGround = cascade.texelWorldSize / sun.y
        print("LROC shadow texel: \(cascade.texelWorldSize) m across, \(alongGround) m along low-sun ground")
        XCTAssertGreaterThan(alongGround, 0.3)

        // The scene fits its cascades to the heights of what is in them (ShadowPass takes them from the
        // casters; here the ground under the sphere plus the stage): along the sun the texel on the
        // ground gets several times shorter than with the square map, so the crater's shadow edge does
        // not stair-step.
        XCTAssertTrue(settings.shadows.fitCascadeHeight)
        XCTAssertTrue(settings.shadows.narrowFilterWithoutBlockers)
        XCTAssertFalse(settings.shadows.halfResolutionVisibility)
        let fitted = CascadeFitting.fit(cameraView: camera.viewMatrix,
            tanHalfFovY: tan(camera.verticalFOV(aspect: 16 / 9) * 0.5), aspect: 16 / 9,
            near: camera.nearPlane, maxDistance: settings.shadows.maxDistance,
            count: settings.shadows.cascadeCount, resolution: settings.shadows.cascadeResolution,
            towardsLight: sun, casterBounds: AABB(min: SIMD3(repeating: -14000), max: SIMD3(repeating: 14000)),
            splitLambda: settings.shadows.splitLambda,
            heightRange: { centre, radius in
                var lo: Float = 0, hi: Float = 4   // the stage
                for x in stride(from: -radius, through: radius, by: radius / 24) {
                    for z in stride(from: -radius, through: radius, by: radius / 24) where x * x + z * z <= radius * radius {
                        let h = self.terrain.height(x: centre.x + x, z: centre.z + z)
                        lo = min(lo, h); hi = max(hi, h)
                    }
                }
                return (lo - 0.5)...(hi + 0.5)
            })
        let fittedCascade = try XCTUnwrap(fitted.first { $0.splitFar >= 100 })
        let m = fittedCascade.viewProj
        let texelY = 2 / (Float(settings.shadows.cascadeResolution) * simd_length(SIMD3(m.columns.0.y, m.columns.1.y, m.columns.2.y)))
        let fittedAlongGround = texelY / sun.y
        print("LROC fitted shadow texel: \(fittedAlongGround) m along low-sun ground")
        XCTAssertLessThan(fittedAlongGround, alongGround / 2.5)
    }

    func testFarReliefBreaksHorizonWithoutChangingLandingArea() {
        for x in stride(from: -100, through: 100, by: 10) {
            for z in stride(from: -100, through: 100, by: 10) {
                let p = SIMD2<Float>(Float(x), Float(z))
                if simd_length(p) <= 120 { XCTAssertEqual(LunarTerrain.farRelief(p), 0) }
            }
        }
        var elevations: [Float] = []
        for k in 0..<72 {
            let a = Float(k) * 2 * .pi / 72
            let dir = SIMD2<Float>(cos(a), sin(a))
            var elevation: Float = -.greatestFiniteMagnitude
            for distance in stride(from: Float(140), through: 1200, by: 20) {
                let p = dir * distance
                let h = terrain.bedHeight(x: p.x, z: p.y, footprint: 2)
                elevation = max(elevation, (h - 1.6) / distance)
            }
            elevations.append(elevation)
        }
        let mean = elevations.reduce(0, +) / Float(elevations.count)
        let variance = elevations.reduce(Float(0)) { $0 + pow($1 - mean, 2) } / Float(elevations.count)
        XCTAssertGreaterThan(variance, 0.000002, "visible, gently varying angular skyline")
        XCTAssertLessThan(elevations.max()!, 0.06, "low mare relief, not mountains")
        XCTAssertEqual(RockScatter.skylineBlocks().count, 7)
        XCTAssertTrue(RockScatter.skylineBlocks().allSatisfy { simd_length($0.position) > 120 })
        print("Horizon angular elevation range: \(elevations.min()!) ... \(elevations.max()!), variance \(variance)")
    }

    /// Two terrains with the same seed agree exactly.
    func testDeterministic() {
        let other = LunarTerrain(seed: LunarTerrain.defaultSeed)
        for p in [SIMD2<Float>(0, 0), SIMD2(-10.4, -4.0), SIMD2(56, 8), SIMD2(800, -1200)] {
            XCTAssertEqual(other.height(x: p.x, z: p.y), terrain.height(x: p.x, z: p.y))
        }
        XCTAssertEqual(other.layout.prints.count, layout.prints.count)
        XCTAssertEqual(other.layout.rocks.count, layout.rocks.count)
        XCTAssertEqual(other.layout.rocks.last?.position, layout.rocks.last?.position)
    }
}
