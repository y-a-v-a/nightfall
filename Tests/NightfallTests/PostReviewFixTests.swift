import XCTest
import Metal
import MetalFX
import simd
@testable import Nightfall

// MARK: - Harness

/// Replaces an image in the post chain with a known one: copies a CPU-made
/// rgba16Float image (output size) into `postColor` every frame. Inserted into
/// the default pass list in front of a chosen pass.
final class KnownImagePass: RenderPass {
    let name = "KnownImage"
    var isEnabled = true
    /// Scene-linear colour (nits) of each output pixel, row-major.
    var image: (_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> SIMD3<Float>
    private var source: MTLTexture?

    init(_ image: @escaping (_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> SIMD3<Float>) { self.image = image }

    func resize(context: RenderContext, resources: FrameResources) throws {}

    /// Rebuilds the source on the next frame (after `image` changed).
    func invalidate() { source = nil }

    func execute(frame: FrameContext) throws {
        let size = frame.outputSize
        if source == nil || source!.width != size.x || source!.height != size.y {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: size.x, height: size.y, mipmapped: false)
            d.usage = [.shaderRead]
            d.storageMode = .shared
            let t = try XCTUnwrap(frame.device.makeTexture(descriptor: d))
            var halfs = [Float16](repeating: 1, count: size.x * size.y * 4)
            for y in 0..<size.y {
                for x in 0..<size.x {
                    let c = image(x, y, size.x, size.y)
                    let i = (y * size.x + x) * 4
                    halfs[i] = Float16(c.x); halfs[i + 1] = Float16(c.y); halfs[i + 2] = Float16(c.z)
                }
            }
            halfs.withUnsafeBytes { raw in
                t.replace(region: MTLRegionMake2D(0, 0, size.x, size.y), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: size.x * 8)
            }
            source = t
        }
        let blit = try frame.makeBlitEncoder("knownImage")
        blit.copy(from: source!, to: frame.resources.texture(.postColor))
        blit.endEncoding()
    }
}

enum PostHarness {
    /// A renderer whose post chain sees `pass`'s image as postColor, from the pass `before` on.
    static func renderer<T: RenderPass>(context: RenderContext, settings: RenderSettings, inject pass: RenderPass,
                                        before: T.Type) throws -> Renderer {
        var passes = try Renderer.makeDefaultPasses(context: context)
        let index = try XCTUnwrap(passes.firstIndex { $0 is T })
        passes.insert(pass, at: index)
        let renderer = try Renderer(context: context, settings: settings, passes: passes)
        renderer.fixedTimeStep = 1.0 / 60.0
        return renderer
    }

    /// Settings with every display-side effect that is not under test turned off.
    static func plainSettings() -> RenderSettings {
        var s = RenderSettings.high
        s.dynamicResolution.enabled = false
        s.post.bloom = false
        s.post.lens = false
        s.post.vignette = 0
        s.post.grain = 0
        s.post.dither = false
        s.post.gradeIntensity = 0
        s.upscaling.sharpness = 0
        return s
    }

    /// A dim grey floor: the scene's own picture does not matter where `KnownImagePass` replaces it.
    static func emptyScene() -> Scene {
        let scene = Scene()
        let grey = scene.add(Material(name: "grey", baseColor: SIMD3(0.5, 0.5, 0.5), roughness: 0.6))
        scene.addInstance(of: scene.add(MeshBuilder.plane(size: SIMD2(20, 20)).mesh(name: "ground", material: grey)))
        scene.environment.fog.density = 0
        return scene
    }

    /// One context for the whole test run (shader compilation is the slow part).
    static let sharedContext: RenderContext? = try? RenderContext()
    static func context() throws -> RenderContext { try XCTUnwrap(sharedContext) }

    static func camera() -> Camera {
        var c = Camera.lookingAt(eye: SIMD3(0, 1, 0), target: SIMD3(0, 1, -10))
        c.iso = 400
        return c
    }

    /// Reads an rgba16Float texture as floats (rgba, row-major).
    static func readFloats(_ texture: MTLTexture, context: RenderContext) throws -> [Float] {
        let w = texture.width, h = texture.height, rowBytes = w * 8
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: texture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float16.self), count: w * h * 4)
        return values.map { Float($0) }
    }

    static func srgbToLinear(_ v: Float) -> Float { ColorMath.srgbToLinear(v) }
}

// MARK: - Output: middle grey in SDR and EDR

final class OutputMiddleGreyTests: XCTestCase {
    /// Display-linear colour (1 = SDR white) of a uniform scene colour that exposes to `exposed`.
    private func displayLinear(exposed: SIMD3<Float>, configure: (inout RenderSettings) -> Void) throws -> SIMD3<Float> {
        let context = try PostHarness.context()
        var settings = PostHarness.plainSettings()
        configure(&settings)
        let camera = PostHarness.camera()
        let nits = exposed / camera.exposure
        let renderer = try PostHarness.renderer(context: context, settings: settings, inject: KnownImagePass { _, _, _, _ in nits },
                                                before: OutputPass.self)
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36, format: .rgba16Float)
        for _ in 0..<2 { try renderer.render(scene: PostHarness.emptyScene(), camera: camera, to: target) }
        renderer.waitUntilIdle()
        let v = try PostHarness.readFloats(target, context: context)
        let i = (18 * 64 + 32) * 4
        let c = SIMD3(v[i], v[i + 1], v[i + 2])
        // SDR float targets get sRGB-encoded values; EDR gets linear.
        return settings.post.edr ? c : SIMD3(PostHarness.srgbToLinear(c.x), PostHarness.srgbToLinear(c.y), PostHarness.srgbToLinear(c.z))
    }

    /// Middle grey lands at the same absolute display level in SDR and in EDR (headroom 4), for
    /// every tone mapper, with and without the night-film grade. ACES in EDR used to come out
    /// at four times the SDR level (two stops over), and the EDR grade treated mid-tones as shadow.
    func testMiddleGreyIsTheSameInSDRAndEDR() throws {
        for mapper in [RenderSettings.Post.ToneMapper.agx, .aces, .clamp] {
            for grade: Float in [0, 1] {
                for exposed: Float in [0.18, 0.05] {
                    let e = SIMD3<Float>(repeating: exposed)
                    let sdr = try displayLinear(exposed: e) { $0.post.toneMapper = mapper; $0.post.gradeIntensity = grade }
                    let edr = try displayLinear(exposed: e) {
                        $0.post.toneMapper = mapper; $0.post.gradeIntensity = grade
                        $0.post.edr = true; $0.post.edrHeadroom = 4
                    }
                    let what = "\(mapper) grade \(grade) exposed \(exposed): SDR \(sdr) EDR \(edr)"
                    XCTAssertGreaterThan(sdr.y, 0.01, what)
                    // AgX's EDR curve differs from SDR away from middle grey (it is solved for the headroom).
                    let tolerance: Float = mapper == .agx && exposed != 0.18 ? 0.12 : 0.03
                    for k in 0..<3 { XCTAssertEqual(edr[k] / sdr[k], 1, accuracy: tolerance, what) }
                }
            }
        }
    }
}

// MARK: - Exposure and TAA history: one bad frame must not stay

/// Overwrites the exposure buffer once (byte pattern), just before the temporal resolve reads it.
final class ExposurePoisonPass: RenderPass {
    let name = "ExposurePoison"
    var isEnabled = true
    var pattern: UInt8?
    func resize(context: RenderContext, resources: FrameResources) throws {}
    func execute(frame: FrameContext) throws {
        guard let pattern else { return }
        self.pattern = nil
        let blit = try frame.makeBlitEncoder("poison")
        blit.fill(buffer: frame.resources.buffer(.exposure), range: 0..<MemoryLayout<NFExposure>.stride, value: pattern)
        blit.endEncoding()
    }
}

final class ExposureHardeningTests: XCTestCase {
    func testCameraExposureIsFiniteForInvalidSettings() {
        var bad: [Camera] = []
        let settings: [(Float, Float, Float)] = [(0, 1 / 30, 1600), (2, -1, 1600), (2, 1 / 30, -100), (.nan, 1 / 30, 1600),
                                                 (2, 0, 1600), (2, 1 / 30, 0), (.infinity, .infinity, .infinity), (-2, -1, -1)]
        for (n, t, s) in settings {
            var c = Camera()
            c.aperture = n; c.shutter = t; c.iso = s
            bad.append(c)
        }
        var nanCompensation = Camera()
        nanCompensation.exposureCompensation = .nan
        bad.append(nanCompensation)
        for c in bad {
            XCTAssertTrue(c.ev100.isFinite, "\(c.aperture) \(c.shutter) \(c.iso)")
            XCTAssertTrue(c.exposure.isFinite && c.exposure > 0, "\(c.aperture) \(c.shutter) \(c.iso)")
            XCTAssertTrue(c.circleOfConfusion(distance: 3).isFinite)
        }
        // Valid settings are unchanged.
        let ok = Camera()
        XCTAssertEqual(ok.ev100, log2(Float(2 * 2) / (1 / 30.0) * 100 / 1600), accuracy: 1e-4)
        XCTAssertEqual(Exposure.exposure(ev100: .nan), Exposure.exposure(ev100: 0))
    }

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

    /// Renders 40 frames with one bad frame at frame 10; returns the final image and the history weights.
    private func run(badFrame: (inout Camera, ExposurePoisonPass) -> Void) throws -> (pixels: [UInt8], weights: [Float]) {
        let context = try PostHarness.context()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.post.grain = 0
        settings.post.dither = false
        let poison = ExposurePoisonPass()
        let renderer = try PostHarness.renderer(context: context, settings: settings, inject: poison, before: TemporalResolvePass.self)
        let scene = makeScene()
        let good = Camera.lookingAt(eye: SIMD3(0, 1.5, 3), target: SIMD3(0, 1, -4))
        let target = try ImageExport.makeTarget(context: context, width: 128, height: 72)
        for i in 0..<40 {
            var camera = good
            if i == 10 { badFrame(&camera, poison) }
            try renderer.render(scene: scene, camera: camera, to: target)
        }
        renderer.waitUntilIdle()
        // The history pair has been swapped: last frame's resolve is the history now.
        let resolved = try PostHarness.readFloats(renderer.resources.texture(.sceneColorHistory), context: context)
        let weights = stride(from: 3, to: resolved.count, by: 4).map { resolved[$0] }
        return (try ImageExport.read(target, context: context).pixels, weights)
    }

    /// One frame of an exposure that is inf, NaN or absurd (camera.aperture = 0, a poisoned exposure
    /// buffer) used to be able to leave NaN in the TAA history's sample weight for good. Thirty frames
    /// later the picture must be back to what it is without the bad frame.
    func testHistoryRecoversAfterOneBadExposureFrame() throws {
        let reference = try run { _, _ in }
        let maxWeight = 1 / RenderSettings.high.upscaling.taaMinBlend
        let cases: [(String, (inout Camera, ExposurePoisonPass) -> Void)] = [
            ("aperture 0", { c, _ in c.aperture = 0 }),
            ("negative shutter", { c, _ in c.shutter = -1 }),
            ("NaN exposure buffer", { _, p in p.pattern = 0xFF }),
            ("huge exposure buffer", { _, p in p.pattern = 0x7F }),
        ]
        for (name, bad) in cases {
            let r = try run(badFrame: bad)
            let broken = r.weights.filter { !($0.isFinite && $0 >= 0 && $0 <= maxWeight + 0.01) }
            XCTAssertEqual(broken.count, 0, "\(name): history weights out of range, e.g. \(broken.prefix(3))")
            var diff = 0.0
            for i in 0..<r.pixels.count where i % 4 != 3 { diff += abs(Double(r.pixels[i]) - Double(reference.pixels[i])) }
            diff /= Double(r.pixels.count * 3 / 4)
            XCTAssertLessThan(diff, 1.5, "\(name): the picture did not recover")
        }
    }
}

// MARK: - Depth of field: circle of confusion

final class DepthOfFieldCoCTests: XCTestCase {
    /// The blur disc is measured against the height of the image on the sensor. A 16:9 image on a
    /// 36 × 24 mm sensor fits the width and is 20.25 mm tall; dividing by the full 24 mm made the
    /// bokeh 15.6 % too small. A 4:3 image fits the height and uses all 24 mm.
    func testCoCUsesTheProjectedImageHeight() {
        var camera = Camera()
        camera.focalLength = 50
        camera.aperture = 1.4
        camera.focusDistance = 2
        for (size, heightMM) in [(SIMD2(1920, 1080), Float(20.25)), (SIMD2(1440, 1080), Float(24))] {
            let aspect = Float(size.x) / Float(size.y)
            XCTAssertEqual(camera.imageHeight(aspect: aspect), heightMM, accuracy: 1e-4)
            XCTAssertEqual(2 * camera.focalLength * tan(camera.verticalFOV(aspect: aspect) / 2), heightMM, accuracy: 1e-3)
            let scale = DepthOfFieldPass.cocScale(camera: camera, outputSize: size)
            for d: Float in [0.7, 5, 1000] {
                // Radius in half-res pixels = diameter (mm) / image height (mm) · output height / 2 / 2.
                let expected = camera.circleOfConfusion(distance: d) / heightMM * Float(size.y) * 0.25
                XCTAssertEqual(scale * abs(1 - camera.focusDistance / d), expected, accuracy: expected * 1e-3, "\(size) at \(d) m")
            }
        }
    }
}

// MARK: - Depth of field: the matte must not flicker with the jitter

/// Sharp bars in focus in front of a far, strongly blurred wall, still camera. The depth of field
/// decides per output pixel how much of the blurred background replaces the sharp image. That
/// decision read this frame's jittered render-size depth after the temporal resolve, so along the
/// silhouettes it moved by up to half a render pixel on the 8-frame jitter cycle and the edges
/// flickered (the same failure FarExposureStabilityTests guards against for the double exposure).
final class DepthOfFieldStabilityTests: XCTestCase {
    private static let size = SIMD2(320, 180)

    /// Mean flicker (second difference in time, 8-bit luma) over the edge pixels, and the number of edge pixels.
    private func measure(depthOfField: Bool) throws -> (flicker: Double, edges: Int) {
        let context = try PostHarness.context()
        var settings = RenderSettings.high
        settings.dynamicResolution.enabled = false
        settings.upscaling.renderScale = 0.4
        settings.post.depthOfField = depthOfField
        settings.post.maxBokehRadius = 0.05
        settings.post.grain = 0
        settings.post.dither = false
        settings.post.bloom = false
        settings.post.lens = false
        settings.post.vignette = 0
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0

        // A glowing wall 1 km away, and thin dark bars 4 m in front of the camera, in focus.
        let scene = Scene()
        let wall = scene.add(Material.emissive(name: "wall", color: SIMD3(1, 1, 1), nits: 2))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(4000, 4000, 1), center: SIMD3(0, 0, -1000))
            .mesh(name: "wall", material: wall)))
        let frame = scene.add(Material(name: "frame", baseColor: SIMD3(0.02, 0.02, 0.02), roughness: 0.9))
        for i in -3...3 {
            scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(0.013, 4, 0.05), center: SIMD3(Float(i) * 0.37 + 0.011, 0, -4))
                .mesh(name: "bar\(i)", material: frame)))
        }
        scene.environment.fog.density = 0
        var camera = Camera.lookingAt(eye: SIMD3(0, 0, 0), target: SIMD3(0, 0, -10))
        camera.focalLength = 50
        camera.aperture = 1.4
        camera.focusDistance = 4
        let target = try ImageExport.makeTarget(context: context, width: Self.size.x, height: Self.size.y)

        var lumas: [[Double]] = []
        for i in 0..<40 {
            try renderer.render(scene: scene, camera: camera, to: target)
            guard i >= 24 else { continue }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            var y = [Double](repeating: 0, count: image.width * image.height)
            for k in 0..<y.count {
                let r = Double(image.pixels[4 * k]), g = Double(image.pixels[4 * k + 1]), b = Double(image.pixels[4 * k + 2])
                y[k] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
            lumas.append(y)
        }
        // Edge pixels: those that differ from the wall's level in the last frame (the bars and their edges).
        let last = lumas[lumas.count - 1]
        let level = last.sorted()[last.count / 2]
        var sum = 0.0, count = 0, edges = 0
        for k in 0..<last.count where abs(last[k] - level) > 2 {
            for t in 2..<lumas.count { sum += 0.5 * abs(lumas[t][k] - 2 * lumas[t - 1][k] + lumas[t - 2][k]) }
            count += lumas.count - 2
            edges += 1
        }
        return (count > 0 ? sum / Double(count) : 0, edges)
    }

    /// The far field is gathered with its own radius. It used the near field's reach as well, so a
    /// slightly blurred background next to a strongly blurred foreground (within the foreground's
    /// tile reach, outside its blur disc) got one centre tap at a coarse mip: fine background detail
    /// was smeared away in 16-pixel tiles around the foreground. Away from the foreground's disc, the
    /// background must look the same with or without the foreground.
    func testFarFieldIsNotSizedByTheNearField() throws {
        func render(foreground: Bool) throws -> [Double] {
            let context = try PostHarness.context()
            var settings = PostHarness.plainSettings()
            settings.post.depthOfField = true
            settings.post.maxBokehRadius = 0.2
            settings.post.bokehCatsEye = 0
            let renderer = try Renderer(context: context, settings: settings)
            renderer.fixedTimeStep = 1.0 / 60.0
            let scene = Scene()
            // Bright stripes (0.1 m wide, 0.2 m period: about 4.4 output pixels) on a dark wall 20 m away.
            let dark = scene.add(Material(name: "dark", baseColor: SIMD3(0.02, 0.02, 0.02), roughness: 0.9))
            scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(100, 100, 1), center: SIMD3(0, 0, -20.6))
                .mesh(name: "wall", material: dark)))
            let glow = scene.add(Material.emissive(name: "glow", color: SIMD3(1, 1, 1), nits: 6))
            for i in -40...40 {
                scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(0.1, 20, 0.1), center: SIMD3(Float(i) * 0.2, 0, -20))
                    .mesh(name: "stripe\(i)", material: glow)))
            }
            if foreground {
                scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(1, 4, 0.05), center: SIMD3(-0.6, 0, -0.6))
                    .mesh(name: "near", material: dark)))
            }
            scene.environment.fog.density = 0
            var camera = Camera.lookingAt(eye: SIMD3(0, 0, 0), target: SIMD3(0, 0, -10))
            camera.focalLength = 50
            camera.aperture = 1.4
            camera.focusDistance = 4
            let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)
            for _ in 0..<12 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
            let image = try ImageExport.read(target, context: context)
            var y = [Double](repeating: 0, count: image.width * image.height)
            for k in 0..<y.count {
                let r = Double(image.pixels[4 * k]), g = Double(image.pixels[4 * k + 1]), b = Double(image.pixels[4 * k + 2])
                y[k] = 0.2126 * r + 0.7152 * g + 0.0722 * b
            }
            return y
        }
        let without = try render(foreground: false)
        let with = try render(foreground: true)
        // The foreground's edge is at about x = 87 and its blur disc reaches about 36 px further; its
        // tile reach (2 half-res tiles) goes to about 150. Compare the band in between.
        var diff = 0.0, contrast = 0.0, n = 0
        for y in 40..<140 {
            for x in 130..<150 {
                diff += abs(with[y * 320 + x] - without[y * 320 + x])
                contrast += abs(without[y * 320 + x] - without[y * 320 + x + 2])
                n += 1
            }
        }
        diff /= Double(n)
        contrast /= Double(n)
        print("far field next to a blurred foreground: mean difference \(diff) levels, stripe contrast \(contrast)")
        XCTAssertGreaterThan(contrast, 2, "the stripes should be visible (slightly blurred)")
        XCTAssertLessThan(diff, 0.25 * contrast, "the far field changed because of a foreground outside its reach")
    }

    func testDepthOfFieldEdgesDoNotFlickerWithAStillCamera() throws {
        let off = try measure(depthOfField: false)
        let on = try measure(depthOfField: true)
        print("depth of field edges: flicker \(on.flicker) levels with (\(on.edges) px), \(off.flicker) without (\(off.edges) px)")
        XCTAssertGreaterThan(on.edges, 100)
        XCTAssertLessThan(on.flicker, max(2 * off.flicker, 0.3), "the depth-of-field matte flickers along the silhouettes")
    }
}

// MARK: - Temporal resolve: MetalFX scaler and the TAA depth history

final class TemporalResolvePathTests: XCTestCase {
    private func renderer(_ configure: (inout RenderSettings) -> Void) throws -> (Renderer, MTLTexture) {
        let context = try PostHarness.context()
        var settings = RenderSettings.high
        configure(&settings)
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        return (renderer, try ImageExport.makeTarget(context: context, width: 160, height: 90))
    }

    /// The MetalFX scaler is built for the dynamic-resolution range; changing only minScale must
    /// rebuild it (its inputContentMinScale was left stale), clamped to what the device supports.
    func testMetalFXScalerFollowsTheDynamicResolutionRange() throws {
        let context = try PostHarness.context()
        guard context.capabilities.supportsMetalFXTemporal else { throw XCTSkip("no MetalFX temporal scaler") }
        let supported = MTLFXTemporalScalerDescriptor.supportedInputContentMinScale(device: context.device)
        let (renderer, target) = try renderer {
            $0.upscaling.mode = .metalFX
            $0.dynamicResolution.minScale = 0.5
            $0.dynamicResolution.maxScale = 0.67
        }
        let scene = PostHarness.emptyScene(), camera = PostHarness.camera()
        try renderer.render(scene: scene, camera: camera, to: target)
        let pass = try XCTUnwrap(renderer.pass(TemporalResolvePass.self))
        XCTAssertEqual(try XCTUnwrap(pass.metalFXContentMinScale), max(0.5 / 0.67, supported), accuracy: 1e-3)
        renderer.settings.dynamicResolution.minScale = 0.4
        try renderer.render(scene: scene, camera: camera, to: target)
        XCTAssertEqual(try XCTUnwrap(pass.metalFXContentMinScale), max(0.4 / 0.67, supported), accuracy: 1e-3)
        renderer.settings.dynamicResolution.minScale = 0.1   // below anything a scaler supports
        try renderer.render(scene: scene, camera: camera, to: target)
        XCTAssertEqual(try XCTUnwrap(pass.metalFXContentMinScale), max(0.25 / 0.67, supported), accuracy: 1e-3)
        renderer.waitUntilIdle()
        XCTAssertEqual(TemporalResolvePass.contentMinScale(renderer.settings.dynamicResolution, supported: 0.6), 0.6, accuracy: 1e-6)
    }

    /// taa.prevDepth is only written by the TAA path: the first TAA frame after MetalFX (or native)
    /// frames must not test disocclusion against that older depth.
    func testFirstTAAFrameAfterAnotherPathDoesNotTrustOldDepth() throws {
        let (renderer, target) = try renderer { $0.dynamicResolution.enabled = false }
        let scene = PostHarness.emptyScene(), camera = PostHarness.camera()
        let pass = try XCTUnwrap(renderer.pass(TemporalResolvePass.self))
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        XCTAssertTrue(pass.lastPrevDepthValid, "consecutive TAA frames")
        for mode in [RenderSettings.Upscaling.Mode.metalFX, .native] {
            renderer.settings.upscaling.mode = mode
            for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.settings.upscaling.mode = .taa
            try renderer.render(scene: scene, camera: camera, to: target)
            XCTAssertFalse(pass.lastPrevDepthValid, "first TAA frame after \(mode)")
            try renderer.render(scene: scene, camera: camera, to: target)
            XCTAssertTrue(pass.lastPrevDepthValid, "second TAA frame after \(mode)")
        }
        renderer.waitUntilIdle()
    }
}

// MARK: - Temporal resolve: jitter sign (the test TemporalResolvePass's documentation refers to)

/// A still, sharp vertical edge at a known sub-pixel position, upscaled 2× by the temporal resolve.
/// With the jitter sign right, the accumulated image converges to the ideal box-filtered
/// (supersampled) edge: same position, a narrow transition. With it wrong, every frame's samples land
/// mirrored about their pixel centres: the edge smears over several pixels and shifts by twice the
/// sequence's mean jitter.
final class TemporalResolveTests: XCTestCase {
    /// Measured edge position (output pixels, from the bright left side) and transition width (pixels
    /// with 10–90 % coverage), averaged over the middle rows.
    private func measureEdge(mode: RenderSettings.Upscaling.Mode, edge: Float) throws -> (position: Double, width: Double) {
        let context = try PostHarness.context()
        var settings = PostHarness.plainSettings()
        settings.upscaling.mode = mode
        settings.upscaling.renderScale = 0.5
        settings.post.toneMapper = .clamp
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let w = 160, h = 90
        let camera = PostHarness.camera()
        let aspect = Float(w) / Float(h)
        let tanHalf = tan(camera.verticalFOV(aspect: aspect) / 2)
        let depth: Float = 10
        // World x at `depth` that projects to output pixel x = edge.
        let xe = (edge / Float(w) * 2 - 1) * tanHalf * aspect * depth
        let scene = Scene()
        let black = scene.add(Material(name: "black", baseColor: SIMD3(0, 0, 0), roughness: 1))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(400, 400, 1), center: SIMD3(0, 1, -30)).mesh(name: "back", material: black)))
        let glow = scene.add(Material.emissive(name: "glow", color: SIMD3(1, 1, 1), nits: 0.5 / camera.exposure))
        scene.addInstance(of: scene.add(MeshBuilder.box(size: SIMD3(100, 100, 0.1), center: SIMD3(xe - 50, 1, -depth))
            .mesh(name: "wall", material: glow)))
        scene.environment.fog.density = 0
        let target = try ImageExport.makeTarget(context: context, width: w, height: h, format: .rgba16Float)
        for _ in 0..<32 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let v = try PostHarness.readFloats(target, context: context)
        func lum(_ x: Int, _ y: Int) -> Double { Double(PostHarness.srgbToLinear(v[(y * w + x) * 4 + 1])) }
        var position = 0.0, width = 0.0, rows = 0
        for y in 30..<60 {
            let bright = (10..<40).map { lum($0, y) }.reduce(0, +) / 30
            let dark = (120..<150).map { lum($0, y) }.reduce(0, +) / 30
            guard bright > dark + 0.05 else { continue }
            var covered = 0.0
            for x in 0..<w {
                let c = (lum(x, y) - dark) / (bright - dark)
                covered += c
                if c > 0.1 && c < 0.9 { width += 1 }
            }
            position += covered
            rows += 1
        }
        XCTAssertGreaterThan(rows, 20, "\(mode): the edge is not in the picture")
        return (position / Double(max(rows, 1)), width / Double(max(rows, 1)))
    }

    func testStaticEdgeConvergesWithoutAShift() throws {
        let edge: Float = 80.3
        var modes: [RenderSettings.Upscaling.Mode] = [.taa]
        if try PostHarness.context().capabilities.supportsMetalFXTemporal { modes.append(.metalFX) }
        for mode in modes {
            let m = try measureEdge(mode: mode, edge: edge)
            print("\(mode): edge at \(m.position) (true \(edge)), transition \(m.width) px")
            // MetalFX's own reconstruction sits about 0.17 px off here; with the opposite jitter sign it
            // is 0.9 px off. The in-house TAA is within 0.07 px; with the opposite sign the edge smears
            // over 3 px.
            XCTAssertEqual(m.position, Double(edge), accuracy: mode == .metalFX ? 0.3 : 0.12, "\(mode): the converged edge is shifted")
            XCTAssertLessThanOrEqual(m.width, 2.5, "\(mode): the edge is smeared (jitter applied with the wrong sign?)")
        }
    }
}

// MARK: - Exposure histogram against a CPU reference

final class ExposureHistogramTests: XCTestCase {
    /// GPU histogram of an image whose 2×2 blocks each sit at the centre of one bin (block k in bin
    /// 7k mod 101), next to the count the CPU expects. `encode` dispatches the histogram kernel.
    private func histograms(width w: Int, height h: Int,
                            encode: (MTLComputeCommandEncoder, MTLComputePipelineState, MTLTexture, MTLBuffer, ExposurePass.Params) -> Void)
        throws -> (gpu: [UInt32], cpu: [UInt32]) {
        let context = try PostHarness.context()
        let pipeline = try context.shaders.computePipeline(file: "Exposure.metal", function: "exposure_histogram")
        let minLog2: Float = -13, range: Float = 35
        func binValue(_ b: Int) -> Float { exp2(minLog2 + Float(b) / 127 * range) }
        var cpu = [UInt32](repeating: 0, count: 128)
        var halfs = [Float16](repeating: 1, count: w * h * 4)
        let bw = (w + 1) / 2, bh = (h + 1) / 2
        for by in 0..<bh {
            for bx in 0..<bw {
                let bin = ((by * bw + bx) * 7) % 101   // bins over ~104 are past the largest half (65504)
                let v = binValue(bin)
                for p in 0..<4 {
                    let x = bx * 2 + (p & 1), y = by * 2 + (p >> 1)
                    guard x < w, y < h else { continue }
                    let i = (y * w + x) * 4
                    halfs[i] = Float16(v); halfs[i + 1] = Float16(v); halfs[i + 2] = Float16(v)
                }
                // The kernel counts a block only when its shared corner is inside the image.
                if bx * 2 + 1 < w && by * 2 + 1 < h { cpu[bin] += 16 }
            }
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        let texture = try XCTUnwrap(context.device.makeTexture(descriptor: d))
        halfs.withUnsafeBytes { texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: w * 8) }
        let histogram = try context.makeBuffer(length: 128 * 4, label: "histogram", options: .storageModeShared)
        memset(histogram.contents(), 0, 128 * 4)
        let params = ExposurePass.Params(minLog2: minLog2, log2Range: range, lowPercentile: 0.1, highPercentile: 0.9, minEV: -10, maxEV: 20,
                                         compensation: 0, speedUp: 1, speedDown: 1, reset: 1, centreWeight: 0, autoMode: 1)
        let cb = try context.makeCommandBuffer(label: "histogram test")
        let enc = try XCTUnwrap(cb.makeComputeCommandEncoder())
        encode(enc, pipeline, texture, histogram, params)
        enc.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let gpu = Array(UnsafeBufferPointer(start: histogram.contents().assumingMemoryBound(to: UInt32.self), count: 128))
        return (gpu, cpu)
    }

    /// The kernel flushed its threadgroup bins with `for (i = lid; i < 128; i += threads_per_threadgroup)`
    /// while the dispatch has partial threadgroups at the right and bottom edges. Whatever Metal
    /// reports there, the pass's dispatch must count every block, at sizes that are not multiples
    /// of the 16-pixel group footprint.
    func testHistogramMatchesTheCPUAtAwkwardSizes() throws {
        for (w, h) in [(37, 23), (50, 30), (129, 65), (18, 200), (16, 16), (3, 3)] {
            let r = try histograms(width: w, height: h) { enc, pipeline, texture, buffer, params in
                ExposurePass.encodeHistogram(enc, pipeline: pipeline, source: texture, histogram: buffer, params: params)
            }
            XCTAssertEqual(r.gpu.reduce(0, +), r.cpu.reduce(0, +), "\(w)×\(h): total")
            XCTAssertEqual(r.gpu, r.cpu, "\(w)×\(h): per bin")
        }
    }
}

// MARK: - Output details: dither depth, sharpening with lens effects, grain in EDR

final class OutputDetailTests: XCTestCase {
    func testDitherIsOneStepOfTheTargetEncoding() {
        XCTAssertEqual(OutputPass.ditherLSB(for: .bgra8Unorm_srgb), 1 / 255)
        XCTAssertEqual(OutputPass.ditherLSB(for: .rgba8Unorm), 1 / 255)
        XCTAssertEqual(OutputPass.ditherLSB(for: .bgr10a2Unorm), 1 / 1023)
        XCTAssertEqual(OutputPass.ditherLSB(for: .bgr10_xr_srgb), 2.003921 / 1023, accuracy: 1e-7)
    }

    /// Display-linear output row through the middle of a known image.
    private func row(_ configure: (inout RenderSettings) -> Void, frames: Int = 2,
                     image: @escaping (Int, Int, Int, Int) -> SIMD3<Float>) throws -> [SIMD3<Float>] {
        let context = try PostHarness.context()
        var settings = PostHarness.plainSettings()
        configure(&settings)
        let renderer = try PostHarness.renderer(context: context, settings: settings, inject: KnownImagePass(image), before: OutputPass.self)
        let target = try ImageExport.makeTarget(context: context, width: 96, height: 54, format: .rgba16Float)
        for _ in 0..<frames { try renderer.render(scene: PostHarness.emptyScene(), camera: PostHarness.camera(), to: target) }
        renderer.waitUntilIdle()
        let v = try PostHarness.readFloats(target, context: context)
        let edr = settings.post.edr
        return (0..<96).map { x in
            let i = (27 * 96 + x) * 4
            let c = SIMD3(v[i], v[i + 1], v[i + 2])
            return edr ? c : SIMD3(PostHarness.srgbToLinear(c.x), PostHarness.srgbToLinear(c.y), PostHarness.srgbToLinear(c.z))
        }
    }

    /// RCAS output sharpening was skipped whenever chromatic aberration or distortion was on.
    func testSharpeningStillAppliesWithLensEffects() throws {
        let nits = 1 / PostHarness.camera().exposure
        // A soft edge (a 10-pixel ramp): sharpening steepens it.
        let edge: (Int, Int, Int, Int) -> SIMD3<Float> = { x, _, _, _ in
            SIMD3(repeating: (0.05 + 0.35 * simd_clamp(Float(x - 43) / 10, 0, 1)) * nits)
        }
        let soft = try row({ $0.post.chromaticAberration = 0.001; $0.upscaling.sharpness = 0 }, image: edge)
        let sharp = try row({ $0.post.chromaticAberration = 0.001; $0.upscaling.sharpness = 1 }, image: edge)
        let plain = try row({ $0.upscaling.sharpness = 1 }, image: edge)
        let plainSoft = try row({ $0.upscaling.sharpness = 0 }, image: edge)
        // The lens path sharpens the ramp about as much as the plain path does.
        var lensChange: Float = 0, plainChange: Float = 0
        for x in 40..<57 {
            lensChange += abs(sharp[x].y - soft[x].y)
            plainChange += abs(plain[x].y - plainSoft[x].y)
        }
        XCTAssertGreaterThan(plainChange, 0.005, "sharpening changes the ramp")
        XCTAssertEqual(lensChange / plainChange, 1, accuracy: 0.35, "with chromatic aberration on")
        // Flat areas are untouched.
        XCTAssertEqual(sharp[10].y, soft[10].y, accuracy: soft[10].y * 0.01)
    }

    /// Film grain used to be skipped in EDR. It now grains the SDR range there too.
    func testFilmGrainAlsoInEDR() throws {
        let grey = SIMD3<Float>(repeating: 0.18 / PostHarness.camera().exposure)
        func spread(_ grain: Float) throws -> Float {
            let r = try row({ $0.post.edr = true; $0.post.grain = grain }) { _, _, _, _ in grey }
            let ys = r.map { $0.y }
            let mean = ys.reduce(0, +) / Float(ys.count)
            return sqrt(ys.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(ys.count)) / mean
        }
        XCTAssertLessThan(try spread(0), 0.002)
        XCTAssertGreaterThan(try spread(0.05), 0.01)
    }
}

// MARK: - Glare: moves light, never adds or loses any

final class GlareEnergyTests: XCTestCase {
    /// Sum of the display-linear output (clamp tone mapper, everything under SDR white, so the output
    /// is the exposed scene light) for a known image: a bright square and a dim one on black.
    private func energy(_ configure: (inout RenderSettings) -> Void, bloomPassEnabled: Bool = true) throws -> Double {
        let context = try PostHarness.context()
        var settings = PostHarness.plainSettings()
        settings.post.toneMapper = .clamp
        settings.post.bloom = true
        settings.post.bloomStrength = 0.25
        configure(&settings)
        let camera = PostHarness.camera()
        let scale = 1 / camera.exposure
        let image = KnownImagePass { x, y, w, h in
            let dx = x - w / 2, dy = y - h / 2
            if abs(dx) < 4 && abs(dy) < 4 { return SIMD3(repeating: 0.8 * scale) }       // over the threshold below
            if abs(dx + 20) < 8 && abs(dy) < 8 { return SIMD3(repeating: 0.1 * scale) }  // under it
            return .zero
        }
        let renderer = try PostHarness.renderer(context: context, settings: settings, inject: image, before: BloomPass.self)
        renderer.pass(BloomPass.self)?.isEnabled = bloomPassEnabled
        let target = try ImageExport.makeTarget(context: context, width: 128, height: 72, format: .rgba16Float)
        for _ in 0..<2 { try renderer.render(scene: PostHarness.emptyScene(), camera: camera, to: target) }
        renderer.waitUntilIdle()
        let v = try PostHarness.readFloats(target, context: context)
        var sum = 0.0
        for i in stride(from: 0, to: v.count, by: 4) {
            for c in 0..<3 { sum += Double(PostHarness.srgbToLinear(v[i + c])) }
        }
        return sum
    }

    /// The glare takes a share of the image and puts it back spread out: the total light stays the
    /// same with bloom on, with BloomPass disabled while `post.bloom` is on (the image used to be
    /// darkened by the glare's share with nothing added back), and with a bloom threshold (light under
    /// the threshold used to be taken away without being spread).
    func testGlareKeepsTheTotalLight() throws {
        let off = try energy { $0.post.bloom = false }
        XCTAssertGreaterThan(off, 10)
        let on = try energy { _ in }
        let disabled = try energy({ _ in }, bloomPassEnabled: false)
        let threshold = try energy { $0.post.bloomThreshold = 0.5 }
        let noDiffraction = try energy { $0.post.diffractionGlare = false }
        print("glare energy: off \(off), on \(on), pass disabled \(disabled), threshold \(threshold), no diffraction \(noDiffraction)")
        XCTAssertEqual(on / off, 1, accuracy: 0.03, "bloom on")
        XCTAssertEqual(disabled / off, 1, accuracy: 0.01, "BloomPass disabled")
        XCTAssertEqual(threshold / off, 1, accuracy: 0.03, "bloom threshold")
        XCTAssertEqual(noDiffraction / off, 1, accuracy: 0.03, "no diffraction glare")
    }

    /// Halation is film's, not the aperture's: turning the diffraction glare off must not turn it off.
    func testHalationDoesNotDependOnDiffractionGlare() {
        let o = GlareModel.Optics(pixelAngle: 0.0005, focalLength: 35, fNumber: 4, blades: 6, roundness: 0.25, rotationDegrees: 0)
        let with = GlareModel.bloomWeights(levels: 8, strength: 0, tail: 2.6, halation: 0.05, halationRadius: 0.12, optics: o)
        let without = GlareModel.bloomWeights(levels: 8, strength: 0, tail: 2.6, halation: 0.05, halationRadius: 0.12, optics: o,
                                              diffraction: false)
        let total = without.reduce(SIMD3<Float>.zero, +)
        XCTAssertEqual(total.x, 0.05 * GlareModel.halationTint.x, accuracy: 1e-5, "halation stays")
        XCTAssertGreaterThan(with.reduce(SIMD3<Float>.zero, +).x, total.x, "diffraction adds its own share")
    }
}

// MARK: - White balance: a K-kelvin lamp is neutral under a white balance of K

final class WhiteBalanceTests: XCTestCase {
    /// ColorMath.blackbody promises that a lamp of K kelvin is neutral under a white balance of K.
    /// The white balance adapts to the 6500 K Planckian point (so 6500 K is the identity), while the
    /// lamp colours were the plain Planckian chromaticities in Rec.709 (white = D65), so a lamp came
    /// out about (1.04, 0.98, 1.03) instead of grey. Colour temperatures now share one convention:
    /// 6500 K is display white, for the lamps and for the white balance.
    func testLampOfKKelvinIsNeutralUnderWhiteBalanceK() {
        for k: Float in [2000, 2700, 3200, 4200, 5200, 6500, 8000, 12000, 20000] {
            let lamp = ColorMath.blackbody(kelvin: k)
            let balanced = ColorGrading.whiteBalanceMatrix(kelvin: k, tint: 0) * lamp
            let grey = balanced / balanced.max()
            for c in 0..<3 { XCTAssertEqual(grey[c], 1, accuracy: 0.01, "\(k) K: \(grey)") }
        }
        // 6500 K is white, and warm lamps are warm.
        let d = ColorMath.blackbody(kelvin: 6500)
        for c in 0..<3 { XCTAssertEqual(d[c], 1, accuracy: 0.005) }
        let warm = ColorMath.blackbody(kelvin: 2700)
        XCTAssertGreaterThan(warm.x, warm.y)
        XCTAssertGreaterThan(warm.y, warm.z)
        // The default white balance stays the identity.
        let m = ColorGrading.whiteBalanceMatrix(kelvin: 6500, tint: 0)
        for c in 0..<3 { XCTAssertEqual(simd_length(m[c] - matrix_identity_float3x3[c]), 0, accuracy: 1e-5) }
    }
}

// MARK: - Dynamic resolution: no limit cycles

final class DynamicResolutionSettlingTests: XCTestCase {
    private func settings() -> RenderSettings.DynamicResolution {
        var s = RenderSettings.DynamicResolution()
        s.enabled = true
        s.targetFrameMilliseconds = 28
        s.minScale = 0.5
        s.maxScale = 0.67
        s.step = 0.025
        return s
    }

    /// Runs `frames` frames of `load(scale, frame)`; returns the scale changes in the second half and
    /// the scale it spent most of the second half at.
    private func run(frames: Int, _ load: (Float, Int) -> Double) -> (changes: Int, scales: [Float: Int], c: DynamicResolutionController) {
        let c = DynamicResolutionController(settings: settings())
        var changes = 0
        var scales: [Float: Int] = [:]
        for frame in 0..<frames {
            let changed = c.addSample(gpuMilliseconds: load(c.scale, frame), scale: c.scale)
            if frame >= frames / 2 {
                if changed { changes += 1 }
                scales[(c.scale * 1000).rounded() / 1000, default: 0] += 1
            }
        }
        return (changes, scales, c)
    }

    /// A load with a step: 30 ms at 0.67 scaling with the pixels, plus 4 ms above 0.6 (an effect that
    /// switches on at a resolution). 0.62 costs 29.7 ms (over 28), 0.595 costs 23.7 ms. The controller
    /// remembered one other rung only; when the fit was inconsistent it fell back to time ∝ scale²,
    /// forgot that 0.62 had measured over the target, and cycled 0.57 → 0.595 → 0.62 → 0.57 about
    /// every 100 frames. It must settle on 0.595, trying 0.62 again only rarely.
    func testStepLoadSettles() {
        let r = run(frames: 6000) { s, _ in 30 * Double(s * s) / 0.4489 + (s > 0.6 ? 4 : 0) }
        let main = r.scales.max { $0.value < $1.value }!
        print("step load: \(r.changes) changes in 3000 frames, at \(r.scales)")
        XCTAssertEqual(main.key, 0.595, accuracy: 1e-3)
        XCTAssertGreaterThan(Double(main.value) / 3000, 0.95, "most of the time on the rung that fits")
        XCTAssertLessThanOrEqual(r.changes, 4, "limit cycle")
    }

    /// A smooth scale² load with a 26 ms hitch every 20 frames. The 8-frame window that decides going
    /// down sees a hitch in 40 % of its means (+3.25 ms), the 30-frame window that decided going up
    /// only the diluted average (+1.3 ms), so it flipped 0.52 ↔ 0.545. Both decisions must agree.
    func testHitchLoadSettles() {
        let r = run(frames: 6000) { s, frame in 85 * Double(s * s) + (frame % 20 == 0 ? 26 : 0) }
        let main = r.scales.max { $0.value < $1.value }!
        print("hitch load: \(r.changes) changes in 3000 frames, at \(r.scales)")
        XCTAssertEqual(main.key, 0.52, accuracy: 1e-3)
        XCTAssertGreaterThan(Double(main.value) / 3000, 0.95)
        XCTAssertLessThanOrEqual(r.changes, 4, "limit cycle")
    }

    /// The back-off is not forever: when the load drops, the rung that was over the target is used again.
    func testRungThatWasOverIsRetriedWhenTheLoadDrops() {
        let c = DynamicResolutionController(settings: settings())
        var heavy = true
        for frame in 0..<8000 {
            if frame == 2000 { heavy = false }
            let s = c.scale
            let ms = heavy ? 30 * Double(s * s) / 0.4489 + (s > 0.6 ? 4 : 0) : 18 * Double(s * s) / 0.4489
            c.addSample(gpuMilliseconds: ms, scale: s)
        }
        XCTAssertEqual(c.scale, 0.67, accuracy: 1e-3, "the light load fits at the largest rung")
    }
}
