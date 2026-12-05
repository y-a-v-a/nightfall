import XCTest
import Metal
import simd
@testable import Nightfall

/// Regression tests for the ray-tracing review fixes (history validity,
/// mirrored instances, upsample alignment, the Hi-Z trace's edge cells,
/// shadow masks, glass layers, texture uploads, the R2 sequence).
final class RayTracingReviewFixTests: XCTestCase {
    // MARK: - Helpers

    /// Compiles `source` (a .metal file that may include the renderer's
    /// headers) with the real compile options and returns its library.
    private func probeLibrary(_ device: MTLDevice, _ source: String) throws -> ShaderLibrary {
        let real = try ShaderLibrary(device: device)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-rtfix-\(UUID().uuidString)")
        try FileManager.default.copyItem(at: real.directory, to: dir)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try source.write(to: dir.appendingPathComponent("Probe.metal"), atomically: true, encoding: .utf8)
        return try ShaderLibrary(device: device, directory: dir)
    }

    private func run(_ device: MTLDevice, _ body: (MTLComputeCommandEncoder) throws -> Void) throws {
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let cb = try XCTUnwrap(queue.makeCommandBuffer())
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        try body(enc)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
    }

    /// Runs `body` (a kernel body with `o`, `d`, `tMax`, `scene`, writing
    /// `out[i]`) once per ray against `scene`'s acceleration structure.
    private func traceProbe(_ scene: Scene, rays: [(SIMD3<Float>, SIMD3<Float>, Float)], include: String = "HitLighting.h",
                            body: String, prepare: ((RenderContext, SceneGPU) throws -> Void)? = nil) throws -> [SIMD4<Float>] {
        let context = try RenderContext()
        try XCTSkipUnless(context.capabilities.supportsRayTracing, "needs ray tracing")
        let library = try probeLibrary(context.device, """
        #include "\(include)"
        kernel void probe(device const float4* origins [[buffer(0)]], device const float4* dirs [[buffer(2)]],
                          device float4* out [[buffer(3)]], constant uint& count [[buffer(4)]],
                          constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                          uint i [[thread_position_in_grid]]) {
            if (i >= count) return;
            float3 o = origins[i].xyz;
            float tMax = origins[i].w;
            float3 d = dirs[i].xyz;
            \(body)
        }
        """)
        let pipeline = try library.computePipeline(file: "Probe.metal", function: "probe")
        let gpu = try SceneGPU(context: context, scene: scene)
        try prepare?(context, gpu)
        let origins = try context.makeBuffer(array: rays.map { SIMD4($0.0, $0.2) }, label: "probe.origins")
        let dirs = try context.makeBuffer(array: rays.map { SIMD4(simd_normalize($0.1), 0) }, label: "probe.dirs")
        let results = try context.makeBuffer(length: rays.count * 16, label: "probe.results")
        let cb = try context.makeCommandBuffer(label: "probe")
        try gpu.update(scene: scene, slot: 0, time: 0, commandBuffer: cb)
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setBuffer(origins, offset: 0, index: 0)
        enc.setBuffer(dirs, offset: 0, index: 2)
        enc.setBuffer(results, offset: 0, index: 3)
        var count = UInt32(rays.count)
        enc.setBytes(&count, length: 4, index: 4)
        enc.setBuffer(gpu.resourcesSlice.buffer, offset: gpu.resourcesSlice.offset, index: Int(NFBufferIndex.scene))
        gpu.useAccelerationStructure(enc)
        enc.dispatch(pipeline, width: rays.count)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
        let values = results.contents().bindMemory(to: SIMD4<Float>.self, capacity: rays.count)
        return (0..<rays.count).map { values[$0] }
    }

    // MARK: - R2 sequence in fixed point

    /// The frame's R2 offset keeps its precision after 2^24 frames (float32
    /// `float(f) * a` had no fractional bits left there).
    func testR2OffsetIsExactForLargeFrameIndices() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let library = try probeLibrary(device, """
        #include "RTSampling.h"
        kernel void probe(device const uint* frames [[buffer(0)]], device float2* out [[buffer(1)]],
                          uint i [[thread_position_in_grid]]) {
            out[i] = rt_r2(frames[i]);
        }
        """)
        let pipeline = try library.computePipeline(file: "Probe.metal", function: "probe")
        let frames: [UInt32] = [0, 1, 2, 1000, 16_385, 70_001, 5_000_000, 123_456_789, 4_000_000_000]
        let input = try XCTUnwrap(device.makeBuffer(bytes: frames, length: frames.count * 4))
        let output = try XCTUnwrap(device.makeBuffer(length: frames.count * 8))
        try run(device) { enc in
            enc.setBuffer(input, offset: 0, index: 0)
            enc.setBuffer(output, offset: 0, index: 1)
            enc.dispatch(pipeline, width: frames.count)
        }
        let out = output.contents().bindMemory(to: SIMD2<Float>.self, capacity: frames.count)
        let a1 = 0.7548776662466927, a2 = 0.5698402909980532
        for (i, f) in frames.enumerated() {
            // Exact reference: f * a modulo 1, in the same 0.32 fixed point.
            let e1 = Double((UInt64(f) * 3_242_174_889) & 0xFFFF_FFFF) / 4_294_967_296
            let e2 = Double((UInt64(f) * 2_447_445_414) & 0xFFFF_FFFF) / 4_294_967_296
            XCTAssertEqual(Double(out[i].x), e1, accuracy: 1e-6, "frame \(f)")
            XCTAssertEqual(Double(out[i].y), e2, accuracy: 1e-6, "frame \(f)")
            // And the fixed point is the R2 sequence itself.
            if f < 100_000 {
                let r1 = (Double(f) * a1).truncatingRemainder(dividingBy: 1)
                let r2 = (Double(f) * a2).truncatingRemainder(dividingBy: 1)
                XCTAssertEqual(Double(out[i].x), r1, accuracy: 1e-4, "frame \(f)")
                XCTAssertEqual(Double(out[i].y), r2, accuracy: 1e-4, "frame \(f)")
            }
            XCTAssertTrue((0..<1).contains(out[i].x) && (0..<1).contains(out[i].y))
        }
    }

    // MARK: - Hi-Z trace at a size that is not a multiple of the coarsest cell

    /// At 1707 x 961 the last cell of each pyramid level also covers the odd
    /// rows and columns folded into it. A ray crossing that strip towards +x
    /// or +y over an empty depth buffer must reach the edge (a miss) within a
    /// few iterations instead of creeping 0.02 px per step until the budget
    /// runs out ("unknown").
    func testScreenTraceCrossesTheLastCellOfOddSizedLevels() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let library = try probeLibrary(device, """
        #include "ScreenTrace.h"
        kernel void probe(texture2d<float> hiz [[texture(0)]],
                          constant NFFrameUniforms& frame [[buffer(0)]],
                          device const float4* rays [[buffer(1)]],
                          device float4* out [[buffer(2)]],
                          uint i [[thread_position_in_grid]]) {
            RTScreenTraceParams p;
            p.maxDistance = 50.0f;
            p.maxIterations = 48u;
            p.thicknessBias = 0.03f;
            p.thicknessScale = 0.02f;
            p.minHitDistance = 0.0f;
            RTScreenTraceResult r = rt_screen_trace(hiz, frame, rays[2 * i].xyz, rays[2 * i + 1].xyz, p);
            out[i] = float4(float(r.status), r.distance, r.uv);
        }
        """)
        let pipeline = try library.computePipeline(file: "Probe.metal", function: "probe")
        let w = 1707, h = 961
        // An empty (sky-only) min pyramid over the whole valid region.
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r32Float, width: w, height: h, mipmapped: true)
        desc.usage = [.shaderRead]
        desc.storageMode = .shared
        let hiz = try XCTUnwrap(device.makeTexture(descriptor: desc))
        for level in 0..<hiz.mipmapLevelCount {
            let lw = max(1, w >> level), lh = max(1, h >> level)
            let values = [Float](repeating: 65_000, count: lw * lh)
            hiz.replace(region: MTLRegionMake2D(0, 0, lw, lh), mipmapLevel: level, withBytes: values, bytesPerRow: lw * 4)
        }
        var frame = NFFrameUniforms()
        let aspect = Float(w) / Float(h)
        frame.view = matrix_identity_float4x4
        // Reverse-Z infinite perspective, tan(fovY / 2) = 1.
        frame.proj = simd_float4x4(columns: (SIMD4(1 / aspect, 0, 0, 0), SIMD4(0, 1, 0, 0),
                                             SIMD4(0, 0, 0, -1), SIMD4(0, 0, 0.1, 0)))
        frame.renderSize = SIMD2(Float(w), Float(h))
        frame.invRenderSize = 1 / frame.renderSize
        frame.nearPlane = 0.1
        frame.tanHalfFovY = 1
        frame.aspect = aspect
        // A view-space point at 10 m depth seen at render pixel (px, py).
        func point(_ px: Float, _ py: Float) -> SIMD4<Float> {
            let ndc = SIMD2(px / Float(w) * 2 - 1, 1 - py / Float(h) * 2)
            return SIMD4(ndc.x * 10 * aspect, ndc.y * 10, -10, 0)
        }
        let rays: [SIMD4<Float>] = [
            point(1650, 480), SIMD4(1, 0, 0, 0),                          // +x across the right strip
            point(850, 930), SIMD4(0, -1, 0, 0),                          // +y across the bottom strip
            point(1660, 930), SIMD4(simd_normalize(SIMD3<Float>(1, -0.6, 0)), 0),
            point(600, 300), SIMD4(-1, 0, 0, 0),                          // -x (unaffected), for reference
        ]
        let count = rays.count / 2
        let input = try XCTUnwrap(device.makeBuffer(bytes: rays, length: rays.count * 16))
        let output = try XCTUnwrap(device.makeBuffer(length: count * 16))
        var f = frame
        try run(device) { enc in
            enc.setTexture(hiz, index: 0)
            enc.setBytes(&f, length: MemoryLayout<NFFrameUniforms>.stride, index: 0)
            enc.setBuffer(input, offset: 0, index: 1)
            enc.setBuffer(output, offset: 0, index: 2)
            enc.dispatch(pipeline, width: count)
        }
        let out = output.contents().bindMemory(to: SIMD4<Float>.self, capacity: count)
        for i in 0..<count {
            XCTAssertEqual(out[i].x, 1, "ray \(i): status \(out[i].x) (0 hit, 1 miss, 2 unknown), distance \(out[i].y)")
            XCTAssertGreaterThan(out[i].y, 0.1, "ray \(i) reported no free space")
        }
    }

    // MARK: - Texture upload

    /// Pixel formats the upload has no row layout for are refused with an
    /// error instead of being copied as if they had 4 bytes per pixel.
    func testUploadingAnUnsupportedPixelFormatThrows() throws {
        let context = try RenderContext()
        for format in [MTLPixelFormat.bc1_rgba, .rgba32Uint, .rgb9e5Float] {
            let scene = Scene()
            _ = scene.add(Material(name: "m"))
            _ = scene.add(TextureAsset(name: "odd", width: 4, height: 4, format: format,
                                       pixels: [UInt8](repeating: 0, count: 4 * 4 * 16), generateMipmaps: false))
            XCTAssertThrowsError(try SceneGPU(context: context, scene: scene), "\(format.rawValue)") { error in
                guard case NightfallError.unsupported = error else { return XCTFail("\(error)") }
            }
        }
        // Formats it knows still upload, with their real pixel size.
        let scene = Scene()
        _ = scene.add(Material(name: "m"))
        _ = scene.add(TextureAsset(name: "half", width: 4, height: 2, format: .rgba16Float,
                                   pixels: [UInt8](repeating: 0, count: 4 * 2 * 8), generateMipmaps: true))
        _ = scene.add(TextureAsset(name: "mono", width: 3, height: 3, format: .r8Unorm,
                                   pixels: [UInt8](repeating: 0, count: 9), generateMipmaps: false))
        let gpu = try SceneGPU(context: context, scene: scene)
        XCTAssertEqual(gpu.textures.count, 2)
    }

    // MARK: - Glass layers

    /// A ray through more glass panes than RT_MAX_GLASS_LAYERS still finds
    /// the opaque floor behind them (it used to come back as a miss: sky).
    func testManyGlassPanesDoNotTurnIntoAMiss() throws {
        let scene = Scene()
        let floorMaterial = scene.add(Material(name: "floor"))
        var glassMaterial = Material(name: "glass")
        glassMaterial.alphaMode = .blend
        glassMaterial.shadingModel = .glass
        glassMaterial.opacity = 0.1
        let glass = scene.add(glassMaterial)
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "floor", material: floorMaterial)))
        let pane = scene.add(MeshBuilder.plane(size: SIMD2(4, 4)).mesh(name: "pane", material: glass))
        for k in 1...6 { scene.addInstance(of: pane, transform: simd_float4x4(translation: SIMD3(0, Float(k), 0))) }
        let down = SIMD3<Float>(0, -1, 0)
        let r = try traceProbe(scene, rays: [(SIMD3(0, 10, 0), down, 20),     // six panes, then the floor
                                             (SIMD3(0, 2.5, 0), down, 20),    // two panes, then the floor
                                             (SIMD3(6, 10, 0), down, 20)],    // no glass
                               body: """
            float3 T;
            NFRayHit h = rt_trace_scene(scene, o, d, 0.0f, tMax, T);
            out[i] = float4(h.hit ? h.distance : -1.0f, T.x, 0.0f, 0.0f);
            """)
        XCTAssertEqual(r[0].x, 10, accuracy: 1e-3, "through six panes: \(r[0])")
        XCTAssertEqual(r[1].x, 2.5, accuracy: 1e-3, "through two panes: \(r[1])")
        XCTAssertEqual(r[2].x, 10, accuracy: 1e-3, "no glass: \(r[2])")
        XCTAssertLessThan(r[0].y, r[1].y, "more panes tint more")
        XCTAssertLessThan(r[1].y, 1)
        XCTAssertEqual(r[2].y, 1, accuracy: 1e-6)
    }

    // MARK: - Ray-traced instances that cast no shadow

    /// An instance that is ray traced but not `.castsShadow` (absent from the
    /// shadow maps) must not block shadow or visibility rays either, while
    /// closest-hit (radiance) rays still see it. Opaque and cutout kinds.
    func testTracedNoShadowInstancesDoNotBlockShadowRays() throws {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey"))
        var leaf = Material(name: "leaf")
        leaf.alphaMode = .mask       // alpha 1 everywhere: solid, but takes the cutout path
        let leafID = scene.add(leaf)
        var glassMaterial = Material(name: "glass")
        glassMaterial.alphaMode = .blend
        glassMaterial.shadingModel = .glass
        let glass = scene.add(glassMaterial)
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "floor", material: grey)))
        let quad = MeshBuilder.plane(size: SIMD2(2, 2))
        let noShadow: InstanceFlags = [.rayTraced, .isStatic, .visible]
        // x = 0: casts shadows; x = 4: opaque, no shadow; x = 8: cutout, no shadow; x = 12: glass, no shadow.
        scene.addInstance(of: scene.add(quad.mesh(name: "caster", material: grey)), transform: simd_float4x4(translation: SIMD3(0, 2, 0)))
        scene.addInstance(of: scene.add(quad.mesh(name: "emitters", material: grey)), transform: simd_float4x4(translation: SIMD3(4, 2, 0)),
                          flags: noShadow)
        scene.addInstance(of: scene.add(quad.mesh(name: "leaves", material: leafID)), transform: simd_float4x4(translation: SIMD3(8, 2, 0)),
                          flags: noShadow)
        scene.addInstance(of: scene.add(quad.mesh(name: "pane", material: glass)), transform: simd_float4x4(translation: SIMD3(12, 2, 0)),
                          flags: noShadow)
        let up = SIMD3<Float>(0, 1, 0)
        let rays = [0, 4, 8, 12].map { (SIMD3<Float>(Float($0), 0.5, 0), up, Float(10)) }
        let shadow = try traceProbe(scene, rays: rays, body: """
            out[i] = float4(rt_occluded(scene, o, d, tMax) ? 1.0f : 0.0f,
                            nf_trace_occluded(scene, o, d, 0.0f, tMax) ? 1.0f : 0.0f,
                            rt_visibility(scene, true, o, d, tMax).x,
                            rt_visibility(scene, false, o, d, tMax).x);
            """)
        let radiance = try traceProbe(scene, rays: rays, body: """
            float3 T;
            out[i] = float4(nf_trace_closest(scene, o, d, 0.0f, tMax).distance,
                            rt_trace_opaque(scene, o, d, 0.0f, tMax).distance,
                            rt_trace_scene(scene, o, d, 0.0f, tMax, T).distance,
                            nf_trace_closest(scene, o, d, 0.0f, tMax, NF_RT_MASK_OPAQUE).distance);
            """)
        // The shadow caster blocks every kind of shadow query.
        XCTAssertEqual(shadow[0], SIMD4(1, 1, 0, 0), "caster: \(shadow[0])")
        for k in 1...3 {
            XCTAssertEqual(shadow[k], SIMD4(0, 0, 1, 1), "no-shadow instance \(k) blocked a shadow ray: \(shadow[k])")
        }
        // Radiance rays still hit them (1.5 m up), glass only where glass counts as a hit.
        for k in 0...2 {
            XCTAssertEqual(radiance[k].x, 1.5, accuracy: 1e-3, "closest, instance \(k): \(radiance[k])")
            XCTAssertEqual(radiance[k].y, 1.5, accuracy: 1e-3, "opaque trace, instance \(k): \(radiance[k])")
            XCTAssertEqual(radiance[k].z, 1.5, accuracy: 1e-3, "scene trace, instance \(k): \(radiance[k])")
            XCTAssertEqual(radiance[k].w, 1.5, accuracy: 1e-3, "kind mask OPAQUE, instance \(k): \(radiance[k])")
        }
        XCTAssertEqual(radiance[3].x, 1.5, accuracy: 1e-3, "closest hit sees the no-shadow pane")
        XCTAssertEqual(radiance[3].y, 10, accuracy: 1e-3, "the opaque trace skips glass")
        XCTAssertEqual(radiance[3].w, 10, accuracy: 1e-3, "kind mask OPAQUE leaves glass out")
    }

    // MARK: - Mirrored instances

    /// A ray hit on a mirrored instance (negative determinant) sees the same
    /// front face, geometric normal and normal-mapped normal as on the plain
    /// instance. The winding-derived normal used to point inward (every hit
    /// on a single-sided mirrored surface counted as a back face) and the
    /// bitangent flipped. A tangent parallel to the normal gives a finite
    /// normal.
    func testMirroredInstancesShadeLikeTheirOriginal() throws {
        let scene = Scene()
        // Tangent-space normal (0, 0.6, 0.8): tilted along the bitangent only.
        let bump = scene.add(TextureAsset(name: "bump", width: 1, height: 1, format: .rgba8Unorm,
                                          pixels: [128, 204, 255, 255], generateMipmaps: false))
        var m = Material(name: "bumpy")
        m.normalTexture = bump
        let material = scene.add(m)
        let plane = scene.add(MeshBuilder.plane(size: SIMD2(2, 2)).mesh(name: "plane", material: material))
        scene.addInstance(of: plane)
        scene.addInstance(of: plane, transform: simd_float4x4(translation: SIMD3(5, 0, 0)) * simd_float4x4(scale: SIMD3(-1, 1, 1)))
        scene.addInstance(of: plane, transform: simd_float4x4(translation: SIMD3(10, 0, 0)) * simd_float4x4(scale: SIMD3(1, 1, -1)))
        var degenerate = MeshBuilder.plane(size: SIMD2(2, 2))
        for k in degenerate.vertices.indices { degenerate.vertices[k].tangent = SIMD4(0, 1, 0, 1) }
        scene.addInstance(of: scene.add(degenerate.mesh(name: "degenerate", material: material)),
                          transform: simd_float4x4(translation: SIMD3(15, 0, 0)))
        let down = SIMD3<Float>(0, -1, 0)
        let r = try traceProbe(scene, rays: [0, 5, 10, 15].map { (SIMD3<Float>(Float($0) + 0.3, 2, 0.2), down, Float(5)) }, body: """
            NFRayHit h = nf_trace_closest(scene, o, d, 0.0f, tMax);
            if (!h.hit) { out[i] = float4(-9.0f); return; }
            NFShadedHit s = nf_shade_hit(scene, h, d, 0.0f);
            out[i] = float4(s.normal, dot(s.geometry.geometricNormal, d));
            """)
        let expected = SIMD3<Float>(0, 0.8, -0.6)
        for k in 0..<3 {
            XCTAssertEqual(r[k].w, -1, accuracy: 1e-3, "instance \(k): the geometric normal must face the ray (front face): \(r[k])")
        }
        // The x mirror leaves this normal alone; the z mirror reflects its z.
        XCTAssertLessThan(simd_distance(SIMD3(r[0].x, r[0].y, r[0].z), expected), 0.02, "plain: \(r[0])")
        XCTAssertLessThan(simd_distance(SIMD3(r[1].x, r[1].y, r[1].z), expected), 0.02, "mirrored in x: \(r[1])")
        XCTAssertLessThan(simd_distance(SIMD3(r[2].x, r[2].y, r[2].z), expected * SIMD3(1, 1, -1)), 0.02, "mirrored in z: \(r[2])")
        let n3 = SIMD3(r[3].x, r[3].y, r[3].z)
        XCTAssertTrue(n3.x.isFinite && n3.y.isFinite && n3.z.isFinite, "tangent along the normal: \(r[3])")
        XCTAssertEqual(simd_length(n3), 1, accuracy: 1e-3, "tangent along the normal: \(r[3])")
        XCTAssertEqual(n3.y, 0.8, accuracy: 0.02, "tangent along the normal: \(r[3])")
    }

    /// The same box, plain or mirrored (it is symmetric, so the geometry is
    /// identical), must give the same picture: its red bounce light on the
    /// floor included. GI rays used to see every face of a mirrored
    /// single-sided box as a back face (black).
    func testMirroredTwinGivesTheSameGI() throws {
        func render(mirrored: Bool) throws -> (red: Double, green: Double) {
            let context = try RenderContext()
            try XCTSkipUnless(context.capabilities.supportsRayTracing)
            let scene = Scene()
            let white = scene.add(Material(name: "white", baseColor: SIMD3(repeating: 0.8), roughness: 0.9))
            let red = scene.add(Material(name: "red", baseColor: SIMD3(0.9, 0.05, 0.05), roughness: 0.9))
            scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "floor", material: white)))
            let box = scene.add(MeshBuilder.box(size: SIMD3(1.5, 2, 1.5), center: SIMD3(0, 1, 0)).mesh(name: "box", material: red))
            let scale = mirrored ? SIMD3<Float>(-1, 1, 1) : SIMD3<Float>(1, 1, 1)
            scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(-1.5, 0, 0)) * simd_float4x4(scale: scale))
            scene.add(AreaLight(shape: .disk(radius: 0.2),
                                transform: AreaLight.transform(at: SIMD3(0.5, 4, 0.5), facing: SIMD3(0, -1, 0)),
                                luminance: 8_000, range: 15, shadowMode: .cached))
            var settings = RenderSettings.high
            settings.upscaling.mode = .native
            settings.reflections.enabled = false
            settings.volumetrics.enabled = false
            let renderer = try Renderer(context: context, settings: settings)
            renderer.fixedTimeStep = 1.0 / 60.0
            // The GI term alone (giDiffuse), so the red bounce is not drowned by direct light.
            renderer.debugView = .gi
            let camera = Camera.lookingAt(eye: SIMD3(1.5, 2.5, 4), target: SIMD3(0, 0.3, 0))
            let target = try ImageExport.makeTarget(context: context, width: 96, height: 64)
            for _ in 0..<24 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            // The lower right of the image: floor beside the box, lit partly by its bounce.
            var r = 0.0, g = 0.0
            for y in (image.height / 2)..<image.height {
                for x in (image.width / 2)..<image.width {
                    let p = image.pixel(x: x, y: y); r += Double(p.x); g += Double(p.y)
                }
            }
            return (r, g)
        }
        let plain = try render(mirrored: false)
        let mirrored = try render(mirrored: true)
        XCTAssertGreaterThan(plain.red, plain.green * 1.02, "the premise: the box tints the floor red (\(plain))")
        XCTAssertEqual(mirrored.red / mirrored.green, plain.red / plain.green, accuracy: 0.01 * plain.red / plain.green,
                       "plain \(plain), mirrored \(mirrored)")
        XCTAssertEqual(mirrored.green, plain.green, accuracy: 0.03 * plain.green, "plain \(plain), mirrored \(mirrored)")
    }

    /// The G-buffer normal of a normal-mapped plane is the same whether the
    /// instance is plain or mirrored in x (the plane is symmetric, and the
    /// tangent-space normal tilts along the bitangent only).
    func testMirroredInstancesKeepTheirNormalMapInTheGBuffer() throws {
        func render(mirrored: Bool) throws -> SIMD3<Double> {
            let context = try RenderContext()
            let scene = Scene()
            let bump = scene.add(TextureAsset(name: "bump", width: 1, height: 1, format: .rgba8Unorm,
                                              pixels: [128, 204, 255, 255], generateMipmaps: false))
            var m = Material(name: "bumpy")
            m.normalTexture = bump
            let plane = scene.add(MeshBuilder.plane(size: SIMD2(6, 6)).mesh(name: "plane", material: scene.add(m)))
            scene.addInstance(of: plane, transform: simd_float4x4(scale: mirrored ? SIMD3(-1, 1, 1) : SIMD3(1, 1, 1)))
            var settings = RenderSettings.high
            settings.upscaling.mode = .native
            let renderer = try Renderer(context: context, settings: settings)
            renderer.debugView = .normal
            let camera = Camera.lookingAt(eye: SIMD3(0, 3, 0.5), target: SIMD3(0, 0, 0))
            let target = try ImageExport.makeTarget(context: context, width: 32, height: 32)
            for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            var sum = SIMD3<Double>(repeating: 0)
            for y in 12..<20 { for x in 12..<20 { let p = image.pixel(x: x, y: y); sum += SIMD3(Double(p.x), Double(p.y), Double(p.z)) } }
            return sum / 64
        }
        let plain = try render(mirrored: false)
        let mirrored = try render(mirrored: true)
        XCTAssertLessThan(simd_distance(plain, mirrored), 3, "plain \(plain), mirrored \(mirrored)")
    }

    // MARK: - Reflection upsample alignment

    /// Runs refl_upsample on a 16 x 16 render with 2 x 2 trace blocks
    /// (offset `offset`) over a flat, uniform surface, with `filtered` set to
    /// `value(q)` at each trace pixel q. Returns the render-size output.
    private func reflectionUpsample(offset: SIMD2<UInt32>, value: (Int, Int) -> SIMD4<Float>) throws -> [[SIMD4<Float>]] {
        let context = try RenderContext()
        let device = context.device
        let pipeline = try context.shaders.computePipeline(file: "Reflection.metal", function: "refl_upsample")
        let w = 16, h = 16, tw = 8, th = 8
        func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, storage: MTLStorageMode = .shared,
                     usage: MTLTextureUsage = [.shaderRead]) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.storageMode = storage
            d.usage = usage
            return try XCTUnwrap(device.makeTexture(descriptor: d))
        }
        func fill(_ t: MTLTexture, _ f: (Int, Int) -> SIMD4<Float>) {
            var values: [SIMD4<Float>] = []
            for y in 0..<t.height { for x in 0..<t.width { values.append(f(x, y)) } }
            t.replace(region: MTLRegionMake2D(0, 0, t.width, t.height), mipmapLevel: 0, withBytes: values, bytesPerRow: t.width * 16)
        }
        let deviceDepth: Float = 0.5, near: Float = 0.1
        let filtered = try texture(.rgba32Float, tw, th)
        let guide = try texture(.rgba32Float, tw, th)
        let normal = try texture(.rgba32Float, w, h)
        let material = try texture(.rgba32Float, w, h)
        let out = try texture(.rgba32Float, w, h, usage: [.shaderRead, .shaderWrite])
        let depth = try texture(.depth32Float, w, h, storage: .private, usage: [.shaderRead, .renderTarget])
        fill(filtered, value)
        // Same depth, normal (oct (0, 0) in both) and roughness everywhere: only the tent weights differ.
        fill(guide) { _, _ in SIMD4(near / deviceDepth, 0, 0, 0.5) }
        fill(normal) { _, _ in SIMD4(0, 0, 0, 0) }
        fill(material) { _, _ in SIMD4(0.5, 0, 1, 0) }
        var params = RTPassParams()
        params.traceSize = SIMD2(UInt32(tw), UInt32(th))
        params.scale = SIMD2(2, 2)
        params.pixelOffset = offset
        var frame = NFFrameUniforms()
        frame.renderSize = SIMD2(Float(w), Float(h))
        frame.invRenderSize = 1 / frame.renderSize
        frame.nearPlane = near
        let cb = try context.makeCommandBuffer(label: "upsample test")
        FrameResources.encodeClear(depth, .depth(Double(deviceDepth)), cb)
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setTextures([filtered, guide, depth, normal, material, out], range: 0..<6)
        enc.setBytes(&params, length: MemoryLayout<RTPassParams>.stride, index: NFBufferIndex.pass)
        enc.setBytes(&frame, length: MemoryLayout<NFFrameUniforms>.stride, index: NFBufferIndex.frame)
        enc.dispatch(pipeline, width: w, height: h)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
        var values = [SIMD4<Float>](repeating: .zero, count: w * h)
        out.getBytes(&values, bytesPerRow: w * 16, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return (0..<h).map { y in Array(values[(y * w)..<(y * w + w)]) }
    }

    /// One bright trace pixel: its reconstruction peaks at the trace pixel's
    /// own render pixel and falls off symmetrically on both sides (it used to
    /// be shifted half a trace pixel towards +x / +y).
    func testReflectionUpsampleIsCentredOnTheTracePixel() throws {
        for offset in [SIMD2<UInt32>(0, 0), SIMD2(1, 1), SIMD2(1, 0)] {
            let q = SIMD2(3, 4)
            let img = try reflectionUpsample(offset: offset) { x, y in
                SIMD4(x == q.x && y == q.y ? 1 : 0, 0, 0, 1)
            }
            let own = SIMD2(q.x * 2 + Int(offset.x), q.y * 2 + Int(offset.y))
            let peak = img[own.y][own.x].x
            for d in 1...2 {
                let left = img[own.y][own.x - d].x, right = img[own.y][own.x + d].x
                let up = img[own.y - d][own.x].x, down = img[own.y + d][own.x].x
                XCTAssertEqual(left, right, accuracy: 1e-4, "offset \(offset), x +-\(d): \(left) vs \(right)")
                XCTAssertEqual(up, down, accuracy: 1e-4, "offset \(offset), y +-\(d): \(up) vs \(down)")
                XCTAssertLessThan(right, peak, "offset \(offset): the peak is at the trace pixel's own pixel")
                XCTAssertLessThan(down, peak, "offset \(offset): the peak is at the trace pixel's own pixel")
            }
        }
        // A linear ramp over the trace grid is reproduced at the trace pixels' own pixels.
        let img = try reflectionUpsample(offset: SIMD2(1, 0)) { x, _ in SIMD4(Float(x), 0, 0, 1) }
        for qx in 2...5 {
            XCTAssertEqual(img[8][qx * 2 + 1].x, Float(qx), accuracy: 1e-3, "trace pixel \(qx)")
        }
    }

    // MARK: - Reflection confidence

    /// Inside ReflectionPass rgb is premultiplied by the confidence; the
    /// output `reflections` holds straight rgb, so the composite's
    /// lerp(GI, rgb, a) applies the confidence once (it used to be conf^2 * L).
    func testReflectionOutputIsNotPremultiplied() throws {
        let img = try reflectionUpsample(offset: SIMD2(0, 0)) { _, _ in SIMD4(0.3, 0.15, 0.6, 0.5) }
        for p in [img[5][5], img[8][9], img[15][15]] {
            XCTAssertEqual(p.w, 0.5, accuracy: 1e-4)
            XCTAssertEqual(p.x, 0.6, accuracy: 1e-4)
            XCTAssertEqual(p.y, 0.3, accuracy: 1e-4)
            XCTAssertEqual(p.z, 1.2, accuracy: 1e-4)
        }
        // No confidence: no colour (and no division by zero).
        let none = try reflectionUpsample(offset: SIMD2(0, 0)) { _, _ in SIMD4(0, 0, 0, 0) }
        XCTAssertEqual(none[7][7], SIMD4<Float>(0, 0, 0, 0))
    }

    // MARK: - Irradiance cache: far probes after a light change

    /// Probes far from surfaces idle on seven turns in eight, but rays leaving
    /// their cascade read them. After a light change they must not stay stale
    /// for 8 periods: every far probe is refreshed during the boost (and at
    /// the latest on its next turn after it).
    func testFarProbesFollowALightChange() throws {
        let context = try RenderContext()
        try XCTSkipUnless(context.capabilities.supportsRayTracing, "needs ray tracing")
        var settings = RenderSettings.recommended(for: context.capabilities, quality: .film)
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = IrradianceCacheTests.makeRoom()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 2.6), target: SIMD3(0, 1.2, 0))
        let target = try ImageExport.makeTarget(context: context, width: 32, height: 32)
        func snapshot() -> [Int: (coord: SIMD4<Int32>, luminance: Float)] {
            renderer.waitUntilIdle()
            let buffer = renderer.resources.buffer("rt.cacheProbes")
            let probes = buffer.contents().bindMemory(to: RTCacheProbe.self, capacity: RTConstants.probesPerCascade)
            var result: [Int: (SIMD4<Int32>, Float)] = [:]
            for i in 0..<RTConstants.probesPerCascade {   // cascade 0: the probes inside the room
                let p = probes[i]
                let valid = (p.coord.w & 0x0F) == 1, far = (p.coord.w & 0x10) != 0
                // Inside the room only (outside, the room light does not reach).
                let pos = SIMD3<Float>(Float(p.coord.x), Float(p.coord.y), Float(p.coord.z)) * IrradianceCache.baseSpacing
                let inside = abs(pos.x) < 2.9 && abs(pos.z) < 2.9 && pos.y > 0.1 && pos.y < 2.9
                guard valid && far && inside else { continue }
                result[i] = (p.coord, 0.2126 * p.shR.x + 0.7152 * p.shG.x + 0.0722 * p.shB.x)
            }
            return result
        }
        for _ in 0..<40 { try renderer.render(scene: scene, camera: camera, to: target) }
        let before = snapshot()
        XCTAssertGreaterThan(before.count, 3, "the premise: the room has probes far from every surface")
        // The light drops to 1 %; 10 boost frames, then one cascade-0 period (64 frames).
        scene.areaLights[0].luminance *= 0.01
        for _ in 0..<(IrradianceCache.boostFrames + 64) { try renderer.render(scene: scene, camera: camera, to: target) }
        let after = snapshot()
        var stale: [String] = []
        var compared = 0
        for (i, b) in before {
            guard let a = after[i], a.coord.x == b.coord.x, a.coord.y == b.coord.y, a.coord.z == b.coord.z, b.luminance > 1e-3 else { continue }
            compared += 1
            if a.luminance > 0.8 * b.luminance { stale.append("probe \(i): \(b.luminance) -> \(a.luminance)") }
        }
        XCTAssertGreaterThan(compared, 3)
        XCTAssertTrue(stale.isEmpty, "\(stale.count) of \(compared) far probes still hold the old light: \(stale.prefix(5))")
    }

    /// rt_cache_update's SIMD-group assumptions hold for the real pipeline
    /// (otherwise the cache switches itself off).
    func testCacheUpdateKernelFitsItsSIMDGroups() throws {
        let context = try RenderContext()
        try XCTSkipUnless(context.capabilities.supportsRayTracing, "needs ray tracing")
        let pipeline = try context.shaders.computePipeline(file: "IrradianceCache.metal", function: "rt_cache_update")
        XCTAssertTrue(IrradianceCache.fitsSIMDGroups(pipeline),
                      "width \(pipeline.threadExecutionWidth), max \(pipeline.maxTotalThreadsPerThreadgroup)")
    }

    // MARK: - History validity

    private func makeHistoryRenderer() throws -> (Renderer, Scene, Camera, MTLTexture) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.upscaling.mode = .native
        settings.gi.halfResolution = true
        settings.gi.traceFraction = .half
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        return (renderer, scene, camera, target)
    }

    /// With the denoisers off (or a GI debug view that skips them) the
    /// accumulation histories are not written, so they must not be valid
    /// when the denoisers come back: they would blend in a frame from
    /// before they were switched off.
    func testHistoriesTheDenoisersSkipAreNotValid() throws {
        let (renderer, scene, camera, target) = try makeHistoryRenderer()
        func frames(_ n: Int) throws { for _ in 0..<n { try renderer.render(scene: scene, camera: camera, to: target) } }
        let gi: [TextureKey] = ["gi.accum", "gi.fast", "gi.moments"]
        let refl: [TextureKey] = ["refl.accum", "refl.meta"]
        try frames(2)
        for key in gi + refl + ["gi.guide", "refl.guide"] { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) after normal frames") }

        renderer.settings.gi.denoise = false
        renderer.settings.reflections.denoise = false
        try frames(2)
        for key in gi + refl { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) with the denoiser off") }
        // The trace still writes the guides.
        for key: TextureKey in ["gi.guide", "refl.guide"] { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key)") }

        renderer.settings.gi.denoise = true
        renderer.settings.reflections.denoise = true
        try frames(1)
        for key in gi + refl { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) once written again") }

        // GI debug views that skip the denoiser, and the reference path tracer.
        for mode in [RenderDiagnostics.GIDebug.raw, .cache] {
            renderer.diagnostics.giDebug = mode
            try frames(2)
            for key in gi { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) in GI debug \(mode)") }
            renderer.diagnostics.giDebug = .none
            try frames(1)
            for key in gi { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) after GI debug \(mode)") }
        }
        renderer.diagnostics.giDebug = .temporal
        try frames(2)
        for key in gi { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key): the temporal view still writes them") }
        renderer.diagnostics.giDebug = .none
        if renderer.context.capabilities.supportsRayTracing {
            renderer.diagnostics.giReference = true
            try frames(2)
            for key in gi + ["gi.guide"] { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) with the GI reference") }
            renderer.diagnostics.giReference = false
            try frames(1)
            for key in gi { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key) after the GI reference") }
        }
        renderer.waitUntilIdle()
    }

    /// Half (2x1 blocks) and full (1x1) GI traces both use render-size
    /// textures, so switching between them keeps the textures: the pairs must
    /// still be invalidated (last frame's texels lie on another grid).
    func testSwitchingTheGITraceGridInvalidatesItsHistory() throws {
        let (renderer, scene, camera, target) = try makeHistoryRenderer()
        let pass = try XCTUnwrap(renderer.pass(DiffuseGIPass.self))
        for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
        XCTAssertTrue(renderer.resources.isHistoryValid("gi.accum"))
        let before = renderer.resources.texture("gi.accum")

        // What the renderer does when the settings change: new settings, resize.
        func apply(_ change: (inout RenderSettings) -> Void) throws {
            var s = renderer.settings
            change(&s)
            renderer.settings = s
            renderer.resources.settings = s
            try pass.resize(context: renderer.context, resources: renderer.resources)
        }
        try apply { $0.gi.maxHistory = 16 }          // same grid: history stays
        for key in DiffuseGIPass.historyKeys { XCTAssertTrue(renderer.resources.isHistoryValid(key), "\(key), same grid") }
        try apply { $0.gi.traceFraction = .full }    // 2x1 -> 1x1 in the same textures
        XCTAssertTrue(renderer.resources.texture("gi.accum") === before || renderer.resources.texture("gi.accumPrev") === before,
                      "the premise: the textures were kept")
        for key in DiffuseGIPass.historyKeys { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) after 2x1 -> 1x1") }
        try renderer.render(scene: scene, camera: camera, to: target)
        XCTAssertTrue(renderer.resources.isHistoryValid("gi.accum"), "valid again once written on the new grid")
        try apply { $0.gi.traceFraction = .half }
        for key in DiffuseGIPass.historyKeys { XCTAssertFalse(renderer.resources.isHistoryValid(key), "\(key) after 1x1 -> 2x1") }
        renderer.waitUntilIdle()
    }

    /// `explicitWrites` pairs become valid only in frames marked written;
    /// default pairs keep the old rule (valid unless discarded).
    func testExplicitWriteHistoriesAreOptIn() throws {
        let context = try RenderContext()
        let resources = FrameResources(context: context, settings: .high)
        try resources.setSizes(render: SIMD2(8, 8), capacity: SIMD2(8, 8), output: SIMD2(8, 8))
        try resources.registerHistory("t.explicit", history: "t.explicitPrev", TextureSpec(.r16Float), explicitWrites: true)
        try resources.registerHistory("t.plain", history: "t.plainPrev", TextureSpec(.r16Float))
        resources.swapHistory()
        XCTAssertFalse(resources.isHistoryValid("t.explicit"), "not written")
        XCTAssertTrue(resources.isHistoryValid("t.plain"), "default rule")
        resources.markHistoryWritten("t.explicit")
        resources.swapHistory()
        XCTAssertTrue(resources.isHistoryValid("t.explicit"), "written")
        resources.swapHistory()
        XCTAssertFalse(resources.isHistoryValid("t.explicit"), "the mark lasts one frame")
        resources.markHistoryWritten("t.explicit")
        resources.swapHistory()
        resources.invalidateHistory("t.explicit")
        resources.invalidateHistory("t.plain")
        XCTAssertFalse(resources.isHistoryValid("t.explicit"))
        XCTAssertFalse(resources.isHistoryValid("t.plain"))
        resources.markHistoryWritten("t.explicit")
        resources.swapHistory()
        XCTAssertTrue(resources.isHistoryValid("t.explicit"), "invalidating does not discard this frame's write")
        XCTAssertTrue(resources.isHistoryValid("t.plain"))
        // Recreating the pairs on resize keeps the rule.
        try resources.setSizes(render: SIMD2(16, 16), capacity: SIMD2(16, 16), output: SIMD2(16, 16))
        resources.swapHistory()
        XCTAssertFalse(resources.isHistoryValid("t.explicit"), "still explicit after a resize")
    }

    // MARK: - Per-frame CPU work

    /// cull reuses its lists' storage between calls: a result the caller still
    /// holds must not change when cull runs again, and a moved dynamic
    /// instance is still uploaded and culled where it now is.
    func testCullStorageReuseKeepsEarlierResultsAndDynamicUpdates() throws {
        let context = try RenderContext()
        let scene = Scene()
        let mat = scene.add(Material(name: "m"))
        let mesh = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: mat))
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -20)))
        scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -5)))
        let mover = scene.addInstance(of: mesh, transform: simd_float4x4(translation: SIMD3(0, 0, -10)), flags: .dynamic)
        let gpu = try SceneGPU(context: context, scene: scene)
        let camera = Camera.lookingAt(eye: .zero, target: SIMD3(0, 0, -1))
        let frustum = Frustum(viewProjection: camera.projectionMatrix(aspect: 1) * camera.viewMatrix)
        let scaleY = camera.projectionMatrix(aspect: 1).columns.1.y
        func update(_ slot: Int) throws {
            let cb = try context.makeCommandBuffer(label: "test")
            try gpu.update(scene: scene, slot: slot, time: 0, commandBuffer: cb)
            cb.commit()
            cb.waitUntilCompleted()
        }
        try update(0)
        let first = gpu.cull(scene: scene, frustum: frustum, viewMatrix: camera.viewMatrix, projectionScaleY: scaleY)
        XCTAssertEqual(first.opaque.map(\.instanceIndex), [1, 2, 0])
        // The mover goes behind the camera; the next frame culls it.
        scene.instances[mover.index].transform = simd_float4x4(translation: SIMD3(0, 0, 10))
        try update(1)
        let second = gpu.cull(scene: scene, frustum: frustum, viewMatrix: camera.viewMatrix, projectionScaleY: scaleY)
        XCTAssertEqual(second.opaque.map(\.instanceIndex), [1, 0])
        XCTAssertEqual(first.opaque.map(\.instanceIndex), [1, 2, 0], "the earlier result changed under its holder")
        XCTAssertEqual(gpu.worldBounds(ofInstance: mover.index).center.z, 10, accuracy: 1e-4)
        let third = gpu.cull(scene: scene, frustum: frustum, viewMatrix: camera.viewMatrix, projectionScaleY: scaleY)
        XCTAssertEqual(third.opaque.map(\.instanceIndex), second.opaque.map(\.instanceIndex))
        // The instance buffer of the new slot holds the moved transform and the old one as previous.
        let instances = gpu.instanceBuffer.contents().bindMemory(to: NFInstance.self, capacity: 3)
        XCTAssertEqual(instances[mover.index].modelMatrix.columns.3.z, 10)
        XCTAssertEqual(instances[mover.index].prevModelMatrix.columns.3.z, -10)
    }

    // MARK: - TLAS rebuild

    /// A dynamic instance that travels far from where the TLAS was built
    /// triggers a rebuild (in place); small moves only refit. Rays find the
    /// instance where it is either way.
    func testFarMovesRebuildTheTLAS() throws {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey"))
        let box = scene.add(MeshBuilder.box(size: SIMD3(1, 1, 1)).mesh(name: "box", material: grey))
        for k in 0..<8 { scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(Float(k) * 3, 0, 0))) }
        let mover = scene.addInstance(of: box, transform: simd_float4x4(translation: SIMD3(0, 0, -5)), flags: .dynamic)
        var rebuilds: [Int] = []
        let down = SIMD3<Float>(0, -1, 0)
        let r = try traceProbe(scene, rays: [(SIMD3(0, 10, -5), down, 20),       // where the mover started
                                             (SIMD3(200, 10, 40), down, 20)],    // where it ends up
                               body: "out[i] = float4(nf_trace_closest(scene, o, d, 0.0f, tMax).distance, 0.0f, 0.0f, 0.0f);",
                               prepare: { context, gpu in
            func frame(_ slot: Int) throws {
                let cb = try context.makeCommandBuffer(label: "frame")
                try gpu.update(scene: scene, slot: slot, time: 0, commandBuffer: cb)
                cb.commit()
                cb.waitUntilCompleted()
                if let error = cb.error { throw error }
            }
            try frame(0)
            rebuilds.append(gpu.tlasRebuildCount)
            // A small move (well under its own size): refit only.
            scene.instances[mover.index].transform = simd_float4x4(translation: SIMD3(0.3, 0, -5))
            try frame(1)
            rebuilds.append(gpu.tlasRebuildCount)
            // Far away: rebuilt.
            scene.instances[mover.index].transform = simd_float4x4(translation: SIMD3(200, 0, 40))
            try frame(2)
            rebuilds.append(gpu.tlasRebuildCount)
            // Back to refits from the new build positions.
            try frame(0)
            rebuilds.append(gpu.tlasRebuildCount)
        })
        XCTAssertEqual(rebuilds, [0, 0, 1, 1])
        XCTAssertEqual(r[0].x, 20, accuracy: 1e-3, "nothing left at the start: \(r[0])")
        XCTAssertEqual(r[1].x, 9.5, accuracy: 1e-3, "the mover's top at its new place: \(r[1])")
    }
}
