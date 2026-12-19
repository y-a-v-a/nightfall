import Foundation
import simd

/// How someone moved along a path (reference 5.9).
enum Gait: String, Sendable {
    /// Flat-footed walking, one foot in front of the other: 0.39 ± 0.08 m steps.
    case walk
    /// Armstrong's lope to Little West: 0.8-1.2 m strides, toe-heavy, scuffed.
    case lope
    /// Kangaroo hop: both feet side by side, pairs 0.6-0.9 m apart.
    case hop
    /// Side-stepping (Armstrong carrying the TV camera out).
    case sideways
}

enum Walker: String, Sendable { case armstrong, aldrin, visitor }

/// One walked path: the data the prints were made from, kept for tests and for
/// other generators (the TV cable, the items agent's footprints near objects).
struct WalkPath: Sendable {
    var name: String
    var walker: Walker
    var gait: Gait
    var points: [SIMD2<Float>]
    /// Index range of this path's prints in `TerrainLayout.prints`.
    var printRange: Range<Int> = 0..<0

    var length: Float {
        var l: Float = 0
        for i in 1..<points.count { l += simd_distance(points[i - 1], points[i]) }
        return l
    }
}

/// A spot where someone stood working and shuffled about.
struct WorkSpot: Sendable {
    var name: String
    var centre: SIMD2<Float>
    var radius: Float
    var weight: Float
}

/// Lays bootprints along paths with a gait, deterministically.
struct Strider {
    var rng: SplitMix
    var prints: [Bootprint] = []
    let avoid: [(SIMD2<Float>, Float)]
    let sole: Sole

    /// A second stream for how each step is turned and pressed, so the positions of the prints
    /// (from `rng`) do not move when the per-print variation changes.
    var aux: SplitMix
    /// The walker's slowly wandering heading about the path (radians).
    var wander: Float = 0

    init(seed: UInt64, avoid: [(SIMD2<Float>, Float)], sole: Sole = .apollo) {
        rng = SplitMix(seed: seed)
        aux = SplitMix(seed: seed ^ 0x5EED_A0C5_0517)
        self.avoid = avoid
        self.sole = sole
    }

    /// The turn of one step about the path direction: the foot's own toe-out (left and right turn
    /// out to opposite sides), the walker's slow wander, the step's own jitter, and now and then a
    /// pivot (looking round, turning to the work). Real gait, not one stamp along a ruled line.
    mutating func stepTurn(side: Float, pivots: Float = 0.06) -> Float {
        wander = 0.7 * wander + 0.075 * aux.gauss()
        var turn = side * (0.05 + 0.09 * aux.unit()) + wander + 0.06 * aux.gauss()
        if aux.unit() < pivots { turn += (aux.unit() < 0.5 ? -1 : 1) * (0.3 + 0.5 * aux.unit()) }
        return turn
    }

    func blocked(_ p: SIMD2<Float>) -> Bool {
        for (c, r) in avoid where simd_distance_squared(p, c) < r * r { return true }
        return false
    }

    /// Softening by the lift-off blast within a few metres of the lander (reference 7).
    mutating func softening(at p: SIMD2<Float>) -> Float {
        let r = simd_length(p)
        return (1 - TMath.smoothstep(3.5, 8, r)) * (0.35 + 0.5 * rng.unit())
    }

    mutating func press(_ p: SIMD2<Float>, heading: Float, foot: Foot, depth: Float, tilt: Float = 0, scuff: Float = 0) {
        guard !blocked(p) else { return }
        // Prints are 0.3-3 cm deep (reference 3.3); toe-heavy lope prints are capped at 2.8 cm.
        var b = Bootprint(centre: p, heading: heading, foot: foot, sole: sole, depth: min(max(depth, 0.003), 0.028))
        b.tilt = tilt
        b.scuff = scuff
        b.softening = sole == .modern ? 0 : softening(at: p)
        b.phase = rng.unit() * Bootprint.ribPitch
        b.random = rng.unit()
        // Reuse the per-print seed: no changes to route sampling or subsequent steps.
        let u = b.random
        b.lengthScale = 0.92 + 0.16 * (0.5 + 0.5 * sin(u * 137))
        b.heading += 0.12 * sin(u * 193)
        b.depth = min(0.028, max(0.003, b.depth * (0.68 + 0.64 * (0.5 + 0.5 * sin(u * 113)))))
        if u < 0.3 {
            b.partial = u < 0.15 ? 0.95 : -0.95
            b.tilt = u < 0.15 ? 0.45 : -0.45
            b.scuff = max(b.scuff, 0.035 + 0.07 * (u / 0.3))
        }
        // How it was pressed, from its own stream: wall from a crisp cut to a crumbled slope, the
        // powder heaped from almost none to a ragged bank, and one in eight slid forward.
        var v = SplitMix(seed: UInt64(b.random.bitPattern) &* 0x2545_F491 ^ 0xB007)
        b.wall = 0.2 + 0.5 * pow(v.unit(), 3) + (sole == .modern ? 0 : 0.15 * b.softening)
        b.rim = 0.25 + 1.25 * pow(v.unit(), 1.4)
        if !(u < 0.3) && v.unit() < 0.13 {
            b.drag = 0.025 + 0.06 * v.unit()
            b.rim *= 1.3
        }
        // Partial and lightly loaded prints are shallower still; a few are deep where the foot
        // came down hard.
        b.depth = min(0.028, max(0.003, b.depth * (0.9 + 0.45 * v.unit())))
        // Occasional short settling steps overlap a preceding sole rather than
        // repeating a regular stride. Keep side and forward offsets small.
        if u > 0.83, let previous = prints.last, simd_distance(previous.centre, p) < 0.65 {
            b.centre = p * 0.65 + previous.centre * 0.35
            if blocked(b.centre) { b.centre = p }
        }
        prints.append(b)
    }

    /// Smooth path through the points (Catmull-Rom), sampled every ~5 cm.
    static func densify(_ pts: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard pts.count > 1 else { return pts }
        var out: [SIMD2<Float>] = []
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            let n = max(2, Int(simd_distance(p1, p2) / 0.05))
            for k in 0..<n {
                let t = Float(k) / Float(n)
                let t2 = t * t, t3 = t2 * t
                let a: SIMD2<Float> = 2 * p1
                let b: SIMD2<Float> = (p2 - p0) * t
                let c0: SIMD2<Float> = 2 * p0 - 5 * p1
                let c1: SIMD2<Float> = 4 * p2 - p3
                let c: SIMD2<Float> = (c0 + c1) * t2
                let d0: SIMD2<Float> = 3 * p1 - p0
                let d1: SIMD2<Float> = p3 - 3 * p2
                let d: SIMD2<Float> = (d0 + d1) * t3
                let sum: SIMD2<Float> = a + b + c + d
                out.append(0.5 * sum)
            }
        }
        out.append(pts.last!)
        return out
    }

    /// Walks the path with `gait`. `depthScale` scales print depths (soft crater rims).
    mutating func walk(_ points: [SIMD2<Float>], gait: Gait, depth: (SIMD2<Float>) -> Float) {
        let path = Self.densify(points)
        guard path.count > 1 else { return }
        var cumulative: [Float] = [0]
        for i in 1..<path.count { cumulative.append(cumulative[i - 1] + simd_distance(path[i - 1], path[i])) }
        let total = cumulative.last!
        func at(_ s: Float) -> (SIMD2<Float>, SIMD2<Float>) {
            var lo = 0, hi = cumulative.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if cumulative[m] < s { lo = m } else { hi = m } }
            let seg = max(cumulative[hi] - cumulative[lo], 1e-5)
            let t = min(max((s - cumulative[lo]) / seg, 0), 1)
            let p = path[lo] + (path[hi] - path[lo]) * t
            let a = path[max(lo - 3, 0)], b = path[min(hi + 3, path.count - 1)]
            let dir = simd_normalize(b - a + SIMD2(1e-6, 0))
            return (p, dir)
        }
        var s: Float = rng.unit() * 0.2
        var foot: Foot = rng.unit() < 0.5 ? .left : .right
        while s < total {
            let (p, dir) = at(s)
            let heading = atan2(dir.y, dir.x)
            let left = SIMD2<Float>(dir.y, -dir.x)
            switch gait {
            case .walk:
                let side: Float = foot == .left ? 1 : -1
                let stance = 0.085 + 0.025 * rng.unit()
                let toeOut = side * (0.06 + 0.06 * rng.unit())
                let q = p + left * side * stance + dir * 0.03 * rng.gauss()
                let d = depth(q) * (0.75 + 0.5 * rng.unit())
                let scuff: Float = rng.unit() < 0.3 ? 0.04 + 0.12 * rng.unit() : 0
                let jitter = 0.07 * rng.gauss()
                press(q, heading: heading + 0.4 * (toeOut + jitter) + stepTurn(side: side), foot: foot, depth: d,
                      tilt: 0.15 * rng.gauss(), scuff: scuff)
                s += max(0.22, 0.39 + 0.08 * rng.gauss())
                foot = foot == .left ? .right : .left
            case .lope:
                // A loping gait: long airborne strides, one foot leading, landing toe-heavy.
                let side: Float = foot == .left ? 1 : -1
                let q = p + left * side * (0.06 + 0.05 * rng.unit()) + left * 0.05 * rng.gauss()
                let d = depth(q) * (1.1 + 0.4 * rng.unit())
                press(q, heading: heading + side * 0.08 + 0.08 * rng.gauss() + 0.5 * stepTurn(side: side, pivots: 0), foot: foot, depth: d,
                      tilt: 0.35 + 0.2 * rng.unit(), scuff: rng.unit() < 0.6 ? 0.08 + 0.15 * rng.unit() : 0)
                s += 0.8 + 0.4 * rng.unit()
                foot = foot == .left ? .right : .left
            case .hop:
                let stance = 0.09 + 0.04 * rng.unit()
                for (f, side) in [(Foot.left, Float(1)), (Foot.right, Float(-1))] {
                    let q = p + left * side * stance + dir * 0.03 * rng.gauss()
                    press(q, heading: heading + side * 0.1 + 0.06 * rng.gauss() + 0.6 * stepTurn(side: side, pivots: 0.03), foot: f, depth: depth(q) * (0.9 + 0.4 * rng.unit()),
                          tilt: 0.2 * rng.gauss(), scuff: rng.unit() < 0.4 ? 0.05 + 0.1 * rng.unit() : 0)
                }
                s += 0.6 + 0.3 * rng.unit()
            case .sideways:
                // Facing across the path, stepping sideways: feet side by side along it.
                let face = heading + (rng.unit() < 0.5 ? 1 : -1) * 0.0 + Float.pi / 2
                let side: Float = foot == .left ? 1 : -1
                let q = p + dir * side * 0.08 + left * 0.04 * rng.gauss()
                press(q, heading: face + 0.1 * rng.gauss() + 0.5 * stepTurn(side: side, pivots: 0.04), foot: foot, depth: depth(q) * (0.8 + 0.4 * rng.unit()), scuff: rng.unit() < 0.5 ? 0.06 : 0)
                s += 0.18 + 0.1 * rng.unit()
                foot = foot == .left ? .right : .left
            }
        }
    }

    /// Standing and shuffling round a work spot: turning steps, many overlapping prints.
    mutating func shuffle(at spot: SIMD2<Float>, radius: Float, count: Int, facing: SIMD2<Float>?, depth: (SIMD2<Float>) -> Float) {
        for _ in 0..<count {
            let a = rng.unit() * 2 * .pi
            let r = radius * sqrt(rng.unit())
            let q = spot + SIMD2(cos(a), sin(a)) * r
            var heading = rng.unit() * 2 * .pi
            if let f = facing, rng.unit() < 0.7 {
                let d = f - q
                heading = atan2(d.y, d.x) + 0.5 * rng.gauss()
            }
            let foot: Foot = rng.unit() < 0.5 ? .left : .right
            let d = depth(q) * (0.6 + 0.6 * rng.unit())
            press(q, heading: heading, foot: foot, depth: d,
                  tilt: 0.25 * rng.gauss(), scuff: rng.unit() < 0.35 ? 0.03 + 0.1 * rng.unit() : 0)
            // Turning on the spot: the same foot set down again a few centimetres on, swung round
            // by 10-35°, cutting its own earlier print.
            if aux.unit() < 0.3 {
                let turn = (aux.unit() < 0.5 ? -1 : 1) * (0.17 + 0.43 * aux.unit())
                let shift = SIMD2(cos(heading + turn), sin(heading + turn)) * (0.02 + 0.06 * aux.unit())
                    + SIMD2(-sin(heading), cos(heading)) * 0.03 * aux.gauss()
                press(q + shift, heading: heading + turn, foot: foot, depth: d * (0.6 + 0.5 * aux.unit()),
                      tilt: 0.3 * aux.gauss(), scuff: aux.unit() < 0.5 ? 0.03 + 0.06 * aux.unit() : 0)
            }
        }
    }
}

/// SplitMix64, local to the layout so the layout does not depend on DemoKit's stream order.
struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed ^ 0x6A09_E667_F3BC_C909 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func unit() -> Float { Float(next() >> 40) * (1.0 / 16_777_216.0) }
    mutating func gauss() -> Float { (unit() + unit() + unit() - 1.5) * 2 }
    mutating func range(_ a: Float, _ b: Float) -> Float { a + (b - a) * unit() }
}

/// The walks of 21 July 1969 (reference 5.9 and the camera stations of 6.2), and today's visit.
enum Traverses {
    // Places (x east, z south, metres).
    static let ladderFoot = SIMD2<Float>(-4.9, 1.3)
    static let mesaFront = SIMD2<Float>(-2.9, -1.9)
    static let seqBay = SIMD2<Float>(2.7, 1.9)
    static let flag = SIMD2<Float>(-8.3, -6.8)
    static let swc = SIMD2<Float>(-3.9, -7.1)
    static let tv = SIMD2<Float>(-15.6, -19.0)
    static let lrrr = SIMD2<Float>(-1.8, 21.5)
    static let psep = SIMD2<Float>(-0.2, 28.5)
    static let pan2 = SIMD2<Float>(-15.1, 2.8)
    static let pan3 = SIMD2<Float>(-1.5, -12.1)
    static let pan4 = SIMD2<Float>(17.0, 10.1)
    static let pan5 = SIMD2<Float>(56.1, 8.6)
    /// The famous print of AS11-40-5878, on pristine soil 0.7 m north of the camera at (−10.4, −3.3).
    static let famousPrint = SIMD2<Float>(-10.4, -4.0)
    /// Where today's visitor stopped (the hero camera).
    static let visitorStop = SIMD2<Float>(9.0, 12.0)

    static let workSpots: [WorkSpot] = [
        WorkSpot(name: "ladder foot", centre: ladderFoot, radius: 1.0, weight: 3.0),
        WorkSpot(name: "MESA", centre: mesaFront, radius: 0.9, weight: 4.0),
        WorkSpot(name: "bulk sample", centre: SIMD2(-4.3, -3.6), radius: 1.2, weight: 2.2),
        WorkSpot(name: "contingency sample", centre: SIMD2(-3.6, -0.6), radius: 0.7, weight: 1.2),
        WorkSpot(name: "flag", centre: SIMD2(-7.9, -6.3), radius: 1.0, weight: 2.0),
        WorkSpot(name: "SWC", centre: SIMD2(-3.4, -6.5), radius: 0.8, weight: 1.5),
        WorkSpot(name: "core tubes", centre: SIMD2(-4.6, -8.3), radius: 0.8, weight: 1.0),
        WorkSpot(name: "TV path start", centre: SIMD2(-5.6, -4.6), radius: 1.0, weight: 1.2),
        WorkSpot(name: "north samples", centre: SIMD2(-0.6, -6.4), radius: 1.3, weight: 1.2),
        WorkSpot(name: "+Y pad", centre: SIMD2(-1.9, -5.4), radius: 0.8, weight: 0.8),
        WorkSpot(name: "visor camera", centre: SIMD2(-3.4, -4.1), radius: 0.5, weight: 0.8),
        WorkSpot(name: "Aldrin in the visor", centre: SIMD2(-0.2, -6.4), radius: 0.6, weight: 0.8),
        WorkSpot(name: "Pan 1", centre: SIMD2(-5.6, 0.9), radius: 0.6, weight: 1.0),
        WorkSpot(name: "SEQ bay", centre: seqBay, radius: 1.0, weight: 1.8),
        WorkSpot(name: "south of the LM", centre: SIMD2(1.2, 6.2), radius: 1.2, weight: 0.8),
        WorkSpot(name: "north-east", centre: SIMD2(3.6, -3.8), radius: 1.0, weight: 0.6),
        WorkSpot(name: "west samples", centre: SIMD2(-8.4, 3.2), radius: 1.2, weight: 1.0),
        WorkSpot(name: "-Z pad photos", centre: SIMD2(5.2, -1.6), radius: 0.7, weight: 0.5),
    ]

    /// Places nobody stepped: under the stage, on the footpads, at the objects, and
    /// round the print of AS11-40-5878 (photographed on pristine soil).
    static var avoid: [(SIMD2<Float>, Float)] {
        var a: [(SIMD2<Float>, Float)] = [(SIMD2(0, 0), 2.1)]
        for pad in LunarTerrain.footpads { a.append((pad, 0.62)) }
        a += [(flag, 0.22), (swc, 0.15), (tv, 0.45), (lrrr, 0.55), (psep, 0.7), (SIMD2(-0.4, 25.9), 0.45),
              (famousPrint, 0.75)]
        // The EASEP and the TV stand on undisturbed soil: no print reaches under them.
        let standing: Set<String> = ["psep", "psep.pins", "lrrr", "lrrr.cover", "lrrr.fitting", "swc", "tv"]
        for f in ItemLayout.footprints where standing.contains(f.name) { a.append((f.centre, f.radius + 0.12)) }
        return a
    }

    /// Routes a straight leg round the descent stage if it would pass under it.
    static func route(_ a: SIMD2<Float>, _ b: SIMD2<Float>, jitter: SIMD2<Float>) -> [SIMD2<Float>] {
        let (d, t) = TMath.segmentDistance(.zero, a, b)
        var mid = (a + b) * 0.5 + jitter
        if d < 3.0 && t > 0.05 && t < 0.95 {
            let m = a + (b - a) * t
            let out = simd_length(m) > 0.1 ? simd_normalize(m) : simd_normalize(SIMD2(-(b - a).y, (b - a).x))
            mid = out * 3.6 + jitter * 0.3
            return [a, mid, b]
        }
        return [a, mid, b]
    }

    struct Result {
        var prints: [Bootprint]
        var paths: [WalkPath]
    }

    static func generate(seed: UInt64, softRim: @escaping (SIMD2<Float>) -> Float) -> Result {
        var paths: [WalkPath] = []
        var prints: [Bootprint] = []
        let avoidZones = avoid
        func depthFn(_ base: Float) -> (SIMD2<Float>) -> Float {
            { p in base * softRim(p) }
        }
        func add(_ name: String, _ walker: Walker, _ gait: Gait, _ pts: [SIMD2<Float>], depth: Float = 0.014, sub: UInt64) {
            var s = Strider(seed: seed &+ sub &* 0x9E37_79B9, avoid: avoidZones)
            s.walk(pts, gait: gait, depth: depthFn(depth))
            let start = prints.count
            prints += s.prints
            paths.append(WalkPath(name: name, walker: walker, gait: gait, points: pts, printRange: start..<prints.count))
        }
        func mill(_ name: String, _ c: SIMD2<Float>, _ r: Float, _ n: Int, facing: SIMD2<Float>? = nil, depth: Float = 0.012, sub: UInt64) {
            var s = Strider(seed: seed &+ sub &* 0xC2B2_AE3D, avoid: avoidZones)
            s.shuffle(at: c, radius: r, count: max(1, n * 2 / 3), facing: facing, depth: depthFn(depth))
            let start = prints.count
            prints += s.prints
            paths.append(WalkPath(name: name, walker: .aldrin, gait: .walk, points: [c, c], printRange: start..<prints.count))
        }

        // The core: walks between the work spots, weighted (densest west and north), plus
        // shuffling at each spot. "Almost every square decimetre printed."
        var rng = SplitMix(seed: seed ^ 0xC0DE)
        let totalWeight = workSpots.reduce(0) { $0 + $1.weight }
        func pick() -> WorkSpot {
            var u = rng.unit() * totalWeight
            for w in workSpots { u -= w.weight; if u <= 0 { return w } }
            return workSpots.last!
        }
        for k in 0..<85 {
            let a = pick()
            var b = pick()
            if b.name == a.name { b = pick() }
            let pa = a.centre + SIMD2(rng.gauss(), rng.gauss()) * a.radius * 0.5
            let pb = b.centre + SIMD2(rng.gauss(), rng.gauss()) * b.radius * 0.5
            let jitter = SIMD2(rng.gauss(), rng.gauss()) * 0.6
            let gait: Gait = rng.unit() < 0.12 ? .hop : .walk
            add("core \(k)", rng.unit() < 0.5 ? .armstrong : .aldrin, gait, route(pa, pb, jitter: jitter), sub: UInt64(1000 + k))
        }
        for (i, w) in workSpots.enumerated() {
            let n = Int(18 * w.weight * w.radius + 8)
            mill("work: \(w.name)", w.centre, w.radius, n, facing: w.name == "MESA" ? SIMD2(-2.1, -1.3) : nil, sub: UInt64(2000 + i))
        }

        // Path to the TV, 24 m north-west: carried out sideways, walked back, revisited.
        add("TV out (sideways)", .armstrong, .sideways,
            [SIMD2(-3.4, -2.6), SIMD2(-6.6, -5.6), SIMD2(-9.6, -10.2), SIMD2(-12.6, -14.8), SIMD2(-15.0, -18.2)], sub: 10)
        add("TV back", .armstrong, .walk,
            [SIMD2(-15.4, -18.0), SIMD2(-12.0, -14.6), SIMD2(-9.2, -9.6), SIMD2(-6.4, -5.2), SIMD2(-3.6, -2.4)], sub: 11)
        add("TV again", .armstrong, .walk,
            [SIMD2(-4.0, -2.9), SIMD2(-7.6, -6.4), SIMD2(-10.8, -11.4), SIMD2(-13.6, -16.0), SIMD2(-15.9, -18.4),
             SIMD2(-13.1, -15.8), SIMD2(-9.0, -11.0), SIMD2(-5.8, -6.0), SIMD2(-3.2, -3.0)], sub: 12)
        add("flag salute camera", .armstrong, .walk, [SIMD2(-8.2, -7.6), SIMD2(-9.4, -11.0), SIMD2(-9.6, -14.3), SIMD2(-8.6, -10.5), SIMD2(-7.6, -7.4)], sub: 13)
        mill("TV tripod", tv + SIMD2(0.3, 0.6), 0.9, 40, facing: tv, sub: 14)
        mill("flag salute", SIMD2(-9.6, -14.3), 0.5, 12, facing: flag, sub: 15)

        // The EASEP: from the SEQ bay south over crater γ's rim (deep prints) to the LRRR and PSEP.
        add("EASEP carry (Aldrin)", .aldrin, .walk,
            [seqBay + SIMD2(0.2, 0.4), SIMD2(5.0, 5.4), SIMD2(6.2, 8.9), SIMD2(5.0, 12.6), SIMD2(2.2, 17.4), SIMD2(0.2, 22.6), SIMD2(-0.3, 27.0)],
            depth: 0.017, sub: 20)
        add("EASEP carry (Armstrong)", .armstrong, .walk,
            [seqBay + SIMD2(-0.4, 0.6), SIMD2(2.6, 6.0), SIMD2(1.4, 12.0), SIMD2(-0.6, 17.0), SIMD2(-1.6, 20.6)], depth: 0.016, sub: 21)
        add("EASEP return", .aldrin, .walk,
            [SIMD2(-0.8, 26.6), SIMD2(-0.2, 21.0), SIMD2(1.0, 15.0), SIMD2(2.8, 8.0), SIMD2(2.4, 3.2)], sub: 22)
        add("EASEP return 2", .armstrong, .walk,
            [SIMD2(-2.4, 21.0), SIMD2(-1.4, 15.0), SIMD2(0.2, 9.0), SIMD2(1.2, 4.0)], sub: 23)
        add("5948/5949 cameras", .aldrin, .walk, [SIMD2(0.6, 29.6), SIMD2(1.6, 34.8), SIMD2(-1.4, 35.3), SIMD2(-1.2, 30.2)], sub: 24)
        add("LRRR close-up camera", .aldrin, .walk, [SIMD2(-2.6, 22.6), SIMD2(-4.1, 24.5), SIMD2(-2.9, 22.8)], sub: 25)
        mill("PSEP levelling", psep + SIMD2(0, -0.2), 2.6, 260, facing: psep, depth: 0.013, sub: 26)
        mill("LRRR", lrrr + SIMD2(0.1, 0.3), 1.9, 120, facing: lrrr, sub: 27)
        mill("ALSCC rock", SIMD2(0.65, 19.6), 0.6, 14, sub: 28)

        // Armstrong's run to Little West: a single line of loping prints east past Pan 4 to
        // Pan 5 on the WSW rim, back a little to the north (5962 at ~(34, 9)).
        add("run to Little West", .armstrong, .lope,
            [SIMD2(10.0, 5.0), SIMD2(13.6, 8.4), pan4, SIMD2(26.0, 10.0), SIMD2(36.0, 9.6), SIMD2(46.0, 9.1), pan5 + SIMD2(-0.6, 0.1)], sub: 30)
        mill("Pan 4", pan4, 0.5, 10, facing: SIMD2(30, 10), sub: 31)
        mill("Pan 5", pan5, 0.7, 24, facing: SIMD2(69.5, -3), sub: 32)
        add("run back", .armstrong, .lope,
            [pan5 + SIMD2(-0.3, -0.7), SIMD2(46.0, 8.0), SIMD2(34.0, 9.0), SIMD2(24.0, 9.0), SIMD2(15.0, 7.0), SIMD2(9.0, 4.0)], sub: 33)
        add("to the run", .armstrong, .walk, [seqBay + SIMD2(0.6, 0.0), SIMD2(6.0, 3.0), SIMD2(10.0, 5.0)], sub: 34)

        // Short loops: Pan 2 on Double Crater's NE rim, Pan 3 north, loops NE and E,
        // the SEQ-bay photo station, the footpad inspection round the stage.
        add("Pan 2", .aldrin, .walk, [ladderFoot, SIMD2(-9.6, 2.4), pan2, SIMD2(-10.4, 1.4), ladderFoot + SIMD2(-0.3, -0.4)], sub: 40)
        mill("Pan 2 station", pan2, 0.5, 16, facing: SIMD2(-2, 0), sub: 41)
        add("Pan 3", .aldrin, .walk, [mesaFront, SIMD2(-2.4, -7.6), pan3, SIMD2(-0.8, -8.0), SIMD2(-1.8, -3.6)], sub: 42)
        mill("Pan 3 station", pan3, 0.5, 14, sub: 43)
        add("loop NE/E", .aldrin, .walk,
            [SIMD2(1.8, -4.4), SIMD2(6.6, -8.6), SIMD2(12.4, -4.8), SIMD2(13.0, 0.4), SIMD2(10.9, 4.4), SIMD2(5.4, 1.4)], sub: 44)
        add("SEQ photo station", .armstrong, .walk, [SIMD2(4.2, 3.2), SIMD2(8.6, 5.4), SIMD2(11.9, 6.2), SIMD2(7.6, 3.8), SIMD2(4.0, 2.6)], sub: 45)
        mill("ALSCC station", SIMD2(10.9, 4.4), 0.5, 10, sub: 46)
        add("footpad inspection", .aldrin, .walk,
            [SIMD2(-5.6, 2.6), SIMD2(-1.6, 5.8), SIMD2(3.0, 5.4), SIMD2(5.8, 1.6), SIMD2(5.6, -2.8), SIMD2(1.8, -5.8),
             SIMD2(-2.6, -5.6), SIMD2(-5.6, -2.4), SIMD2(-5.8, 0.4)], sub: 47)
        add("under the stage", .aldrin, .walk, [SIMD2(-2.6, 2.6), SIMD2(-1.0, 2.6), SIMD2(0.6, 2.9)], sub: 48)
        add("documented samples SW", .aldrin, .walk, [SIMD2(-6.0, 3.0), SIMD2(-10.4, 6.0), SIMD2(-12.6, 5.0), SIMD2(-8.0, 2.0)], sub: 49)
        add("documented samples S", .armstrong, .walk, [SIMD2(0.6, 5.0), SIMD2(1.8, 9.4), SIMD2(3.2, 12.2), SIMD2(1.0, 8.0)], sub: 50)

        // The soil-mechanics prints of 5876-5880: one right-boot print on pristine soil.
        do {
            var s = Strider(seed: seed &+ 77, avoid: avoidZones.filter { simd_distance($0.0, famousPrint) > 0.1 })
            s.walk([SIMD2(-6.8, -1.6), SIMD2(-9.0, -2.4), SIMD2(-10.2, -2.7)], gait: .walk, depth: depthFn(0.012))
            var famous = Bootprint(centre: famousPrint, heading: -Float.pi / 2 + 0.12, foot: .right, sole: .apollo, depth: 0.017)
            famous.pristine = true
            famous.phase = 0.004
            famous.random = 0.37
            famous.tilt = 0.12
            s.prints.append(famous)
            // Standing back on the south side to photograph it.
            s.press(SIMD2(-10.55, -2.85), heading: -Float.pi / 2, foot: .left, depth: 0.012)
            s.press(SIMD2(-10.25, -2.9), heading: -Float.pi / 2 + 0.1, foot: .right, depth: 0.012)
            let start = prints.count
            prints += s.prints
            paths.append(WalkPath(name: "bootprint photographs", walker: .aldrin, gait: .walk,
                                  points: [SIMD2(-6.8, -1.6), SIMD2(-10.2, -2.7), famousPrint], printRange: start..<prints.count))
        }

        // Today's visitor: fresh modern prints from the east-south-east, keeping a respectful
        // distance from the 1969 tracks, stopping at the hero camera.
        do {
            var s = Strider(seed: seed &+ 99, avoid: [], sole: .modern)
            s.walk(modernPath, gait: .walk, depth: { _ in 0.011 })
            // Standing still at the stop, facing the lander.
            let face = atan2(-visitorStop.y, -visitorStop.x)
            let left = SIMD2<Float>(sin(face), -cos(face))
            let back = -SIMD2<Float>(cos(face), sin(face)) * 0.12
            s.press(visitorStop + back + left * 0.11, heading: face + 0.12, foot: .left, depth: 0.012)
            s.press(visitorStop + back - left * 0.11, heading: face - 0.1, foot: .right, depth: 0.013)
            let start = prints.count
            prints += s.prints
            paths.append(WalkPath(name: "visitor", walker: .visitor, gait: .walk, points: modernPath, printRange: start..<prints.count))
        }
        wearTreads(&prints)
        return Result(prints: prints, paths: paths)
    }

    /// Later soles smear the fine pattern in earlier impressions, even when
    /// lightly loaded and too shallow to replace the older depression entirely.
    static func wearTreads(_ prints: inout [Bootprint]) {
        var buckets: [SIMD2<Int>: [Int]] = [:]
        for i in prints.indices.reversed() {
            let pr = prints[i]
            let key = SIMD2<Int>(Int(floor(pr.centre.x / 0.4)), Int(floor(pr.centre.y / 0.4)))
            if !pr.pristine {
                let forward = SIMD2<Float>(cos(pr.heading), sin(pr.heading))
                let side = SIMD2<Float>(sin(pr.heading), -cos(pr.heading))
                let samples = [pr.centre, pr.centre + forward * 0.09, pr.centre - forward * 0.09,
                               pr.centre + side * 0.04, pr.centre - side * 0.04]
                var wear = 0.15 * Float(prints.count - 1 - i) / Float(max(1, prints.count))
                for z in -1...1 {
                    for x in -1...1 {
                        for j in buckets[key &+ SIMD2(x, z)] ?? [] {
                            let later = prints[j]
                            if simd_distance_squared(later.centre, pr.centre) > 0.13 { continue }
                            let covered = samples.filter { later.outline(later.soleCoordinates($0)) < 0 }.count
                            wear += 0.45 * Float(covered) / Float(samples.count)
                        }
                    }
                }
                prints[i].treadWear = min(0.97, wear)
            }
            buckets[key, default: []].append(i)
        }
    }

    /// Today's path: from 45 m out at bearing ~112° (east-south-east) to the hero camera.
    static let modernPath: [SIMD2<Float>] = [
        SIMD2(50.5, 29.2), SIMD2(40.0, 25.8), SIMD2(30.0, 22.6), SIMD2(21.0, 18.6), SIMD2(14.4, 15.0), SIMD2(10.4, 12.9), SIMD2(9.2, 12.3),
    ]
}
