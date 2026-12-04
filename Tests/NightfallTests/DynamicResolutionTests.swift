import XCTest
import Metal
import simd
@testable import Nightfall

/// DynamicResolutionController: the ladder, quick steps down, slow steps up,
/// hysteresis, and samples from another scale.
final class DynamicResolutionControllerTests: XCTestCase {
    private func settings(target: Float = 20, min: Float = 0.5, max: Float = 0.67, step: Float = 0.05) -> RenderSettings.DynamicResolution {
        var s = RenderSettings.DynamicResolution()
        s.enabled = true
        s.targetFrameMilliseconds = target
        s.minScale = min
        s.maxScale = max
        s.step = step
        return s
    }

    /// Feeds `count` frames of `ms` at the controller's current scale.
    /// Returns how many of them changed the scale.
    @discardableResult
    private func feed(_ c: DynamicResolutionController, _ ms: Double, count: Int) -> Int {
        var changes = 0
        for _ in 0..<count where c.addSample(gpuMilliseconds: ms, scale: c.scale) { changes += 1 }
        return changes
    }

    func testLadder() {
        let levels = DynamicResolutionController.levels(for: settings())
        XCTAssertEqual(levels.count, 5)
        for (a, b) in zip(levels, [0.67, 0.62, 0.57, 0.52, 0.5] as [Float]) { XCTAssertEqual(a, b, accuracy: 1e-4) }
        XCTAssertEqual(DynamicResolutionController.levels(for: settings(min: 0.6, max: 0.6)), [0.6])
        // Out-of-range settings are clamped, never empty.
        let odd = DynamicResolutionController.levels(for: settings(min: 2, max: 0.1, step: 0))
        XCTAssertFalse(odd.isEmpty)
        XCTAssertTrue(odd.allSatisfy { $0 >= 0.25 && $0 <= 1 })
    }

    func testStartsAtTheLargestScale() {
        let c = DynamicResolutionController(settings: settings())
        XCTAssertEqual(c.scale, 0.67, accuracy: 1e-4)
    }

    func testCheapFramesKeepTheLargestScale() {
        let c = DynamicResolutionController(settings: settings())
        XCTAssertEqual(feed(c, 10, count: 500), 0)
        XCTAssertEqual(c.scale, 0.67, accuracy: 1e-4)
    }

    func testGoesDownQuicklyAndFarEnough() {
        let c = DynamicResolutionController(settings: settings())
        // Settle frames, then the averaging window: down within 12 frames.
        let needed = DynamicResolutionController.settleFrames + DynamicResolutionController.downWindow
        XCTAssertEqual(feed(c, 40, count: needed - 1), 0)
        XCTAssertEqual(feed(c, 40, count: 1), 1)
        // Twice the target: the cost model wants 0.67 * sqrt(0.45) = 0.45, so it
        // jumps straight to the floor instead of one rung at a time.
        XCTAssertEqual(c.scale, 0.5, accuracy: 1e-4)
        // Already at the floor: stays there however slow.
        XCTAssertEqual(feed(c, 80, count: 200), 0)
        XCTAssertEqual(c.scale, 0.5, accuracy: 1e-4)
    }

    func testSlightlyOverGoesDownOneRung() {
        let c = DynamicResolutionController(settings: settings())
        feed(c, 21, count: 12)
        XCTAssertEqual(c.scale, 0.62, accuracy: 1e-4)
    }

    func testIgnoresFramesRenderedAtAnotherScale() {
        let c = DynamicResolutionController(settings: settings())
        for _ in 0..<100 { XCTAssertFalse(c.addSample(gpuMilliseconds: 100, scale: 0.5)) }
        XCTAssertEqual(c.scale, 0.67, accuracy: 1e-4)
        // Non-finite and non-positive times are ignored too.
        for _ in 0..<100 {
            XCTAssertFalse(c.addSample(gpuMilliseconds: .nan, scale: c.scale))
            XCTAssertFalse(c.addSample(gpuMilliseconds: 0, scale: c.scale))
        }
        XCTAssertEqual(c.scale, 0.67, accuracy: 1e-4)
    }

    func testGoesUpSlowlyOneRungAtATime() {
        let c = DynamicResolutionController(settings: settings())
        feed(c, 40, count: 12)
        XCTAssertEqual(c.scale, 0.5, accuracy: 1e-4)
        // Very cheap frames: not before upDelayFrames, then exactly one rung.
        XCTAssertEqual(feed(c, 5, count: DynamicResolutionController.upDelayFrames - 1), 0)
        XCTAssertEqual(feed(c, 5, count: 1), 1)
        XCTAssertEqual(c.scale, 0.52, accuracy: 1e-4)
        // And again after another delay.
        XCTAssertEqual(feed(c, 5, count: DynamicResolutionController.upDelayFrames), 1)
        XCTAssertEqual(c.scale, 0.57, accuracy: 1e-4)
    }

    /// When the next rung up is predicted over 95 % of the target and this one is
    /// under the target, it holds its scale: no back and forth. (At 0.5 the next rung
    /// is 0.52, 8 % more pixels: 18 ms would become 19.5 ms, over 95 % of 20.)
    func testHysteresisHoldsTheScale() {
        let c = DynamicResolutionController(settings: settings())
        feed(c, 40, count: 12)
        for ms in [18, 18.5, 19, 19.9] {
            XCTAssertEqual(feed(c, ms, count: 300), 0, "\(ms) ms")
            XCTAssertEqual(c.scale, 0.5, accuracy: 1e-4)
        }
    }

    /// Going up must not be predicted to land over 95 % of the target.
    func testDoesNotGoUpIntoTheTarget() {
        // Coarse ladder: 0.5 -> 0.67 is 1.8x the pixels; 14 ms would become 25 ms.
        let c = DynamicResolutionController(settings: settings(min: 0.5, max: 0.67, step: 0.17))
        feed(c, 40, count: 12)
        XCTAssertEqual(c.scale, 0.5, accuracy: 1e-4)
        XCTAssertEqual(feed(c, 14, count: 500), 0)
    }

    func testOscillatingLoadSettles() {
        // A load whose cost follows scale²: about 44 ms at 0.67. The scale
        // must settle on one rung under the target and stay there.
        let c = DynamicResolutionController(settings: settings(target: 28, min: 0.4, max: 0.67))
        var changes = 0
        for frame in 0..<2000 {
            let ms = 44 * Double(c.scale * c.scale) / (0.67 * 0.67) + (frame % 2 == 0 ? 0.5 : -0.5)
            if c.addSample(gpuMilliseconds: ms, scale: c.scale) { changes += 1 }
        }
        let finalMs = 44 * Double(c.scale * c.scale) / (0.67 * 0.67)
        XCTAssertLessThan(finalMs, 28)
        XCTAssertLessThanOrEqual(changes, 3, "settled, no back and forth")
    }

    /// A load with a fixed part, as real frames have: 12 ms that do not depend on
    /// the scale plus 16 ms at 0.67 that scale with the pixels. After a heavy phase
    /// drives it to the floor, it must climb back to the largest rung that fits in
    /// 95 % of the target (0.62: 25.7 ms). The old rules (up only under 75 % of the
    /// target, time ∝ scale²) stopped it at 0.47.
    func testFixedCostLoadClimbsAsHighAsItFits() {
        let c = DynamicResolutionController(settings: settings(target: 28, min: 0.4, max: 0.67, step: 0.025))
        func load(_ fixed: Double, _ scaled: Double) -> Double { fixed + scaled * Double(c.scale * c.scale) / (0.67 * 0.67) }
        for _ in 0..<300 { c.addSample(gpuMilliseconds: load(30, 30), scale: c.scale) }
        XCTAssertEqual(c.scale, 0.4, accuracy: 1e-4, "heavy phase: down to the floor")
        var changes = 0
        for frame in 0..<3000 {
            if c.addSample(gpuMilliseconds: load(12, 16) + (frame % 2 == 0 ? 0.3 : -0.3), scale: c.scale) { changes += 1 }
        }
        XCTAssertEqual(c.scale, 0.62, accuracy: 1e-4)
        XCTAssertLessThan(load(12, 16), 28)
        XCTAssertLessThanOrEqual(changes, 9, "one rung at a time, never back down")
    }

    /// The fitted fixed share: exact for a load that follows the model, none
    /// when the two measurements contradict it (the load changed in between).
    func testFixedShareFit() {
        // Slower at the smaller rung than at the larger one: the load changed, no fit.
        let c = DynamicResolutionController(settings: settings(target: 20, min: 0.4, max: 0.67, step: 0.05))
        feed(c, 21, count: 12)
        XCTAssertEqual(c.scale, 0.62, accuracy: 1e-4)
        XCTAssertEqual(c.fixedShare(mean: 25), 0)
        XCTAssertEqual(c.predict(0.67, from: 25), 25 * (0.67 * 0.67) / (0.62 * 0.62), accuracy: 1e-4)
        let c2 = DynamicResolutionController(settings: settings(target: 15, min: 0.4, max: 0.67, step: 0.05))
        func load2() -> Double { 10 + 20 * Double(c2.scale * c2.scale) }
        for _ in 0..<40 { c2.addSample(gpuMilliseconds: load2(), scale: c2.scale) }
        XCTAssertLessThan(c2.scale, 0.67)
        XCTAssertEqual(c2.fixedShare(mean: load2()), 10 / load2(), accuracy: 1e-5)
        XCTAssertEqual(c2.predict(0.67, from: load2()), 10 + 20 * 0.67 * 0.67, accuracy: 1e-4)
    }

    func testConfigureKeepsTheNearestRungAndResetGoesBackUp() {
        let c = DynamicResolutionController(settings: settings())
        feed(c, 21, count: 12)
        XCTAssertEqual(c.scale, 0.62, accuracy: 1e-4)
        c.configure(settings(min: 0.4, max: 0.8, step: 0.1))   // 0.8, 0.7, 0.6, 0.5, 0.4
        XCTAssertEqual(c.scale, 0.6, accuracy: 1e-4)
        c.reset()
        XCTAssertEqual(c.scale, 0.8, accuracy: 1e-4)
    }
}

/// The renderer with a render scale that changes between frames.
final class DynamicResolutionRenderTests: XCTestCase {
    func testPresetsTurnItOnExceptFilm() {
        for q in [RenderSettings.Quality.low, .medium, .high, .ultra] {
            let s = RenderSettings.preset(q)
            XCTAssertTrue(s.dynamicResolution.enabled, "\(q)")
            XCTAssertEqual(s.dynamicResolution.maxScale, s.upscaling.renderScale, accuracy: 1e-4, "\(q)")
            XCTAssertLessThan(s.dynamicResolution.minScale, s.dynamicResolution.maxScale, "\(q)")
        }
        XCTAssertFalse(RenderSettings.preset(.film).dynamicResolution.enabled)
    }

    /// Changes the scale every few frames (through the settings, as a narrow
    /// ladder): no crash, every render-size texture follows the new size, the
    /// output-size TAA history is kept, and the output stays finite.
    func testScaleChangesAcrossFrames() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.post.edr = true                 // half-float output: NaNs would show
        settings.post.edrHeadroom = 4
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = RenderSmokeTests().makeScene()
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90, format: .rgba16Float)
        let scales: [Float] = [0.67, 0.5, 0.4, 0.62, 0.25, 1, 0.5]
        var frame = 0
        for scale in scales {
            renderer.settings.dynamicResolution.minScale = scale
            renderer.settings.dynamicResolution.maxScale = scale
            for k in 0..<4 {
                camera.position.x += 0.02                    // a little motion, so velocity is used
                try renderer.render(scene: scene, camera: camera, to: target)
                frame += 1
                XCTAssertEqual(renderer.currentRenderScale, scale, accuracy: 0.01, "frame \(frame)")   // measured from whole pixels
                if k == 0 {
                    renderer.waitUntilIdle()
                    try checkSizes(renderer, scale: scale)
                }
            }
            renderer.waitUntilIdle()
            try checkFinite(target, context: context, "scale \(scale)")
        }
        // The output-size TAA history survives scale changes (only render-size
        // histories are recreated).
        XCTAssertTrue(renderer.resources.registeredTextureKeys.contains { key in
            if case .output = renderer.resources.spec(key)?.size { return renderer.resources.isHistoryValid(key) }
            return false
        }, "an output-size history should still be valid")
    }

    /// Frame times reach the controller tagged with the rung it chose, not the
    /// measured width ratio. At 160 px, 0.67 gives 107 px (0.66875): with the
    /// measured ratio every sample was dropped as "from another scale" and the
    /// controller never moved. With a target no frame can meet it must step down.
    func testSamplesCountWhenRoundingChangesTheMeasuredScale() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.minScale = 0.4
        settings.dynamicResolution.maxScale = 0.67
        settings.dynamicResolution.targetFrameMilliseconds = 1
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        XCTAssertNotEqual(Float(Renderer.renderSize(output: SIMD2(160, 90), scale: 0.67).x) / 160, 0.67)
        for _ in 0..<30 {
            try renderer.render(scene: scene, camera: camera, to: target)
            renderer.waitUntilIdle()                 // the frame time is in the inbox for the next frame
        }
        let scale = try XCTUnwrap(renderer.dynamicRenderScale)
        XCTAssertLessThan(scale, 0.67, "the controller ignored every sample")
    }

    /// A dynamic-resolution step only moves the valid region: no texture is
    /// recreated (render-size or output-size) and every history stays valid,
    /// so TAA keeps its accumulated picture through the change.
    func testScaleStepKeepsTexturesAndHistory() throws {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.minScale = 0.4
        settings.dynamicResolution.maxScale = 0.67
        settings.dynamicResolution.step = 0.05
        let renderer = try Renderer(context: context, settings: settings)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        for _ in 0..<4 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let controller = try XCTUnwrap(renderer.dynamicResolutionController)
        let r = renderer.resources
        // Every texture, both halves of each pair (pairs swap every frame).
        func identities() -> Set<ObjectIdentifier> {
            var out = Set<ObjectIdentifier>()
            for key in r.registeredTextureKeys {
                if let p = r.pairIfPresent(key) {
                    out.insert(ObjectIdentifier(p.current)); out.insert(ObjectIdentifier(p.previous))
                } else if let t = r.textureIfPresent(key) {
                    out.insert(ObjectIdentifier(t))
                }
            }
            return out
        }
        let before = identities()
        let capacity = r.renderCapacity
        var historyKeys = r.registeredTextureKeys.filter { r.isHistoryValid($0) }
        XCTAssertFalse(historyKeys.isEmpty)
        for level in [3, 5, 1, 0] {
            controller.force(levelIndex: level)
            try renderer.render(scene: scene, camera: camera, to: target)
            renderer.waitUntilIdle()
            let scale = controller.levels[level]
            XCTAssertEqual(r.renderSize, Renderer.renderSize(output: SIMD2(160, 90), scale: scale), "rung \(level)")
            XCTAssertEqual(r.renderCapacity, capacity, "rung \(level): the allocation must not change")
            let now = identities()
            let changed = r.registeredTextureKeys.filter { key in
                r.textureIfPresent(key).map { !before.contains(ObjectIdentifier($0)) } ?? false
            }
            XCTAssertEqual(now, before, "rung \(level): the set of textures changed")
            XCTAssertEqual(changed, [], "rung \(level): these textures were recreated")
            for key in historyKeys {
                XCTAssertTrue(r.isHistoryValid(key), "rung \(level): history \(key) was discarded")
            }
            historyKeys = historyKeys.filter { r.isHistoryValid($0) }
        }
    }

    /// The part of each render-size texture outside this frame's region never
    /// reaches the picture: rendering with that part filled with huge values
    /// and with zeros, through a series of scale steps, gives the same output.
    func testUnusedRegionDoesNotLeak() throws {
        let scene = RenderSmokeTests().makeScene()
        let a = try renderWithFill(.loud, scene: scene)
        let b = try renderWithFill(.alternate, scene: scene)
        XCTAssertEqual(a.count, b.count)
        var worst = 0, bright = 0
        for i in 0..<a.count {
            worst = max(worst, abs(Int(a[i]) - Int(b[i])))
            if i % 4 != 3 && a[i] == 255 { bright += 1 }
        }
        XCTAssertLessThanOrEqual(worst, 2, "the unused region leaks into the output")
        XCTAssertLessThan(bright, a.count / 400, "clipped pixels: the huge fill value reached the output")
    }

    private func renderWithFill(_ fill: RenderDiagnostics.UnusedRegionFill, scene: Scene) throws -> [UInt8] {
        let context = try RenderContext()
        var settings = RenderSettings.high
        settings.dynamicResolution.minScale = 0.4
        settings.dynamicResolution.maxScale = 0.67
        settings.dynamicResolution.step = 0.05
        settings.upscaling.jitterSequenceLength = 1
        let renderer = try Renderer(context: context, settings: settings)
        renderer.diagnostics.unusedRegionFill = fill
        renderer.fixedTimeStep = 1.0 / 60.0
        var camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        camera.iso = 400
        let target = try ImageExport.makeTarget(context: context, width: 160, height: 90)
        try renderer.render(scene: scene, camera: camera, to: target)
        let controller = try XCTUnwrap(renderer.dynamicResolutionController)
        for level in [0, 2, 5, 1, 4, 0, 3] {
            controller.force(levelIndex: level)
            for _ in 0..<3 {
                camera.position.x += 0.01
                try renderer.render(scene: scene, camera: camera, to: target)
            }
        }
        renderer.waitUntilIdle()
        return try ImageExport.read(target, context: context).pixels
    }

    private func checkSizes(_ renderer: Renderer, scale: Float) throws {
        let r = renderer.resources
        let render = Renderer.renderSize(output: SIMD2(160, 90), scale: scale)
        for key in r.registeredTextureKeys {
            guard let spec = r.spec(key), case .render = spec.size, let t = r.textureIfPresent(key) else { continue }
            let want = r.pixelSize(of: spec.size)
            XCTAssertEqual(t.width, want.x, "\(key) at scale \(scale)")
            XCTAssertEqual(t.height, want.y, "\(key) at scale \(scale)")
        }
        let depth = r.texture(.depth)
        XCTAssertEqual(depth.width, render.x)
        XCTAssertEqual(depth.height, render.y)
    }

    private func checkFinite(_ target: MTLTexture, context: RenderContext, _ what: String) throws {
        let w = target.width, h = target.height, rowBytes = w * 8
        let buffer = try context.makeBuffer(length: rowBytes * h, label: "readback")
        let cb = try context.makeCommandBuffer(label: "readback")
        let blit = try XCTUnwrap(cb.makeBlitCommandEncoder())
        blit.copy(from: target, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: w, height: h, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: rowBytes, destinationBytesPerImage: rowBytes * h)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        let values = UnsafeBufferPointer(start: buffer.contents().assumingMemoryBound(to: Float16.self), count: w * h * 4)
        var sum: Float = 0
        for v in values {
            XCTAssertTrue(Float(v).isFinite, "\(what): non-finite output")
            if !Float(v).isFinite { return }
            sum += Float(v)
        }
        XCTAssertGreaterThan(sum / Float(values.count), 0.01, "\(what): output is black")
    }
}
