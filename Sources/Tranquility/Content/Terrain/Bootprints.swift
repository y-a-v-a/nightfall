import Foundation
import simd

/// The sole that made a print.
enum Sole: UInt8, Sendable {
    /// The Apollo lunar overshoe: 33 × 15 cm, flat-topped transverse ribs across the
    /// whole sole (about 11 at a 2.5 cm pitch) inside a smooth raised margin
    /// (reference 3.3, AS11-40-5878).
    case apollo
    /// Today's visitors: a narrower 31 × 12.5 cm boot with a waist, chevron lugs
    /// under the forefoot and a block-lug heel. Recognisably not 1969.
    case modern
}

enum Foot: UInt8, Sendable { case left, right }

/// One bootprint pressed into the regolith.
struct Bootprint: Sendable {
    var centre: SIMD2<Float>
    /// Direction the toe points (radians, atan2(z, x) convention: 0 = east, π/2 = south).
    var heading: Float
    var foot: Foot
    var sole: Sole
    /// Depth of the sole below the surrounding surface (m), 0.003-0.03.
    var depth: Float
    /// Deeper at the toe (> 0) or the heel (< 0), fraction of the depth at the ends.
    var tilt: Float = 0
    /// Length of the heel-drag scuff behind the print (m, 0 = none).
    var scuff: Float = 0
    /// 0 = fresh; 1 = blurred by the lift-off blast.
    var softening: Float = 0
    /// Phase of the rib pattern (m) and a per-print random number.
    var phase: Float = 0
    var random: Float = 0

    static let length: Float = 0.33
    static let width: Float = 0.15
    static let ribPitch: Float = 0.025
    /// Sole margin width (m).
    static let margin: Float = 0.014

    /// The isolated soil-mechanics impression retains its unabraded sole detail.
    var pristine: Bool = false
    /// Abrasion by later traffic, independent of the depression depth.
    var treadWear: Float = 0
    /// Apparent contact length varies with roll and slip, not the physical boot size.
    var lengthScale: Float = 1
    /// Positive: toe loaded, negative: heel loaded; zero is a full sole contact.
    var partial: Float = 0
    /// Horizontal run of the wall as a fraction of the depth: ~0.25 a crisp, near-vertical cut,
    /// ~0.9 a wall that crumbled back as the boot lifted.
    var wall: Float = 0.36
    /// How much powder this print pushed up round its edge (1 = the old uniform lip; loose,
    /// lightly loaded prints have almost none, a twisting step heaps more on one side).
    var rim: Float = 1
    /// The sole slid this far forward (m) while it pressed: a longer outline, shallow at the toe end.
    var drag: Float = 0

    /// A per-print hash seed for the clods and the irregular outline.
    var grain: UInt32 { TMath.hash(UInt32(truncatingIfNeeded: Int(random * 16_777_216)) ^ 0x51ED_270B) }

    /// Most walked soil has lost its small ribs to scuffing and subsequent traffic.
    /// A seeded minority of firmly loaded, little-blurred prints retain clear relief.
    var treadClarity: Float {
        pristine ? 1 : TMath.smoothstep(0.74, 0.96, random)
            * TMath.smoothstep(0.007, 0.017, depth) * pow(1 - softening, 2) * (1 - treadWear)
    }

    /// Exactly the same local sole coordinates for both depression and tread.
    func soleCoordinates(_ p: SIMD2<Float>) -> SIMD2<Float> {
        var q = local(p)
        q.x *= (1 + 0.035 * sin(random * 31)) / lengthScale
        q.y *= 1 + 0.055 * cos(random * 47)
        return q
    }

    /// Influence radius round the centre (print, crumbled rim, scuff).
    var influence: Float { 0.17 * max(1, lengthScale) + 0.14 + scuff + drag }

    @inline(__always)
    func local(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let d = p - centre
        let c = cos(heading), s = sin(heading)
        // u along the toe direction, v to the foot's left-hand side.
        return SIMD2(d.x * c + d.y * s, d.x * s - d.y * c)
    }

    /// Signed distance (m) to the sole outline in local coordinates; negative inside.
    @inline(__always)
    func outline(_ q: SIMD2<Float>) -> Float {
        let side: Float = foot == .left ? 1 : -1
        switch sole {
        case .apollo:
            let un = q.x / 0.165
            // A slight banana curve: the inner edge straighter than the outer.
            let v = q.y - side * 0.008 * (un * un - 0.35)
            return Self.unevenCapsule(SIMD2(abs(v), q.x + 0.10), r1: 0.065, r2: 0.075, h: 0.19)
        case .modern:
            let un = q.x / 0.155
            let v = q.y - side * 0.010 * (un * un - 0.3)
            var s = Self.unevenCapsule(SIMD2(abs(v), q.x + 0.095), r1: 0.05, r2: 0.0625, h: 0.185)
            // The waist: pinched on the inner side.
            let inner = side * v < 0 ? 1 : 0.35 as Float
            s += 0.016 * inner * exp(-((q.x + 0.025) / 0.045) * ((q.x + 0.025) / 0.045))
            return s
        }
    }

    /// Inigo Quilez's uneven capsule: circles of radius r1 at y = 0 and r2 at y = h, x ≥ 0.
    @inline(__always)
    static func unevenCapsule(_ p: SIMD2<Float>, r1: Float, r2: Float, h: Float) -> Float {
        let b = (r1 - r2) / h
        let a = sqrt(1 - b * b)
        let k = simd_dot(p, SIMD2(-b, a))
        if k < 0 { return simd_length(p) - r1 }
        if k > a * h { return simd_length(p - SIMD2(0, h)) - r2 }
        return simd_dot(p, SIMD2(a, b)) - r1
    }

    /// Relief of the sole pattern pressed into the floor (0 = deepest, 1 = soil squeezed up
    /// between the sole's ribs or lugs), faded by the footprint so it never aliases.
    @inline(__always)
    func tread(_ q: SIMD2<Float>, _ s: Float, footprint: Float) -> Float {
        switch sole {
        case .apollo:
            // Ribs across the sole inside the smooth margin.
            let pitch = Self.ribPitch
            let fade = 1 - TMath.smoothstep(0.25 * pitch, 0.9 * pitch, footprint)
            guard fade > 0 else { return 0 }
            let inner = TMath.smoothstep(-Self.margin, -Self.margin - 0.006, s)
            guard inner > 0 else { return 0 }
            let w = cos(2 * Float.pi * (q.x - phase) / pitch)
            // Rounded compressed-powder ribs with broad bevels.
            let bar = TMath.smoothstep(-0.65, 0.8, w)
            return bar * inner * fade * treadClarity
        case .modern:
            let fade = 1 - TMath.smoothstep(0.004, 0.012, footprint)
            guard fade > 0 else { return 0 }
            let inner = TMath.smoothstep(-0.006, -0.012, s)
            guard inner > 0 else { return 0 }
            var v: Float
            if q.x > -0.02 {
                // Chevrons pointing to the toe.
                let t = (q.x - 0.7 * abs(q.y) - phase) / 0.021
                let f = t - floor(t)
                v = TMath.smoothstep(0.1, 0.25, f) * (1 - TMath.smoothstep(0.55, 0.7, f))
            } else if q.x < -0.06 {
                // Block lugs under the heel.
                let a = (q.x - phase) / 0.022, b = q.y / 0.022 + 0.5
                let fa = a - floor(a), fb = b - floor(b)
                v = (TMath.smoothstep(0.15, 0.25, fa) * (1 - TMath.smoothstep(0.75, 0.85, fa)))
                    * (TMath.smoothstep(0.15, 0.25, fb) * (1 - TMath.smoothstep(0.75, 0.85, fb)))
                v = 1 - v
            } else {
                v = 0.6   // the smooth waist
            }
            return v * inner * fade * treadClarity
        }
    }

    /// The print's effect at world point p: the depression (≤ 0), the soil pushed up
    /// round it (≥ 0), and how far inside the print the point is (0-1).
    @inline(__always)
    func evaluate(_ p: SIMD2<Float>, footprint: Float) -> (cut: Float, raised: Float, inside: Float) {
        var q = soleCoordinates(p)
        let r = random
        // A sole that slid forward while it pressed: the outline is swept along by `drag`, the
        // swept part shallower towards its far end and without ribs (smeared by the slide).
        var slid: Float = 0
        if drag > 0 && !pristine && q.x > 0 {
            slid = min(q.x, drag) / drag
            q.x -= min(q.x, drag)
        }
        // A crumbled, uneven edge: lumps of a few millimetres every few centimetres, unique to
        // each print (a clean capsule outline stamped thousands of times read as pills). Ordinary
        // prints also wander by up to a centimetre over a few centimetres, and swell or pinch
        // as a whole, so no two outlines are the same stamp.
        var edgeWear = 0.0012 * sin(q.x * 173 + r * 83) * sin(q.y * 219 + r * 41)
        if !pristine {
            edgeWear += 0.0035 * sin(q.x * 47 + q.y * 31 + r * 59) * sin(q.y * 61 - q.x * 23 + r * 17)
            let a = atan2(q.y, q.x * 0.45)
            edgeWear += 0.006 * sin(2 * a + r * 37) * sin(r * 11) + 0.004 * sin(3 * a - r * 23)
                + 0.008 * (TMath.valueNoise(q * 22, seed: grain) - 0.5)
        }
        let s = outline(q) + edgeWear
        let soft = softening
        // Walls hold ~70° (reference 3.3): a horizontal run of `wall` × depth, from a crisp cut to a
        // crumbled slope by print. Stretches of each wall have slumped back into the print,
        // gentler and lower.
        let angle = atan2(q.y, q.x)
        let slump: Float = pristine ? 0 : TMath.smoothstep(0.2, 0.9, sin(angle * 3 + r * 29) * 0.6 + 0.5 * sin(angle * 5 - r * 13))
        let wallRun = pristine ? 0.36 : wall
        let wallWidth = max(wallRun * depth * (1 + 3 * soft) * (1 + 1.3 * slump), 0.7 * footprint, 0.002)
        let along = TMath.clamp01(q.x / 0.165 * 0.5 + 0.5)       // 0 heel … 1 toe
        var floorDepth = depth * (1 + tilt * (along * 2 - 1) + 0.12 * sin(random * 73) * q.y / 0.075) * (1 - 0.35 * soft)
        if !pristine {
            // Uneven loading: ball and heel pressed deeper than the arch, by print.
            floorDepth *= 1 + 0.16 * sin(q.x * 26 + r * 71) + 0.1 * (TMath.valueNoise(q * 9, seed: grain &+ 3) - 0.5)
            floorDepth *= 1 - 0.55 * slid
        }
        var cut: Float = 0, raised: Float = 0, inside: Float = 0
        if s < wallWidth {
            inside = TMath.smoothstep(wallWidth, -wallWidth * 0.15, s)
            // Ordinary ribs rise only a few mm inside the floor. The famous
            // isolated impression keeps its deeper photographic detail.
            let ribHeight = (pristine ? min(0.38 * floorDepth, 0.0075) : min(0.16 * floorDepth, 0.0025)) * (1 - soft) * (1 - slid)
            let relief = tread(q, s, footprint: footprint) * ribHeight
            cut = -(floorDepth - relief) * inside
        }
        if pristine {
            // The famous print keeps its photographed narrow bank.
            if s > -wallWidth && s < 0.045 {
                let band = max(0.018, footprint)
                let edge = TMath.smoothstep(-wallWidth, 0, s)
                let crumb = 0.65 + 0.35 * sin(q.x * 241 + random * 97) * sin(q.y * 317 - random * 53)
                let lip = 0.24 * floorDepth * max(0, 1 - max(s, 0) / band) * edge
                raised = lip * crumb * (1 - soft)
            }
        } else if s > -wallWidth && s < 0.07 {
            // The displaced powder: low, broken into clods with gaps between them, heaped more on
            // some stretches than others and fallen back into the print where the wall slumped.
            // Never a smooth extruded bead along the whole outline.
            let a = atan2(q.y, q.x * 0.45)
            let heap = TMath.clamp01(0.55 + 0.5 * sin(a * 2 + r * 41) * sin(a * 3 - r * 23) + 0.45 * (TMath.valueNoise(SIMD2(cos(a), sin(a)) * 1.8 + r * 7, seed: grain &+ 5) - 0.5))
            let band = max(0.012 + 0.03 * heap, footprint)
            let edge = TMath.smoothstep(-wallWidth, 0, s)
            let out = max(s, 0) / band
            let profile = out < 1 ? (1 - out) * (1 - out) * (1 + out) : 0
            // Clods a few centimetres across; the finest only where the mesh can carry them.
            let fine = 1 - TMath.smoothstep(0.012, 0.03, footprint)
            let coarse = TMath.clods(q / max(0.045, 0.9 * footprint), seed: grain &+ 7)
            let small = TMath.clods(q / 0.018, seed: grain &+ 9)
            let lumps = 0.25 + 0.95 * coarse + fine * 0.55 * (small - 0.3)
            let lip = 0.2 * rim * floorDepth * (0.2 + 0.8 * heap) * (1 - 0.8 * slump) * profile * edge
            raised = max(0, lip * lumps) * (1 - soft)
        }
        // A small fan of kicked soil at the toe; sparse irregular ridges rather
        // than a second complete outline. Each print has its own fan direction.
        if scuff > 0 && q.x > 0.13 && q.x < 0.27 {
            let u = (q.x - 0.13) / 0.14
            let v = q.y - (random - 0.5) * 0.09 * u
            let fan = max(0, 1 - abs(v) / (0.04 + u * 0.05))
            raised += depth * 0.12 * fan * sin(Float.pi * u) * (0.5 + 0.5 * sin(v * 290 + random * 61)) * (1 - soft)
        }
        // Heel-drag scuff: a shallow trough behind the heel with soil pushed onto the heel.
        if scuff > 0 && q.x < -0.1 && q.x > -0.165 - scuff - 0.03 {
            let u = (-q.x - 0.12) / (scuff + 0.045)            // 0 at the heel … 1 at the far end
            let half = 0.045 * (1 - 0.5 * TMath.clamp01(u))
            let across = abs(q.y) / max(half, 0.01)
            if across < 1.6 && u > -0.2 {
                let profile = max(0, 1 - across * across)
                let lengthwise = TMath.smoothstep(-0.2, 0.1, u) * (1 - TMath.smoothstep(0.7, 1.0, u))
                let trough = -0.35 * depth * profile * lengthwise * (1 - soft)
                cut = min(cut, trough)
                if across > 1 { raised += 0.1 * depth * (1 - (across - 1) / 0.6) * lengthwise }
            }
        }
        // The lift-off blast filled and scoured the prints round the stage unevenly: patches of
        // each are filled in, so they are broken hollows rather than a field of soft scallops.
        if soft > 0.05 {
            let fill = TMath.smoothstep(-0.25, 0.6, 0.6 * sin(q.x * 23 + r * 37) + 0.5 * sin(q.y * 37 - q.x * 11 + r * 53))
            cut *= 1 - 0.9 * soft * fill
            raised *= 1 - 0.6 * soft * fill
        }
        // A rolling foot can leave only its toe or heel. Fade the displaced lip and
        // albedo mask too, so the missing contact never leaves a complete stamped outline.
        if partial != 0 && !pristine {
            let direction: Float = partial > 0 ? 1 : -1
            let load = TMath.smoothstep(-0.09, 0.09, q.x * direction + 0.035)
            let contact = TMath.lerp(1, load, abs(partial))
            cut *= contact
            raised *= contact
            inside *= contact
        }
        // Coarse footprints: the print becomes a soft dent.
        let coarse = TMath.smoothstep(0.12, 0.35, footprint)
        if coarse > 0 {
            cut *= 1 - 0.5 * coarse
            raised *= 1 - coarse
        }
        return (cut, raised, inside)
    }
}

/// Every print, in a uniform grid for fast queries.
struct PrintField: Sendable {
    let prints: [Bootprint]
    private let origin: SIMD2<Float>
    private let cell: Float = 0.5
    private let nx: Int, nz: Int
    private let starts: [Int32]
    private let items: [Int32]

    init(prints: [Bootprint]) {
        self.prints = prints
        guard !prints.isEmpty else {
            origin = .zero; nx = 1; nz = 1; starts = [0, 0]; items = []
            return
        }
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in prints {
            lo = simd_min(lo, p.centre - p.influence)
            hi = simd_max(hi, p.centre + p.influence)
        }
        origin = lo
        nx = Int(ceil((hi.x - lo.x) / cell)) + 1
        nz = Int(ceil((hi.y - lo.y) / cell)) + 1
        var buckets = [[Int32]](repeating: [], count: nx * nz)
        for (i, p) in prints.enumerated() {
            let r = p.influence
            let x0 = Int((p.centre.x - r - lo.x) / cell), x1 = Int((p.centre.x + r - lo.x) / cell)
            let z0 = Int((p.centre.y - r - lo.y) / cell), z1 = Int((p.centre.y + r - lo.y) / cell)
            for z in max(0, z0)...min(nz - 1, z1) {
                for x in max(0, x0)...min(nx - 1, x1) { buckets[z * nx + x].append(Int32(i)) }
            }
        }
        var s: [Int32] = [0]
        var it: [Int32] = []
        for b in buckets { it.append(contentsOf: b); s.append(Int32(it.count)) }
        starts = s
        items = it
    }

    var bounds: (SIMD2<Float>, SIMD2<Float>) {
        (origin, origin + SIMD2(Float(nx), Float(nz)) * cell)
    }

    /// How much of an older hollow survives under a later sole pressed into it.
    static let underlying: Float = 0.5

    /// Combined effect at p, in the order the prints were made: a later sole presses the soil
    /// inside its outline down to its own floor, flattening the rims and ribs of the earlier prints
    /// there (a little of an older hollow remains: that soil was already lower), and its own
    /// displaced powder spills over the soil round it. So an overlap reads as one print cutting
    /// another, not as two floors interleaved into a corrugated sheet.
    @inline(__always)
    func evaluate(_ p: SIMD2<Float>, footprint: Float) -> (height: Float, inside: Float) {
        let fx = (p.x - origin.x) / cell, fz = (p.y - origin.y) / cell
        guard fx >= 0, fz >= 0 else { return (0, 0) }
        let ix = Int(fx), iz = Int(fz)
        guard ix < nx, iz < nz else { return (0, 0) }
        let b = iz * nx + ix
        let s0 = Int(starts[b]), s1 = Int(starts[b + 1])
        guard s1 > s0 else { return (0, 0) }
        var h: Float = 0, inside: Float = 0
        for k in s0..<s1 {                       // ascending print index: the order they were made
            let pr = prints[Int(items[k])]
            let d = p - pr.centre
            let r = pr.influence
            if d.x * d.x + d.y * d.y > r * r { continue }
            let e = pr.evaluate(p, footprint: footprint)
            h = Self.press(h, e)
            inside = max(inside, e.inside)
        }
        return (h, inside)
    }

    /// One print laid over the surface `h` made by the earlier ones.
    @inline(__always)
    static func press(_ h: Float, _ e: (cut: Float, raised: Float, inside: Float)) -> Float {
        let w = e.inside
        let pressed = h * (1 - w) + e.cut + w * underlying * min(h, 0)
        let lip = e.raised * (1 - w)
        return pressed + max(0, lip - max(pressed, 0))
    }

    /// The print whose floor is the surface at p (the latest one pressed there, as in `evaluate`),
    /// with how far inside its pressed floor p lies, at full resolution. Nil where no print presses.
    @inline(__always)
    func dominant(_ p: SIMD2<Float>) -> (index: Int, inside: Float)? {
        let fx = (p.x - origin.x) / cell, fz = (p.y - origin.y) / cell
        guard fx >= 0, fz >= 0 else { return nil }
        let ix = Int(fx), iz = Int(fz)
        guard ix < nx, iz < nz else { return nil }
        let b = iz * nx + ix
        let s0 = Int(starts[b]), s1 = Int(starts[b + 1])
        var index = -1, inside: Float = 0
        for k in s0..<s1 {
            let i = Int(items[k])
            let pr = prints[i]
            let d = p - pr.centre
            let r = pr.influence
            if d.x * d.x + d.y * d.y > r * r { continue }
            let e = pr.evaluate(p, footprint: LunarTerrain.finestFootprint)
            if e.cut < -0.001 && e.inside > 0.5 { index = i; inside = e.inside }
        }
        return index < 0 ? nil : (index, inside)
    }
}
