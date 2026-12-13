import DemoKit
import Foundation
import simd

/// Where the things the crew left on the surface lie, as plain data: ground
/// positions (x east, z south, metres; see `Site`), headings, the TV cable's
/// route and a ground footprint circle per object. Nothing here builds scene
/// geometry or reads the terrain, so other generators (bootprints, cable
/// scratches, rock scatter) can use it freely.
///
/// Sources: docs/reference/apollo-11-tranquility-base.md, sections 5 and 8.
/// Positions marked "estimate" are the reference's [E] values, sometimes moved
/// a little so two objects do not overlap or an object clears a footpad.
enum ItemLayout {
    /// A circle on the ground an object covers (with a few centimetres of margin).
    struct Footprint: Sendable {
        var name: String
        var centre: SIMD2<Float>
        var radius: Float
    }

    // MARK: EASEP (reference 5.4, 5.5)

    /// Passive Seismic Experiment Package: centre of the pallet. Panels out east and west.
    static let psep = SIMD2<Float>(-0.2, 28.5)
    /// Solar panel tilt from vertical (photogrammetry on the Moon; NASM gives 20°).
    static let psepPanelTilt: Float = 30
    /// Top edges of the two panels are 60 in (1.524 m) apart; each panel is 0.33 m wide.
    static let psepPanelTopSeparation: Float = 1.524
    static let psepPanelWidth: Float = 0.330
    static let psepPanelLength: Float = 1.860
    /// The helical antenna points at the Earth (azimuth 272.96°, elevation 59.09°).
    static let earthAzimuth: Float = 272.96
    static let earthElevation: Float = 59.09

    /// Laser Ranging Retro-Reflector: centre of the pallet (x is the mean of the
    /// VP map −2.4 and the catalogue −1.2).
    static let lrrr = SIMD2<Float>(-1.8, 21.5)
    /// The array is tilted 23.5° from horizontal, its face towards the west (east edge high).
    static let lrrrTilt: Float = 23.5
    static let lrrrCubeGrid = 10
    static let lrrrCover = SIMD2<Float>(1.15, 23.05)
    static let lrrrFitting = SIMD2<Float>(-1.15, 21.8)
    /// The fitting's middle: it lies pointing away from the array, its socket end at the mapped spot.
    static var lrrrFittingCentre: SIMD2<Float> { lrrrFitting + SIMD2(0.08, 0) }
    /// Release pins and small hardware discarded 1–2 m from the PSEP.
    static var psepPins: SIMD2<Float> { psep + SIMD2(1.55, -1.0) }
    /// The close-up camera's flat rock during the EASEP deployment (the rock is the terrain's).
    static let alsccRock = SIMD2<Float>(0.65, 20.2)

    // MARK: Flag and solar wind staff (5.1, 5.3)

    /// Where the staff stood. It is lying now (see `FlagBuilder`).
    static let flagBase = SIMD2<Float>(-8.3, -6.8)
    /// The staff fell away from the lander's ascent blast: its top lies towards this bearing.
    static let flagFallBearing: Float = 310
    /// The crossbar flopped over to the south-west side of the fallen staff.
    static let flagCrossbarBearing: Float = 220
    static let flagStaffLength: Float = 2.35
    static let flagCrossbarLength: Float = 1.18
    /// Solar Wind Composition staff, still upright.
    static let swc = SIMD2<Float>(-3.9, -7.1)

    // MARK: TV camera and cable (5.2)

    static let tv = SIMD2<Float>(-15.6, -19.0)
    /// The camera looked back at the lander.
    static let tvBearing: Float = 140
    /// The camera's height above the ground on its tripod (lens axis).
    static let tvHeight: Float = 1.32
    /// The MESA (deployed table) the cable came from; the MESA itself is the lander's.
    static let mesa = SIMD2<Float>(-2.1, -1.3)
    /// Height of the cable's end at the MESA (it hangs from the table edge).
    static let cableMESAHeight: Float = 0.95
    static let cableLength: Float = 30.5
    static let cableRadius: Float = 0.005

    /// Ground points where the cable leaves the MESA's hanging drop and where it rises to the camera.
    static let cableGroundStart = SIMD2<Float>(-2.45, -1.75)
    static var cableGroundEnd: SIMD2<Float> { tv + bearingVector(tvBearing + 180 + 25) * 0.3 }
    /// The camera's cable socket (rear of the body), world x/z and height above the ground at the tripod.
    static var cableCameraEnd: SIMD2<Float> { tv + bearingVector(tvBearing + 180) * 0.16 }

    /// The meander amplitude of the cable's route as the terrain's scratch band assumes it.
    /// The cable itself is laid on the finished ground in 3D (`TVCable`), which solves its own
    /// amplitude for the 100 ft along that surface; it lands within a few centimetres of this
    /// (a test keeps the two together), so the scratches stay under the loops.
    static let cableGuideAmplitude: Float = 0.77
    /// The route's centre (no loops), sparse: for the scratch band the cable dragged (≈0.5 m wide).
    static let cableGuide: [SIMD2<Float>] = cableShape(amplitude: cableGuideAmplitude).guide

    // MARK: Jettisoned and left items (5.6, 5.7, 5.8)

    struct Placed: Sendable {
        var name: String
        var position: SIMD2<Float>
        /// Compass bearing of the object's long axis (or front).
        var heading: Float
        var radius: Float
    }

    /// Everything around the ladder and the MESA. Positions are the reference's estimates,
    /// spread a little outwards (west) as the lift-off blast would have pushed light things.
    static let ladderItems: [Placed] = [
        Placed(name: "plss.1", position: SIMD2(-5.6, 0.45), heading: 200, radius: 0.75),
        Placed(name: "plss.2", position: SIMD2(-6.6, 2.1), heading: 115, radius: 0.75),
        Placed(name: "overshoe.1a", position: SIMD2(-6.1, -0.55), heading: 30, radius: 0.22),
        Placed(name: "overshoe.1b", position: SIMD2(-6.55, -0.2), heading: 75, radius: 0.22),
        Placed(name: "overshoe.2a", position: SIMD2(-8.75, 3.1), heading: 285, radius: 0.22),
        Placed(name: "overshoe.2b", position: SIMD2(-9.2, 3.6), heading: 115, radius: 0.22),
        Placed(name: "lioh.1", position: SIMD2(-7.1, 0.1), heading: 20, radius: 0.3),
        Placed(name: "lioh.2", position: SIMD2(-5.2, 2.55), heading: 95, radius: 0.3),
        Placed(name: "lioh.container", position: SIMD2(-7.9, 2.0), heading: 60, radius: 0.32),
        Placed(name: "bag.trash.1", position: SIMD2(-6.9, 3.2), heading: 140, radius: 0.32),
        Placed(name: "bag.trash.2", position: SIMD2(-8.2, 0.75), heading: 10, radius: 0.28),
        Placed(name: "bag.jettison", position: SIMD2(-1.0, 2.1), heading: 75, radius: 0.30),
        Placed(name: "bag.jettison.trash.1", position: SIMD2(-1.55, 2.6), heading: 30, radius: 0.14),
        Placed(name: "bag.jettison.trash.2", position: SIMD2(-0.45, 2.75), heading: 110, radius: 0.12),
        Placed(name: "lec", position: SIMD2(-5.0, 3.75), heading: 250, radius: 0.85),
        Placed(name: "camera.hasselblad.iva", position: SIMD2(-5.05, 1.5), heading: 70, radius: 0.13),
        Placed(name: "camera.hasselblad.data", position: SIMD2(-3.3, -0.4), heading: 300, radius: 0.13),
        Placed(name: "camera.alscc", position: SIMD2(-4.45, -1.35), heading: 310, radius: 0.65),
        Placed(name: "memorial", position: SIMD2(-4.95, -0.2), heading: 20, radius: 0.10),
        Placed(name: "sampler.handle", position: SIMD2(-4.2, 2.35), heading: 300, radius: 0.55),
        Placed(name: "tool.scoop", position: SIMD2(-4.25, -3.35), heading: 215, radius: 0.45),
        Placed(name: "tool.extension", position: SIMD2(-1.95, -2.9), heading: 255, radius: 0.42),
        Placed(name: "tool.tongs", position: SIMD2(-4.5, -2.45), heading: 330, radius: 0.36),
        Placed(name: "tool.gnomon", position: SIMD2(-5.2, -3.0), heading: 30, radius: 0.30),
        Placed(name: "tool.hammer", position: SIMD2(-3.0, -5.9), heading: 75, radius: 0.22),
        Placed(name: "kapton.cover", position: SIMD2(3.85, 0.0), heading: 40, radius: 0.22),
    ]

    static func item(_ name: String) -> Placed { ladderItems.first { $0.name == name }! }

    /// How each overshoe lies: 0 upright, 1 on its side, 2 sole up. (The second pair, in the
    /// `overshoes` close-up: one on its sole, its empty upper slumped; one on its side with its tread
    /// turned up towards the sun and the camera. Sole up, the empty shoe stood on its tall heel shaft,
    /// balanced on end, and cast a long straight-ended shadow.)
    static func overshoePose(_ name: String) -> Int {
        name.hasSuffix("a") ? 0 : 1
    }

    /// Roll (degrees about the shoe's length) of an overshoe on its side, when it is not left to
    /// chance: past 90° the sole turns up off the vertical.
    static func overshoeRoll(_ name: String) -> Float? {
        name == "overshoe.2b" ? 104 : nil
    }

    /// The patch of soil an overshoe pressed as it settled, for the ground's own dent and lip round
    /// it (`SiteFeatures`): an ellipse `half` (along, across) round `centre`, its long axis `axis`.
    struct ShoeBed: Sendable {
        var centre: SIMD2<Float>
        var axis: SIMD2<Float>
        var half: SIMD2<Float>
        var phase: Float
    }

    /// Upright, the sole's patch; on its side, the side of the upper (the shoe's height lies to the
    /// right of its heading); sole up, the top of the upper.
    static let shoeBeds: [ShoeBed] = ladderItems.filter { $0.name.hasPrefix("overshoe") }.map { it in
        let axis = bearingVector(it.heading)
        switch overshoePose(it.name) {
        case 0: return ShoeBed(centre: it.position, axis: axis, half: SIMD2(0.16, 0.06), phase: it.heading * 0.01)
        case 1: return ShoeBed(centre: it.position + bearingVector(it.heading + 90) * 0.07, axis: axis, half: SIMD2(0.15, 0.05),
                               phase: it.heading * 0.01)
        default: return ShoeBed(centre: it.position + axis * 0.02, axis: axis, half: SIMD2(0.13, 0.05), phase: it.heading * 0.01)
        }
    }

    /// Where each PLSS's remote control unit lies, still on its cable (inside the PLSS footprint).
    static func rcuPosition(_ plss: Placed) -> SIMD2<Float> { plss.position + bearingVector(plss.heading + 100) * 0.5 }

    // MARK: Footprints

    /// Ground circles of every object, for rock scatter and bootprint avoidance.
    /// The cable is not included (use `TVCable.plan` with `cableRadius`), nor the foil scraps
    /// (use `foilScraps(seed:)`).
    static let footprints: [Footprint] = {
        var f: [Footprint] = [
            Footprint(name: "psep", centre: psep, radius: 1.35),
            Footprint(name: "psep.pins", centre: psepPins, radius: 0.18),
            Footprint(name: "lrrr", centre: lrrr, radius: 0.5),
            Footprint(name: "lrrr.cover", centre: lrrrCover, radius: 0.38),
            Footprint(name: "lrrr.fitting", centre: lrrrFittingCentre, radius: 0.25),
            Footprint(name: "flag", centre: flagBase + bearingVector(flagFallBearing) * 1.35
                                                  + bearingVector(flagCrossbarBearing) * 0.45, radius: 1.45),
            Footprint(name: "swc", centre: swc, radius: 0.22),
            Footprint(name: "tv", centre: tv, radius: 0.55),
        ]
        f += ladderItems.map { Footprint(name: $0.name, centre: $0.position, radius: $0.radius) }
        return f
    }()

    // MARK: The lander's keep-out (for tests and scatter)

    /// Footpad centres (reference 4.1) and their radius with a margin.
    static let padCentres: [SIMD2<Float>] = [SIMD2(-4.14, 0.98), SIMD2(4.14, -0.98), SIMD2(-0.98, -4.14), SIMD2(0.98, 4.14)]
    static let padKeepOut: Float = 0.62

    /// True when a ground point at `height` above the soil would collide with the lander's
    /// low parts: a footpad, the low end of a primary strut, a bent probe lying north of
    /// the +Y, −Y and −Z pads, or the engine bell (exit 0.48 m up, 1.5 m across).
    static func insideLander(_ p: SIMD2<Float>, height: Float = 0) -> Bool {
        for c in padCentres where simd_distance(p, c) < padKeepOut { return true }
        // Primary struts: from each pad towards the centre; below ~1.2 m within r 3.0–4.25.
        if height < 1.2 {
            for c in padCentres {
                let inner = c * (3.0 / 4.25)
                if distance(p, segment: c, inner) < 0.25 { return true }
            }
        }
        // Probes trail ~north (bearing 350°) for 1.7 m from three pads (none on the ladder pad).
        if height < 0.1 {
            for c in padCentres.dropFirst() {
                if distance(p, segment: c, c + bearingVector(350) * 1.75) < 0.12 { return true }
            }
        }
        if height < 0.6 && simd_length(p) < 0.95 { return true }
        return false
    }

    // MARK: Insulation debris (reference 7)

    enum FoilKind: Int, Sendable, CaseIterable {
        /// Aluminised Kapton: amber-gold on the film side, silver on the metal side.
        case kapton
        /// Kapton browned by 57 years of sun and thermal cycling.
        case agedKapton
        /// Aluminised Mylar: silver both sides.
        case mylar
        /// Nickel foil / Inconel mesh from the base heat shield: dull grey metal.
        case inconel
    }

    struct Scrap: Sendable {
        var centre: SIMD2<Float>
        /// Longest dimension (m).
        var size: Float
        var heading: Float
        var kind: FoilKind
        var seed: UInt64
    }

    /// Crumpled foil fragments the ascent engine blew off the descent stage: a few dozen
    /// within 10–30 m, more to the west and east (along the ascent path), a handful out to
    /// 150 m. Clear of every footprint above and of the lander's pads.
    static func foilScraps(seed: UInt64) -> [Scrap] {
        var rng = ContentRNG(seed: seed ^ 0xF011_5C2A)
        var out: [Scrap] = []
        func clear(_ p: SIMD2<Float>, _ r: Float) -> Bool {
            if insideLander(p) || simd_length(p) < 4.6 { return false }
            for f in footprints where simd_distance(p, f.centre) < f.radius + r + 0.1 { return false }
            for q in out where simd_distance(p, q.centre) < (r + q.size * 0.5) + 0.2 { return false }
            // Keep off the cable.
            for g in cableGuide where simd_distance(p, g) < r + 0.5 { return false }
            return true
        }
        let plan: [(count: Int, rMin: Float, rMax: Float)] = [(6, 5.5, 10), (30, 10, 30), (8, 30, 100), (3, 100, 150)]
        for band in plan {
            var placed = 0, tries = 0
            while placed < band.count && tries < band.count * 60 {
                tries += 1
                // Bearing: two lobes, east and west, plus a uniform share.
                var bearing: Float
                if rng.chance(0.7) {
                    bearing = (rng.chance(0.5) ? 90 : 270) + rng.gauss() * 32
                } else {
                    bearing = rng.range(0, 360)
                }
                let d = band.rMin + (band.rMax - band.rMin) * pow(rng.unit(), 1.4)
                let p = bearingVector(bearing) * d
                // Size 5–32 cm, mostly small (log-uniform, skewed); bigger sheets lay on the soil
                // as one broad mirror that flashed white at a camera looking towards the sun.
                let size = 0.05 * pow(10, 0.8 * pow(rng.unit(), 1.3))
                let kindRoll = rng.unit()
                // Mylar (silver both sides) is the thin outer film that shredded small; a scrap of
                // it a hand across or more caught the sun up-sun as a white card on the soil.
                var kind: FoilKind = kindRoll < 0.48 ? .kapton : kindRoll < 0.74 ? .agedKapton : kindRoll < 0.88 ? .mylar : .inconel
                if kind == .mylar && size > 0.16 { kind = .kapton }
                let s = Scrap(centre: p, size: size, heading: rng.range(0, 360), kind: kind, seed: rng.next())
                guard clear(p, size * 0.5) else { continue }
                out.append(s)
                placed += 1
            }
        }
        return out
    }

    // MARK: Helpers

    /// Horizontal unit vector (x, z) along compass `bearing` degrees.
    static func bearingVector(_ bearing: Float) -> SIMD2<Float> {
        let b = bearing * .pi / 180
        return SIMD2(sin(b), -cos(b))
    }

    static func distance(_ p: SIMD2<Float>, segment a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
        let ab = b - a
        let t = simd_clamp(simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-9), 0, 1)
        return simd_distance(p, a + ab * t)
    }

    // MARK: The cable's shape

    /// The cable's route on the ground in plan, before it is laid on the terrain.
    struct CableShape: Sendable {
        /// Dense plan points (≈1.2 cm apart) from where the MESA drop meets the soil to where
        /// the rise to the camera leaves it.
        var plan: [SIMD2<Float>]
        /// Height of the cable's underside above the surface it rests on: loops stand up to
        /// ~10 cm and the spiral set of the storage reel lifts it a little where the coil
        /// turns over (it kept that set in 1/6 g). 0 = lying on the ground.
        var lift: [Float]
        /// The route's centre without loops and coil, points ~0.5 m apart.
        var guide: [SIMD2<Float>]
    }

    /// Loops the cable kept from its storage reel: guide arc length where each starts,
    /// radius, the guide distance covered while it turns, its side and how far it stands up.
    private struct Loop { var s: Float; var radius: Float; var advance: Float; var side: Float; var tilt: Float }
    /// The storage set left the loops lying on the soil, sagged flat in the low gravity over
    /// the years, the far side raised at most a centimetre or two (lift ≈ 2 · radius · sin tilt).
    /// Standing up 2–7 cm as clean circles they read as rings drawn on the ground.
    private static let loops: [Loop] = [
        Loop(s: 2.1, radius: 0.13, advance: 0.20, side: 1, tilt: 4),
        Loop(s: 5.4, radius: 0.16, advance: 0.26, side: -1, tilt: 2),
        Loop(s: 9.2, radius: 0.12, advance: 0.17, side: 1, tilt: 5),
        Loop(s: 12.9, radius: 0.15, advance: 0.24, side: -1, tilt: 2.5),
        Loop(s: 16.6, radius: 0.11, advance: 0.16, side: 1, tilt: 3.5),
        Loop(s: 19.8, radius: 0.15, advance: 0.22, side: 1, tilt: 1.5),
    ]

    /// A loop's shape round its turn (th 0 → 2π): an uneven oval, not a circle. The radius along
    /// the route and across it differ (the loop was pulled out one way), and wanders round the
    /// turn where the cable kinked; the perimeter stays close to the circle's, so the cable's
    /// solved length is unchanged. Returns the offsets along and across the route.
    static func loopOffset(_ th: Float, radius r: Float, key: Float) -> (along: Float, across: Float) {
        let squash = 0.22 * Noise.perlin(key * 1.7, 0.3, seed: 916)
        let wob = 1 + 0.16 * Noise.perlin(th * 0.9 + key * 3.1, 1.1, seed: 917) + 0.07 * Noise.perlin(th * 2.3 + key, 2.7, seed: 918)
        return (r * (1 + squash) * wob * sin(th), r * (1 - squash) * wob * (1 - cos(th)))
    }

    /// The route for a meander amplitude (m): the same guide wander, loops and coil at any
    /// amplitude, so the length can be solved for (see `TVCable`).
    static func cableShape(amplitude: Float) -> CableShape {
        let a = cableGroundStart, b = cableGroundEnd
        let ab = b - a
        let L = simd_length(ab)
        let t = ab / L
        let n = SIMD2<Float>(-t.y, t.x)   // left of the direction of travel
        // Guide: the straight run with a slow meander (zero at both ends).
        func guide(_ s: Float) -> SIMD2<Float> {
            let u = s / L
            let env = sin(min(max(u, 0), 1) * .pi)
            let w = 0.55 * sin(2 * .pi * s / 8.7 + 0.6) + 0.30 * sin(2 * .pi * s / 3.9 + 2.2) + 0.15 * sin(2 * .pi * s / 1.7 + 0.4)
            return a + t * s + n * (amplitude * env * w)
        }
        var plan: [SIMD2<Float>] = []
        var lift: [Float] = []
        var guidePts: [SIMD2<Float>] = []
        var s: Float = 0
        var coil: Float = 0   // phase of the small spiral set between loops
        while s <= L {
            let g = guide(s)
            let ahead = guide(min(L, s + 0.02)), behind = guide(max(0, s - 0.02))
            var tg = ahead - behind
            tg = simd_length(tg) > 1e-6 ? simd_normalize(tg) : t
            let ng = SIMD2<Float>(-tg.y, tg.x)
            if guidePts.isEmpty || simd_distance(guidePts.last!, g) >= 0.5 { guidePts.append(g) }

            // The small spiral set (a stretched spring): side-to-side waves that lift where the
            // coil turns over. Its phase holds still through the loops so the cable stays smooth.
            // The coil's set is uneven along the cable: some stretches were pulled straighter
            // than others, and the turns are not evenly spaced.
            let env = max(0, min(1, 0.5 + 0.5 * sin(s * 0.9 + 1.3) + 0.45 * Noise.perlin(s * 0.7, 0.4, seed: 913)))
            let jitter = 1 + 0.35 * Noise.perlin(s * 2.3, 1.7, seed: 914)
            var p = g + ng * (0.028 * env * jitter * sin(coil))
            var h: Float = 0.022 * env * jitter * max(0, cos(coil))
            var step: Float = 0.012
            if let loop = loops.first(where: { s >= $0.s && s < $0.s + $0.advance }) {
                let u = (s - loop.s) / loop.advance
                let th = 2 * Float.pi * u
                let tilt = loop.tilt * .pi / 180
                let o = loopOffset(th, radius: loop.radius, key: loop.s)
                p += tg * o.along + ng * (loop.side * o.across * cos(tilt))
                h += o.across * sin(tilt)
                step = 0.012 * loop.advance / (2 * .pi * loop.radius)
            } else {
                coil += step * 2 * .pi / (0.34 * (1 + 0.3 * Noise.perlin(s * 0.9, 2.9, seed: 915)))
            }
            // Fade the lifts at the two ends so the cable meets its hanging runs on the soil.
            let endFade = min(1, min(s, L - s) / 0.4)
            plan.append(p)
            lift.append(h * max(0, endFade))
            s += step
        }
        if simd_distance(plan.last!, b) > 1e-4 { plan.append(b); lift.append(0) }
        guidePts.append(b)
        return CableShape(plan: plan, lift: lift, guide: guidePts)
    }

    /// Lifts the later pass wherever the cable crosses over itself, so the two passes are a
    /// cable diameter apart, with a smooth ramp either side. `lift` is any height of the
    /// centre line (absolute heights work as well as heights above the ground).
    static func resolveCrossings(_ plan: [SIMD2<Float>], _ lift: inout [Float]) {
        let clearance = 2 * cableRadius + 0.0015
        let cell: Float = 0.02
        var grid: [SIMD2<Int32>: [Int]] = [:]
        func key(_ p: SIMD2<Float>) -> SIMD2<Int32> { SIMD2(Int32(floor(p.x / cell)), Int32(floor(p.y / cell))) }
        for (i, p) in plan.enumerated() { grid[key(p), default: []].append(i) }
        // Arc length along the plan, to skip neighbours along the cable.
        var arc = [Float](repeating: 0, count: plan.count)
        for i in 1..<plan.count { arc[i] = arc[i - 1] + simd_distance(plan[i], plan[i - 1]) }
        for _ in 0..<3 {
            var raised = false
            for j in plan.indices {
                let kj = key(plan[j])
                var need: Float = lift[j]
                for dx in -1...1 { for dy in -1...1 {
                    guard let list = grid[kj &+ SIMD2(Int32(dx), Int32(dy))] else { continue }
                    for i in list where i < j && arc[j] - arc[i] > 0.08 {
                        let d = simd_distance(plan[i], plan[j])
                        if d < clearance {
                            // Vertical separation needed at this planar distance.
                            let dy2 = sqrt(max(0, clearance * clearance - d * d))
                            if lift[j] < lift[i] + dy2 { need = max(need, lift[i] + dy2) }
                        }
                    }
                } }
                if need > lift[j] + 1e-5 {
                    raised = true
                    let rise = need - lift[j]
                    // Ramp over ±6 cm of cable.
                    var k = j
                    while k >= 0 && arc[j] - arc[k] < 0.06 {
                        let w = 1 - (arc[j] - arc[k]) / 0.06
                        lift[k] = max(lift[k], need - rise * (1 - w * w))
                        k -= 1
                    }
                    k = j + 1
                    while k < plan.count && arc[k] - arc[j] < 0.06 {
                        let w = 1 - (arc[k] - arc[j]) / 0.06
                        lift[k] = max(lift[k], need - rise * (1 - w * w))
                        k += 1
                    }
                    lift[j] = need
                }
            }
            if !raised { break }
        }
    }
}
