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

    /// Both Earth pictures have the Earth's sunlit part wholly in frame, and the earthrise the
    /// whole disc. The Earth picture makes it the subject: through a 600 mm lens the gibbous phase
    /// fills most of the frame's height and the night side, which the renderer draws black, runs off
    /// the bottom (at 300 mm and off centre four fifths of the frame were black sky). The earthrise
    /// holds it over the stage's top edge through a 70 mm lens: a disc with its phase, at least 120
    /// pixels across in the gallery's 2560 (the old 14 mm frame drew it as a 25-pixel dot).
    func testEarthCamerasFrameTheEarthLargeEnough() throws {
        let config = TranquilityConfig()
        let earth = config.earthDirection, sun = simd_normalize(config.sunDirection)
        let radius = SkyBuilder.earthAngularRadius
        for (name, minimumShare, wholeDisc) in [("earth", Float(0.9), false), ("earthrise", 120 / 1440, true)] {
            let c = try camera(name)
            let far = c.position + earth * 1000
            let f = try XCTUnwrap(frame(c, far), name)
            let halfHeight = atan(10.125 / c.focalLength)
            if wholeDisc {
                XCTAssertLessThan(abs(f.y) + tan(radius) / tan(halfHeight), 1, "\(name): the Earth is cut by the frame")
                XCTAssertLessThan(abs(f.x) + tan(radius) / tan(halfHeight) * 20.25 / 36, 1, "\(name): the Earth is cut by the frame")
            }
            // The sunlit part: every point of the visible hemisphere the sun falls on.
            var litHeight = SIMD2<Float>(1, -1)
            for i in 0..<48 {
                for j in 0..<24 {
                    let th = Float(i) / 48 * 2 * .pi, ph = (Float(j) + 0.5) / 24 * .pi
                    let n = SIMD3(sin(ph) * cos(th), cos(ph), sin(ph) * sin(th))
                    guard simd_dot(n, -earth) > 0, simd_dot(n, sun) > 0 else { continue }
                    let q = try XCTUnwrap(frame(c, far + n * 1000 * tan(radius)), name)
                    XCTAssertLessThan(max(abs(q.x), abs(q.y)), 0.98, "\(name): the sunlit Earth is cut by the frame at \(q)")
                    litHeight = SIMD2(min(litHeight.x, q.y), max(litHeight.y, q.y))
                }
            }
            let share = radius / halfHeight   // the disc's diameter over the frame's height
            XCTAssertGreaterThan(share, minimumShare, "\(name): the Earth fills only \(share) of the frame height")
            if !wholeDisc {
                XCTAssertGreaterThan((litHeight.y - litHeight.x) / 2, 0.55, "\(name): the sunlit Earth fills too little of the frame")
            }
        }
    }

    /// The earthrise has the descent stage under the Earth: the Earth stands 59° up, so the camera is
    /// low and within a few metres of the stage, looking along the Earth's azimuth, with the Earth
    /// centred across the frame and in its upper part, above the sunlit aft face's top edge and the
    /// aft leg's primary strut where it meets the stage, which cross the lower half. (Through a 14 mm
    /// lens the stage filled the lower half with the horizon and the Earth was a dot; through a 95 mm
    /// lens from the north-east corner the frame was almost all black sky over a strut and a blanket
    /// bundle.) Nothing of the body nearer than 2.4 m: close foil at the frame's edge read as smeared
    /// and low-resolution. The lens is short enough for the stage, 3-4 m off, and the Earth to be
    /// sharp together at f/22.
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
        XCTAssertLessThan(ft.y, 0, "the aft face's top is at \(ft), not in the lower half")
        XCTAssertGreaterThan(ft.y, -0.8, "the aft face's top is at \(ft), at the frame's bottom edge")
        // Depth of field: the face's top edge and the Earth both sharp to ~4 pixels of the gallery's
        // 1440 (the blur circle f² / N × |1/d − 1/focus| on the 20.25 mm high frame).
        func blur(_ d: Float) -> Float {
            let f = c.focalLength / 1000
            return f * f / c.aperture * abs(1 / d - 1 / c.focusDistance) * 1000 / 20.25 * 1440
        }
        XCTAssertLessThan(blur(simd_distance(faceTop, c.position)), 4, "the stage's edge is out of focus")
        XCTAssertLessThan(blur(.infinity), 4, "the Earth is out of focus")
        XCTAssertLessThan(ft.y, earth.y - 0.4, "the Earth is not clear of the stage: \(ft) vs \(earth)")
        let sun = TranquilityConfig().sunDirection
        let n = Site.world(lander: LanderLayout.faceNormal(LanderLayout.Face.aft.rawValue)) - Site.world(lander: .zero)
        XCTAssertGreaterThan(simd_dot(simd_normalize(SIMD3(n.x, 0, n.z)), simd_normalize(SIMD3(sun.x, 0, sun.z))), 0.9,
                             "the aft face is not the one the sun falls on")
        // The aft strut's top (where it meets the outrigger) under the Earth: in frame, below the Earth and
        // near the middle, close enough to the camera to be a subject.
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

    // MARK: The night

    /// The night sky has its stars at the night exposure (f/2, 1/2 s, ISO 400: mid-grey ~0.25
    /// nits): stars down to the sixth magnitude are drawn, the fourth is a visible grey point; by day
    /// (EV100 13) even the brightest stays far under the sunlit ground. (With the faintest magnitude
    /// at 1 and 0.6 nits for magnitude 0, the night pictures were all but starless.)
    func testNightSkyHasStars() throws {
        var env = Environment.airless(planetRadius: Site.moonRadius)
        SkyBuilder.configureStars(&env)
        XCTAssertGreaterThanOrEqual(env.stars.density, 6, "faintest magnitude drawn")
        XCTAssertEqual(env.stars.twinkle, 0, "no air")
        let night = try XCTUnwrap(TranquilityCameras.all(for: .night)["hero"]), day = try camera("hero")
        // Mid-grey luminance at an exposure: 12.5 × 2^EV100 / 100 (the reflected-light meter's K).
        func grey(_ c: Camera) -> Float { 0.125 * pow(2, log2(c.aperture * c.aperture / c.shutter) - log2(c.iso / 100)) }
        let mag4 = env.stars.luminance * pow(10, -0.4 * 4)
        XCTAssertGreaterThan(mag4, 0.1 * grey(night), "a fourth-magnitude star at night")
        XCTAssertLessThan(env.stars.luminance * pow(10, 0.4 * 1.5), 0.02 * grey(day), "the brightest star by day")
    }

    /// The earthlight has the colour of the Earth the bake draws (a blue disc with white weather)
    /// and the measured strength of a nearly full Earth: ~12 lux (geometric albedo 0.367 over the
    /// 1.9° disc), from the Earth's own direction, 59° up in the west.
    func testEarthlightIsTheBakedEarthsColourAndStrength() throws {
        var config = TranquilityConfig()
        config.time = .night
        let view = SkyBuilder.earthView(config: config)
        let values = EarthLighting.radiance(width: 256, seed: config.seed, view: view)
        let albedo = EarthLighting.meanAlbedo(values, width: 256, view: view)
        print("Earth's mean albedo at night: \(albedo)")
        XCTAssertGreaterThan(albedo.z, 1.2 * albedo.x, "bluish")
        var env = Environment.airless(planetRadius: Site.moonRadius)
        env.sunDirection = config.sunDirection
        env.sunIlluminance = SkyBuilder.sunIlluminance
        var earth = Environment.Planet(direction: config.earthDirection, angularRadius: SkyBuilder.earthAngularRadius)
        earth.color = SkyBuilder.earthColor(meanAlbedo: albedo)
        env.planet = earth
        env.usePlanetAsNightLight()
        let light = try XCTUnwrap(env.planetLight)
        print("earthlight: \(light.illuminance) lux, colour \(light.color)")
        XCTAssertGreaterThan(light.illuminance, 9)
        XCTAssertLessThan(light.illuminance, 15)
        XCTAssertGreaterThan(light.color.z, 1.2 * light.color.x, "bluish earthlight")
        XCTAssertGreaterThan(env.moon.direction.y, 0.8, "from 59° up")
        XCTAssertLessThan(env.moon.direction.x, -0.4, "from the west")
    }

    // MARK: The walk

    /// The walk's view at stop `i` + `f` (0…1), as DemoKit's `Flythrough` turns it: the yaw the short
    /// way round, eased; the pitch eased; the position Catmull-Rom through the neighbouring stops.
    private func walkView(_ keys: [Camera], _ i: Int, _ f: Float) -> Camera {
        let n = keys.count
        func key(_ k: Int) -> Camera { keys[((k % n) + n) % n] }
        let p0 = key(i - 1).position, p1 = key(i).position, p2 = key(i + 1).position, p3 = key(i + 2).position
        let f2 = f * f, f3 = f2 * f
        var pos = 2 * p1 + (p2 - p0) * f
        pos += (2 * p0 - 5 * p1 + 4 * p2 - p3) * f2
        pos += (3 * p1 - p0 - 3 * p2 + p3) * f3
        pos *= 0.5
        pos.y = max(pos.y, min(p1.y, p2.y))
        let e = f * f * (3 - 2 * f)
        let a = key(i).yawPitch, b = key(i + 1).yawPitch
        var dyaw = (b.yaw - a.yaw).truncatingRemainder(dividingBy: 2 * .pi)
        if dyaw > .pi { dyaw -= 2 * .pi }
        if dyaw < -.pi { dyaw += 2 * .pi }
        var c = keys[0]
        c.position = pos
        c.setYawPitch(yaw: a.yaw + dyaw * e, pitch: a.pitch + (b.pitch - a.pitch) * e)
        return c
    }

    /// The walk never looks into the antisolar point. There the regolith's opposition surge draws a
    /// bright smudge on the soil, which in a still is the halo round the photographer's head shadow
    /// but in the walk, with no shadow of ours, read as a stain on the lens; and down-sun the ground
    /// is flat and washed out. The point stays clear of the 35 mm frame (the walk's optics are the
    /// hero camera's) by a margin for the broad part of the surge.
    func testWalkNeverLooksDownSun() throws {
        let keys = TranquilityCameras.flythrough
        let sun = TranquilityConfig().sunDirection
        var closest: Float = .infinity
        for i in keys.indices {
            for s in 0..<40 {
                let c = walkView(keys, i, Float(s) / 40)
                // Far away along the antisolar direction: where it lands in the frame.
                let d = -sun
                let z = simd_dot(d, c.forward)
                guard z > 0 else { continue }
                let x = simd_dot(d, c.right) / z / (18 / c.focalLength), y = simd_dot(d, c.up) / z / (10.125 / c.focalLength)
                // Outside the frame by: the larger of the two overshoots (in half-frames).
                let out = max(abs(x) - 1, abs(y) - 1)
                closest = min(closest, out)
                XCTAssertGreaterThan(out, 0.15, "stop \(i) + \(Float(s) / 40): the antisolar point at (\(x), \(y)) in the frame")
            }
        }
        print("walk: the antisolar point stays \(closest) half-frames outside the frame")
    }

    /// The walk crosses the hero stop sideways, never through the photographer standing just behind it:
    /// it comes no nearer his helmet than the hero camera itself, a hand's breadth in front of the visor.
    func testWalkKeepsClearOfThePhotographer() throws {
        let keys = TranquilityCameras.flythrough
        let helmet = VisitorsBuilder.photographerHelmet
        let atHero = simd_distance(keys[0].position, helmet)
        var nearest: Float = .infinity
        for i in [keys.count - 1, 0] {
            for s in 0...200 {
                let c = walkView(keys, i, Float(s) / 200)
                nearest = min(nearest, simd_distance(c.position, helmet))
            }
        }
        XCTAssertGreaterThan(nearest, atHero - 0.01, "the walk passes \(nearest) m from the photographer's helmet (hero: \(atHero) m)")
    }
}
