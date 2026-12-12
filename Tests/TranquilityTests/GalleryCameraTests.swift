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

    /// Both Earth pictures have the whole disc in frame. The Earth picture makes it the subject; the
    /// earthrise trades size for the stage and the horizon under it: the Earth stands 59° up, so it
    /// takes a 14 mm lens to hold the horizon too, and the disc is about a thirty-eighth of the frame's
    /// height (some 40 pixels in the gallery's 1440: a small blue Earth, not a dot).
    func testEarthCamerasFrameTheEarthLargeEnough() throws {
        let earth = TranquilityConfig().earthDirection
        let radius = SkyBuilder.earthAngularRadius
        for (name, minimumShare) in [("earth", Float(0.4)), ("earthrise", 0.022)] {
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

    /// The earthrise has the descent stage under the Earth: the Earth stands 59° up, so the camera is
    /// low and within ~3 m of the stage, looking along the Earth's azimuth, with the Earth centred
    /// across the frame and in its upper part, above the sunlit aft face and the aft leg's primary
    /// strut where it meets the stage. The stage fills the lower half: the top of the aft face
    /// is near the frame's middle. (Through a 95 mm lens from the north-east corner the frame was
    /// almost all black sky over a strut and a blanket bundle; before that, close-up blanket bundles
    /// on the deck's corners filled the lower half.) Nothing of the body nearer than 2.4 m: close
    /// foil at the frame's edge read as smeared and low-resolution.
    func testEarthriseHasTheStageUnderTheEarth() throws {
        let c = try camera("earthrise")
        let earth = try XCTUnwrap(frame(c, c.position + TranquilityConfig().earthDirection * 1000))
        XCTAssertLessThan(abs(earth.x), 0.25, "the Earth is off centre: \(earth)")
        XCTAssertGreaterThan(earth.y, 0.3, "the Earth is not above the stage: \(earth)")
        XCTAssertLessThan(earth.y, 0.8, "the Earth is at the frame's edge: \(earth)")
        let flat = simd_length(SIMD2(c.position.x, c.position.z))
        XCTAssertGreaterThan(flat, LanderLayout.acrossCorners / 2 + 0.3, "the camera is under the stage")
        XCTAssertLessThan(c.position.y - LunarTerrain.shared.height(x: c.position.x, z: c.position.z), 1, "the camera is not low")
        // The sunlit aft face, its top edge near the frame's middle and well under the Earth: the
        // stage fills the lower half of the frame, not a strip along its bottom.
        let faceTop = Site.world(lander: SIMD3(-LanderLayout.beamEnd, LanderLayout.upperDeck, 0))
        let ft = try XCTUnwrap(frame(c, faceTop), "the aft face is behind the camera")
        XCTAssertLessThan(abs(ft.x), 0.5, "the aft face is off to the side: \(ft)")
        XCTAssertLessThan(abs(ft.y), 0.3, "the aft face's top is at \(ft), not near the middle")
        XCTAssertLessThan(ft.y, earth.y - 0.4, "the Earth is not clear of the stage: \(ft) vs \(earth)")
        let sun = TranquilityConfig().sunDirection
        let n = Site.world(lander: LanderLayout.faceNormal(LanderLayout.Face.aft.rawValue)) - Site.world(lander: .zero)
        XCTAssertGreaterThan(simd_dot(simd_normalize(SIMD3(n.x, 0, n.z)), simd_normalize(SIMD3(sun.x, 0, sun.z))), 0.9,
                             "the aft face is not the one the sun falls on")
        // The aft strut's top (where it meets the outrigger) under the Earth: in frame, below the Earth and
        // near the middle, close enough to the camera to be a subject (a 14 mm lens a few metres out,
        // to hold the horizon too).
        let top = Site.world(lander: LanderLayout.strutTop(.aft))
        XCTAssertLessThan(simd_distance(c.position, top), 5, "the strut is too far off to be under the Earth")
        let s = try XCTUnwrap(frame(c, top), "the strut's top is behind the camera")
        XCTAssertLessThan(max(abs(s.x), abs(s.y)), 0.6, "the strut's top is at \(s), not near the middle")
        XCTAssertLessThan(s.y, earth.y - 0.4, "the strut's top is not under the Earth: \(s) vs \(earth)")
        XCTAssertLessThan(abs(s.x - earth.x), 0.65, "the strut's top is not under the Earth: \(s) vs \(earth)")
        // The body's faces (sides from the lower deck to the upper) that are in frame are 1.5 m off or more.
        let octagon = LanderLayout.octagon
        for k in 0..<8 {
            let a = octagon[k], b = octagon[(k + 1) % 8]
            for i in 0...12 {
                for j in 0...8 {
                    let q = a + (b - a) * (Float(i) / 12)
                    let y = LanderLayout.lowerDeck + (LanderLayout.upperDeck - LanderLayout.lowerDeck) * Float(j) / 8
                    let p = Site.world(lander: SIMD3(q.x, y, q.y))
                    guard let f = frame(c, p), abs(f.x) < 1, abs(f.y) < 1 else { continue }
                    XCTAssertGreaterThan(simd_distance(p, c.position), 2.4, "face \(k) at \(f) is too close")
                }
            }
        }
    }

    // MARK: Framings

    /// Little West, looking back at the site: the photographer's long shadow (and so him) stays out of
    /// the frame, which is about the stage and the companion; both of those stay in.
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
        // It looks down onto the sunlit soil round them: the frame's top edge meets the ground within
        // ~4 m (looking out over the low ground, the stage's long shadow filled half the frame with black).
        let halfHeight: Float = 10.125 / c.focalLength
        let topRay: SIMD3<Float> = c.forward + c.up * halfHeight
        let topRayPitch: Float = atan2(topRay.y, simd_length(SIMD2<Float>(topRay.x, topRay.z)))
        XCTAssertLessThan(topRayPitch, -atan2(1.2, 4.0), "the top of the frame looks out to \(topRayPitch * 180 / .pi)°")
    }

    /// The sunlit edge of the pile is seen from the stage's side, looking south and down out of the
    /// stage's shadow: the frame is sunlit soil with the canister, a trash bag and a backpack in it,
    /// not the black under the stage (looking north from the south, its top half was that shadow).
    func testJettisonSunLooksOutOfTheStagesShadow() throws {
        let c = try camera("jettison.sun")
        XCTAssertGreaterThan(c.forward.z, 0.5, "jettison.sun does not look south, away from the stage")
        XCTAssertLessThan(c.forward.y, -0.3, "jettison.sun does not look down onto the soil")
        // The top of the frame meets the ground, south of the stage's shadow edge (z ≈ 2.3 m here).
        let top = simd_normalize(c.forward + c.up * (10.125 / c.focalLength))
        XCTAssertLessThan(top.y, 0, "the top of the frame looks over the horizon")
        for (name, p) in [("lioh.2", SIMD2<Float>(-5.2, 2.55)), ("bag.trash.1", SIMD2<Float>(-6.9, 3.2))] {
            assertInFrame("jettison.sun", c, ground(p, 0.1), margin: 0.95, name)
        }
    }

    /// The jettison pile lies in the stage's shadow: the camera is exposed for that shadow, four stops
    /// over the sunlit f/8 at 1/250 s with the shadow side's compensation.
    func testJettisonIsExposedForTheShadow() throws {
        let c = try camera("jettison")
        let look = TranquilityCameras.look(for: "jettison")
        let light: Float = 64 / (c.aperture * c.aperture) * c.shutter * 250
        let stops: Float = log2(light) + (look.exposureCompensation ?? 0)
        XCTAssertEqual(stops, 4, accuracy: 0.2)
    }
}
