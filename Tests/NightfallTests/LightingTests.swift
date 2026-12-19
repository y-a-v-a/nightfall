import XCTest
import Metal
import simd
import Nightfall

/// Tests for the direct lighting group: cluster assignment, cascade fitting,
/// the shadow atlas allocator and the LTC area-light integration.
final class LightingTests: XCTestCase {

    // MARK: - Clusters

    func testClusterSlicesAreContiguousAndCoverTheDepthRange() {
        XCTAssertEqual(ClusterGrid.sliceRange(0).lowerBound, NFConstants.clusterNear, accuracy: 1e-6)
        for s in 0..<(NFConstants.clusterZ - 1) {
            XCTAssertEqual(ClusterGrid.sliceRange(s).upperBound, ClusterGrid.sliceRange(s + 1).lowerBound, accuracy: 1e-3 * ClusterGrid.sliceRange(s).upperBound)
        }
        XCTAssertEqual(ClusterGrid.sliceRange(NFConstants.clusterZ - 1).upperBound, NFConstants.clusterFar, accuracy: 0.5)
        // Every depth falls into the slice whose range contains it.
        for d in stride(from: Float(0.11), to: 1900, by: 0.37) {
            let s = ClusterGrid.slice(linearDepth: d)
            let r = ClusterGrid.sliceRange(s)
            XCTAssertTrue(d >= r.lowerBound * 0.999 && d <= r.upperBound * 1.001, "depth \(d) in slice \(s) \(r)")
        }
    }

    /// Renders a scene with a few hundred lights of every shape, reads back
    /// the GPU cluster lists, and checks that every light that can actually
    /// reach a point is in the list of the point's cluster.
    func testGPUClusterListsContainEveryLightThatReachesAPoint() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: grey))
        scene.addInstance(of: ground)

        var rng = TestRandom(seed: 5)
        for i in 0..<300 {
            let p = SIMD3<Float>(rng.next(-10, 10), rng.next(0.1, 3), rng.next(-25, 2))
            let dir = simd_normalize(SIMD3<Float>(rng.next(-1, 1), rng.next(-1, 0.3), rng.next(-1, 1)))
            let transform = AreaLight.transform(at: p, facing: dir)
            let shape: AreaLight.Shape
            switch i % 5 {
            case 0: shape = .rect(width: rng.next(0.1, 1.5), height: rng.next(0.1, 1.0))
            case 1: shape = .disk(radius: rng.next(0.05, 0.5))
            case 2: shape = .tube(length: rng.next(0.2, 2), radius: rng.next(0.01, 0.1))
            case 3: shape = .sphere(radius: rng.next(0.02, 0.3))
            default: shape = .spot(radius: rng.next(0.02, 0.2), innerAngle: 0.2, outerAngle: rng.next(0.3, 1.2))
            }
            scene.add(AreaLight(shape: shape, transform: transform, luminance: 1000, range: rng.next(0.5, 4), twoSided: i % 7 == 0))
        }

        let camera = Camera.lookingAt(eye: SIMD3(0, 2, 6), target: SIMD3(0, 1, -5))
        let width = 320, height = 180
        let target = try ImageExport.makeTarget(context: context, width: width, height: height)
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()

        let grid = try readBack(renderer.resources.bufferIfPresent(.lightClusterGrid), context: context)
        let indices = try readBack(renderer.resources.bufferIfPresent(.lightClusterIndices), context: context)
        let entries = grid.contents().bindMemory(to: NFClusterEntry.self, capacity: NFConstants.clusterCount)
        let list = indices.contents().bindMemory(to: UInt32.self, capacity: indices.length / 4)

        let aspect = Float(width) / Float(height)
        let tanHalfFovY = tan(camera.verticalFOV(aspect: aspect) * 0.5)
        let view = camera.viewMatrix
        let invView = view.inverse
        var checkedPoints = 0, checkedPairs = 0
        for _ in 0..<4000 {
            // A random point inside the view frustum, between 0.2 and 40 m.
            let depth = exp(rng.next(log(0.2), log(40)))
            let ndc = SIMD2<Float>(rng.next(-0.98, 0.98), rng.next(-0.98, 0.98))
            let v = SIMD3<Float>(ndc.x * depth * tanHalfFovY * aspect, ndc.y * depth * tanHalfFovY, -depth)
            // Skip points right on a cluster boundary (rounding could pick either side).
            let tile = SIMD2((ndc.x * 0.5 + 0.5) * Float(NFConstants.clusterX), (0.5 - ndc.y * 0.5) * Float(NFConstants.clusterY))
            let frac = tile - tile.rounded(.down)
            if frac.x < 0.01 || frac.x > 0.99 || frac.y < 0.01 || frac.y > 0.99 { continue }
            let r = ClusterGrid.sliceRange(ClusterGrid.slice(linearDepth: depth))
            if depth < r.lowerBound * 1.002 || depth > r.upperBound * 0.998 { continue }

            let cluster = ClusterGrid.cluster(viewPoint: v, tanHalfFovY: tanHalfFovY, aspect: aspect)
            let entry = entries[cluster]
            if entry.count >= UInt32(NFConstants.maxLightsPerCluster) { continue }   // overflowed: keeps only the brightest
            let members = Set((0..<Int(entry.count)).map { list[Int(entry.offset) + $0] })
            let world = invView.transformPoint(v)
            checkedPoints += 1
            for (i, light) in scene.areaLights.enumerated() where ClusterGrid.lightReaches(light, point: world) {
                checkedPairs += 1
                XCTAssertTrue(members.contains(UInt32(i)), "light \(i) (\(light.shape)) reaches \(world) but is missing from cluster \(cluster)")
            }
        }
        XCTAssertGreaterThan(checkedPoints, 1000)
        XCTAssertGreaterThan(checkedPairs, 200, "the test should exercise many light/point pairs")
    }

    // MARK: - Cascades

    func testCascadesCoverTheirFrustumSlices() {
        let camera = Camera.lookingAt(eye: SIMD3(3, 2, 5), target: SIMD3(0, 1, -10))
        let aspect: Float = 16.0 / 9.0
        let tanHalf = tan(camera.verticalFOV(aspect: aspect) * 0.5)
        let moon = simd_normalize(SIMD3<Float>(-0.4, 0.5, -0.75))
        let casters = AABB(min: SIMD3(-50, 0, -50), max: SIMD3(50, 20, 50))
        let cascades = CascadeFitting.fit(cameraView: camera.viewMatrix, tanHalfFovY: tanHalf, aspect: aspect, near: 0.1,
                                          maxDistance: 120, count: 4, resolution: 2048, towardsLight: moon, casterBounds: casters)
        XCTAssertEqual(cascades.count, 4)
        let invView = camera.viewMatrix.inverse
        var near: Float = 0.1
        for c in cascades {
            for z in [near, c.splitFar] {
                for sx: Float in [-1, 1] {
                    for sy: Float in [-1, 1] {
                        let v = SIMD3(sx * z * tanHalf * aspect, sy * z * tanHalf, -z)
                        let p = c.viewProj * SIMD4(invView.transformPoint(v), 1)
                        XCTAssertLessThanOrEqual(abs(p.x / p.w), 1.0001)
                        XCTAssertLessThanOrEqual(abs(p.y / p.w), 1.0001)
                        XCTAssertGreaterThan(p.z / p.w, 0)
                        XCTAssertLessThan(p.z / p.w, 1)
                    }
                }
            }
            XCTAssertEqual(c.texelWorldSize, 2 * c.radius / 2048, accuracy: 1e-6)
            near = c.splitFar
        }
        // Splits grow, and so do the texels.
        for i in 1..<cascades.count {
            XCTAssertGreaterThan(cascades[i].splitFar, cascades[i - 1].splitFar)
            XCTAssertGreaterThan(cascades[i].texelWorldSize, cascades[i - 1].texelWorldSize)
        }
    }

    /// A moving camera slides each cascade by whole texels, and turning the
    /// camera does not change the cascade sizes: shadow edges do not shimmer.
    func testCascadesAreTexelSnappedAndDoNotChangeSizeWhenTurning() {
        let aspect: Float = 16.0 / 9.0
        let moon = simd_normalize(SIMD3<Float>(-0.4, 0.5, -0.75))
        let casters = AABB(min: SIMD3(-50, 0, -50), max: SIMD3(50, 20, 50))
        func fit(_ camera: Camera) -> [CascadeFitting.Cascade] {
            CascadeFitting.fit(cameraView: camera.viewMatrix, tanHalfFovY: tan(camera.verticalFOV(aspect: aspect) * 0.5), aspect: aspect,
                               near: 0.1, maxDistance: 120, count: 4, resolution: 2048, towardsLight: moon, casterBounds: casters)
        }
        let a = fit(Camera.lookingAt(eye: SIMD3(0, 2, 5), target: SIMD3(0, 1, -10)))
        let b = fit(Camera.lookingAt(eye: SIMD3(0.137, 2.01, 4.93), target: SIMD3(0.137, 1.01, -10.07)))
        let world = SIMD3<Float>(1.3, 0.2, -4.1)
        for (ca, cb) in zip(a, b) {
            XCTAssertEqual(ca.radius, cb.radius)
            let pa = ca.viewProj * SIMD4(world, 1), pb = cb.viewProj * SIMD4(world, 1)
            // Clip x/y in texels; the shift between the two fits is a whole number of texels.
            let shift = (SIMD2(pb.x, pb.y) - SIMD2(pa.x, pa.y)) * 0.5 * 2048
            XCTAssertEqual(shift.x, shift.x.rounded(), accuracy: 0.02, "x shift \(shift.x) is not whole texels")
            XCTAssertEqual(shift.y, shift.y.rounded(), accuracy: 0.02, "y shift \(shift.y) is not whole texels")
        }
        let turned = fit(Camera.lookingAt(eye: SIMD3(0, 2, 5), target: SIMD3(-6, 1.5, -8)))
        for (ca, ct) in zip(a, turned) { XCTAssertEqual(ca.radius, ct.radius) }
    }

    /// `fitCascadeHeight`: under a low sun a cascade fitted to a slab of heights covers every
    /// point of its sphere in that slab, is finer along light-space y than the square fit, still
    /// slides by whole texels in both axes, and without a height range is the square fit exactly.
    func testHeightFittedCascadesCoverTheSlabWithFinerTexelsAndStaySnapped() {
        let aspect: Float = 16.0 / 9.0
        let sun = simd_normalize(SIMD3<Float>(0.97, 0.243, -0.02))   // 14 degrees up
        let casters = AABB(min: SIMD3(-500, -10, -500), max: SIMD3(500, 8, 500))
        let slab: ClosedRange<Float> = -3...6
        func fit(_ camera: Camera, band: ClosedRange<Float>?, snap: Float = 0) -> [CascadeFitting.Cascade] {
            CascadeFitting.fit(cameraView: camera.viewMatrix, tanHalfFovY: tan(camera.verticalFOV(aspect: aspect) * 0.5), aspect: aspect,
                               near: 0.1, maxDistance: 400, count: 4, resolution: 2048, towardsLight: sun, casterBounds: casters,
                               snapFraction: snap, heightRange: band.map { b in { _, _ in b } })
        }
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.6, 5), target: SIMD3(-3, 1.2, -10))
        let square = fit(camera, band: nil)
        let fitted = fit(camera, band: slab)
        XCTAssertEqual(square.map(\.viewProj), CascadeFitting.fit(cameraView: camera.viewMatrix,
            tanHalfFovY: tan(camera.verticalFOV(aspect: aspect) * 0.5), aspect: aspect, near: 0.1, maxDistance: 400, count: 4,
            resolution: 2048, towardsLight: sun, casterBounds: casters).map(\.viewProj))
        var rng = SystemRandomNumberGenerator()
        for (s, f) in zip(square, fitted) {
            XCTAssertEqual(s.radius, f.radius)
            XCTAssertEqual(s.texelWorldSize, f.texelWorldSize)
            // uv per metre along y over along x: > 1 is finer along y.
            let rowX = SIMD3(f.viewProj.columns.0.x, f.viewProj.columns.1.x, f.viewProj.columns.2.x)
            let rowY = SIMD3(f.viewProj.columns.0.y, f.viewProj.columns.1.y, f.viewProj.columns.2.y)
            let gain = simd_length(rowY) / simd_length(rowX)
            if f.radius > 20 { XCTAssertGreaterThan(gain, 2, "cascade of radius \(f.radius)") }
            XCTAssertGreaterThanOrEqual(gain, 0.9999)
            // Every point of the sphere inside the slab is inside the fitted map.
            for _ in 0..<2000 {
                var d = SIMD3<Float>(Float.random(in: -1...1, using: &rng), Float.random(in: -1...1, using: &rng), Float.random(in: -1...1, using: &rng))
                if simd_length(d) > 1 { d = simd_normalize(d) }
                var p = f.center + d * f.radius
                p.y = min(max(p.y, slab.lowerBound), slab.upperBound)
                guard simd_distance(p, f.center) <= f.radius else { continue }
                let c = f.viewProj * SIMD4(p, 1)
                XCTAssertLessThanOrEqual(abs(c.x / c.w), 1.0001)
                XCTAssertLessThanOrEqual(abs(c.y / c.w), 1.0001, "point \(p) outside the fitted cascade of radius \(f.radius)")
            }
        }
        // A small move slides every fitted map by whole texels (x and y texels differ).
        let moved = fit(Camera.lookingAt(eye: SIMD3(0.137, 1.61, 4.93), target: SIMD3(-2.863, 1.21, -10.07)), band: slab)
        let world = SIMD3<Float>(-1.3, 0.2, -4.1)
        for (a, b) in zip(fitted, moved) {
            let pa = a.viewProj * SIMD4(world, 1), pb = b.viewProj * SIMD4(world, 1)
            let shift = (SIMD2(pb.x, pb.y) - SIMD2(pa.x, pa.y)) * 0.5 * 2048
            XCTAssertEqual(shift.x, shift.x.rounded(), accuracy: 0.03, "x shift \(shift.x) is not whole texels")
            XCTAssertEqual(shift.y, shift.y.rounded(), accuracy: 0.03, "y shift \(shift.y) is not whole texels")
        }
        // A slab as tall as the scene changes nothing.
        XCTAssertEqual(fit(camera, band: -1000...1000).map(\.viewProj), square.map(\.viewProj))
    }

    // MARK: - Shadow atlas

    func testShadowAtlasAllocatorPacksWithoutOverlapAndMergesFreedTiles() {
        let atlas = ShadowAtlasAllocator(size: 1024, minTile: 64)
        var tiles: [(SIMD2<Int>, Int)] = []
        for size in [512, 256, 256, 128, 128, 128, 64, 64] {
            guard let o = atlas.allocate(size) else { return XCTFail("could not place a \(size) tile") }
            tiles.append((o, size))
        }
        for i in 0..<tiles.count {
            for j in (i + 1)..<tiles.count {
                let (a, sa) = tiles[i], (b, sb) = tiles[j]
                let overlap = a.x < b.x + sb && b.x < a.x + sa && a.y < b.y + sb && b.y < a.y + sa
                XCTAssertFalse(overlap, "tiles \(tiles[i]) and \(tiles[j]) overlap")
            }
            XCTAssertEqual(tiles[i].0.x % tiles[i].1, 0)
        }
        for (o, s) in tiles { atlas.free(origin: o, tile: s) }
        XCTAssertEqual(atlas.usage, 0)
        XCTAssertNotNil(atlas.allocate(1024), "freed tiles should merge back into the whole atlas")
        XCTAssertNil(atlas.allocate(64))
    }

    // MARK: - Shadow caching

    /// Nothing moves: after the first frames, no cascade and no local light is
    /// redrawn. A moving caster: only the moving casters are redrawn (cascade
    /// and local light), never the static ones.
    func testShadowMapsAreCachedAndOnlyMovingCastersAreRedrawn() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        renderer.fixedTimeStep = 1.0 / 60.0
        guard let shadow = renderer.passes.compactMap({ $0 as? ShadowPass }).first else { return XCTFail("no ShadowPass") }
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "ground", material: grey))
        scene.addInstance(of: ground)
        let box = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: grey))
        scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(-1.5, 0.5, 0)))
        let mover = scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(1.5, 0.5, 0)), flags: .dynamic)
        scene.add(AreaLight(shape: .sphere(radius: 0.2), transform: simd_float4x4(translation: SIMD3(0, 3, 0)),
                            luminance: 5000, range: 15, shadowMode: .cached))
        scene.environment.moon.illuminance = 0.25
        let camera = Camera.lookingAt(eye: SIMD3(0, 2, 6), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)

        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        var s = shadow.lastStats
        XCTAssertEqual(s.shadowedLights, 1)
        XCTAssertEqual(s.cascadeStaticRedraws, 0, "a still frame redrew a cascade")
        XCTAssertEqual(s.cascadeDynamicRedraws, 0, "a still frame redrew moving casters in a cascade")
        XCTAssertEqual(s.fullUpdates + s.dynamicUpdates, 0, "a still frame redrew a local shadow map")

        scene.instances[mover.index].transform = simd_float4x4(translation: SIMD3(1.5, 0.5, 0.3))
        try renderer.render(scene: scene, camera: camera, to: target)
        renderer.waitUntilIdle()
        s = shadow.lastStats
        XCTAssertEqual(s.cascadeStaticRedraws, 0, "a moving caster redrew a cascade's static casters")
        XCTAssertGreaterThan(s.cascadeDynamicRedraws, 0, "the moving caster was not redrawn in the cascades")
        XCTAssertEqual(s.fullUpdates, 0, "a moving caster redrew the light's static casters")
        XCTAssertEqual(s.dynamicUpdates, 1, "the moving caster was not redrawn in the light's map")

        // Flicker (luminance only) invalidates nothing.
        scene.areaLights[0].luminance = 4000
        try renderer.render(scene: scene, camera: camera, to: target)
        renderer.waitUntilIdle()
        s = shadow.lastStats
        XCTAssertEqual(s.fullUpdates + s.dynamicUpdates + s.cascadeStaticRedraws + s.cascadeDynamicRedraws, 0,
                       "a brightness change redrew shadow maps")
    }

    // MARK: - LTC

    /// LTC against a Monte Carlo integral of the same BRDF over the light,
    /// for every shape and several roughness values.
    func testLTCMatchesMonteCarloReference() throws {
        let context = try RenderContext()
        let down = AreaLight.transform(at: SIMD3(0, 1.5, 0), facing: SIMD3(0, -1, 0))
        let lights: [(String, AreaLight)] = [
            ("rect", AreaLight(shape: .rect(width: 1.0, height: 0.5), transform: down, luminance: 1000, range: 50)),
            ("disk", AreaLight(shape: .disk(radius: 0.4), transform: down, luminance: 1000, range: 50)),
            ("sphere", AreaLight(shape: .sphere(radius: 0.3), transform: down, luminance: 1000, range: 50)),
            ("tube", AreaLight(shape: .tube(length: 1.2, radius: 0.08), transform: down, luminance: 1000, range: 50)),
            // Small lights: these take the shader's point-light shortcut
            // (diffuse always here, specular on the rougher surfaces).
            ("small sphere", AreaLight(shape: .sphere(radius: 0.06), transform: down, luminance: 1000, range: 50)),
            ("small disk", AreaLight(shape: .disk(radius: 0.06), transform: down, luminance: 1000, range: 50)),
            ("small tube", AreaLight(shape: .tube(length: 0.2, radius: 0.02), transform: down, luminance: 1000, range: 50)),
        ]
        // Points on the floor. The first three are below and beside the light,
        // seen at a low angle, so the light sits in the tail of the specular
        // lobe. The last two are near the mirror reflection of the light (the
        // highlight).
        let points: [SIMD3<Float>] = [SIMD3(0.3, 0, 0.2), SIMD3(1.2, 0, -0.4), SIMD3(-0.6, 0, 1.0),
                                      SIMD3(0, 0, 1.94), SIMD3(0.25, 0, 1.7)]
        let isHighlight: (SIMD3<Float>) -> Bool = { $0.z > 1.5 }
        let eye = SIMD3<Float>(0, 1.2, 3.5)
        var cases: [DeferredLightingPass.LTCCheckCase] = []
        var labels: [String] = []
        for (name, light) in lights {
            for p in points {
                for roughness: Float in [0.25, 0.5, 0.8] {
                    cases.append(.init(point: p, normal: SIMD3(0, 1, 0), view: simd_normalize(eye - p), roughness: roughness, light: light))
                    labels.append("\(name) at \(p) roughness \(roughness)")
                }
            }
        }
        let results = try DeferredLightingPass.checkLTC(context: context, cases: cases)
        // The GPU reference itself agrees with a CPU brute-force integral (rect cases).
        for k in 0..<9 {
            let c = cases[k]
            let cpu = Self.cpuRectSpecular(light: c.light, point: c.point, normal: c.normal, view: c.view, roughness: c.roughness)
            print(String(format: "rect case %d: CPU specular %.4f, GPU reference %.4f, LTC %.4f", k, cpu, results[k].referenceSpecular, results[k].ltcSpecular))
            XCTAssertEqual(Double(results[k].referenceSpecular), cpu, accuracy: 0.03 * cpu + 1e-3, "GPU reference for \(labels[k])")
        }
        // Diffuse must match closely everywhere. Specular is held to two
        // standards:
        //  - in the highlight, against the reference specular itself;
        //  - in the lobe's tail, against the pixel's total light (diffuse +
        //    specular), which is what the eye sees. One LTC lobe cannot follow
        //    GGX's tail exactly at low viewing angles; the error comes from the
        //    fit (Tools/LTCFit reproduces these cases on the CPU), not the shader.
        var worstDiffuse: Float = 0, worstHighlight: Float = 0, worstTail: Float = 0
        for (r, (c, label)) in zip(results, zip(cases, labels)) {
            let ed = abs(r.ltcDiffuse - r.referenceDiffuse) / max(r.referenceDiffuse, 1e-3)
            worstDiffuse = max(worstDiffuse, ed)
            XCTAssertLessThan(ed, 0.06, "diffuse \(label): LTC \(r.ltcDiffuse) vs reference \(r.referenceDiffuse)")
            let ds = abs(r.ltcSpecular - r.referenceSpecular)
            if isHighlight(c.point) {
                let es = ds / max(r.referenceSpecular, 1e-3)
                worstHighlight = max(worstHighlight, es)
                // Measured at up to 16 %: a small light inside a sharp lobe
                // (roughness 0.25) samples the very peak of the fitted lobe,
                // which is a little low there. Before the phase 3 refit in
                // Tools/LTCFit this was 22 %.
                XCTAssertLessThan(es, 0.18, "highlight \(label): LTC \(r.ltcSpecular) vs reference \(r.referenceSpecular)")
            } else {
                let es = ds / max(r.referenceSpecular + r.referenceDiffuse, 1e-3)
                worstTail = max(worstTail, es)
                // Measured at up to 11.5 % (roughness 0.5, about 65 degrees from
                // the normal). Before the phase 3 refit in Tools/LTCFit: 16 %.
                XCTAssertLessThan(es, 0.13, "specular tail \(label): LTC \(r.ltcSpecular) vs reference \(r.referenceSpecular)")
            }
        }
        print(String(format: "LTC vs Monte Carlo over %d cases: worst diffuse error %.1f%%, highlight %.1f%%, tail (of total light) %.1f%%",
                     results.count, worstDiffuse * 100, worstHighlight * 100, worstTail * 100))
    }

    /// Brute-force GGX specular from a rect light on the CPU, in double
    /// precision (same BRDF as BRDF.h, f0 = 1), to check the GPU reference.
    static func cpuRectSpecular(light: AreaLight, point: SIMD3<Float>, normal: SIMD3<Float>, view: SIMD3<Float>, roughness: Float) -> Double {
        guard case .rect(let w, let h) = light.shape else { return 0 }
        let m = light.transform
        let c = SIMD3<Double>(m.translation)
        let r = SIMD3<Double>(simd_normalize(m.columns.0.xyz)), u = SIMD3<Double>(simd_normalize(m.columns.1.xyz))
        let fwd = -SIMD3<Double>(simd_normalize(m.columns.2.xyz))
        let hw = 0.5 * Double(w) * Double(simd_length(m.columns.0.xyz)), hh = 0.5 * Double(h) * Double(simd_length(m.columns.1.xyz))
        let P = SIMD3<Double>(point), N = SIMD3<Double>(normal), V = simd_normalize(SIMD3<Double>(view))
        let rr = max(Double(roughness), 0.045)
        let alpha = rr * rr, a2 = alpha * alpha
        let NdotV = max(simd_dot(N, V), 1e-4)
        let n = 600
        let dA = (2 * hw / Double(n)) * (2 * hh / Double(n))
        var sum = 0.0
        for j in 0..<n {
            for i in 0..<n {
                let q = c + r * ((Double(i) + 0.5) / Double(n) * 2 - 1) * hw + u * ((Double(j) + 0.5) / Double(n) * 2 - 1) * hh
                let d = q - P
                let d2 = simd_length_squared(d)
                let L = d / d2.squareRoot()
                let NdotL = simd_dot(N, L)
                let cosLight = -simd_dot(L, fwd)
                if NdotL <= 0 || cosLight <= 0 { continue }
                let H = simd_normalize(V + L)
                let NdotH = max(simd_dot(N, H), 0)
                let dd = (NdotH * a2 - NdotH) * NdotH + 1
                let D = a2 / (Double.pi * dd * dd)
                let gv = NdotL * (NdotV * NdotV * (1 - a2) + a2).squareRoot()
                let gl = NdotV * (NdotL * NdotL * (1 - a2) + a2).squareRoot()
                let Vis = 0.5 / max(gv + gl, 1e-5)
                sum += D * Vis * NdotL * cosLight / d2 * dA
            }
        }
        return sum * Double(light.luminance)
    }

    // MARK: - Helpers

    private func readBack(_ buffer: MTLBuffer?, context: RenderContext) throws -> MTLBuffer {
        let source = try XCTUnwrap(buffer)
        let copy = try context.makeBuffer(length: source.length, label: "readBack")
        let cb = try context.makeCommandBuffer(label: "readBack")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: source, sourceOffset: 0, to: copy, destinationOffset: 0, size: source.length)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return copy
    }
}

/// Small deterministic random numbers for the tests.
private struct TestRandom {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next(_ lo: Float, _ hi: Float) -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return lo + (hi - lo) * Float(z >> 40) / Float(1 << 24)
    }
}
