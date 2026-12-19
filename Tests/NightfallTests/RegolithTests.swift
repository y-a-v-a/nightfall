import XCTest
import Metal
import simd
@testable import Nightfall

/// Compiles a one-thread kernel `body` (reads `in`, writes `out`, `su` = the scene uniforms)
/// against the renderer's own shader sources with the runtime options (fast math) and returns
/// `outputs` floats. Same idea as AtmosphereReviewFixTests.runProbe.
func runShaderProbe(_ context: RenderContext, includes: [String], prelude: String = "", body: String,
                    inputs: [Float] = [], outputs: Int, sceneUniforms: NFSceneUniforms = NFSceneUniforms()) throws -> [Float] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nf-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let src = context.shaders.directory
    for f in try FileManager.default.contentsOfDirectory(atPath: src.path) where f.hasSuffix(".h") || f.hasSuffix(".metal") {
        try FileManager.default.copyItem(at: src.appendingPathComponent(f), to: dir.appendingPathComponent(f))
    }
    var s = "#include <metal_stdlib>\nusing namespace metal;\n"
    for i in includes { s += "#include \"\(i)\"\n" }
    s += prelude + "\n"
    s += "kernel void probe_main(device const float* in [[buffer(20)]], device float* out [[buffer(21)]],\n"
    s += "                       constant NFSceneUniforms& su [[buffer(23)]], uint tid [[thread_position_in_grid]]) {\n"
    s += "  if (tid != 0) return;\n" + body + "\n}\n"
    try s.write(to: dir.appendingPathComponent("probe_main.metal"), atomically: true, encoding: .utf8)
    let lib = try ShaderLibrary(device: context.device, directory: dir)
    let pipeline = try lib.computePipeline(file: "probe_main.metal", function: "probe_main")
    let inBuffer = try context.makeBuffer(length: max(inputs.count, 1) * 4, label: "probe.in")
    if !inputs.isEmpty { inputs.withUnsafeBytes { inBuffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) } }
    let outBuffer = try context.makeBuffer(length: max(outputs, 1) * 4, label: "probe.out")
    let cb = try context.makeCommandBuffer(label: "probe")
    let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
    enc.setBuffer(inBuffer, offset: 0, index: 20)
    enc.setBuffer(outBuffer, offset: 0, index: 21)
    var su = sceneUniforms
    enc.setBytes(&su, length: MemoryLayout<NFSceneUniforms>.stride, index: 23)
    enc.dispatch(pipeline, width: 1)
    enc.endEncoding()
    cb.commit()
    cb.waitUntilCompleted()
    let p = outBuffer.contents().bindMemory(to: Float.self, capacity: outputs)
    return (0..<outputs).map { p[$0] }
}

/// ShadingModel.regolith (BRDF.h nf_regolith_factor): energy, opposition surge, the flat full moon,
/// and that the rasterised and the ray-traced paths light it the same way.
final class RegolithTests: XCTestCase {
    func testShadingModelIdsAgree() throws {
        let context = try RenderContext()
        let out = try runShaderProbe(context, includes: ["ShaderTypes.h"], body: "out[0] = float(NFShadingModelRegolith);", outputs: 1)
        XCTAssertEqual(ShadingModel.regolith.rawValue, 6)
        XCTAssertEqual(out[0], Float(ShadingModel.regolith.rawValue))
    }

    /// Directional-hemispherical reflectance of a white (baseColor 1) regolith, integrated on the
    /// GPU over the outgoing hemisphere, at incidences 0-89 degrees: never above 1 (energy is
    /// conserved for baseColor <= 1) and within 2 % of it (baseColor is the albedo).
    func testEnergyIsConservedAtEveryIncidence() throws {
        let context = try RenderContext()
        let angles: [Float] = [0, 15, 30, 45, 60, 70, 80, 85, 89]
        let out = try runShaderProbe(context, includes: ["BRDF.h"], body: """
          const uint nT = 256u, nP = 512u;
          for (uint k = 0u; k < \(angles.count)u; ++k) {
            float ti = in[k] * (NF_PI / 180.0f);
            float3 L = float3(sin(ti), cos(ti), 0.0f), N = float3(0.0f, 1.0f, 0.0f);
            float sum = 0.0f;
            for (uint i = 0u; i < nT; ++i) {
              float mu = (float(i) + 0.5f) / float(nT);          // uniform in cos(theta): d omega = dmu dphi
              float st = sqrt(1.0f - mu * mu);
              for (uint j = 0u; j < nP; ++j) {
                float ph = (float(j) + 0.5f) / float(nP) * 2.0f * NF_PI;
                float3 V = float3(st * cos(ph), mu, st * sin(ph));
                sum += nf_regolith_brdf(float3(1.0f), N, L, V).x * mu;
              }
            }
            out[k] = sum * (1.0f / float(nT)) * (2.0f * NF_PI / float(nP));
          }
        """, inputs: angles, outputs: angles.count)
        for (a, r) in zip(angles, out) {
            XCTAssertLessThanOrEqual(r, 1.0 + 2e-3, "incidence \(a): reflects \(r) of the light")
            XCTAssertGreaterThan(r, 0.98, "incidence \(a): reflects only \(r) of the light")
        }
    }

    /// The opposition surge: light and view 30 degrees off the normal, phase 0 against phase 20
    /// degrees (same incidence and emission angles). Designed value 2.372: (1 + B0)/(1 + B(20)) = 1.59
    /// for the shadow hiding, times the backscatter lobe (1.08), the lunar-Lambert weight (1.05) and
    /// the narrow coherent peak (1 + C0)/(1 + C(20)) = 1.32.
    func testOppositionPeak() throws {
        let context = try RenderContext()
        let out = try runShaderProbe(context, includes: ["BRDF.h"], body: """
          float t = 30.0f * (NF_PI / 180.0f);
          float3 N = float3(0.0f, 1.0f, 0.0f), L = float3(sin(t), cos(t), 0.0f);
          // Same polar angle, azimuth so that the angle between L and V is 20 degrees.
          float cphi = (cos(20.0f * NF_PI / 180.0f) - cos(t) * cos(t)) / (sin(t) * sin(t));
          float sphi = sqrt(1.0f - cphi * cphi);
          float3 V20 = float3(sin(t) * cphi, cos(t), sin(t) * sphi);
          out[0] = nf_regolith_factor(N, L, L);
          out[1] = nf_regolith_factor(N, L, V20);
          out[2] = acos(dot(L, V20)) * 180.0f / NF_PI;
        """, outputs: 3)
        XCTAssertEqual(out[2], 20, accuracy: 0.05)
        XCTAssertEqual(out[0] / out[1], 2.372, accuracy: 0.01)
    }

    /// A full moon looks flat: lit from the viewer, a flat disc's limb is nearly as bright as its
    /// centre (Lambert: limb/centre = mu0). At mu0 = mu = 0.1 (84 degrees out) Lambert gives 0.1.
    func testFullMoonIsFlat() throws {
        let context = try RenderContext()
        let out = try runShaderProbe(context, includes: ["BRDF.h"], body: """
          float3 N = float3(0.0f, 1.0f, 0.0f);
          float3 centre = N;
          float m = 0.1f;
          float3 limb = float3(sqrt(1.0f - m * m), m, 0.0f);
          // Radiance ∝ f_r * mu0, viewer and light together (phase 0).
          out[0] = nf_regolith_factor(N, centre, centre) * 1.0f;
          out[1] = nf_regolith_factor(N, limb, limb) * m;
        """, outputs: 2)
        let ratio = out[1] / out[0]
        XCTAssertGreaterThan(ratio, 0.85, "limb/centre \(ratio)")
        XCTAssertLessThan(ratio, 1.15, "limb/centre \(ratio)")
        XCTAssertGreaterThan(ratio, 5 * 0.1, "well above Lambert's 0.1")
    }

    /// The rasterised path (AreaLights.h nf_eval_moon times the regolith factor, as
    /// DeferredLighting.metal does) and the ray-traced hit path (HitLighting.h: the directional
    /// sample's irradiance, rt_simplified_diffuse / pi, times the same factor) give the same
    /// radiance for the same point, light and viewer, over a sweep of geometries.
    func testDeferredAndHitLightingAgree() throws {
        let context = try RenderContext()
        var su = NFSceneUniforms()
        let sun = simd_normalize(SIMD3<Float>(0.3, 0.24, -0.9))
        su.directionalLight = SIMD4(sun, 128_000)
        su.directionalColor = SIMD4(1, 0.98, 0.95, 0.00465)
        let out = try runShaderProbe(context, includes: ["AreaLights.h", "HitLighting.h"], body: """
          float3 albedo = float3(0.12f, 0.11f, 0.10f);
          float3 L = su.directionalLight.xyz;
          for (uint k = 0u; k < 16u; ++k) {
            float a = float(k) * 0.39f, b = float(k) * 0.17f;
            float3 N = normalize(float3(sin(a) * 0.2f, 1.0f, -cos(b) * 0.2f));
            float3 V = normalize(float3(cos(a), 0.2f + 0.05f * float(k), sin(a)));
            // Deferred (DeferredLighting.metal, metallic forced to 0 for regolith).
            NFLightSample m = nf_eval_moon(su, N, V, albedo, float3(0.04f), 1.0f);
            float deferred = m.diffuse.y * nf_regolith_factor(N, L, V);
            // Hit (HitLighting.h rt_shade_hit, the directional sample, unshadowed, no cache).
            float3 Ed = su.directionalColor.rgb * su.directionalLight.w * max(dot(N, L), 0.0f);
            float hit = (rt_simplified_diffuse(albedo, 0.0f) * NF_INV_PI * Ed * nf_regolith_factor(N, L, V)).y;
            out[2u * k] = deferred;
            out[2u * k + 1u] = hit;
          }
        """, outputs: 32, sceneUniforms: su)
        for k in 0..<16 {
            let d = out[2 * k], h = out[2 * k + 1]
            XCTAssertGreaterThan(d, 0, "geometry \(k)")
            XCTAssertEqual(d / h, 1, accuracy: 1e-3, "geometry \(k): deferred \(d), hit \(h)")
        }
    }
}
