import XCTest
import simd
import Nightfall

final class CullingTests: XCTestCase {
    let camera = Camera.lookingAt(eye: .zero, target: SIMD3(0, 0, -1))

    func frustum(aspect: Float = 16.0 / 9.0) -> Frustum {
        Frustum(viewProjection: camera.projectionMatrix(aspect: aspect) * camera.viewMatrix)
    }

    func box(_ c: SIMD3<Float>, _ r: Float = 0.5) -> AABB {
        AABB(min: c - r, max: c + r)
    }

    func testFrustumPlanes() {
        let f = frustum()
        XCTAssertEqual(f.planes.count, 6)
        XCTAssertTrue(f.contains(point: SIMD3(0, 0, -5)))
        XCTAssertFalse(f.contains(point: SIMD3(0, 0, 5)), "behind the camera")
        XCTAssertFalse(f.contains(point: SIMD3(0, 0, -0.01)), "in front of the near plane")
        XCTAssertTrue(f.contains(point: SIMD3(0, 0, -1e6)), "infinite far plane")
    }

    func testAABBCulling() {
        let f = frustum()
        XCTAssertTrue(f.intersects(box(SIMD3(0, 0, -10))))
        XCTAssertFalse(f.intersects(box(SIMD3(0, 0, 10))), "behind")
        XCTAssertFalse(f.intersects(box(SIMD3(100, 0, -10))), "far right")
        XCTAssertFalse(f.intersects(box(SIMD3(-100, 0, -10))), "far left")
        XCTAssertFalse(f.intersects(box(SIMD3(0, 60, -10))), "above")
        XCTAssertTrue(f.intersects(box(SIMD3(0, 0, -50_000), 10)), "very far but in view")
        // Straddling a side plane counts as visible.
        let fovY = camera.verticalFOV(aspect: 16.0 / 9.0)
        let edgeX = tan(fovY / 2) * 16.0 / 9.0 * 10
        XCTAssertTrue(f.intersects(box(SIMD3(edgeX + 0.4, 0, -10))))
        XCTAssertFalse(f.intersects(box(SIMD3(edgeX + 2, 0, -10))))
        XCTAssertTrue(Frustum.everything.intersects(box(SIMD3(0, 0, 100))))
    }

    func testSceneCullingProducesSortedDrawItems() throws {
        let context = try RenderContext()
        let scene = Scene()
        let mat = scene.add(Material(name: "m"))
        var glass = Material.glass(name: "glass")
        glass.alphaMode = .blend
        let glassID = scene.add(glass)
        let mesh = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: mat))
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -20)))      // visible, far
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -5)))       // visible, near
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, 10)))       // behind
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -8)), materials: [glassID]) // transparent
        var hidden = Instance(mesh: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -6)))
        hidden.flags.remove(.visible)
        scene.add(hidden)
        // A ray-tracing-only proxy in plain view: rays see it, the rasteriser must not.
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -7)), flags: .rayTracingOnly)
        let gpu = try SceneGPU(context: context, scene: scene)
        let cb = try context.makeCommandBuffer(label: "test")
        try gpu.update(scene: scene, slot: 0, time: 0, commandBuffer: cb)
        cb.commit()
        cb.waitUntilCompleted()
        let r = gpu.cull(scene: scene, frustum: frustum(), viewMatrix: camera.viewMatrix,
                         projectionScaleY: camera.projectionMatrix(aspect: 16.0 / 9.0).columns.1.y)
        XCTAssertEqual(r.opaque.map(\.instanceIndex), [1, 0], "front to back, behind and hidden culled")
        XCTAssertEqual(r.transparent.map(\.instanceIndex), [3])
        XCTAssertEqual(r.transparent.first?.materialIndex, UInt32(glassID.index), "instance material override applied")
        XCTAssertEqual(r.visibleInstances, 3)
        XCTAssertTrue(gpu.hasRayTracing)
    }

    func testDistantLightTiling() throws {
        let context = try RenderContext()
        let scene = Scene()
        scene.add(Material(name: "m"))
        var lights: [DistantLight] = []
        for i in 0..<5000 {
            lights.append(DistantLight(position: SIMD3(Float(i % 100) * 20, 0, Float(i / 100) * 20), color: SIMD3(1, 1, 1), intensity: 100))
        }
        scene.distantLights = lights
        let gpu = try SceneGPU(context: context, scene: scene)
        XCTAssertEqual(gpu.distantLightCount, 5000)
        XCTAssertEqual(gpu.distantLightTiles.reduce(0) { $0 + Int($1.lightCount) }, 5000)
        // Tiles are contiguous and non-overlapping.
        var expected: UInt32 = 0
        for t in gpu.distantLightTiles {
            XCTAssertEqual(t.firstLight, expected)
            expected += t.lightCount
            XCTAssertLessThanOrEqual(t.boundsMax.x - t.boundsMin.x, SceneGPU.distantLightTileSize)
        }
    }

    /// TLAS instance masks: opaque, glass and water geometry get their own bits (NF_RT_MASK_*), and an
    /// instance that mixes them gets every bit, so a ray mask can skip glass without losing frames.
    func testRayTracingInstanceMasks() throws {
        let context = try RenderContext()
        let scene = Scene()
        let opaque = scene.add(Material(name: "opaque"))
        var glass = Material.glass(name: "glass")
        glass.alphaMode = .blend
        let glassID = scene.add(glass)
        var water = Material(name: "water")
        water.shadingModel = .water
        let waterID = scene.add(water)
        let box = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: opaque))
        scene.addInstance(of: box, transform: .identity)
        scene.addInstance(of: box, transform: .identity, materials: [glassID])
        scene.addInstance(of: box, transform: .identity, materials: [waterID])
        let gpu = try SceneGPU(context: context, scene: scene)
        XCTAssertEqual(gpu.instanceRayMasks, [NFConstants.rtMaskOpaque, NFConstants.rtMaskGlass, NFConstants.rtMaskWater])
        XCTAssertEqual(NFConstants.rtMaskAll & NFConstants.rtMaskGlass, NFConstants.rtMaskGlass, "the default mask sees glass")
    }
}
