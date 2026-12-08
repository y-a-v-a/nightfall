import XCTest
import Metal
import simd
@testable import Nightfall

/// Regression tests for the review of the atmosphere, cloud, fog, water, glass and city-light passes.
final class AtmosphereReviewFixTests: XCTestCase {

    // MARK: Helpers

    /// Compiles `body` as the body of a one-thread kernel (with `in` = the float inputs, `out` = the float
    /// outputs, and `a` = an AtmosphereParams block) against the renderer's own shader sources, with the
    /// runtime compile options (fast math), runs it and returns `outputs` floats.
    /// `extraParams` are added to the kernel's parameters (e.g. textures bound from `textures`, index 0 up).
    private func runProbe(_ context: RenderContext, includes: [String], prelude: String = "", extraParams: String = "",
                          body: String, inputs: [Float], outputs: Int, atmosphere: AtmosphereParams = AtmosphereParams(),
                          textures: [MTLTexture] = [], sceneUniforms: NFSceneUniforms = NFSceneUniforms()) throws -> [Float] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-atmoprobe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = context.shaders.directory
        let files = try FileManager.default.contentsOfDirectory(atPath: src.path).filter { $0.hasSuffix(".h") || $0.hasSuffix(".metal") }
        for f in files { try FileManager.default.copyItem(at: src.appendingPathComponent(f), to: dir.appendingPathComponent(f)) }
        var s = "#include <metal_stdlib>\nusing namespace metal;\n"
        for i in includes { s += "#include \"\(i)\"\n" }
        s += prelude + "\n"
        s += "kernel void probe_main(device const float* in [[buffer(20)]], device float* out [[buffer(21)]],\n"
        s += "                       constant AtmosphereParams& a [[buffer(22)]], constant NFSceneUniforms& su [[buffer(23)]], \(extraParams)uint tid [[thread_position_in_grid]]) {\n"
        s += "  if (tid != 0) return;\n" + body + "\n}\n"
        try s.write(to: dir.appendingPathComponent("probe_main.metal"), atomically: true, encoding: .utf8)
        let lib = try ShaderLibrary(device: context.device, directory: dir)
        let pipeline = try lib.computePipeline(file: "probe_main.metal", function: "probe_main")
        let inBuffer = try context.makeBuffer(length: max(inputs.count, 1) * 4, label: "probe.in")
        inputs.withUnsafeBytes { inBuffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let outBuffer = try context.makeBuffer(length: max(outputs, 1) * 4, label: "probe.out")
        var atmo = atmosphere
        let cb = try context.makeCommandBuffer(label: "probe")
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setBuffer(inBuffer, offset: 0, index: 20)
        enc.setBuffer(outBuffer, offset: 0, index: 21)
        enc.setBytes(&atmo, length: MemoryLayout<AtmosphereParams>.stride, index: 22)
        for (i, t) in textures.enumerated() { enc.setTexture(t, index: i) }
        var su = sceneUniforms
        enc.setBytes(&su, length: MemoryLayout<NFSceneUniforms>.stride, index: 23)
        enc.dispatch(pipeline, width: 1)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let p = outBuffer.contents().bindMemory(to: Float.self, capacity: outputs)
        return (0..<outputs).map { p[$0] }
    }

    private static func isFinite(_ v: SIMD4<Float>) -> Bool { v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite }

    /// A cloudy night: a flat ground, the default cloud deck, a camera looking up at it.
    private func cloudyScene() -> Scene {
        let scene = Scene()
        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(0.2, 0.2, 0.2), roughness: 0.9))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(2000, 2000)).mesh(name: "ground", material: ground)))
        scene.environment.clouds.coverage = 0.7
        scene.environment.clouds.density = 0.8
        return scene
    }

    // MARK: Finding 5: cloud slab intersection

    /// Entry and exit of the cloud slab in double precision (the same branches as `cloud_slab`).
    private static func slabReference(y0: Double, dy: Double, base: Double, top: Double, radius: Double) -> (Double, Double)? {
        let a = (1 - dy * dy) / (2 * radius)
        func up(_ h: Double) -> Double { let c = h - y0; return 2 * c / (dy + (dy * dy + 4 * a * c).squareRoot()) }
        func down(_ h: Double) -> Double? {
            let c = y0 - h, disc = dy * dy - 4 * a * c
            return disc >= 0 ? 2 * c / (-dy + disc.squareRoot()) : nil
        }
        if y0 < base { return (up(base), up(top)) }
        if y0 < top { return (0, dy >= 0 ? up(top) : (down(base) ?? .nan)) }
        guard dy < 0, let t0 = down(top) else { return nil }
        let discT = dy * dy - 4 * a * (y0 - top)
        return (t0, down(base) ?? (-dy + discT.squareRoot()) / (2 * a))
    }

    /// Steep views down from inside or above the layer used to cancel catastrophically (a hole at
    /// dy = -0.9999, NaN straight down, a few percent elsewhere).
    func testCloudSlabMatchesDoublePrecision() throws {
        let context = try RenderContext()
        let base: Float = 1500, top: Float = 2300, radius: Double = 6_360_000
        var cases: [(Float, Float)] = []
        for dy: Float in [-1, -0.99999, -0.9999, -0.99, -0.7, -0.3, -0.05] {
            cases.append((base + 400, dy))      // inside the layer
            cases.append((top + 1000, dy))      // above it
            cases.append((top + 20000, dy))     // far above it
        }
        for dy: Float in [0.05, 0.5, 0.9999, 1] { cases.append((10, dy)); cases.append((base + 400, dy)) }
        var inputs: [Float] = []
        for c in cases { inputs += [c.0, c.1] }
        let out = try runProbe(context, includes: ["Cloud.metal"], body: """
            for (uint i = 0; i < \(cases.count)u; ++i) {
                float t0 = -1.0f, t1 = -1.0f;
                bool hit = cloud_slab(in[2 * i], in[2 * i + 1], \(base)f, \(top)f, \(Float(radius))f, t0, t1);
                out[3 * i] = hit ? 1.0f : 0.0f; out[3 * i + 1] = t0; out[3 * i + 2] = t1;
            }
            """, inputs: inputs, outputs: cases.count * 3)
        for (i, c) in cases.enumerated() {
            let gpu = (out[3 * i + 1], out[3 * i + 2])
            guard let ref = Self.slabReference(y0: Double(c.0), dy: Double(c.1), base: Double(base), top: Double(top), radius: radius)
            else { XCTAssertEqual(out[3 * i], 0, "y0 \(c.0) dy \(c.1): should miss"); continue }
            // Beyond the march's 60 km the slab is not used; the hit flag covers it.
            if ref.0 >= 60_000 { continue }
            XCTAssertEqual(out[3 * i], 1, "y0 \(c.0) dy \(c.1): should hit")
            XCTAssertTrue(gpu.0.isFinite && gpu.1.isFinite, "y0 \(c.0) dy \(c.1): \(gpu)")
            XCTAssertEqual(Double(gpu.0), ref.0, accuracy: max(ref.0 * 2e-4, 0.05), "t0, y0 \(c.0) dy \(c.1)")
            XCTAssertEqual(Double(gpu.1), ref.1, accuracy: max(ref.1 * 2e-4, 0.05), "t1, y0 \(c.0) dy \(c.1)")
        }
    }

    // MARK: Finding 2: the sun in the air's in-scattering

    /// Luminance of the clean resolved picture along the centre column, for black ground under a low sun
    /// with no fog and no clouds: below the horizon the picture is only the air's aerial perspective.
    private func dayHorizonColumn(sun: Float) throws -> (column: [Float], height: Int) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 1
        settings.distantLights.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        let black = scene.add(Material(name: "black", baseColor: SIMD3(0, 0, 0), roughness: 1))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(120_000, 120_000)).mesh(name: "ground", material: black)))
        scene.environment.sunDirection = simd_normalize(SIMD3(1, 0.18, 0))
        scene.environment.sunIlluminance = sun
        scene.environment.fog.density = 0
        scene.environment.fog.marineLayerDensity = 0
        scene.environment.clouds.coverage = 0
        // 200 m up, looking level and across the sun: ground rows just below the horizon are 10-40 km away.
        let camera = Camera.lookingAt(eye: SIMD3(0, 200, 0), target: SIMD3(0, 200, -1000))
        let size = SIMD2(96, 128)
        let target = try ImageExport.makeTarget(context: context, width: size.x, height: size.y)
        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try readRGBA16Float(renderer.resources.texture(.sceneColorHistory), context: context)
        let w = renderer.resources.texture(.sceneColorHistory).width
        let column = (0..<size.y).map { y -> Float in
            let p = image[y * w + size.x / 2]
            return 0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z
        }
        return (column, size.y)
    }

    /// With the sun up, distant terrain must glow with the air's in-scattered sunlight, as the sky-view LUT
    /// (which includes the sun) does just above the horizon. The far march used to add the moon only.
    func testDayFarTerrainGlowsLikeTheSkyAtTheHorizon() throws {
        let (column, h) = try dayHorizonColumn(sun: 128_000)
        let sky = column[h / 2 - 3]
        // Rows 1-4 below the horizon: ground 10-40 km away. Measured: 0.20 with the sun in the air term, 0.10 without.
        let terrain = column[(h / 2 + 1)...(h / 2 + 4)].reduce(0, +) / 4
        print("day horizon: sky \(sky), far black terrain \(terrain), ratio \(terrain / max(sky, 1e-6))")
        XCTAssertGreaterThan(sky, 0)
        XCTAssertTrue(terrain.isFinite)
        XCTAssertGreaterThan(terrain / sky, 0.15, "far terrain lacks the air's sunlit glow")
        XCTAssertLessThan(terrain / sky, 1.2)
    }

    // MARK: Finding 6: closed-form fog transmittance of the clamped density

    /// The fog's closed-form transmittance (distant lights, panorama) must match a brute-force integral of
    /// `atmo_height_fog`, whose density is clamped below baseHeight - 4 / heightFalloff. The part below the
    /// clamp used to count as no fog at all.
    func testFogTransmittanceMatchesBruteForceAcrossTheClamp() throws {
        let context = try RenderContext()
        var a = AtmosphereParams()
        // No air (scale heights kept non-zero), only height fog: clamp at y = 10 - 4 / 0.02 = -190.
        a.rayleigh = SIMD4(0, 0, 0, 8); a.mie = SIMD4(0, 0, 0, 1.2); a.mieExtinction = SIMD4(0, 0, 0, 0.8)
        a.planet = SIMD4(6360, 6460, 0, 15)
        a.fog = SIMD4(4e-6, 0.02, 10, 0.6)
        let segments: [(SIMD3<Float>, SIMD3<Float>)] = [
            (SIMD3(0, 50, 0), SIMD3(3000, 400, 0)),        // above the clamp
            (SIMD3(0, -400, 0), SIMD3(2000, 300, 500)),    // across it, upwards
            (SIMD3(2000, 300, 500), SIMD3(0, -400, 0)),    // across it, downwards
            (SIMD3(0, -900, 0), SIMD3(4000, -300, 0)),     // below it
            (SIMD3(0, -500, 0), SIMD3(5000, -500, 0)),     // horizontal, below it
            (SIMD3(0, -190, 0), SIMD3(5000, -186, 0)),     // nearly horizontal at the clamp
            (SIMD3(0, -300, 0), SIMD3(5000, -280, 0)),     // shallow, below it
        ]
        var inputs: [Float] = []
        for s in segments { inputs += [s.0.x, s.0.y, s.0.z, s.1.x, s.1.y, s.1.z] }
        let out = try runProbe(context, includes: ["Atmosphere.h"], body: """
            for (uint i = 0; i < \(segments.count)u; ++i) {
                float3 from = float3(in[6 * i], in[6 * i + 1], in[6 * i + 2]);
                float3 to = float3(in[6 * i + 3], in[6 * i + 4], in[6 * i + 5]);
                out[i] = atmo_view_transmittance(a, from, to).g;
            }
            """, inputs: inputs, outputs: segments.count, atmosphere: a)
        for (i, s) in segments.enumerated() {
            let n = 20000
            var tau = 0.0
            let from = SIMD3<Double>(s.0), to = SIMD3<Double>(s.1)
            let len = simd_length(to - from)
            for k in 0..<n {
                let y = from.y + (to.y - from.y) * (Double(k) + 0.5) / Double(n)
                tau += Double(a.fog.x) * exp(min(-Double(a.fog.y) * (y - Double(a.fog.z)), 4)) * len / Double(n)
            }
            let reference = exp(-tau)
            print("fog segment \(i): closed form \(out[i]), brute force \(reference) (tau \(tau))")
            XCTAssertEqual(Double(out[i]), reference, accuracy: max(reference * 0.01, 1e-6), "segment \(i)")
        }
    }

    // MARK: Finding 9: far fog end depth and chromatic transmittance for water and glass

    private func texture(_ context: RenderContext, _ pixels: [SIMD4<Float>], width: Int, height: Int, depth: Int = 1) throws -> MTLTexture {
        let d = MTLTextureDescriptor()
        d.textureType = depth > 1 ? .type3D : .type2D
        d.pixelFormat = .rgba32Float
        d.width = width; d.height = height; d.depth = depth
        d.usage = [.shaderRead]
        d.storageMode = .shared
        let t = try XCTUnwrap(context.device.makeTexture(descriptor: d))
        pixels.withUnsafeBytes {
            t.replace(region: MTLRegionMake3D(0, 0, 0, width, height, depth), mipmapLevel: 0, slice: 0, withBytes: $0.baseAddress!,
                      bytesPerRow: width * 16, bytesPerImage: width * height * 16)
        }
        return t
    }

    /// Across a sky/geometry edge the far scatter's end depth (negated for sky) used to be filtered: a mix of
    /// -40 km and +1 km. And fw_fog_sample returned grey transmittance where the opaque composite uses the
    /// chromatic far transmittance.
    func testForwardFogSelectsTheEndDepthAndKeepsColour() throws {
        let context = try RenderContext()
        // 2x2 far textures: sky texels (0,0) and (1,1) end at -40 km, geometry texels at +1 km.
        let scatter = try texture(context, [SIMD4(1, 1, 1, -40_000), SIMD4(1, 1, 1, 1000),
                                            SIMD4(1, 1, 1, 1000), SIMD4(1, 1, 1, -40_000)], width: 2, height: 2)
        let tr = try texture(context, Array(repeating: SIMD4(0.5, 0.6, 0.7, 0.58), count: 4), width: 2, height: 2)
        let volume = try texture(context, Array(repeating: SIMD4(0, 0, 0, 1), count: 8), width: 2, height: 2, depth: 2)
        var su = NFSceneUniforms()
        su.fogAlbedo.w = 160
        // (uv, linear depth) per case.
        let cases: [(SIMD2<Float>, Float)] = [(SIMD2(0.5, 0.5), 500), (SIMD2(0.4, 0.4), 500), (SIMD2(0.62, 0.55), 900)]
        var inputs: [Float] = []
        for c in cases { inputs += [c.0.x, c.0.y, c.1] }
        let out = try runProbe(context, includes: ["Atmosphere.h", "ForwardFog.h"],
                               extraParams: "texture2d<float> farS [[texture(0)]], texture2d<float> farT [[texture(1)]], texture3d<float> vol [[texture(2)]], ",
                               body: """
            for (uint i = 0; i < \(cases.count)u; ++i) {
                FWFog f = fw_fog_sample(vol, farS, farT, float2(in[3 * i], in[3 * i + 1]), float2(2.0f), in[3 * i + 2], su);
                out[6 * i] = f.scatter.r; out[6 * i + 1] = f.scatter.g; out[6 * i + 2] = f.scatter.b;
                out[6 * i + 3] = f.transmittance.r; out[6 * i + 4] = f.transmittance.g; out[6 * i + 5] = f.transmittance.b;
            }
            """, inputs: inputs, outputs: cases.count * 6, textures: [scatter, tr, volume], sceneUniforms: su)
        for (i, c) in cases.enumerated() {
            // The geometry texels' segment (160 m .. 1 km) reaches the surface: scale it to the surface.
            let f = (c.1 - 160) / (1000 - 160)
            let expected = SIMD3<Float>(powf(0.5, f), powf(0.6, f), powf(0.7, f))
            let got = SIMD3(out[6 * i + 3], out[6 * i + 4], out[6 * i + 5])
            XCTAssertEqual(got.x, expected.x, accuracy: 2e-3, "case \(i): red transmittance")
            XCTAssertEqual(got.y, expected.y, accuracy: 2e-3, "case \(i): green transmittance")
            XCTAssertEqual(got.z, expected.z, accuracy: 2e-3, "case \(i): blue transmittance")
            XCTAssertTrue(out[6 * i] > 0.1 && out[6 * i].isFinite, "case \(i): scatter \(out[6 * i])")
        }
    }

    /// A surface at the end of a geometry segment, beside sky: the far fog in front of it is the geometry
    /// segment's. The stored values of the four texels used to be filtered first and then scaled by the
    /// geometry texel's end depth, which gave the surface part of the 40 km sky segment's fog.
    func testFarFogKeepsEachSegmentWithItsOwnEndDepth() throws {
        let context = try RenderContext()
        // Sky texels (0,0) and (1,1): 40 km, nearly opaque, bright. Geometry texels: 1 km, half transparent.
        let sky = SIMD4<Float>(5, 5, 5, -40_000), geometry = SIMD4<Float>(1, 1, 1, 1000)
        let scatter = try texture(context, [sky, geometry, geometry, sky], width: 2, height: 2)
        let skyT = SIMD4<Float>(1e-6, 1e-6, 1e-6, 1e-6), geometryT = SIMD4<Float>(0.5, 0.5, 0.5, 0.5)
        let tr = try texture(context, [skyT, geometryT, geometryT, skyT], width: 2, height: 2)
        let volume = try texture(context, Array(repeating: SIMD4(0, 0, 0, 1), count: 8), width: 2, height: 2, depth: 2)
        var su = NFSceneUniforms()
        su.fogAlbedo.w = 160
        // (uv, linear depth): between the four texels, and nearer a sky texel.
        let cases: [(SIMD2<Float>, Float)] = [(SIMD2(0.5, 0.5), 1000), (SIMD2(0.35, 0.4), 1000), (SIMD2(0.5, 0.5), 580)]
        var inputs: [Float] = []
        for c in cases { inputs += [c.0.x, c.0.y, c.1] }
        let out = try runProbe(context, includes: ["Atmosphere.h", "ForwardFog.h"],
                               extraParams: "texture2d<float> farS [[texture(0)]], texture2d<float> farT [[texture(1)]], texture3d<float> vol [[texture(2)]], ",
                               body: """
            for (uint i = 0; i < \(cases.count)u; ++i) {
                FWFog f = fw_fog_sample(vol, farS, farT, float2(in[3 * i], in[3 * i + 1]), float2(2.0f), in[3 * i + 2], su);
                out[2 * i] = f.scatter.r; out[2 * i + 1] = f.transmittance.r;
            }
            """, inputs: inputs, outputs: cases.count * 2, textures: [scatter, tr, volume], sceneUniforms: su)
        for (i, c) in cases.enumerated() {
            let f = (c.1 - 160) / (1000 - 160)
            let expectedT = powf(0.5, f), expectedScatter = (1 - powf(0.5, f)) / 0.5
            print("far fog at a sky edge, case \(i): transmittance \(out[2 * i + 1]) (geometry segment \(expectedT)), scatter \(out[2 * i]) (\(expectedScatter))")
            XCTAssertEqual(out[2 * i + 1], expectedT, accuracy: 0.01, "case \(i): transmittance")
            XCTAssertEqual(out[2 * i], expectedScatter, accuracy: 0.02, "case \(i): scatter")
        }
    }

    // MARK: Finding 8: frosted glass is fogged once

    /// A fully frosted clear pane in front of a uniform glowing wall, in fog, must show about the wall as seen
    /// beside it (less what the pane reflects away). The blurred scene behind the pane is already fogged; it
    /// used to be dimmed by the fog in front of the pane a second time and given that fog's light again.
    func testFrostedGlassInFogShowsTheSceneBehindItOnce() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 1
        settings.distantLights.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = Scene()
        scene.environment.clouds.coverage = 0
        scene.environment.fog.density = 0.02
        scene.environment.fog.heightFalloff = 1e-5
        scene.environment.fog.noiseAmount = 0
        let wall = scene.add(Material.emissive(name: "wall", color: SIMD3(1, 1, 1), nits: 50))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(400, 400, 0.1)).mesh(name: "wall", material: wall)),
                          transform: simd_float4x4(translation: SIMD3(0, 0, -60)))
        var frostedMaterial = Material.glass(name: "frosted", tint: SIMD3(1, 1, 1), roughness: 1)
        frostedMaterial.transmissionTint = SIMD3(1, 1, 1)
        let frosted = scene.add(frostedMaterial)
        // The pane covers the left half of the view.
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(100, 100, 0.0001)).mesh(name: "pane", material: frosted)),
                          transform: simd_float4x4(translation: SIMD3(-50, 0, -30)))
        let camera = Camera.lookingAt(eye: SIMD3(0, 0, 0), target: SIMD3(0, 0, -100))
        let size = SIMD2(128, 72)
        let target = try ImageExport.makeTarget(context: context, width: size.x, height: size.y)
        for _ in 0..<6 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let tex = renderer.resources.texture(.sceneColorHistory)
        let image = try readRGBA16Float(tex, context: context)
        func lum(_ x: Int, _ y: Int) -> Float { let p = image[y * tex.width + x]; return 0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z }
        let through = lum(size.x / 4, size.y / 2), beside = lum(size.x * 3 / 4, size.y / 2)
        print("frosted pane in fog: through \(through), beside \(beside), ratio \(through / max(beside, 1e-6))")
        XCTAssertGreaterThan(beside, 0)
        XCTAssertGreaterThan(through / beside, 0.8, "the frosted part is fogged twice")
        XCTAssertLessThan(through / beside, 1.1)
    }

    // MARK: Finding 3: forward reflections disabled

    /// A pool, a glass pane and a lamp, seen from a still camera.
    private func waterAndGlassScene() -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(40, 40)).mesh(name: "ground", material: grey)),
                          transform: simd_float4x4(translation: SIMD3(0, -1, 0)))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(2, 3, 2)).mesh(name: "block", material: grey)),
                          transform: simd_float4x4(translation: SIMD3(-3, 1.5, -6)))
        scene.add(WaterSurface(geometry: .plane(center: SIMD3(0, 0, -4), size: SIMD2(10, 8))))
        let glass = scene.add(Material.glass(name: "glass", roughness: 0.01))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(3, 2, 0.0001)).mesh(name: "pane", material: glass)),
                          transform: simd_float4x4(translation: SIMD3(2, 1, -3)))
        scene.add(AreaLight(shape: .rect(width: 1, height: 1),
                            transform: simd_float4x4(translation: SIMD3(0, 4, -5), rotation: simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))),
                            luminance: 3000, range: 30))
        return scene
    }

    /// With ForwardReflectionsPass disabled, water, glass and the city lights must not read its outputs
    /// (fw.front, fw.frontDepth, the mirror mask): they hold the last frame it ran, drawn with another jitter.
    func testForwardReflectionsDisabledPublishesThatItDidNotRun() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = waterAndGlassScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 3), target: SIMD3(0, 0, -5))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        let pass = try XCTUnwrap(renderer.pass(ForwardReflectionsPass.self))
        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        XCTAssertNotNil(renderer.resources.textureIfPresent(ForwardReflectionsPass.ranMarker), "the pass ran")

        pass.isEnabled = false
        var frames: [[SIMD4<Float>]] = []
        for i in 0..<14 {
            try renderer.render(scene: scene, camera: camera, to: target)
            renderer.waitUntilIdle()
            XCTAssertNil(renderer.resources.textureIfPresent(ForwardReflectionsPass.ranMarker), "frame \(i): marked as run")
            XCTAssertNil(renderer.resources.textureIfPresent(ForwardReflectionsPass.mirrorMarker), "frame \(i): mirror mask marked")
            if i >= 8 { frames.append(try readRGBA16Float(renderer.resources.texture(.sceneColorHistory), context: context)) }
        }
        // A still camera: once settled, the picture holds still.
        var worst: Float = 0, mean: Float = 0
        for f in frames[0] { mean += 0.2126 * f.x + 0.7152 * f.y + 0.0722 * f.z }
        mean /= Float(frames[0].count)
        for k in 1..<frames.count {
            var change: Float = 0
            for i in 0..<frames[k].count {
                let d = frames[k][i] - frames[k - 1][i]
                change += abs(0.2126 * d.x + 0.7152 * d.y + 0.0722 * d.z)
            }
            worst = max(worst, change / Float(frames[k].count) / max(mean, 1e-6))
        }
        print("forward reflections off: worst mean frame-to-frame change \(worst * 100) % of the mean")
        XCTAssertTrue(frames.allSatisfy { $0.allSatisfy(Self.isFinite) })
        XCTAssertLessThan(worst, 0.02, "the picture changes from frame to frame with the camera still")

        // Enabled again: it runs and says so.
        pass.isEnabled = true
        try renderer.render(scene: scene, camera: camera, to: target)
        renderer.waitUntilIdle()
        XCTAssertNotNil(renderer.resources.textureIfPresent(ForwardReflectionsPass.ranMarker))
    }

    // MARK: Finding 1: the panorama pass disabled

    /// A ground and a grid of bright street lamps 0.4-3 km away.
    private func cityScene() -> Scene {
        let scene = Scene()
        let ground = scene.add(Material(name: "ground", baseColor: SIMD3(0.2, 0.2, 0.2), roughness: 0.9))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20_000, 20_000)).mesh(name: "ground", material: ground)))
        var lights: [DistantLight] = []
        for row in 0..<30 {
            for col in -20...20 {
                lights.append(DistantLight(position: SIMD3(Float(col) * 40, 6, -400 - Float(row) * 90), color: SIMD3(1, 0.8, 0.6),
                                           intensity: 200_000, size: 0.3, flickerSeed: Float(row * 41 + col + 20) / 2000))
            }
        }
        scene.distantLights = lights
        return scene
    }

    /// Total luminance and luminance-weighted centroid (x) of the lights' own image after `frames` frames per camera.
    private func lightsImage(panoramaPassFrames: Int, cameras: [Camera], frames: Int,
                             starsSeen: ((Int) -> Void)? = nil) throws -> (total: Double, centroidX: Double) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.distantLights.twinkle = 0
        settings.distantLights.flickerFraction = 0
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        var frameCount = 0
        let scene = cityScene()
        let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)
        for camera in cameras {
            for _ in 0..<frames {
                // The panorama pass runs for the first `panoramaPassFrames` frames only.
                renderer.pass(DistantLightsPanoramaPass.self)?.isEnabled = frameCount < panoramaPassFrames
                frameCount += 1
                try renderer.render(scene: scene, camera: camera, to: target)
                renderer.waitUntilIdle()
                starsSeen?(renderer.pass(DistantLightsPass.self)?.statistics.stars ?? 0)
            }
        }
        let image = try distantLightsImage(renderer, context: context)
        var total = 0.0, cx = 0.0
        for (i, p) in image.pixels.enumerated() {
            let l = Double(max(0.2126 * p.x + 0.7152 * p.y + 0.0722 * p.z, 0))
            total += l
            cx += l * Double(i % image.width)
        }
        return (total, cx / max(total, 1e-12))
    }

    /// With only DistantLightsPanoramaPass disabled the lights must still be culled every frame: they follow the
    /// camera, and the diffraction-star count (reset by the cull) does not grow from frame to frame.
    func testPanoramaPassDisabledStillCullsTheLights() throws {
        let left = Camera.lookingAt(eye: SIMD3(0, 30, 0), target: SIMD3(-300, 0, -1500))
        let right = Camera.lookingAt(eye: SIMD3(0, 30, 0), target: SIMD3(300, 0, -1500))
        let on = try lightsImage(panoramaPassFrames: .max, cameras: [left, right], frames: 8)
        XCTAssertGreaterThan(on.total, 0)
        // Off from the start, and switched off after 4 frames (before the camera turns).
        for onFrames in [0, 4] {
            var stars: [Int] = []
            let off = try lightsImage(panoramaPassFrames: onFrames, cameras: [left, right], frames: 8) { stars.append($0) }
            print("panorama pass off after \(onFrames): total \(off.total), centroid \(off.centroidX); on: total \(on.total), "
                  + "centroid \(on.centroidX); stars \(stars)")
            XCTAssertEqual(off.total, on.total, accuracy: on.total * 0.05, "off after \(onFrames): the lights are drawn as with the pass on")
            XCTAssertEqual(off.centroidX, on.centroidX, accuracy: 3, "off after \(onFrames): the lights follow the camera")
            // A still camera: the star count settles and does not grow.
            let lastFrames = stars.suffix(4)
            XCTAssertEqual(lastFrames.max() ?? 0, lastFrames.min() ?? 0, "off after \(onFrames): the star count grows")
            XCTAssertLessThanOrEqual(stars.max() ?? 0, 30 * 41, "off after \(onFrames): more stars than lights")
        }
    }

    // MARK: Finding 7: the panorama splat keeps each light's energy at any sub-texel position

    /// One light 1 km away is moved across a panorama texel in quarter-texel steps; the illuminance the
    /// panorama holds (sum of radiance x texel solid angle) must not change. Point-sampling the Gaussian at
    /// sigma 0.446 texel changed it by +-8.5 %.
    func testPanoramaEnergyIsIndependentOfSubTexelPosition() throws {
        let context = try RenderContext()
        var settings = RenderSettings.low
        settings.dynamicResolution.enabled = false
        settings.distantLights.panorama = true
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        let camera = Camera.lookingAt(eye: SIMD3(0, 30, 0), target: SIMD3(0, 30, -100))
        let size = DistantLightsPass.panoramaSize
        let texelMetres = 2 * Float.pi / Float(size.x) * 1000
        var energies: [Double] = []
        for step in 0..<5 {
            let offset = Float(step) * 0.25 * texelMetres
            let scene = Scene()
            let grey = scene.add(Material(name: "grey"))
            scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(10, 10)).mesh(name: "ground", material: grey)))
            scene.environment.fog.density = 0
            scene.environment.clouds.coverage = 0
            scene.distantLights = [DistantLight(position: SIMD3(offset, 30 + 0.6 * offset, -1000), color: SIMD3(1, 1, 1),
                                                intensity: 1000, size: 0.1, flickerSeed: 0.5)]
            for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            let pano = try readRGBA16Float(renderer.resources.texture(.distantLightsPanorama), context: context)
            var e = 0.0
            for (i, p) in pano.enumerated() where p.y > 0 {
                let row = i / size.x
                let theta = (Double(row) + 0.5) / Double(size.y) * Double.pi
                e += Double(p.y) * (2 * Double.pi / Double(size.x)) * (Double.pi / Double(size.y)) * sin(theta)
            }
            energies.append(e)
        }
        print("panorama energy per quarter-texel step: \(energies)")
        let mean = energies.reduce(0, +) / Double(energies.count)
        XCTAssertGreaterThan(mean, 0)
        for e in energies { XCTAssertEqual(e, mean, accuracy: mean * 0.01, "panorama energy depends on the sub-texel position") }
    }

    // MARK: Finding 10: city lights behind the cloud deck

    private func lightsTotal(coverage: Float, camera: Camera) throws -> Double {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.distantLights.twinkle = 0
        settings.distantLights.flickerFraction = 0
        settings.distantLights.maxDistance = 200_000
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = cityScene()
        scene.environment.clouds.coverage = coverage
        scene.environment.clouds.density = 1
        scene.environment.clouds.type = 0
        scene.environment.fog.density = 0
        let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)
        for _ in 0..<6 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try distantLightsImage(renderer, context: context)
        return image.pixels.reduce(0.0) { $0 + Double(max(0.2126 * $1.x + 0.7152 * $1.y + 0.0722 * $1.z, 0)) }
    }

    /// Seen from above a dense, full deck, the city lights below it must be dimmed by the cloud; they used to be
    /// drawn at full strength on top of it. Seen from below the deck, the lights are not dimmed.
    func testCityLightsBehindTheCloudDeckAreDimmed() throws {
        let above = Camera.lookingAt(eye: SIMD3(0, 4000, 2500), target: SIMD3(0, 0, -1500))
        let clearAbove = try lightsTotal(coverage: 0, camera: above)
        let cloudyAbove = try lightsTotal(coverage: 1, camera: above)
        let below = Camera.lookingAt(eye: SIMD3(0, 30, 0), target: SIMD3(0, 0, -1500))
        let clearBelow = try lightsTotal(coverage: 0, camera: below)
        let cloudyBelow = try lightsTotal(coverage: 1, camera: below)
        print("lights through the deck: above \(cloudyAbove / clearAbove), below \(cloudyBelow / clearBelow)")
        XCTAssertGreaterThan(clearAbove, 0)
        XCTAssertLessThan(cloudyAbove / clearAbove, 0.3, "lights below the deck are drawn on top of it")
        XCTAssertEqual(cloudyBelow / clearBelow, 1, accuracy: 0.05, "lights under the deck are dimmed by cloud behind them")
    }

    /// A level line of sight inside the slab runs through cloud all the way. It used to count as clear,
    /// because it crosses no height: a light at the camera's height inside the deck shone through it.
    func testCloudDeckDimsALevelPathInsideTheSlab() throws {
        let context = try RenderContext()
        var atmo = AtmosphereParams()
        atmo.clouds = SIMD4(1, 1500, 800, 0.5)   // coverage, base, thickness, density
        // (from height, to height) of a 1 km segment: level inside, 1 mm of rise, level below, level above,
        // steep through the whole slab.
        let cases: [(Float, Float)] = [(1800, 1800), (1800, 1800.001), (1000, 1000), (3000, 3000), (1000, 3000)]
        var inputs: [Float] = []
        for c in cases { inputs += [c.0, c.1] }
        let out = try runProbe(context, includes: ["Atmosphere.h"], body: """
            for (uint i = 0; i < \(cases.count)u; ++i)
                out[i] = nf_cloud_deck_mean_transmittance(a, float3(0.0f, in[2 * i], 0.0f), float3(1000.0f, in[2 * i + 1], 0.0f));
            """, inputs: inputs, outputs: cases.count, atmosphere: atmo)
        print("cloud deck transmittance: level inside \(out[0]), 1 mm rise \(out[1]), below \(out[2]), above \(out[3]), through \(out[4])")
        XCTAssertLessThan(out[0], 1e-3, "a level path inside the slab is clear")
        XCTAssertEqual(out[0], out[1], accuracy: 1e-3, "a level path and one rising 1 mm differ")
        XCTAssertEqual(out[2], 1, "below the deck")
        XCTAssertEqual(out[3], 1, "above the deck")
        XCTAssertLessThan(out[4], 1e-3, "through the deck")
    }

    // MARK: Finding 12: work done once

    /// The fog volume and the panorama are cleared once when the fog or the lights go off, and must still be
    /// neutral (and come back) after toggling: off, on, off again.
    func testNeutralFogAndPanoramaSurviveToggling() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = cityScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 30, 0), target: SIMD3(0, 0, -1500))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        func panoramaSum() throws -> Float {
            try readRGBA16Float(renderer.resources.texture(.distantLightsPanorama), context: context).reduce(0) { $0 + $1.y }
        }
        func fogVolumeIsNeutral() throws -> Bool {
            let t = renderer.resources.texture(.fogVolume)
            let n = t.width * t.height * t.depth
            let buffer = try context.makeBuffer(length: n * 8, label: "fog readback")
            let cb = try context.makeCommandBuffer(label: "fog readback")
            let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
            blit.copy(from: t, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(),
                      sourceSize: MTLSize(width: t.width, height: t.height, depth: t.depth), to: buffer, destinationOffset: 0,
                      destinationBytesPerRow: t.width * 8, destinationBytesPerImage: t.width * t.height * 8)
            blit.endEncoding()
            cb.commit()
            cb.waitUntilCompleted()
            let p = buffer.contents().bindMemory(to: Float16.self, capacity: n * 4)
            return (0..<n).allSatisfy { p[$0 * 4] == 0 && p[$0 * 4 + 3] == 1 }
        }
        for round in 0..<2 {
            renderer.settings.volumetrics.enabled = true
            renderer.settings.distantLights.enabled = true
            for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            XCTAssertGreaterThan(try panoramaSum(), 0, "round \(round): the panorama is drawn")
            XCTAssertFalse(try fogVolumeIsNeutral(), "round \(round): the fog is integrated")
            renderer.settings.volumetrics.enabled = false
            renderer.settings.distantLights.enabled = false
            for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            XCTAssertEqual(try panoramaSum(), 0, "round \(round): the panorama is empty with the lights off")
            XCTAssertTrue(try fogVolumeIsNeutral(), "round \(round): the fog volume is neutral with the fog off")
        }
    }

    // MARK: Finding 11: cloud step count

    /// maxSteps below 12 used to hand `clamp(x, 12, maxSteps)` a lower bound above its upper bound.
    func testCloudsWithEightMaxStepsRenderFinite() throws {
        let context = try RenderContext()
        var settings = RenderSettings.low
        settings.dynamicResolution.enabled = false
        settings.clouds.maxSteps = 8
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = cloudyScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 2, 0), target: SIMD3(0, 400, -1000))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let layer = try readRGBA16Float(renderer.resources.texture(.cloudLayer), context: context)
        XCTAssertTrue(layer.allSatisfy(Self.isFinite), "cloud layer has NaN or Inf")
        XCTAssertTrue(layer.contains { $0.w < 0.99 }, "some cloud is drawn")
    }

    // MARK: Layout: the Swift mirrors of the atmosphere group's parameter blocks match Metal

    /// Evaluates integer constant expressions (`sizeof`, `__builtin_offsetof`) with the Metal compiler,
    /// in a probe file that includes `include` (a header or a pass's .metal file, whose structs live there).
    private func metalLayout(_ context: RenderContext, include: String, _ expressions: [String]) throws -> [Int] {
        let src = context.shaders.directory
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-atmolayout-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let files = try FileManager.default.contentsOfDirectory(atPath: src.path).filter { $0.hasSuffix(".h") || $0.hasSuffix(".metal") }
        for f in files { try FileManager.default.copyItem(at: src.appendingPathComponent(f), to: dir.appendingPathComponent(f)) }
        var probe = "#include <metal_stdlib>\n#include \"\(include)\"\nusing namespace metal;\n"
        probe += "kernel void layout_probe(device uint* out [[buffer(0)]], uint tid [[thread_position_in_grid]]) {\n  if (tid != 0) return;\n"
        for (i, e) in expressions.enumerated() { probe += "  out[\(i)] = uint(\(e));\n" }
        probe += "}\n"
        try probe.write(to: dir.appendingPathComponent("LayoutProbe.metal"), atomically: true, encoding: .utf8)
        let lib = try ShaderLibrary(device: context.device, directory: dir)
        let pipeline = try lib.computePipeline(file: "LayoutProbe.metal", function: "layout_probe")
        let out = try context.makeBuffer(length: max(expressions.count, 1) * 4, label: "layout probe")
        let cb = try context.makeCommandBuffer(label: "layout probe")
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        enc.setBuffer(out, offset: 0, index: 0)
        enc.dispatch(pipeline, width: 1)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = out.contents().bindMemory(to: UInt32.self, capacity: expressions.count)
        return (0..<expressions.count).map { Int(values[$0]) }
    }

    private func assertLayout(_ context: RenderContext, include: String, _ probes: [(metal: String, swift: Int)],
                              file: StaticString = #filePath, line: UInt = #line) throws {
        let values = try metalLayout(context, include: include, probes.map(\.metal))
        for (p, v) in zip(probes, values) {
            XCTAssertEqual(v, p.swift, "\(p.metal): Metal \(v) vs Swift \(p.swift)", file: file, line: line)
        }
    }

    /// Structs whose members are all 16-byte vectors: every Swift member (by name, in declaration order)
    /// must sit at the same offset in the Metal struct, and the sizes must agree.
    /// `renamed` maps Swift member names to Metal member expressions (Swift `plane0` for Metal `planes[0]`).
    private func vectorFieldProbes<T>(_ value: T, metal: String, renamed: [String: String] = [:]) -> [(metal: String, swift: Int)] {
        let labels = Mirror(reflecting: value).children.compactMap(\.label)
        return [("sizeof(\(metal))", MemoryLayout<T>.stride), ("\(labels.count) * 16", MemoryLayout<T>.stride)]
            + labels.enumerated().map { ("__builtin_offsetof(\(metal), \(renamed[$0.element] ?? $0.element))", $0.offset * 16) }
    }

    func testAtmosphereParamsLayoutMatchesMetal() throws {
        let context = try RenderContext()
        XCTAssertEqual(MemoryLayout<AtmosphereParams>.stride, AtmosphereParams.fieldCount * 16)
        XCTAssertEqual(Mirror(reflecting: AtmosphereParams()).children.count, AtmosphereParams.fieldCount)
        try assertLayout(context, include: "Atmosphere.h", vectorFieldProbes(AtmosphereParams(), metal: "AtmosphereParams"))
    }

    func testDistantLightParamsLayoutMatchesMetal() throws {
        let context = try RenderContext()
        XCTAssertEqual(MemoryLayout<DLParams>.stride, 304)
        let planes = Dictionary(uniqueKeysWithValues: (0..<6).map { ("plane\($0)", "planes[\($0)]") })
        var probes = vectorFieldProbes(DLParams(), metal: "DLParams", renamed: planes)
        probes += [
            ("sizeof(DLMirror)", MemoryLayout<DLMirror>.stride),
            ("__builtin_offsetof(DLMirror, plane)", MemoryLayout<DLMirror>.offset(of: \.plane)!),
            ("__builtin_offsetof(DLMirror, camera)", MemoryLayout<DLMirror>.offset(of: \.camera)!),
            ("__builtin_offsetof(DLMirror, frustum)", MemoryLayout<DLMirror>.offset(of: \.frustum0)!),
            ("__builtin_offsetof(DLMirror, frustum[5])", MemoryLayout<DLMirror>.offset(of: \.frustum5)!),
            ("sizeof(DLMirrors)", MemoryLayout<DLMirrors>.stride),
            ("__builtin_offsetof(DLMirrors, mirrors)", MemoryLayout<DLMirrors>.offset(of: \.mirrors)!),
            ("DL_MAX_MIRRORS", 4),
        ]
        try assertLayout(context, include: "DistantLights.metal", probes)
    }

    func testFogPassParamsLayoutMatchesMetal() throws {
        let context = try RenderContext()
        typealias P = VolumetricFogPass.PassParams
        try assertLayout(context, include: "VolumetricFog.metal", [
            ("sizeof(FogPassParams)", MemoryLayout<P>.stride),
            ("__builtin_offsetof(FogPassParams, grid)", MemoryLayout<P>.offset(of: \.grid)!),
            ("__builtin_offsetof(FogPassParams, jitter)", MemoryLayout<P>.offset(of: \.jitter)!),
            ("__builtin_offsetof(FogPassParams, sizes)", MemoryLayout<P>.offset(of: \.sizes)!),
            ("__builtin_offsetof(FogPassParams, far)", MemoryLayout<P>.offset(of: \.far)!),
        ])
    }

    func testCloudTraceParamsLayoutMatchesMetal() throws {
        let context = try RenderContext()
        typealias P = CloudPass.TraceParams
        try assertLayout(context, include: "Cloud.metal", [
            ("sizeof(CloudTraceParams)", MemoryLayout<P>.stride),
            ("__builtin_offsetof(CloudTraceParams, sizes)", MemoryLayout<P>.offset(of: \.sizes)!),
            ("__builtin_offsetof(CloudTraceParams, maxSteps)", MemoryLayout<P>.offset(of: \.maxSteps)!),
            ("__builtin_offsetof(CloudTraceParams, lightSteps)", MemoryLayout<P>.offset(of: \.lightSteps)!),
            ("__builtin_offsetof(CloudTraceParams, temporalBlend)", MemoryLayout<P>.offset(of: \.temporalBlend)!),
            ("__builtin_offsetof(CloudTraceParams, traceScale)", MemoryLayout<P>.offset(of: \.traceScale)!),
        ])
    }

    func testSkinParamsLayoutMatchesMetal() throws {
        let context = try RenderContext()
        try assertLayout(context, include: "Skin.metal", [
            ("sizeof(SkinParams)", MemoryLayout<SkinParams>.stride),
            ("__builtin_offsetof(SkinParams, misc)", MemoryLayout<SkinParams>.offset(of: \.misc)!),
            ("sizeof(SkinDraw)", MemoryLayout<SkinDraw>.stride),
            ("__builtin_offsetof(SkinDraw, draw)", MemoryLayout<SkinDraw>.offset(of: \.draw)!),
            ("__builtin_offsetof(SkinDraw, width)", MemoryLayout<SkinDraw>.offset(of: \.width)!),
        ])
    }
}
