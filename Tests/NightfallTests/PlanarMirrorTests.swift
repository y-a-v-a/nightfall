import XCTest
import Metal
import simd
@testable import Nightfall

/// Mirrored city lights in flat glass: the reflection maths, finding and choosing the
/// mirror planes, the shared GPU layouts, and the mirror mask in a real render.
final class PlanarMirrorTests: XCTestCase {
    private let planeX2 = SIMD4<Float>(1, 0, 0, -2)          // the plane x = 2, normal +X

    private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ eps: Float = 1e-4, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThan(simd_length(a - b), eps, "\(a) vs \(b)", file: file, line: line)
    }

    // MARK: - Reflection maths

    func testReflectMirrorsAPointAndIsItsOwnInverse() {
        near(PlanarMirrors.reflect(SIMD3(5, 1, -3), across: planeX2), SIMD3(-1, 1, -3))
        let tilted = simd_normalize(SIMD4<Float>(0.3, 0.1, -0.9, 0))
        let plane = SIMD4<Float>(tilted.x, tilted.y, tilted.z, 4)
        for p in [SIMD3<Float>(1, 2, 3), SIMD3(-40, 7, 900), SIMD3(0, 0, 0)] {
            near(PlanarMirrors.reflect(PlanarMirrors.reflect(p, across: plane), across: plane), p, 1e-3)
            // The plane is the perpendicular bisector of p and its image.
            let image = PlanarMirrors.reflect(p, across: plane)
            let mid = (p + image) / 2
            XCTAssertEqual(simd_dot(SIMD3(plane.x, plane.y, plane.z), mid) + plane.w, 0, accuracy: 1e-3)
        }
    }

    func testReflectionMatrixMatchesReflectAndFlipsWinding() {
        let n = simd_normalize(SIMD3<Float>(0.6, 0.2, 0.77))
        let plane = SIMD4<Float>(n, -3.5)
        let m = PlanarMirrors.reflectionMatrix(plane)
        XCTAssertEqual(simd_determinant(m), -1, accuracy: 1e-4)
        let mm = m * m
        for c in 0..<4 { for r in 0..<4 { XCTAssertEqual(mm[c][r], c == r ? 1 : 0, accuracy: 1e-5) } }
        for p in [SIMD3<Float>(1, 2, 3), SIMD3(-50, 4, 20)] {
            let q = m * SIMD4(p, 1)
            near(SIMD3(q.x, q.y, q.z), PlanarMirrors.reflect(p, across: plane), 1e-3)
        }
    }

    /// A culling plane carried across the mirror keeps exactly the points whose image it kept.
    func testReflectPlaneKeepsThePointsWhoseImagesItKeeps() {
        let mirror = SIMD4<Float>(simd_normalize(SIMD3(0.2, 0, 1)), -1)
        let cull = SIMD4<Float>(simd_normalize(SIMD3(-1, 0.3, 0.5)), 7)
        let carried = PlanarMirrors.reflectPlane(cull, across: mirror)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let x = SIMD3<Float>(Float.random(in: -100...100, using: &rng), Float.random(in: -100...100, using: &rng),
                                 Float.random(in: -100...100, using: &rng))
            let image = PlanarMirrors.reflect(x, across: mirror)
            let a = simd_dot(SIMD3(cull.x, cull.y, cull.z), image) + cull.w
            let b = simd_dot(SIMD3(carried.x, carried.y, carried.z), x) + carried.w
            XCTAssertEqual(a, b, accuracy: 1e-2)   // same signed distance: reflection keeps lengths
        }
    }

    /// The image of a light, seen from the camera, lies along the ray that bounces off the mirror
    /// towards the light: the law of reflection.
    func testMirrorImageObeysTheLawOfReflection() {
        let camera = SIMD3<Float>(0, 1.6, 5)
        let light = SIMD3<Float>(800, -40, 3000)
        let mirror = SIMD4<Float>(0, 0, 1, 0)   // the plane z = 0, camera on its +Z side
        let image = PlanarMirrors.reflect(light, across: mirror)
        let dir = simd_normalize(image - camera)
        // Where the ray towards the image crosses the glass.
        let t = -(camera.z) / dir.z
        let hit = camera + dir * t
        XCTAssertEqual(hit.z, 0, accuracy: 1e-3)
        let bounced = simd_reflect(dir, SIMD3(0, 0, 1))
        near(bounced, simd_normalize(light - hit), 1e-4)
        // And the path length is the same: eye -> pane -> light = eye -> image.
        XCTAssertEqual(simd_length(hit - camera) + simd_length(light - hit), simd_length(image - camera), accuracy: 0.05)
    }

    func testFrustumPlanesOfTheWholeScreenMatchTheFrustum() {
        let proj = Projection.reverseZInfinite(fovY: 1, aspect: 16 / 9, near: 0.1)
        let view = Projection.lookAt(eye: SIMD3(1, 2, 3), target: SIMD3(0, 0, -10))
        let vp = proj * view
        let full = PlanarMirrors.frustumPlanes(viewProjection: vp, ndcRect: SIMD4(-1, -1, 1, 1))
        let reference = Frustum(viewProjection: vp).planes
        for i in 0..<5 {
            for k in 0..<4 { XCTAssertEqual(full[i][k], reference[i][k], accuracy: 1e-4, "plane \(i)") }
        }
        // A sub-rectangle keeps the point at its centre and rejects the screen corners.
        let sub = PlanarMirrors.frustumPlanes(viewProjection: vp, ndcRect: SIMD4(0.2, -0.2, 0.6, 0.4))
        let inv = vp.inverse
        func world(_ ndc: SIMD2<Float>) -> SIMD3<Float> {
            let p = inv * SIMD4(ndc.x, ndc.y, 0.5, 1)
            return SIMD3(p.x, p.y, p.z) / p.w
        }
        let inside = Frustum(planes: sub)
        XCTAssertTrue(inside.contains(point: world(SIMD2(0.4, 0.1))))
        XCTAssertFalse(inside.contains(point: world(SIMD2(-0.9, -0.9))))
        XCTAssertFalse(inside.contains(point: world(SIMD2(0.7, 0.1))))
    }

    // MARK: - Finding and choosing planes

    private func glassScene() -> (Scene, glass: MaterialID) {
        let scene = Scene()
        let glass = scene.add(Material.glass(name: "glass", roughness: 0.01))
        return (scene, glass)
    }

    /// A vertical pane of `w` × `h` m facing ±X at x, centred on (y, z).
    private func addPane(_ scene: Scene, _ material: MaterialID, x: Float, z: Float, w: Float = 2, h: Float = 2.4) {
        let mesh = MeshBuilder.box(size: SIMD3(0.0001, h, w)).mesh(name: "pane", material: material)
        // A box this thin is two big faces (the pane) plus four slivers far below the minimum area.
        scene.addInstance(of: scene.add(mesh), transform: simd_float4x4(translation: SIMD3(x, h / 2, z)),
                          flags: [.isStatic, .visible])
    }

    func testFindGroupsCoplanarPanesAndSkipsSmallOrRoughGlass() {
        let (first0, glass) = glassScene()
        var scene = first0
        addPane(scene, glass, x: 2, z: 0)
        addPane(scene, glass, x: 2, z: 3)          // same wall, next pane
        addPane(scene, glass, x: 4, z: 0)          // a parallel wall 2 m further: another plane
        addPane(scene, glass, x: -6, z: 0, w: 0.3, h: 0.3)   // too small
        addPane(scene, scene.add(Material.glass(name: "frosted", roughness: 0.3)), x: -8, z: 0)   // too rough
        let opaque = scene.add(Material(name: "wall", baseColor: SIMD3(0.5, 0.5, 0.5)))
        addPane(scene, opaque, x: -10, z: 0)                 // not glass
        let mirrors = PlanarMirrors.find(in: scene)
        XCTAssertEqual(mirrors.count, 2)
        let first = mirrors[0]
        XCTAssertEqual(first.area, 2 * (2 * 2 * 2.4), accuracy: 0.05)   // two panes, both faces
        XCTAssertEqual(abs(first.normal.x), 1, accuracy: 1e-4)
        XCTAssertEqual(first.distance(to: SIMD3(2, 5, 7)), 0, accuracy: 0.01)
        XCTAssertEqual(first.bounds.min.z, -1, accuracy: 0.01)
        XCTAssertEqual(first.bounds.max.z, 4, accuracy: 0.01)
        XCTAssertEqual(mirrors[1].distance(to: SIMD3(4, 0, 0)), 0, accuracy: 0.01)
        // Cached per revision; an explicit list wins.
        XCTAssertEqual(scene.resolvedPlanarMirrors, mirrors)
        scene.planarMirrors = []
        XCTAssertTrue(scene.resolvedPlanarMirrors.isEmpty)
        scene = Scene()
        XCTAssertTrue(scene.resolvedPlanarMirrors.isEmpty)
    }

    func testSelectChoosesVisiblePlanesByScreenAreaAndFacesThemToTheCamera() {
        let camera = SIMD3<Float>(0, 1.5, 0)
        let proj = Projection.reverseZInfinite(fovY: 1, aspect: 16 / 9, near: 0.1)
        let vp = proj * Projection.lookAt(eye: camera, target: SIMD3(0, 1.5, -10))
        func wall(z: Float, width: Float) -> PlanarMirror {
            PlanarMirror(plane: SIMD4(0, 0, 1, -z), bounds: AABB(min: SIMD3(-width / 2, 0, z), max: SIMD3(width / 2, 3, z)),
                         area: width * 3)
        }
        let mirrors = [wall(z: -20, width: 4),     // far and small
                       wall(z: -3, width: 6),      // near and big
                       wall(z: 10, width: 50),     // behind the camera
                       wall(z: -8, width: 6)]
        let chosen = PlanarMirrors.select(mirrors, camera: camera, viewProjection: vp, maxCount: 2)
        XCTAssertEqual(chosen.map(\.id), [2, 4])               // ids are list index + 1
        XCTAssertGreaterThan(chosen[0].screenFraction, chosen[1].screenFraction)
        for c in chosen {
            // Flipped so the camera is on the positive side.
            XCTAssertGreaterThan(simd_dot(SIMD3(c.plane.x, c.plane.y, c.plane.z), camera) + c.plane.w, 0)
        }
        XCTAssertEqual(PlanarMirrors.select(mirrors, camera: camera, viewProjection: vp, maxCount: 9).count, 3)
        XCTAssertTrue(PlanarMirrors.select(mirrors, camera: camera, viewProjection: vp, maxCount: 0).isEmpty)
        // A camera standing in the plane cannot see it as a mirror.
        let edgeOn = PlanarMirrors.select([wall(z: 0, width: 6)], camera: SIMD3(0, 1.5, 0.001), viewProjection: vp)
        XCTAssertTrue(edgeOn.isEmpty)
    }

    func testPlaneIDMatchesOnlyPointsOnThePlaneWithItsNormal() {
        let s = PlanarMirrors.Selection(id: 7, plane: SIMD4(0, 0, 1, 3), bounds: AABB(min: SIMD3(-1, 0, -3), max: SIMD3(1, 2, -3)),
                                        ndcRect: SIMD4(-1, -1, 1, 1), screenFraction: 1)
        XCTAssertEqual(PlanarMirrors.planeID([s], point: SIMD3(0.5, 1, -3.005), normal: SIMD3(0, 0, -1), tolerance: 0.02), 7)
        XCTAssertEqual(PlanarMirrors.planeID([s], point: SIMD3(0.5, 1, -3.2), normal: SIMD3(0, 0, 1), tolerance: 0.02), 0)
        XCTAssertEqual(PlanarMirrors.planeID([s], point: SIMD3(0.5, 1, -3), normal: SIMD3(1, 0, 0), tolerance: 0.02), 0)
        XCTAssertEqual(PlanarMirrors.planeID([s], point: SIMD3(5, 1, -3), normal: SIMD3(0, 0, 1), tolerance: 0.02), 0)
    }

    func testMirrorParametersCarryTheMirroredCameraAndCullingPlanes() {
        let camera = SIMD3<Float>(0, 1.5, 0)
        let vp = Projection.reverseZInfinite(fovY: 1, aspect: 16 / 9, near: 0.1)
            * Projection.lookAt(eye: camera, target: SIMD3(0, 1.5, -10))
        let wall = PlanarMirror(plane: SIMD4(0, 0, 1, 5), bounds: AABB(min: SIMD3(-3, 0, -5), max: SIMD3(3, 3, -5)), area: 18)
        let chosen = PlanarMirrors.select([wall], camera: camera, viewProjection: vp)
        var params = DistantLightsPass.makeMirrors(chosen, camera: camera, viewProjection: vp)
        XCTAssertEqual(params.count.x, 1)
        let m = withUnsafeBytes(of: &params.mirrors) { $0.load(as: DLMirror.self) }
        near(SIMD3(m.camera.x, m.camera.y, m.camera.z), SIMD3(0, 1.5, -10))
        XCTAssertEqual(m.camera.w, 1)
        // A light behind the camera (which the wall reflects into view) passes every culling plane;
        // a light in front of the wall (on its far side) does not.
        let planes = [m.frustum0, m.frustum1, m.frustum2, m.frustum3, m.frustum4, m.frustum5]
        func passes(_ p: SIMD3<Float>) -> Bool { planes.allSatisfy { simd_dot(SIMD3($0.x, $0.y, $0.z), p) + $0.w >= 0 } }
        XCTAssertTrue(passes(SIMD3(0, 1, 2000)))
        XCTAssertFalse(passes(SIMD3(0, 1, -2000)))
        XCTAssertFalse(passes(SIMD3(5000, 1, 2000)))   // its image is off the wall's part of the screen
    }

    /// The mirror mask stores each plane's slot in this frame's list (1...4),
    /// not its scene-wide id: rg16Float holds small integers exactly, but not
    /// ids above 2048 (2049 reads back as 2048). Distant lights compare the
    /// same slot, and the mask history is remapped when the list changes.
    func testMirrorIdsAreSlotsAndHistoryIsRemapped() {
        XCTAssertEqual(Float(Float16(2049)), 2048, "why scene ids cannot go in the mask")
        let camera = SIMD3<Float>(0, 1.5, 0)
        let vp = Projection.reverseZInfinite(fovY: 1, aspect: 16 / 9, near: 0.1)
            * Projection.lookAt(eye: camera, target: SIMD3(0, 1.5, -10))
        let s = PlanarMirrors.Selection(id: 3001, plane: SIMD4(0, 0, 1, 5), bounds: AABB(min: SIMD3(-3, 0, -5), max: SIMD3(3, 3, -5)),
                                        ndcRect: SIMD4(-0.5, -0.5, 0.5, 0.5), screenFraction: 0.25)
        var params = DistantLightsPass.makeMirrors([s], camera: camera, viewProjection: vp)
        let m = withUnsafeBytes(of: &params.mirrors) { $0.load(as: DLMirror.self) }
        XCTAssertEqual(m.camera.w, 1, "slot, not the scene id 3001")
        // Last frame: planes 5, 9, 3001 in slots 1-3. This frame: 3001, 5.
        let remap = ForwardReflectionsPass.slotRemap(previous: [5, 9, 3001], current: [3001, 5])
        XCTAssertEqual(remap, SIMD4<UInt32>(2, 0, 1, 0))
        XCTAssertEqual(ForwardReflectionsPass.slotRemap(previous: [], current: [7]), SIMD4<UInt32>(repeating: 0))
    }

    // MARK: - GPU layouts

    func testLayoutsMatchTheShaders() throws {
        XCTAssertEqual(MemoryLayout<PlanarMirrorGPU>.stride, 48)
        XCTAssertEqual(MemoryLayout<PlanarMirrorsGPU>.stride, 16 + 48 * PlanarMirrors.maxPlanes)
        XCTAssertEqual(MemoryLayout<DLMirror>.stride, 128)
        XCTAssertEqual(MemoryLayout<DLMirrors>.stride, 16 + 128 * PlanarMirrors.maxPlanes)
        XCTAssertEqual(MemoryLayout<MirrorMaskParams>.stride, 32)

        // NFMirrorPlanes is in a header: ask the Metal compiler.
        let context = try RenderContext()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-mirrorlayout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for h in context.shaders.headerFiles {
            try FileManager.default.copyItem(at: context.shaders.directory.appendingPathComponent(h), to: dir.appendingPathComponent(h))
        }
        let probes: [(String, Int)] = [
            ("sizeof(NFMirrorPlanes)", MemoryLayout<PlanarMirrorsGPU>.stride),
            ("sizeof(NFMirrorPlane)", MemoryLayout<PlanarMirrorGPU>.stride),
            ("__builtin_offsetof(NFMirrorPlanes, planes)", MemoryLayout<PlanarMirrorsGPU>.offset(of: \.planes)!),
            ("NF_MAX_MIRROR_PLANES", PlanarMirrors.maxPlanes),
        ]
        var src = "#include <metal_stdlib>\n#include \"ShaderTypes.h\"\n#include \"PlanarMirrors.h\"\nusing namespace metal;\n"
        src += "kernel void probe(device uint* out [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n  if (tid != 0) return;\n"
        for (i, p) in probes.enumerated() { src += "  out[\(i)] = uint(\(p.0));\n" }
        src += "}\n"
        try src.write(to: dir.appendingPathComponent("probe.metal"), atomically: true, encoding: .utf8)
        let lib = try ShaderLibrary(device: context.device, directory: dir)
        let pipeline = try lib.computePipeline(file: "probe.metal", function: "probe")
        let out = try context.makeBuffer(length: probes.count * 4, label: "probe")
        let cb = try context.makeCommandBuffer(label: "probe")
        let enc = cb.makeComputeCommandEncoder()!
        enc.setBuffer(out, offset: 0, index: 0)
        enc.dispatch(pipeline, width: 1)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = out.contents().bindMemory(to: UInt32.self, capacity: probes.count)
        for (i, p) in probes.enumerated() { XCTAssertEqual(Int(values[i]), p.1, p.0) }
    }

    // MARK: - In a render

    /// A pane in front of the camera, city lights behind the camera: the mirror mask is registered,
    /// holds the plane's id over the pane and nothing elsewhere, and the mirrored lights are drawn.
    func testMirrorMaskCoversThePaneInARender() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 1
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let (scene, glass) = glassScene()
        let floor = scene.add(Material(name: "floor", baseColor: SIMD3(0.3, 0.3, 0.3), roughness: 0.8))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "floor", material: floor)))
        // The pane: the plane z = -4, 3 m wide, in the middle of the view.
        let pane = MeshBuilder.box(size: SIMD3(3, 2, 0.0001)).mesh(name: "pane", material: glass)
        scene.addInstance(of: scene.add(pane), transform: simd_float4x4(translation: SIMD3(0, 1.5, -4)), flags: [.isStatic, .visible])
        // A field of lights 2-4 km behind the camera, below the horizon.
        var lights: [DistantLight] = []
        for i in 0..<400 {
            let x = Float(i % 20 - 10) * 60, z = 2000 + Float(i / 20) * 100
            lights.append(DistantLight(position: SIMD3(x, -80, z), color: SIMD3(1, 0.8, 0.6), intensity: 5000))
        }
        scene.distantLights = lights
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 0), target: SIMD3(0, 1.5, -10))
        let target = try ImageExport.makeTarget(context: context, width: 192, height: 108)
        for _ in 0..<6 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()

        XCTAssertEqual(scene.resolvedPlanarMirrors.count, 1)
        let mask = renderer.resources.texture(.mirrorMask)
        XCTAssertEqual(mask.pixelFormat, .rg16Float)
        XCTAssertEqual(mask.width, renderer.resources.renderCapacity.x)
        let values = try readRG16(mask, context: context)
        func at(_ x: Int, _ y: Int) -> SIMD2<Float> { values[y * mask.width + x] }
        let centre = at(mask.width / 2, mask.height / 2)
        XCTAssertEqual(centre.y, 1, accuracy: 0.01, "plane slot over the pane")
        XCTAssertGreaterThan(centre.x, 0.02, "the pane's reflectance")
        XCTAssertLessThan(centre.x, 0.3)
        XCTAssertEqual(at(2, 2).y, 0, "no mirror in the corner")
        XCTAssertEqual(at(2, 2).x, 0)
    }

    private func readRG16(_ texture: MTLTexture, context: RenderContext) throws -> [SIMD2<Float>] {
        let w = texture.width, h = texture.height
        let buffer = try context.makeBuffer(length: w * h * 4, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = cb.makeBlitCommandEncoder()!
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: w * 4, destinationBytesPerImage: w * h * 4)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = buffer.contents().bindMemory(to: Float16.self, capacity: w * h * 2)
        return (0..<(w * h)).map { SIMD2(Float(p[$0 * 2]), Float(p[$0 * 2 + 1])) }
    }
}
