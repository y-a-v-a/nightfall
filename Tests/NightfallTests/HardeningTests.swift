import XCTest
import Metal
import simd
@testable import Nightfall

/// A history pair whose producer was switched off this frame is not valid
/// history next frame.
final class HistoryValidityTests: XCTestCase {
    func testSwitchedOffProducersDoNotLeaveValidHistory() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        let keys: [TextureKey] = ["refl.accum", "gi.accum", .fogFarScatter]
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        for key in keys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) after normal frames") }
        renderer.pass(ReflectionPass.self)?.isEnabled = false
        renderer.settings.gi.enabled = false
        renderer.settings.volumetrics.enabled = false
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        for key in keys { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) while its producer is off") }
        renderer.pass(ReflectionPass.self)?.isEnabled = true
        renderer.settings.gi.enabled = true
        renderer.settings.volumetrics.enabled = true
        try renderer.render(scene: scene, camera: camera, to: target)
        for key in keys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) once written again") }
        renderer.waitUntilIdle()
    }
}

/// The sanitisers that keep NaN and Inf out of temporal histories must work
/// with the compile options every shader uses (fast math).
final class SanitizerTests: XCTestCase {
    func testSanitizersRemoveNaNAndInfUnderTheRealCompileOptions() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let real = try ShaderLibrary(device: device)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-sanitize-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: real.directory, to: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let probe = """
        #include "ColorScience.h"
        #include "RTSampling.h"
        kernel void probe(device const float* input [[buffer(0)]], device float* output [[buffer(1)]],
                          uint i [[thread_position_in_grid]]) {
            float x = input[i];
            // Arithmetic first: fast math may assume its result is finite.
            output[i * 3 + 0] = nf_sanitize(float3(x) * input[7] + input[8]).x;
            output[i * 3 + 1] = rt_sanitize(float3(x)).x;
            output[i * 3 + 2] = rt_sanitize4(float4(x)).x;
        }
        """
        try probe.write(to: dir.appendingPathComponent("SanitizeProbe.metal"), atomically: true, encoding: .utf8)
        let library = try ShaderLibrary(device: device, directory: dir)
        let pipeline = try library.computePipeline(file: "SanitizeProbe.metal", function: "probe")
        let inputs: [Float] = [.nan, -.nan, .infinity, -.infinity, 1e6, 2, -3]
        let input = try XCTUnwrap(device.makeBuffer(bytes: inputs + [1, 0], length: (inputs.count + 2) * 4))
        let output = try XCTUnwrap(device.makeBuffer(length: inputs.count * 12))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setBuffer(input, offset: 0, index: 0)
        enc.setBuffer(output, offset: 0, index: 1)
        enc.dispatch(pipeline, width: inputs.count)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let out = output.contents().bindMemory(to: Float.self, capacity: inputs.count * 3)
        for (i, x) in inputs.enumerated() {
            for k in 0..<3 {
                let y = out[i * 3 + k]
                XCTAssertTrue(y.isFinite && y >= 0, "sanitiser \(k) turned \(x) into \(y)")
            }
            XCTAssertLessThanOrEqual(out[i * 3], 65504, "nf_sanitize clamps to half max")
        }
    }
}

/// Bad references must be caught by validation (a thrown error), not reach
/// an array subscript or the GPU.
final class SceneValidationTests: XCTestCase {
    func makeScene() -> (Scene, MaterialID, MeshID) {
        let scene = Scene()
        let m = scene.add(Material(name: "m"))
        let mesh = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: m))
        return (scene, m, mesh)
    }

    func assertInvalid(_ scene: Scene, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try scene.validate(), what, file: file, line: line) { error in
            guard case NightfallError.invalidScene = error else { return XCTFail("\(what): wrong error \(error)", file: file, line: line) }
        }
    }

    func testNegativeAndMissingReferencesAreRejected() throws {
        do { let (s, _, _) = makeScene(); s.addInstance(of: MeshID(-1)); assertInvalid(s, "negative mesh id") }
        do { let (s, _, mesh) = makeScene(); s.addInstance(of: mesh, materials: [MaterialID(-2)]); assertInvalid(s, "negative material override") }
        do {
            let (s, m, _) = makeScene()
            var mesh = MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "bad", material: m)
            mesh.submeshes[0].indexStart = -3
            s.addInstance(of: s.add(mesh))
            assertInvalid(s, "negative submesh offset")
        }
        do {
            let (s, m, _) = makeScene()
            var mesh = MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "bad", material: m)
            mesh.submeshes[0].indexCount = Int.max
            s.addInstance(of: s.add(mesh))
            assertInvalid(s, "submesh range that overflows")
        }
        do {
            let (s, m, _) = makeScene()
            var mesh = MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "lodded", material: m)
            var lod = MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "lod", material: MaterialID(7))
            mesh.lods = [MeshLOD(mesh: lod, screenFraction: 0.1)]
            assertInvalid({ s.addInstance(of: s.add(mesh)); return s }(), "LOD with a missing material")
            lod = MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "lod", material: m)
            lod.indices[0] = 9999
            mesh.lods = [MeshLOD(mesh: lod, screenFraction: 0.1)]
            let s2 = makeScene().0
            s2.addInstance(of: s2.add(mesh))
            assertInvalid(s2, "LOD with an index past its vertices")
        }
        do {
            let (s, _, _) = makeScene()
            s.add(AreaLight(shape: .rect(width: 1, height: 1), transform: matrix_identity_float4x4, luminance: 10, texture: TextureID(3)))
            assertInvalid(s, "area light texture")
        }
        do { let (s, _, _) = makeScene(); s.environment.cityEmissionMap = TextureID(-1); assertInvalid(s, "city emission map") }
        do {
            let (s, _, _) = makeScene()
            s.add(WaterSurface(geometry: .mesh(MeshID(5), transform: matrix_identity_float4x4)))
            assertInvalid(s, "water mesh")
        }
        let (good, _, mesh) = makeScene()
        good.addInstance(of: mesh)
        XCTAssertNoThrow(try good.validate())
    }

    /// The renderer reports an invalid scene as an error from `render`.
    func testRendererThrowsForAnInvalidScene() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .low)
        let (scene, _, _) = makeScene()
        scene.addInstance(of: MeshID(-1))
        let target = try ImageExport.makeTarget(context: context, width: 16, height: 16)
        XCTAssertThrowsError(try renderer.render(scene: scene, camera: Camera(), to: target))
    }

    /// Pointing an instance at another mesh after upload without
    /// `markStructureChanged()` is an error from `render`, not a trap.
    func testChangingAnInstanceMeshWithoutReuploadThrows() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .low)
        let (scene, _, mesh) = makeScene()
        scene.addInstance(of: mesh, flags: [.visible, .castsShadow, .rayTraced])
        let target = try ImageExport.makeTarget(context: context, width: 16, height: 16)
        try renderer.render(scene: scene, camera: Camera(), to: target)
        scene.instances[0].mesh = MeshID(42)
        XCTAssertThrowsError(try renderer.render(scene: scene, camera: Camera(), to: target))
        scene.instances[0].mesh = mesh
        try renderer.render(scene: scene, camera: Camera(), to: target)
        renderer.waitUntilIdle()
    }
}

/// Caches of scene content (irradiance cache, city light pyramid, distant
/// light panorama) are keyed on the upload, not on `Scene.revision`, which
/// two different scenes can share.
final class SceneIdentityTests: XCTestCase {
    func testTwoScenesWithTheSameRevisionGetDifferentUploads() throws {
        let context = try RenderContext()
        let a = RenderSmokeTests().makeScene()
        let b = RenderSmokeTests().makeScene()
        XCTAssertEqual(a.revision, b.revision, "the premise: revisions are per scene")
        let renderer = try Renderer(context: context, settings: .low)
        let first = try renderer.prepare(scene: a).uploadID
        let second = try renderer.prepare(scene: b).uploadID
        let again = try renderer.prepare(scene: a).uploadID
        XCTAssertNotEqual(first, second)
        XCTAssertNotEqual(second, again)
        XCTAssertNotEqual(first, again, "uploading the same scene again is a new upload")
    }
}

/// Ray queries see an instance as opaque or as glass the way its shading
/// does, also when its material overrides differ from the mesh's materials.
final class InstanceOpacityTests: XCTestCase {
    func testMaterialOverridesSetTheInstanceOpacity() throws {
        let context = try RenderContext()
        let scene = Scene()
        let solid = scene.add(Material(name: "solid"))
        var glassMaterial = Material(name: "glass")
        glassMaterial.alphaMode = .blend
        glassMaterial.shadingModel = .glass
        let glass = scene.add(glassMaterial)
        let solidBox = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "solidBox", material: solid))
        let glassBox = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "glassBox", material: glass))
        scene.addInstance(of: solidBox)
        scene.addInstance(of: solidBox, materials: [glass])
        scene.addInstance(of: glassBox)
        scene.addInstance(of: glassBox, materials: [solid])
        let gpu = try SceneGPU(context: context, scene: scene)
        XCTAssertEqual(gpu.instanceOpacityOptions, [[], .nonOpaque, [], .opaque])
    }
}

/// A moving glass pane under a light with a cached shadow takes its coloured
/// shadow with it.
final class MovingGlassShadowTests: XCTestCase {
    /// Red over green of the floor where the pane's shadow falls when the pane
    /// is at x = 1 (around x = 2.5, seen from low in front, with the pane out
    /// of the middle of the view), after the pane spent 12 frames at each of
    /// `positions` in turn.
    private func floorRedness(positions: [Float]) throws -> Double {
        let context = try RenderContext()
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(repeating: 0.6), roughness: 0.8))
        var glassMaterial = Material(name: "redGlass")
        glassMaterial.alphaMode = .blend
        glassMaterial.shadingModel = .glass
        glassMaterial.opacity = 0.1
        glassMaterial.transmission = 1
        glassMaterial.transmissionTint = SIMD3(1, 0.05, 0.05)
        let glass = scene.add(glassMaterial)
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "floor", material: grey)))
        let pane = scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1.5, 0.02, 1.5)).mesh(name: "pane", material: glass)),
                                     transform: simd_float4x4(translation: SIMD3(positions[0], 1.5, 0)), flags: .dynamic)
        scene.add(AreaLight(shape: .disk(radius: 0.1),
                            transform: AreaLight.transform(at: SIMD3(0, 3, 0), facing: SIMD3(0, -1, 0)),
                            luminance: 200_000, range: 10, shadowMode: .cached))
        var settings = RenderSettings.high
        settings.upscaling.mode = .native
        settings.gi.enabled = false
        settings.reflections.enabled = false
        settings.volumetrics.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let camera = Camera.lookingAt(eye: SIMD3(2.5, 1, 3), target: SIMD3(2.5, 0, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 64)
        for x in positions {
            scene.instances[pane.index].transform = simd_float4x4(translation: SIMD3(x, 1.5, 0))
            for _ in 0..<12 { try renderer.render(scene: scene, camera: camera, to: target) }
        }
        renderer.waitUntilIdle()
        let image = try ImageExport.read(target, context: context)
        var r = 0.0, g = 0.0
        for y in 28..<36 { for x in 28..<36 { let p = image.pixel(x: x, y: y); r += Double(p.x); g += Double(p.y) } }
        return r / max(g, 1)
    }

    func testTheTintedShadowFollowsThePane() throws {
        let under = try floorRedness(positions: [1])
        let movedAway = try floorRedness(positions: [1, -4])
        let neverThere = try floorRedness(positions: [-4])
        XCTAssertGreaterThan(under, neverThere * 1.5, "the premise: the pane tints the floor (\(under) vs \(neverThere))")
        XCTAssertEqual(movedAway, neverThere, accuracy: 0.1 * neverThere, "the old tinted shadow stayed behind")
    }
}

/// A mirror shows ray-traced geometry up to `mirrorRayLength`, not a fixed
/// 80 m that suits only the demo city.
final class ReflectionRangeTests: XCTestCase {
    private func floorBrightness(mirrorRayLength: Float) throws -> Double {
        let context = try RenderContext()
        try XCTSkipUnless(context.capabilities.supportsRayTracing)
        let scene = Scene()
        var mirror = Material(name: "mirror", baseColor: SIMD3(repeating: 0.9), metallic: 1, roughness: 0.02)
        mirror.doubleSided = true
        let floor = scene.add(MeshBuilder.plane(size: SIMD2(60, 60)).mesh(name: "floor", material: scene.add(mirror)))
        scene.addInstance(of: floor)
        // A bright wall 150 m away: beyond 80 m, inside 300 m.
        let wallMaterial = scene.add(Material.emissive(name: "wall", color: SIMD3(1, 1, 1), nits: 500))
        let wall = scene.add(MeshBuilder.box(size: SIMD3(600, 300, 1), center: SIMD3(0, 150, -150)).mesh(name: "wall", material: wallMaterial))
        scene.addInstance(of: wall)
        var settings = RenderSettings.high
        settings.upscaling.mode = .native
        settings.reflections.screenSpace = false
        settings.reflections.mirrorRayLength = mirrorRayLength
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let camera = Camera.lookingAt(eye: SIMD3(0, 2, 0), target: SIMD3(0, 0, -10))
        let target = try ImageExport.makeTarget(context: context, width: 128, height: 72)
        for _ in 0..<8 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try ImageExport.read(target, context: context)
        // Bottom quarter: the floor close to the camera.
        var sum = 0.0, n = 0.0
        for y in (image.height * 3 / 4)..<image.height {
            for x in 0..<image.width {
                let p = image.pixel(x: x, y: y)
                sum += Double(p.x) + Double(p.y) + Double(p.z); n += 3
            }
        }
        return sum / n
    }

    func testLongerMirrorRaysShowFarGeometry() throws {
        let short = try floorBrightness(mirrorRayLength: 80)
        let long = try floorBrightness(mirrorRayLength: 300)
        XCTAssertGreaterThan(long, short + 20, "80 m: \(short), 300 m: \(long)")
    }
}
