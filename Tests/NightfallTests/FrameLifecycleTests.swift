import XCTest
import Metal
import simd
@testable import Nightfall

/// The frame's CPU/GPU hand-off: the per-frame allocator, frame-in-flight
/// permits, failed frames and completion handlers.
final class FrameLifecycleTests: XCTestCase {
    /// An arena created by an earlier frame in the same slot can be smaller
    /// than a later request; the slice must still fit inside its buffer.
    func testAllocatorSlicesStayInsideTheirBuffer() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device") }
        let allocator = try FrameAllocator(device: device, arenaSize: 1024)
        func check(_ slice: BufferSlice, _ what: String) {
            XCTAssertLessThanOrEqual(slice.offset + slice.length, slice.buffer.length, what)
            XCTAssertEqual(slice.offset % 256, 0, what)
        }
        allocator.begin(slot: 0)
        check(try allocator.allocate(length: 1000), "first frame, fits")
        check(try allocator.allocate(length: 2000), "first frame, grows to a 2000-byte arena")
        allocator.begin(slot: 0)
        check(try allocator.allocate(length: 1000), "second frame, fits")
        check(try allocator.allocate(length: 8000), "second frame, larger than the arena made last time")
        check(try allocator.allocate(length: 300), "second frame, after growing")
        allocator.begin(slot: 1)
        for i in 0..<64 { check(try allocator.allocate(length: 100 + i * 37), "many small allocations \(i)") }
    }

    final class ThrowingPass: RenderPass {
        struct Failure: Error {}
        let name = "Throwing"
        var isEnabled = true
        var throwing = true
        func resize(context: RenderContext, resources: FrameResources) throws {}
        func execute(frame: FrameContext) throws {
            // Encode some GPU work first, so the failed frame has work in flight.
            let scratch = try frame.context.makeBuffer(length: 256, label: "ThrowingPass.scratch")
            let encoder = try frame.makeBlitEncoder()
            encoder.fill(buffer: scratch, range: 0..<256, value: 0)
            encoder.endEncoding()
            if throwing { throw Failure() }
        }
    }

    /// A pass that throws must not leak the frame-in-flight permit, and the
    /// next frame must use a different slot (the failed one may still be on
    /// the GPU) and start without history.
    func testFailedFrameReleasesItsSlotAndMovesOn() throws {
        let context = try RenderContext()
        let failing = ThrowingPass()
        for perPass in [true, false] {
            var settings = RenderSettings.low
            settings.debug.perPassTiming = perPass
            let passes = try Renderer.makeDefaultPasses(context: context)
            let renderer = try Renderer(context: context, settings: settings,
                                        passes: [passes[0], failing] + passes.dropFirst())
            let scene = RenderSmokeTests().makeScene()
            let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
            let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
            failing.throwing = true
            for attempt in 0..<(NFConstants.framesInFlight * 2) {
                XCTAssertThrowsError(try renderer.render(scene: scene, camera: camera, to: target))
                XCTAssertEqual(renderer.frameIndex, attempt + 1, "a failed frame still uses up its slot")
            }
            // No permit leaked: this would hang otherwise.
            let idle = expectation(description: "idle")
            DispatchQueue.global().async { renderer.waitUntilIdle(); idle.fulfill() }
            wait(for: [idle], timeout: 10)
            failing.throwing = false
            for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
            renderer.waitUntilIdle()
        }
    }

    /// The completion handler may wait for the renderer.
    func testCompletionMayWaitUntilIdle() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .low)
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let target = try ImageExport.makeTarget(context: context, width: 64, height: 36)
        let done = expectation(description: "completion returned")
        try renderer.render(scene: scene, camera: camera, to: target) { _ in
            renderer.waitUntilIdle()
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
    }
}

/// The library must render any target size from 1×1 up, and survive resizing
/// every frame.
final class TargetSizeTests: XCTestCase {
    func testTinyAndOddSizes() throws {
        let context = try RenderContext()
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        for preset in [RenderSettings.high, .low] {
            var settings = preset
            settings.post.depthOfField = true
            let renderer = try Renderer(context: context, settings: settings)
            for (w, h) in [(1, 1), (2, 2), (3, 5), (7, 3), (1, 64), (64, 1), (17, 9), (33, 31)] {
                let target = try ImageExport.makeTarget(context: context, width: w, height: h)
                for _ in 0..<2 { try renderer.render(scene: scene, camera: camera, to: target) }
                renderer.waitUntilIdle()
            }
        }
    }

    func testResizingEveryFrame() throws {
        let context = try RenderContext()
        let renderer = try Renderer(context: context, settings: .high)
        renderer.fixedTimeStep = 1.0 / 60.0
        let scene = RenderSmokeTests().makeScene()
        let camera = Camera.lookingAt(eye: SIMD3(0, 1.5, 5), target: SIMD3(0, 0.5, 0))
        let sizes = [(160, 90), (161, 91), (40, 300), (1, 1), (320, 180), (99, 7), (160, 90)]
        let targets = try sizes.map { try ImageExport.makeTarget(context: context, width: $0.0, height: $0.1) }
        for i in 0..<(targets.count * 3) {
            try renderer.render(scene: scene, camera: camera, to: targets[i % targets.count])
            if i % 5 == 0 { renderer.settings.upscaling.renderScale = i % 10 == 0 ? 0.5 : 0.67 }
        }
        renderer.waitUntilIdle()
        // Still renders a lit picture after all that.
        let target = try ImageExport.makeTarget(context: context, width: 320, height: 180)
        for _ in 0..<3 { try renderer.render(scene: scene, camera: camera, to: target) }
        renderer.waitUntilIdle()
        let image = try ImageExport.read(target, context: context)
        let centre = image.pixel(x: 160, y: 100)
        XCTAssertGreaterThan(Int(centre.x), Int(centre.y) + 20, "centre should be the red box: \(centre)")
    }
}
