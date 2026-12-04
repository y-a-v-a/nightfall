import XCTest
import Metal
import simd
import Nightfall

/// The presentation chain: colour maths on the CPU, and every temporal / post path through the GPU.
final class PresentationTests: XCTestCase {
    // MARK: Colour maths

    func testToneCurveIsMonotonicAndSpansZeroToOne() {
        for (contrast, shoulder) in [(Float(1), Float(1)), (1.4, 0.7), (0.7, 1.5)] {
            let curve = ColorGrading.toneCurve(contrast: contrast, shoulder: shoulder)
            XCTAssertEqual(curve.evaluate(0), 0, accuracy: 0.01)
            XCTAssertEqual(curve.evaluate(1), 1, accuracy: 0.01)
            var last = -Float.infinity
            for i in 0...100 {
                let y = curve.evaluate(Float(i) / 100)
                XCTAssertGreaterThanOrEqual(y, last - 1e-5, "curve must not go down")
                last = y
            }
        }
    }

    func testWhiteBalanceIsIdentityAtD65() {
        let m = ColorGrading.whiteBalanceMatrix(kelvin: 6500, tint: 0)
        let white = m * SIMD3<Float>(1, 1, 1)
        XCTAssertEqual(white.x, 1, accuracy: 0.02)
        XCTAssertEqual(white.y, 1, accuracy: 0.02)
        XCTAssertEqual(white.z, 1, accuracy: 0.02)
        // Warmer setting (lower K) makes the image cooler: blue up relative to red.
        let warm = ColorGrading.whiteBalanceMatrix(kelvin: 3200, tint: 0) * SIMD3<Float>(1, 1, 1)
        XCTAssertGreaterThan(warm.z, warm.x)
    }

    func testNeutralLUTIsIdentityAndNightFilmKeepsBlack() {
        let n = 32
        let neutral = ColorGrading.lut(.neutral, size: n)
        XCTAssertEqual(neutral.count, n * n * n)
        for (i, v) in neutral.enumerated() where i % 97 == 0 {
            let expected = SIMD3(Float(i % n), Float((i / n) % n), Float(i / (n * n))) / Float(n - 1)
            XCTAssertEqual(simd_length(SIMD3(v.x, v.y, v.z) - expected), 0, accuracy: 1e-4)
        }
        let film = ColorGrading.lut(.nightFilm, size: n)
        XCTAssertLessThan(simd_length(SIMD3(film[0].x, film[0].y, film[0].z)), 0.01, "black stays black")
    }

    func testSpikeCountFollowsBlades() {
        XCTAssertEqual(LensPass.spikeCount(blades: 0), 0)
        XCTAssertEqual(LensPass.spikeCount(blades: 6), 6)
        XCTAssertEqual(LensPass.spikeCount(blades: 5), 10)
        XCTAssertEqual(LensPass.spikeCount(blades: 8), 8)
    }

    func testBloomWeightsConserveEnergyAndFavourTheCore() {
        let w = BloomPass.levelWeights(count: 7, tail: 2.6)
        XCTAssertEqual(w.reduce(0, +), 1, accuracy: 1e-4)
        XCTAssertGreaterThan(w[0], w[w.count - 1], "tight core, long but weaker tail")
    }

    func testApertureKernelStaysInsideTheUnitDisc() {
        let k = DepthOfFieldPass.apertureKernel(blades: 6, rotationDegrees: 15, roundness: 0)
        XCTAssertEqual(k.count, 61)
        for o in k { XCTAssertLessThanOrEqual(simd_length(o), 1.0001) }
        // A hexagon's corners reach 1; its edge midpoints only cos(30°).
        XCTAssertLessThan(k.map { simd_length($0) }.filter { $0 > 0.99 }.count, 24)
    }

    // MARK: GPU paths

    private func makeScene() -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        let lamp = scene.add(Material.emissive(name: "lamp", color: SIMD3(1, 0.8, 0.6), nits: 50000))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "ground", material: grey)))
        scene.addInstance(of: scene.add(MeshBuilder.sphere(radius: 0.05).mesh(name: "lamp", material: lamp)),
                          transform: simd_float4x4(translation: SIMD3(0, 1.5, -4)))
        scene.add(AreaLight(shape: .rect(width: 1, height: 1),
                            transform: simd_float4x4(translation: SIMD3(0, 3, 1), rotation: simd_quatf(angle: -.pi / 2, axis: SIMD3(1, 0, 0))),
                            luminance: 2000, range: 20))
        return scene
    }

    private func render(_ configure: (inout RenderSettings) -> Void, format: MTLPixelFormat = .rgba8Unorm_srgb,
                        frames: Int = 4) throws -> (MTLTexture, RenderContext) {
        let context = try RenderContext()
        var settings = RenderSettings.high
        configure(&settings)
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 3), target: SIMD3(0, 1, -4))
        camera.iso = 400
        let target = try ImageExport.makeTarget(context: context, width: 192, height: 108, format: format)
        for _ in 0..<frames { try renderer.render(scene: makeScene(), camera: camera, to: target) }
        renderer.waitUntilIdle()
        return (target, context)
    }

    private func meanLuma(_ image: ImageExport.Image) -> Double {
        var sum = 0.0
        for i in stride(from: 0, to: image.pixels.count, by: 4) {
            sum += 0.2126 * Double(image.pixels[i]) + 0.7152 * Double(image.pixels[i + 1]) + 0.0722 * Double(image.pixels[i + 2])
        }
        return sum / Double(image.pixels.count / 4)
    }

    func testEveryTemporalPathAndPostOptionRenders() throws {
        let variants: [(String, (inout RenderSettings) -> Void)] = [
            ("taa", { $0.upscaling.mode = .taa }),
            ("metalFX", { $0.upscaling.mode = .metalFX }),
            ("native", { $0.upscaling.mode = .native }),
            ("dof", { $0.post.depthOfField = true; $0.post.apertureBlades = 5 }),
            ("aces+auto", { $0.post.toneMapper = .aces; $0.post.autoExposure = true }),
            ("no bloom/lens", { $0.post.bloom = false; $0.post.lens = false; $0.post.gradeIntensity = 0 }),
            ("anamorphic+ca", { $0.post.anamorphicStreak = 1; $0.post.chromaticAberration = 1; $0.post.distortion = 0.1 }),
        ]
        var means: [String: Double] = [:]
        for (name, configure) in variants {
            let (target, context) = try render(configure)
            let mean = meanLuma(try ImageExport.read(target, context: context))
            XCTAssertGreaterThan(mean, 2, "\(name): image is black")
            XCTAssertLessThan(mean, 250, "\(name): image is white")
            means[name] = mean
        }
        // The temporal paths must agree on overall brightness (no exposure or energy mistakes).
        let taa = means["taa"]!, mfx = means["metalFX"]!, native = means["native"]!
        XCTAssertEqual(mfx / taa, 1, accuracy: 0.15)
        XCTAssertEqual(native / taa, 1, accuracy: 0.15)
    }

    func testEDRTargetGetsValuesAboveSDRWhite() throws {
        let (target, context) = try render({ $0.post.edr = true; $0.post.edrHeadroom = 4 }, format: .rgba16Float)
        // Read back the half-float target.
        let w = target.width, h = target.height, rowBytes = w * 8
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "EDR readback")
        let cb = try context.makeCommandBuffer(label: "EDR readback")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float16.self), count: w * h * 4)
        var maxValue: Float = 0, minValue: Float = .infinity
        for i in stride(from: 0, to: values.count, by: 4) {
            let v = Float(max(values[i], values[i + 1], values[i + 2]))
            XCTAssertTrue(v.isFinite)
            maxValue = max(maxValue, v)
            minValue = min(minValue, v)
        }
        XCTAssertGreaterThan(maxValue, 1.2, "the lamp should use the EDR headroom")
        XCTAssertLessThanOrEqual(maxValue, 4.01, "never above the headroom")
        XCTAssertGreaterThanOrEqual(minValue, 0)
    }
}
