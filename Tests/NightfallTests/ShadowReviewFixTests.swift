import XCTest
import Metal
import simd
@testable import Nightfall

/// Regression tests for the shadow and direct lighting review fixes.
final class ShadowReviewFixTests: XCTestCase {

    // MARK: - Helpers

    private struct Rig {
        let context: RenderContext
        let renderer: Renderer
        let shadow: ShadowPass
        let scene: Scene
        let camera: Camera
        let target: MTLTexture
        /// A dynamic box under the lights.
        let mover: InstanceID

        func render(_ frames: Int = 1) throws {
            for _ in 0..<frames { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
        }
    }

    /// A ground, a few boxes, and `lights` shadowed sphere lights in a row.
    private func makeRig(lights: Int, mode: AreaLight.ShadowMode = .cached, settings: RenderSettings = .high,
                         passes: ((RenderContext) throws -> [RenderPass])? = nil) throws -> Rig {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: settings, passes: passes?(context))
        renderer.fixedTimeStep = 1.0 / 60.0
        guard let shadow = renderer.pass(ShadowPass.self) else { throw XCTSkip("no ShadowPass") }
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        let ground = scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: grey))
        scene.addInstance(of: ground)
        let box = scene.add(MeshBuilder.box(size: SIMD3(0.6, 1, 0.6)).mesh(name: "box", material: grey))
        for i in 0..<6 {
            scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(Float(i) * 1.5 - 4, 0.5, -1)))
        }
        for i in 0..<lights { scene.add(Self.light(i, mode: mode)) }
        scene.environment.moon.illuminance = 0.25
        let camera = Camera.lookingAt(eye: SIMD3(0, 3, 7), target: SIMD3(0, 0.5, -1))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        let mover = scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(0, 0.5, 1)), flags: .dynamic)
        return Rig(context: context, renderer: renderer, shadow: shadow, scene: scene, camera: camera, target: target, mover: mover)
    }

    private static func light(_ i: Int, mode: AreaLight.ShadowMode = .cached) -> AreaLight {
        let x = Float(i % 8) * 1.1 - 4, z = Float(i / 8) * -1.2 + 0.5
        return AreaLight(shape: .sphere(radius: 0.05), transform: simd_float4x4(translation: SIMD3(x, 2, z)),
                         luminance: 20000, range: 8, shadowMode: mode)
    }

    // MARK: - 1. Records of removed lights

    /// Shrinking `areaLights` used to trap on `lights[k]` for records of the
    /// removed lights. Removing one from the middle keeps the maps of the
    /// lights after it (their records follow them to their new index).
    func testRemovingAndAppendingShadowedLightsAtRuntime() throws {
        let rig = try makeRig(lights: 6)
        try rig.render(4)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 6)

        // Remove the last two.
        rig.scene.areaLights.removeLast(2)
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 4)

        // Remove one from the middle: the others keep their maps.
        rig.scene.areaLights.remove(at: 1)
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 3)
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 0, "lights after the removed one lost their cached maps")

        // Append some back, then remove everything.
        rig.scene.areaLights.append(Self.light(10))
        rig.scene.areaLights.append(Self.light(11))
        try rig.render(2)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 5)
        rig.scene.areaLights.removeAll()
        try rig.render(2)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 0)
        XCTAssertEqual(rig.shadow.lastStats.atlasUsage, 0, "the removed lights' tiles were not freed")
    }

    // MARK: - 2. Far cascades take turns

    /// With the light direction moving every frame every cascade wants a
    /// redraw every frame. Cascade 2 used to take the far-cascade budget
    /// every time and cascade 3 was never redrawn.
    func testFarCascadesTakeTurnsWhenTheLightMoves() throws {
        var settings = RenderSettings.high
        settings.shadows.cascadeCount = 4
        let rig = try makeRig(lights: 0, settings: settings)
        XCTAssertEqual(rig.shadow.farCascadeUpdatesPerFrame, 1)
        try rig.render(2)
        var redraws = [Int](repeating: 0, count: 4)
        let base = rig.scene.environment.moon.direction
        for frame in 0..<8 {
            let a = Float(frame + 1) * 0.01
            rig.scene.environment.moon.direction = simd_normalize(base + SIMD3(a, 0, -a))
            try rig.render()
            let mask = rig.shadow.lastStats.cascadeStaticRedrawMask
            for c in 0..<4 where mask & (1 << UInt32(c)) != 0 { redraws[c] += 1 }
            XCTAssertLessThanOrEqual((mask >> 2).nonzeroBitCount, 1, "more far cascades than the budget in one frame")
        }
        XCTAssertEqual(redraws[0], 8)
        XCTAssertEqual(redraws[1], 8)
        XCTAssertEqual(redraws[2], 4, "far cascades should alternate")
        XCTAssertEqual(redraws[3], 4, "cascade 3 starved by cascade 2")
    }

    // MARK: - 3. No unshadowed frames while a map is redrawn

    private func assertAllPublished(_ rig: Rig, _ lights: Range<Int>, _ message: String, line: UInt = #line) {
        for i in lights {
            XCTAssertNotNil(rig.shadow.publishedShadowIndex(light: i), "light \(i) published unshadowed: \(message)", line: line)
        }
    }

    /// Every tile is reallocated at once (much smaller) with one update per
    /// frame: each light keeps showing its old tile until its new one is drawn.
    func testLightsStayShadowedWhileTheirTilesAreReallocated() throws {
        var settings = RenderSettings.high
        settings.shadows.localUpdatesPerFrame = 1
        let rig = try makeRig(lights: 6, settings: settings)
        try rig.render(8)
        assertAllPublished(rig, 0..<6, "after start-up")

        rig.shadow.maxTileForTesting = 64
        var redraws = 0
        for frame in 0..<10 {
            try rig.render()
            redraws += rig.shadow.lastStats.fullUpdates
            assertAllPublished(rig, 0..<6, "frame \(frame) after the reallocation")
        }
        XCTAssertGreaterThanOrEqual(redraws, 6, "the reallocated tiles were not redrawn")
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 0, "still redrawing after 10 frames")
    }

    /// A settings change calls resize on every pass; the atlas keeps its size,
    /// so the maps stay valid and nothing is redrawn or unpublished.
    func testResizeKeepsLocalShadowMaps() throws {
        let rig = try makeRig(lights: 4)
        try rig.render(4)
        assertAllPublished(rig, 0..<4, "before the resize")
        rig.renderer.settings.shadows.contactShadows.toggle()
        try rig.render()
        assertAllPublished(rig, 0..<4, "after the resize")
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 0, "a resize with the same atlas redrew local maps")
    }

    /// A light that moves every frame (so always needs a redraw) must not
    /// starve a new light of its first map when the budget is one update.
    func testFirstMapsAreNotStarvedByMovingLights() throws {
        var settings = RenderSettings.high
        settings.shadows.localUpdatesPerFrame = 1
        let rig = try makeRig(lights: 0, settings: settings)
        rig.scene.add(AreaLight(shape: .sphere(radius: 0.05), transform: simd_float4x4(translation: SIMD3(0, 2, 4)),
                                luminance: 20000, range: 8, shadowMode: .cached))
        try rig.render(3)
        rig.scene.add(AreaLight(shape: .sphere(radius: 0.05), transform: simd_float4x4(translation: SIMD3(3, 2, -3)),
                                luminance: 20000, range: 8, shadowMode: .cached))
        for frame in 0..<3 {
            rig.scene.areaLights[0].transform = simd_float4x4(translation: SIMD3(0.01 * Float(frame + 1), 2, 4))
            try rig.render()
        }
        assertAllPublished(rig, 0..<2, "with a moving light taking the budget")
    }

    // MARK: - 7. Odd shadow settings

    func testAtlasAllocatorRoundsToPowersOfTwoAndTerminates() {
        let odd = ShadowAtlasAllocator(size: 3000, minTile: 64)
        XCTAssertEqual(odd.size, 2048)
        XCTAssertNotNil(odd.allocate(512))
        XCTAssertNotNil(odd.allocate(64))
        let zero = ShadowAtlasAllocator(size: 0, minTile: 64)   // used to loop forever
        XCTAssertNil(zero.allocate(64))
        XCTAssertNil(zero.allocate(0))
        XCTAssertNil(zero.allocate(-4))
        let tiny = ShadowAtlasAllocator(size: 100, minTile: 48)
        XCTAssertEqual(tiny.size, 64)
        XCTAssertEqual(tiny.minTile, 32)
        XCTAssertNotNil(tiny.allocate(32))
    }

    func testSanitizedShadowSettings() {
        var s = RenderSettings.Shadows()
        s.localAtlasResolution = 3000; s.cascadeCount = 0; s.cascadeResolution = 0; s.localUpdatesPerFrame = 0
        var t = ShadowPass.sanitized(s)
        XCTAssertEqual(t.localAtlasResolution, 2048)
        XCTAssertEqual(t.cascadeCount, 1)
        XCTAssertEqual(t.cascadeResolution, 256)
        XCTAssertEqual(t.localUpdatesPerFrame, 1)
        s.localAtlasResolution = 0; s.cascadeCount = 9; s.cascadeResolution = 100_000
        t = ShadowPass.sanitized(s)
        XCTAssertEqual(t.localAtlasResolution, 256)
        XCTAssertEqual(t.cascadeCount, NFConstants.maxShadowCascades)
        XCTAssertEqual(t.cascadeResolution, 16384)
        XCTAssertEqual(ShadowPass.sanitized(RenderSettings.high.shadows), RenderSettings.high.shadows, "defaults must not change")
    }

    /// A non-power-of-two atlas used to place no tile at all (every local
    /// shadow vanished); 0 hung the allocator. Odd cascade settings render too.
    func testOddShadowSettingsStillShadowLocalLights() throws {
        for (atlas, cascades, resolution) in [(3000, 0, 0), (0, 9, 1000)] {
            var settings = RenderSettings.high
            settings.shadows.localAtlasResolution = atlas
            settings.shadows.cascadeCount = cascades
            settings.shadows.cascadeResolution = resolution
            let rig = try makeRig(lights: 2, settings: settings)
            try rig.render(3)
            XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 2, "atlas \(atlas)")
        }
    }

    // MARK: - 4/6. Shadowed lights without a visibility slot

    /// Mean luminance (0...1) of the lower half of the image: the floor in
    /// front of a wall, with every light behind the wall.
    private func floorBrightnessBehindWall(placeholders: Int, lights: Int, mode: AreaLight.ShadowMode,
                                           deferredStats: inout DeferredLightingPass.Stats) throws -> Double {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.gi.enabled = false
        // Every map in the first frame: a light lit before its map is drawn
        // leaks through the wall into the temporal history for a while.
        settings.shadows.localUpdatesPerFrame = 32
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.6, 0.6, 0.6), roughness: 0.8))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(60, 60)).mesh(name: "ground", material: grey)))
        let wall = scene.add(MeshBuilder.box(size: SIMD3(40, 4, 0.3)).mesh(name: "wall", material: grey))
        scene.addInstance(of: wall, transform: simd_float4x4(translation: SIMD3(0, 2, 0)))
        scene.environment.moon.illuminance = 0
        for _ in 0..<placeholders {
            scene.add(AreaLight(shape: .sphere(radius: 0.05), transform: simd_float4x4(translation: SIMD3(0, 50, -50)), luminance: 0, range: 1))
        }
        for i in 0..<lights {
            let x = Float(i) / Float(max(lights - 1, 1)) * 8 - 4
            scene.add(AreaLight(shape: .sphere(radius: 0.1), transform: simd_float4x4(translation: SIMD3(x, 1.5, -1.2)),
                                luminance: 200_000, range: 10, shadowMode: mode))
        }
        let camera = Camera.lookingAt(eye: SIMD3(0, 2.5, 7), target: SIMD3(0, 0, 2.5))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for _ in 0..<8 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        deferredStats = try XCTUnwrap(renderer.pass(DeferredLightingPass.self)).lastStats
        let image = try ImageExport.read(target, context: context)
        var sum = 0.0, n = 0
        for y in (image.height / 2)..<image.height {
            for x in 0..<image.width {
                let i = (y * image.width + x) * 4
                sum += (0.2126 * Double(image.pixels[i]) + 0.7152 * Double(image.pixels[i + 1]) + 0.0722 * Double(image.pixels[i + 2])) / 255
                n += 1
            }
        }
        return sum / Double(n)
    }

    /// 20 shadowed lights behind a wall: only 15 get a visibility slot; the
    /// other 5 used to shine through the wall.
    func testShadowedLightsBeyondTheSlotsAreStillShadowed() throws {
        var stats = DeferredLightingPass.Stats()
        let open = try floorBrightnessBehindWall(placeholders: 0, lights: 20, mode: .none, deferredStats: &stats)
        XCTAssertEqual(stats.shadowedLights, 0)
        let shadowed = try floorBrightnessBehindWall(placeholders: 0, lights: 20, mode: .cached, deferredStats: &stats)
        XCTAssertEqual(stats.shadowedLights, 20)
        XCTAssertEqual(stats.slottedLights, DeferredLightingPass.maxShadowSlots)
        XCTAssertEqual(stats.unslottedLights, 20 - DeferredLightingPass.maxShadowSlots)
        XCTAssertGreaterThan(open, 0.2, "the unshadowed lights should light the floor")
        XCTAssertLessThan(shadowed, open * 0.05, "light leaks through the wall: \(shadowed) vs \(open) unshadowed")
    }

    /// Shadowed lights at index 4096 and up (past the slot buffer) are
    /// shadowed too, and nothing reads past the slot buffer.
    func testShadowedLightsPastTheSlotBufferAreShadowed() throws {
        var stats = DeferredLightingPass.Stats()
        let shadowed = try floorBrightnessBehindWall(placeholders: 4096, lights: 4, mode: .cached, deferredStats: &stats)
        XCTAssertEqual(stats.shadowedLights, 4)
        XCTAssertEqual(stats.slottedLights, 0)
        let open = try floorBrightnessBehindWall(placeholders: 4096, lights: 4, mode: .none, deferredStats: &stats)
        XCTAssertGreaterThan(open, 0.1)
        XCTAssertLessThan(shadowed, open * 0.05, "light leaks through the wall: \(shadowed) vs \(open) unshadowed")
    }

    // MARK: - 5. Stand-ins without LightClusterPass

    /// Without LightClusterPass the lighting reads a stand-in cluster grid;
    /// it used to be 4 KB against a 27 KB grid (out-of-bounds reads).
    func testLightingWithoutClusterPassRenders() throws {
        let rig = try makeRig(lights: 3, passes: { try Renderer.makeDefaultPasses(context: $0).filter { !($0 is LightClusterPass) } })
        try rig.render(3)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 3)
    }

    // MARK: - 9. Very wide spots in the cluster lists

    /// Spots wider than about 88.85 degrees were culled against a cone clamped
    /// to that angle, so clusters near the disk's plane missed them.
    func testVeryWideSpotsReachGrazingClusters() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: grey)))
        // Far from the camera, lighting the small clusters near it at a
        // grazing angle (the cluster test is conservative by the cluster's
        // size; the clamped cone fell 1.1 degrees, about 0.8 m there, short).
        let spot = AreaLight(shape: .spot(radius: 0.05, innerAngle: 1.4, outerAngle: 1.5695),
                             transform: AreaLight.transform(at: SIMD3(0, 1.2, -40), facing: SIMD3(0, -1, 0)),
                             luminance: 1000, range: 45)
        scene.add(spot)
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.2, 2), target: SIMD3(0, 1.0, -6))
        let width = 320, height = 180
        let target = try ImageExport.makeTarget(context: context, width: width, height: height)
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()

        func readBack(_ buffer: MTLBuffer?) throws -> MTLBuffer {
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
        let grid = try readBack(renderer.resources.bufferIfPresent(.lightClusterGrid))
        let indices = try readBack(renderer.resources.bufferIfPresent(.lightClusterIndices))
        let entries = grid.contents().bindMemory(to: NFClusterEntry.self, capacity: NFConstants.clusterCount)
        let aspect = Float(width) / Float(height)
        let tanHalfFovY = tan(camera.verticalFOV(aspect: aspect) * 0.5)
        var checked = 0
        // Points just below the disk's plane, 1.5 to 3 m in front of the
        // camera: between 88.85 degrees and the outer angle from the axis.
        for x in stride(from: Float(-0.4), through: 0.4, by: 0.1) {
            for z in stride(from: Float(-1), through: 0.5, by: 0.1) {
                let p = SIMD3<Float>(x, 1.2 - 0.004 * simd_length(SIMD2(x, z + 40)), z)   // 89.77 degrees
                guard ClusterGrid.lightReaches(spot, point: p) else { continue }
                let v = camera.viewMatrix.transformPoint(p)
                let cluster = ClusterGrid.cluster(viewPoint: v, tanHalfFovY: tanHalfFovY, aspect: aspect)
                let e = entries[cluster]
                let list = indices.contents().bindMemory(to: UInt32.self, capacity: indices.length / 4)
                let members = (0..<Int(e.count)).map { list[Int(e.offset) + $0] }
                XCTAssertTrue(members.contains(0), "wide spot missing from the cluster of \(p)")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 20)
    }

    // MARK: - SIMD width of the cluster assignment

    func testClusterAssignRequiresSIMDWidth32() throws {
        XCTAssertNoThrow(try LightClusterPass(context: RenderContext()))
        XCTAssertNoThrow(try LightClusterPass.checkAssignPipeline(threadExecutionWidth: 32, maxThreads: 1024))
        XCTAssertThrowsError(try LightClusterPass.checkAssignPipeline(threadExecutionWidth: 16, maxThreads: 1024))
        XCTAssertThrowsError(try LightClusterPass.checkAssignPipeline(threadExecutionWidth: 64, maxThreads: 1024))
        XCTAssertThrowsError(try LightClusterPass.checkAssignPipeline(threadExecutionWidth: 32, maxThreads: 64))
    }

    // MARK: - castsShadow / visible at runtime

    /// Hiding an instance (`.visible`) keeps its shadow; toggling
    /// `.castsShadow` on a static instance redraws the cached maps around it;
    /// an instance that did not cast at upload gaining the flag used to trap.
    func testCastsShadowTogglesAtRuntime() throws {
        let rig = try makeRig(lights: 1)
        let extra = rig.scene.addInstance(of: rig.scene.instances[1].mesh, transform: simd_float4x4(translation: SIMD3(0, 0.5, 3)),
                                          flags: [.isStatic, .visible])
        try rig.render(4)
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates + rig.shadow.lastStats.cascadeStaticRedraws, 0)

        rig.scene.instances[1].flags.remove(.visible)
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates + rig.shadow.lastStats.cascadeStaticRedraws, 0, "hiding changed the shadows")

        rig.scene.instances[1].flags.remove(.castsShadow)
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 1, "a static caster stopped casting but the light kept its shadow")
        XCTAssertGreaterThan(rig.shadow.lastStats.cascadeStaticRedraws, 0)

        rig.scene.instances[1].flags.insert(.castsShadow)
        rig.scene.instances[extra.index].flags.insert(.castsShadow)
        try rig.render(2)
        XCTAssertEqual(rig.shadow.lastStats.shadowedLights, 1)
    }

    // MARK: - 8. A light switched from .dynamic to .cached

    /// A `.dynamic` light never fills the static cache tile; switched to
    /// `.cached`, the first moving caster must redraw everything (and fill
    /// the cache) instead of copying the empty cache tile over the map.
    func testDynamicToCachedSwitchRedrawsTheStaticCache() throws {
        let rig = try makeRig(lights: 1, mode: .dynamic)
        try rig.render(3)
        rig.scene.areaLights[0].shadowMode = .cached
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates + rig.shadow.lastStats.dynamicUpdates, 0)

        rig.scene.instances[rig.mover.index].transform = simd_float4x4(translation: SIMD3(0.2, 0.5, 1))
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.dynamicUpdates, 0, "copied a never-drawn cache tile over the map")
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 1)

        rig.scene.instances[rig.mover.index].transform = simd_float4x4(translation: SIMD3(0.4, 0.5, 1))
        try rig.render()
        XCTAssertEqual(rig.shadow.lastStats.dynamicUpdates, 1, "the cache tile should be valid now")
        XCTAssertEqual(rig.shadow.lastStats.fullUpdates, 0)
    }
}
