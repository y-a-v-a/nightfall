import DemoKit
import Nightfall
import simd
@testable import Tranquility
import XCTest

/// The gallery's compositions: what each named camera must (and must not) have in its frame.
final class GalleryCameraTests: XCTestCase {
    private func camera(_ name: String) throws -> Camera {
        try XCTUnwrap(TranquilityCameras.all[name], "no camera \(name)")
    }

    /// Where a world point lands in a 16:9 frame: (−1…1, −1…1) inside, x right, y up; nil behind.
    private func frame(_ c: Camera, _ p: SIMD3<Float>) -> SIMD2<Float>? {
        let d = p - c.position
        let z = simd_dot(d, c.forward)
        guard z > 0 else { return nil }
        return SIMD2(simd_dot(d, c.right) / z / (18 / c.focalLength), simd_dot(d, c.up) / z / (10.125 / c.focalLength))
    }

    private func ground(_ p: SIMD2<Float>, _ lift: Float = 0) -> SIMD3<Float> {
        LunarTerrain.shared.point(x: p.x, z: p.y) + SIMD3(0, lift, 0)
    }

    private func assertInFrame(_ name: String, _ c: Camera, _ p: SIMD3<Float>, margin: Float = 0.9, _ what: String,
                               file: StaticString = #filePath, line: UInt = #line) {
        guard let f = frame(c, p) else { return XCTFail("\(name): \(what) is behind the camera", file: file, line: line) }
        XCTAssertLessThan(max(abs(f.x), abs(f.y)), margin, "\(name): \(what) is at \(f), not well inside the frame", file: file, line: line)
    }

    // MARK: The Earth

    /// Both Earth pictures have the whole disc in frame and make it a subject, not a dot.
    func testEarthCamerasFrameTheEarthLargeEnough() throws {
        let earth = TranquilityConfig().earthDirection
        let radius = SkyBuilder.earthAngularRadius
        for (name, minimumShare) in [("earth", Float(0.4)), ("earthrise", 0.12)] {
            let c = try camera(name)
            let far = c.position + earth * 1000
            let f = try XCTUnwrap(frame(c, far), name)
            let halfHeight = atan(10.125 / c.focalLength)
            // The disc's edge inside the frame, top and bottom.
            XCTAssertLessThan(abs(f.y) + tan(radius) / tan(halfHeight), 1, "\(name): the Earth is cut by the frame")
            XCTAssertLessThan(abs(f.x) + tan(radius) / tan(halfHeight) * 20.25 / 36, 1, "\(name): the Earth is cut by the frame")
            let share = radius / halfHeight   // the disc's diameter over the frame's height
            XCTAssertGreaterThan(share, minimumShare, "\(name): the Earth fills only \(share) of the frame height")
        }
    }

    // MARK: Framings

    /// Little West, looking back at the site: the photographer at the hero stop is not drawn, only his
    /// shadow is; from out here that shadow would lie on the ground with nobody casting it, so it must
    /// stay out of the frame. The stage and the companion stay in.
    func testLittleWestKeepsThePhotographersShadowOutOfFrame() throws {
        let c = try camera("ground.littlewest")
        let sun = TranquilityConfig().sunDirection
        let away = simd_normalize(SIMD2(-sun.x, -sun.z))
        let length = 1.9 / tan(asin(sun.y))
        for k in 0...10 {
            let p = VisitorLayout.photographer + away * (length * Float(k) / 10)
            if let f = frame(c, ground(p)) {
                XCTAssertGreaterThan(max(abs(f.x), abs(f.y)), 1.02, "the photographer's shadow shows at \(f)")
            }
        }
        assertInFrame("ground.littlewest", c, ground(.zero, 2), "the descent stage")
        assertInFrame("ground.littlewest", c, ground(VisitorLayout.companion, 1), margin: 0.97, "the companion")
    }

    /// The experiments, the retroreflector, the stage and our companion spread round the middle of the
    /// frame, not crowded into its right half with empty soil on the left (the old 30 mm framing put
    /// their centres 0.59 of the half-width apart, centred 0.6 right of the middle).
    func testEASEPFillsTheFrame() throws {
        let c = try camera("easep")
        let points = [ground(ItemLayout.psep, 0.3), ground(ItemLayout.lrrr, 0.2), ground(.zero, 2), ground(VisitorLayout.companion, 1)]
        let xs = try points.map { try XCTUnwrap(frame(c, $0)).x }
        for (p, x) in zip(["PSEP", "LRRR", "stage", "companion"], xs) { XCTAssertLessThan(abs(x), 0.95, "\(p) at x \(x)") }
        XCTAssertGreaterThan(xs.max()! - xs.min()!, 0.7, "the subjects span only \(xs.max()! - xs.min()!) of the frame's width 2")
        XCTAssertLessThan(abs((xs.max()! + xs.min()!) / 2), 0.3, "the subjects sit off to one side")
    }

    /// The tools close-up shows the tongs and the gnomon in the sun and keeps the scoop, which lies in the
    /// stage's shadow and read as ghost geometry at the frame's edge, out of it.
    func testToolsCloseUpFramesTheTongsAndGnomon() throws {
        let c = try camera("tools.close")
        for name in ["tool.tongs", "tool.gnomon"] {
            assertInFrame("tools.close", c, ground(ItemLayout.item(name).position, 0.03), margin: 0.85, name)
        }
        let scoop = ground(ItemLayout.item("tool.scoop").position, 0.03)
        if let f = frame(c, scoop) { XCTAssertGreaterThan(max(abs(f.x), abs(f.y)), 1.15, "the scoop is at the frame edge: \(f)") }
    }
}
