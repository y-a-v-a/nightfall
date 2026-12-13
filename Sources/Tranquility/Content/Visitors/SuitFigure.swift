import DemoKit
import Foundation
import Nightfall
import simd

/// A person in a surface suit, built from a posed `SuitSkeleton` in the figure
/// frame (origin on the ground between the feet, +Z forward, +X the figure's left).
///
/// The suit is a generic modern design, not any agency's: a white woven outer
/// garment over a hard upper torso, bearings at the shoulders, upper arms, waist
/// and hips, bellows at the elbows and knees, a rear backpack, a bubble helmet
/// under a shell with the gold visor down and two lamps at the temples, boots
/// with a lugged sole and a toe bumper. Limbs are single sweeps along the bent
/// joint chain whose radius carries the anatomy, the bellows, the bunching
/// above the boots and the creases, so the fabric reads as fabric.
enum SuitFigure {
    enum Detail {
        /// Everything: folds, bearings, gloves with fingers, helmet lamps.
        case full
        /// A coarse stand-in of the same build, for a shadow caster.
        case shadow
    }

    struct Built {
        var batch = MeshBatch()
        /// Helmet lamp lens centres and the direction they shine (figure frame).
        var lamps: [(position: SIMD3<Float>, direction: SIMD3<Float>)] = []
        /// Lowest point of each boot sole (figure frame), left then right.
        var soles: [SIMD3<Float>] = []
        /// The hand-held camera's centre (the photographer).
        var camera: SIMD3<Float>?
    }

    /// Accent colours carried by vertex colour.
    struct Accents {
        /// Identification stripes on the thighs and upper arms (nil: none).
        var stripe: SIMD3<Float>?
        /// Anodising of the wrist disconnects, left and right.
        var leftWrist: SIMD3<Float>
        var rightWrist: SIMD3<Float>

        static let companion = Accents(stripe: SIMD3(0.42, 0.05, 0.04),
                                       leftWrist: SIMD3(0.30, 0.42, 0.80), rightWrist: SIMD3(0.80, 0.30, 0.25))
        /// The photographer: blue stripes, so the two read apart.
        static let photographer = Accents(stripe: SIMD3(0.05, 0.11, 0.36),
                                          leftWrist: SIMD3(0.30, 0.42, 0.80), rightWrist: SIMD3(0.80, 0.30, 0.25))
    }

    /// `camera`: a camera held in both hands in front of the chest (the photographer).
    static func build(_ sk: SuitSkeleton, detail: Detail, m: VisitorMaterials, accents: Accents = .companion,
                      seed: UInt32 = 1, camera: Bool = false) -> Built {
        switch detail {
        case .full:
            var out = buildFull(sk, m: m, accents: accents, seed: seed)
            if camera {
                let (frame, parts) = heldCamera(sk, m: m)
                for (g, mat) in parts { out.batch.add(g, mat, transform: frame) }
                out.camera = frame.transformPoint(.zero)
            }
            return out
        case .shadow: return buildShadow(sk, m: m)
        }
    }

    /// A mirrorless camera with a short zoom held in both hands at the chest: its frame (centre of
    /// the body, +Z along the lens, axes of the chest) and its parts in that frame.
    static func heldCamera(_ sk: SuitSkeleton, m: VisitorMaterials) -> (simd_float4x4, [(MeshGeometry, MaterialID)]) {
        let chest = sk.chest
        let cam = 0.5 * (sk.leftArm.wrist + sk.rightArm.wrist) + chest.transformDirection(SIMD3(0, -0.04, 0.06))
        let frame = simd_float4x4(translation: cam) * simd_float4x4(simd_quatf(chest.upperLeft3x3))
        var parts: [(MeshGeometry, MaterialID)] = []
        // Body in a white thermal jacket (it lives outside), the lens barrel and hood black.
        parts.append((Soft.box(SIMD3(-0.07, -0.05, -0.05), SIMD3(0.07, 0.05, 0.05), radius: 0.012, arc: 2), m.hard))
        parts.append((Soft.box(SIMD3(0.02, 0.05, -0.03), SIMD3(0.06, 0.062, 0.02), radius: 0.004, arc: 1), m.dark))
        parts.append((Shapes.cylinder(from: SIMD3(0, 0, 0.05), to: SIMD3(0, 0, 0.12), radius: 0.035, segments: 28), m.dark))
        parts.append((Shapes.cylinder(from: SIMD3(0, 0, 0.075), to: SIMD3(0, 0, 0.09), radius: 0.037, segments: 28), m.metal))
        parts.append((Shapes.cylinder(from: SIMD3(0, 0, 0.12), to: SIMD3(0, 0, 0.15), radius: 0.042, segments: 28, capped: false), m.dark))
        parts.append((Shapes.cylinder(from: SIMD3(0, 0, 0.118), to: SIMD3(0, 0, 0.121), radius: 0.03, segments: 28), m.dark))
        return (frame, parts)
    }

    // MARK: Dust

    /// Fabric colour with `amount` of grey regolith dust rubbed in.
    static func dusty(_ amount: Float) -> SIMD3<Float> {
        let a = min(max(amount, 0), 1)
        return SIMD3<Float>(repeating: 1) + (VisitorMaterials.dustTint - 1) * a
    }

    /// Dust on the suit by height above the ground: the boots grey, a tide line
    /// fading up the shins, rubbed patches, the front of the knees from kneeling.
    static func dustAmount(_ p: SIMD3<Float>, _ sk: SuitSkeleton, seed: UInt32) -> Float {
        let y = p.y
        let patch = Noise.fbm(p.x * 7 + 3, p.y * 9 + p.z * 7, octaves: 4, seed: seed)
        let fine = Noise.fbm(p.x * 31, p.y * 27 + p.z * 31, octaves: 2, seed: seed &+ 5)
        // Streaks running up the shins from the boots (kicked-up soil sticks in vertical smears).
        let streak = Noise.fbm(p.x * 40 + p.z * 40, p.y * 4, octaves: 3, seed: seed &+ 11)
        // Boots and shins soil-grey to mid-calf, then streaky tongues of dust fading out by the knee.
        var a = 1.1 * (1 - SuitShapes.smoothstep(0.34, 0.58 + 0.14 * streak, y + 0.08 * patch))
        a += 0.85 * (1 - SuitShapes.smoothstep(0.5, 0.85 + 0.12 * streak, y + 0.15 * patch)) * (0.45 + 0.9 * max(0, streak + 0.1))
        a += 0.45 * (1 - SuitShapes.smoothstep(0.7, 1.15, y + 0.2 * patch)) * (0.4 + 0.7 * patch)
        a += 0.15 * max(0, patch) * (1 - SuitShapes.smoothstep(0.9, 1.4, y))
        for leg in [sk.left, sk.right] {
            let fwd = leg.foot.transformDirection(SIMD3(0, 0, 1))
            let k = leg.knee + fwd * 0.08
            let d = simd_distance(p, k)
            a += 0.6 * exp(-d * d / (0.08 * 0.08)) * (0.8 + 0.4 * patch)
        }
        a += 0.06 + 0.05 * fine
        // Mottled where it is thickest, so the shins are not a flat grey.
        return min(max(min(a, 1) * (0.9 + 0.18 * fine + 0.08 * streak), 0), 0.97)
    }

    /// A painted hard part's colour with `amount` of dust (dust lightens dark parts and darkens light ones).
    static func dustyHard(_ c: SIMD3<Float>, _ amount: Float) -> SIMD3<Float> {
        c + (SIMD3<Float>(0.165, 0.155, 0.142) - c) * min(max(amount, 0), 1)
    }

    // MARK: Surface details

    /// A point on a sweep's surface at arc length `s` and angle `a`, lifted `lift` off it, with the outward normal.
    static func onSweep(_ rings: [SuitShapes.Ring], _ s: Float, _ a: Float, radius: (Float, Float) -> Float,
                        lift: Float) -> (p: SIMD3<Float>, n: SIMD3<Float>) {
        let total = rings.last?.s ?? 1
        let x = min(max(s / total, 0), 1) * Float(rings.count - 1)
        let i = min(Int(x), rings.count - 2), f = x - Float(i)
        let r0 = rings[i], r1 = rings[i + 1]
        let c = r0.centre + (r1.centre - r0.centre) * f
        let u = simd_normalize(r0.u + (r1.u - r0.u) * f), v = simd_normalize(r0.v + (r1.v - r0.v) * f)
        let n = u * cos(a) + v * sin(a)
        return (c + n * (radius(s, a) + lift), n)
    }

    /// The angle on a sweep's ring at `s` that faces `direction`.
    static func angle(on rings: [SuitShapes.Ring], at s: Float, facing direction: SIMD3<Float>) -> Float {
        guard let r = rings.min(by: { abs($0.s - s) < abs($1.s - s) }) else { return 0 }
        return atan2(simd_dot(direction, r.v), simd_dot(direction, r.u))
    }

    /// A sewn-on patch lying on a sweep: `half` extents across (x) and along (y) the limb, round or
    /// rectangular, coloured per vertex by `colour(x, y)` in metres from its centre.
    static func patch(on rings: [SuitShapes.Ring], radius: (Float, Float) -> Float, s0: Float, a0: Float, half: SIMD2<Float>,
                      round: Bool, colour: (SIMD2<Float>) -> SIMD3<Float>) -> MeshGeometry {
        let r0 = radius(s0, a0)
        var g = MeshGeometry()
        let nu = round ? 56 : 24, nv = 16
        func local(_ i: Int, _ j: Int) -> SIMD2<Float> {
            if round {
                let rho = Float(j) / Float(nv), th = Float(i) / Float(nu) * 2 * .pi
                return SIMD2(cos(th), sin(th)) * rho * half
            }
            return SIMD2(Float(i) / Float(nu) * 2 - 1, Float(j) / Float(nv) * 2 - 1) * half
        }
        for j in 0...nv {
            for i in 0...nu {
                let q = local(i, j)
                // Puffed a little in the middle, down at the stitched edge.
                let e = round ? simd_length(q / half) : max(abs(q.x / half.x), abs(q.y / half.y))
                let at = onSweep(rings, s0 + q.y, a0 + q.x / r0, radius: radius, lift: 0.0018 + 0.0012 * (1 - e * e))
                g.vertices.append(Vertex(position: at.p, normal: at.n, tangent: SIMD4(1, 0, 0, 1), uv0: q,
                                         color: ColorMath.packRGBA8(SIMD4(colour(q), 1))))
            }
        }
        let row = UInt32(nu + 1)
        for j in 0..<UInt32(nv) {
            for i in 0..<UInt32(nu) {
                let a = j * row + i, b = a + 1, c = a + row + 1, d = a + row
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pd = g.vertices[Int(d)].position
                if simd_dot(simd_cross(pb - pa, pd - pa), g.vertices[Int(a)].normal) >= 0 {
                    g.indices += [a, b, c, a, c, d]
                } else {
                    g.indices += [a, c, b, a, d, c]
                }
            }
        }
        return g
    }

    /// The round shoulder patch: a mission-style emblem with no real insignia: a gold-bordered
    /// disc of night sky, the limb of a grey moon across its foot, a small half-lit earth and a
    /// gold arc from one to the other.
    static func emblem(_ q: SIMD2<Float>, radius r: Float) -> SIMD3<Float> {
        let rho = simd_length(q) / r
        if rho > 0.86 { return SIMD3(0.72, 0.56, 0.2) }
        if simd_length(q - SIMD2(0, -0.95 * r)) < 0.62 * r { return SIMD3(0.62, 0.62, 0.63) }
        let e = q - SIMD2(-0.36 * r, 0.32 * r)
        if simd_length(e) < 0.17 * r { return e.x > -0.03 * r ? SIMD3(0.25, 0.45, 0.85) : SIMD3(0.05, 0.08, 0.2) }
        let arc = abs(simd_length(q - SIMD2(0.55 * r, -0.2 * r)) - 0.62 * r)
        if arc < 0.035 * r && q.y > -0.35 * r { return SIMD3(0.72, 0.56, 0.2) }
        return SIMD3(0.035, 0.05, 0.14)
    }

    /// Scales metre uvs to the fabric texture's tile.
    static func fabricUV(_ g: MeshGeometry) -> MeshGeometry {
        var out = g
        let k = 1 / VisitorMaterials.weaveTile
        for i in out.vertices.indices { out.vertices[i].uv0 *= k }
        return out
    }

    /// A sharp-crested fold from a sine: a narrow crest at its peak and a broad, flat valley, mean ~0.
    /// (A plain sine ripples a tube evenly, like a corrugated pipe.)
    static func ridge(_ x: Float) -> Float {
        let p = max(0, x)
        return 1.6 * p * p * p - 0.34
    }

    /// A cut panel of the garment takes the cloth at its own grain and scale: its metre uvs turned by
    /// `angle`, divided by `scale` and moved by `offset`, then its tangents rebuilt. The suit is sewn from
    /// panels of a few fabrics (ripstop in two weights, a heavier cloth over the shoulders and the
    /// pack), not printed with one texture.
    struct Panel {
        var scale: Float
        var angle: Float
        var offset: SIMD2<Float>

        static let leftLeg = Panel(scale: 1, angle: 0, offset: SIMD2(0.13, 0.41))
        static let rightLeg = Panel(scale: 1, angle: 0, offset: SIMD2(0.57, 0.08))
        static let arm = Panel(scale: 0.8, angle: .pi / 2, offset: SIMD2(0.31, 0.77))
        static let brief = Panel(scale: 1.2, angle: 0, offset: SIMD2(0.7, 0.2))
        static let torso = Panel(scale: 0.9, angle: .pi / 2, offset: SIMD2(0.05, 0.66))
        static let pack = Panel(scale: 1.35, angle: 0.3, offset: SIMD2(0.42, 0.35))
        static let shoulder = Panel(scale: 1.5, angle: 0.5, offset: SIMD2(0.21, 0.5))
    }

    static func panel(_ g: MeshGeometry, _ p: Panel) -> MeshGeometry {
        var out = g
        let c = cos(p.angle), s = sin(p.angle)
        for i in out.vertices.indices {
            let q = out.vertices[i].uv0
            out.vertices[i].uv0 = SIMD2(c * q.x - s * q.y, s * q.x + c * q.y) / p.scale + p.offset * VisitorMaterials.weaveTile
        }
        out.generateTangents()
        return out
    }

    /// A band of the unit sphere between elevations `el` (radians), `rows` × `segments` cells, normals
    /// radial, uvs from `uv(point)`: one panel of a padded cap, before it is shaped.
    static func capPanel(el: ClosedRange<Float>, rows: Int, segments: Int, uv: (SIMD3<Float>) -> SIMD2<Float>) -> MeshGeometry {
        var g = MeshGeometry()
        for j in 0...rows {
            let e = el.lowerBound + (el.upperBound - el.lowerBound) * Float(j) / Float(rows)
            for i in 0...segments {
                let a = Float(i) / Float(segments) * 2 * .pi
                let p = SIMD3(cos(e) * sin(a), sin(e), cos(e) * cos(a))
                let t = SIMD3<Float>(cos(a), 0, -sin(a))
                g.vertices.append(Vertex(position: p, normal: p, tangent: SIMD4(t, 1), uv0: uv(p)))
            }
        }
        let row = UInt32(segments + 1)
        for j in 0..<UInt32(rows) {
            for i in 0..<UInt32(segments) {
                let a = j * row + i, b = a + 1, c = a + row + 1, d = a + row
                let pa = g.vertices[Int(a)].position, pb = g.vertices[Int(b)].position, pd = g.vertices[Int(d)].position
                let n = g.vertices[Int(a)].normal + g.vertices[Int(c)].normal
                if simd_dot(simd_cross(pb - pa, pd - pa), n) >= 0 { g.indices += [a, b, c, a, c, d] } else { g.indices += [a, c, b, a, d, c] }
            }
        }
        return g
    }

    /// A stitched seam: a thin cord along `path`, the thread showing as darker dashes along it.
    static func stitchedCord(_ path: [SIMD3<Float>], radius: Float) -> MeshGeometry {
        var arc: [Float] = [0]
        for i in 1..<path.count { arc.append(arc[i - 1] + simd_distance(path[i], path[i - 1])) }
        return SuitShapes.painted(Soft.tube(path, radius: radius, sides: 5, caps: false)) { p in
            var best = 0
            var d = Float.infinity
            for (i, q) in path.enumerated() where simd_distance_squared(p, q) < d { d = simd_distance_squared(p, q); best = i }
            let dash = 0.5 + 0.5 * sin(arc[best] / 0.006 * 2 * .pi)
            return SIMD3(repeating: 0.86 - 0.22 * dash)
        }
    }

    // MARK: Full figure

    private static func buildFull(_ sk: SuitSkeleton, m: VisitorMaterials, accents: Accents, seed: UInt32) -> Built {
        var out = Built()
        var fabric = MeshGeometry()     // dust applied at the end by position
        var gloves = MeshGeometry()     // dustier
        var patches = MeshGeometry()    // sewn-on patches, coloured per vertex
        var hard = MeshBatch()

        let pelvis = sk.pelvis, chest = sk.chest
        let pelvisUp = pelvis.transformDirection(SIMD3(0, 1, 0))

        // Legs: hip → knee → ankle, one sweep each.
        for (leg, s) in [(sk.left, Float(1)), (sk.right, Float(-1))] {
            let top = leg.hip + pelvisUp * 0.08 - pelvis.transformDirection(SIMD3(s * 0.012, 0, 0))
            let rings = SuitShapes.spine([top, leg.hip, leg.knee, leg.ankle], hinge: leg.hinge, bend: 0.075, step: 0.005)
            let total = rings.last?.s ?? 1
            let sKnee = 0.08 + sk.body.thigh
            let kneeBend = acos(min(1, simd_dot(simd_normalize(leg.knee - leg.hip), simd_normalize(leg.ankle - leg.knee))))
            let bendGain = 0.5 + 2.0 * min(kneeBend, 0.6)
            let legSeed = seed &+ (s > 0 ? 11 : 23)
            let legRadius: (Float, Float) -> Float = { sv, a in
                var r = SuitShapes.profile([(0, 0.125), (0.08, 0.124), (0.22, 0.117), (0.42, 0.105), (sKnee, 0.1),
                                            (sKnee + 0.08, 0.097), (sKnee + 0.2, 0.09), (total - 0.1, 0.078),
                                            (total, 0.072)], sv)
                // The thigh deeper front to back than across.
                r *= 1 - 0.035 * cos(2 * a) * (1 - SuitShapes.smoothstep(0.3, sKnee, sv))
                // Knee bellows and the kneecap pushing the fabric out at the front (+v).
                r += SuitShapes.bellows(s: sv, a: a, centre: sKnee + 0.005, count: 5, pitch: 0.027, depth: 0.0085,
                                        inside: -.pi / 2, bendGain: bendGain)
                r += 0.008 * exp(-pow((sv - sKnee) / 0.045, 2)) * max(0, sin(a))
                // Thigh bearing under the fabric: a soft ridge.
                r += 0.004 * exp(-pow((sv - 0.2) / 0.008, 2))
                // Cloth bunching above the boot: the trouser leg slack over the ankle, in uneven rolls.
                r += SuitShapes.bellows(s: sv, a: a + 0.6 * Noise.perlin(sv * 20, 0.3, seed: legSeed &+ 9), centre: total - 0.08,
                                        count: 4, pitch: 0.028, depth: 0.0085, inside: .pi / 2, bendGain: 0.45)
                // Creases: long round the leg, short along it (fabric folds across a tube).
                let c = cos(a), sn = sin(a)
                let crease = Noise.fbm(c * 1.4 + sv * 3, sv * 34 + sn * 1.4, octaves: 3, seed: legSeed)
                let sag = Noise.fbm(c * 0.7, sv * 9 + sn * 0.7, octaves: 2, seed: legSeed &+ 3)
                // Pull lines on the thigh from the crotch, round to the outside of the knee: sharp-crested,
                // strongest at the crotch and on the inside of the thigh, where the cloth is gathered into
                // the brief.
                let inner: Float = s > 0 ? .pi : 0
                let diag = sin((sv * 20 + a * 2) + 2.0 * Noise.perlin(c * 1.1, sv * 6 + sn * 1.1, seed: legSeed &+ 7))
                r += (0.004 + 0.0045 * (1 - SuitShapes.smoothstep(0.1, 0.3, sv))) * ridge(diag) * (0.55 + 0.45 * cos(a - inner))
                    * (1 - SuitShapes.smoothstep(0.25, sKnee - 0.04, sv)) * SuitShapes.smoothstep(0.06, 0.13, sv)
                // Hanging folds: the slack of the leg falls in three long folds down the thigh and the shin,
                // narrow crests between broad flat valleys, slanting a little round the leg, dying out at
                // the knee's bellows and in the bunching over the boot.
                let hang = sin(3 * a + 4.5 * sv + 1.4 * Noise.perlin(c * 0.9 + 2, sv * 2.5 + sn * 0.9, seed: legSeed &+ 17))
                let thighHang = SuitShapes.smoothstep(0.16, 0.26, sv) * (1 - SuitShapes.smoothstep(sKnee - 0.08, sKnee - 0.03, sv))
                let shinHang = SuitShapes.smoothstep(sKnee + 0.06, sKnee + 0.12, sv) * (1 - SuitShapes.smoothstep(total - 0.17, total - 0.1, sv))
                r += ridge(hang) * (0.0065 * thighHang + 0.009 * shinHang)
                // The small creases and sag between: the garment's big folds carry the cloth now.
                r += 0.003 * crease + 0.005 * sag
                return r
            }
            let geo = panel(SuitShapes.sweep(rings, sides: 32, radius: legRadius), s > 0 ? .leftLeg : .rightLeg)
            fabric.append(stripe(geo, from: leg.hip, along: simd_normalize(leg.knee - leg.hip),
                                 range: 0.25...0.285, accents: accents))
            // Seams: down the outside and the inside of the leg, and round it either side of the knee.
            let outer: Float = s > 0 ? 0 : .pi
            for a in [outer, outer + .pi] {
                fabric.append(stripe(SuitShapes.seam(rings, angle: a, from: 0.1, to: total - 0.09, radius: legRadius),
                                     from: leg.hip, along: simd_normalize(leg.knee - leg.hip), range: 0.25...0.285, accents: accents))
            }
            for sv in [sKnee - 0.085, sKnee + 0.09] {
                fabric.append(SuitShapes.seamRing(rings, at: sv, radius: legRadius))
            }
            // A bellows pocket with a flap on the outside of the left thigh, for tools and samples.
            if s > 0 {
                let side = pelvis.transformDirection(SIMD3(1, 0, 0))
                let sp = sKnee - 0.2
                let a0 = angle(on: rings, at: sp, facing: side)
                let at = onSweep(rings, sp, a0, radius: legRadius, lift: 0.008)
                let ring = rings.min { abs($0.s - sp) < abs($1.s - sp) }!
                let along = -ring.t, across = simd_normalize(simd_cross(at.n, along))
                let frame = simd_float4x4(columns: (SIMD4(across, 0), SIMD4(along, 0), SIMD4(at.n, 0), SIMD4(at.p, 1)))
                fabric.append(SuitShapes.painted(Soft.box(SIMD3(-0.06, -0.075, -0.03), SIMD3(0.06, 0.075, 0.016), radius: 0.012,
                                                          bulge: SIMD3(0, 0, 0.004), arc: 2)) { _ in SIMD3(repeating: 0.93) },
                              transform: frame)
                fabric.append(SuitShapes.painted(Soft.box(SIMD3(-0.064, 0.035, 0.012), SIMD3(0.064, 0.082, 0.024), radius: 0.006,
                                                          arc: 2)) { _ in SIMD3(repeating: 0.9) }, transform: frame)
                hard.add(Soft.box(SIMD3(-0.012, 0.05, 0.022), SIMD3(0.012, 0.066, 0.03), radius: 0.003, arc: 1), m.dark, transform: frame)
            }
            // Boot.
            let boot = buildBoot(leg, s: s, m: m, sk: sk, seed: seed)
            hard.add(boot.batch)
            fabric.append(boot.fabric)
            out.soles.append(boot.sole)
        }

        // Lower torso (brief): a soft rounded block over the hips, narrowing at the crotch.
        // Its cloth gathers under the waist bearing in rolls round the body, and pulls in diagonal folds
        // down to the crotch and over the seat.
        let briefSeed = seed &+ 61
        let brief = SuitShapes.deformed(Soft.box(SIMD3(-0.195, -0.14, -0.145), SIMD3(0.195, 0.155, 0.142), radius: 0.11,
                                                 bulge: SIMD3(0.01, 0, 0.018), arc: 5, middle: 7)) { p in
            let k = 1 - 0.13 * SuitShapes.smoothstep(0.02, -0.14, p.y)
            var q = SIMD3(p.x * k, p.y, p.z * (1 - 0.05 * SuitShapes.smoothstep(0.02, -0.14, p.y)))
            let out = simd_normalize(SIMD3(q.x, 0, q.z * 1.3) + SIMD3(0, 0.0001, 0))
            let n1 = Noise.perlin(p.x * 9, p.z * 9 + p.y * 4, seed: briefSeed)
            let waist = sin(p.y * 160 + 3 * n1) * SuitShapes.smoothstep(0.05, 0.13, p.y)
            let crotch = sin(abs(p.x) * 75 + p.y * 60 + 2.5 * Noise.perlin(p.x * 7 + 3, p.y * 7, seed: briefSeed &+ 1))
                * SuitShapes.smoothstep(0.02, -0.1, p.y)
            let lumps = Noise.fbm(p.x * 12, p.y * 12 + p.z * 12, octaves: 2, seed: briefSeed &+ 2)
            q += out * (0.0032 * waist + 0.0036 * crotch + 0.004 * lumps)
            return q
        }
        fabric.append(panel(brief, .brief), transform: pelvis)

        // Waist bearing between the brief and the hard upper torso.
        let waist = pelvis.transformPoint(SIMD3(0, sk.body.waistAboveHips + 0.005, 0))
        let waistAxis = simd_normalize(pelvisUp + chest.transformDirection(SIMD3(0, 1, 0)))
        let waistRef = chest.transformDirection(SIMD3(1, 0, 0))
        hard.add(SuitShapes.ring(centre: waist, axis: waistAxis, radius: 0.168, tube: 0.017, segments: 56, sides: 10,
                                 scale: SIMD2(1.12, 0.86), reference: waistRef, section: SIMD2(0.8, 1.3)), m.metal)
        hard.add(SuitShapes.ring(centre: waist + waistAxis * 0.03, axis: waistAxis, radius: 0.166, tube: 0.008,
                                 segments: 56, sides: 6, scale: SIMD2(1.12, 0.86), reference: waistRef), m.dark)

        // Hard upper torso under the fabric: wider at the shoulders, the chest rounded forward.
        // The outer garment over it is drawn into folds round the shoulder bearings (arcs about each
        // armhole, where the sleeve's cloth is taken up) and creased across the front of the waist.
        let hutSeed = seed &+ 67
        let hut = SuitShapes.deformed(Soft.box(SIMD3(-0.215, -0.335, -0.15), SIMD3(0.215, 0.075, 0.155), radius: 0.085,
                                               bulge: SIMD3(0.006, 0, 0.022), arc: 5, middle: 7)) { p in
            let k = 0.83 + 0.17 * SuitShapes.smoothstep(-0.335, -0.06, p.y)
            // Shoulders slope down from the neck.
            let slope = -0.035 * SuitShapes.smoothstep(0.06, 0.2, abs(p.x)) * SuitShapes.smoothstep(-0.05, 0.075, p.y)
            var q = SIMD3(p.x * k, p.y + slope, p.z)
            let out = simd_normalize(q - SIMD3(0, -0.13, 0))
            let cap = SIMD3<Float>(p.x > 0 ? 0.2 : -0.2, -0.045, -0.005)
            let d = simd_distance(p, cap)
            let arcs = sin(d * 135 + 2.5 * Noise.perlin(p.y * 9, p.z * 9 + p.x * 3, seed: hutSeed)) * exp(-pow((d - 0.12) / 0.045, 2))
            let low = sin(p.y * 120 + 2 * Noise.perlin(p.x * 8, p.z * 8, seed: hutSeed &+ 1)) * SuitShapes.smoothstep(-0.2, -0.3, p.y)
            q += out * (0.0028 * arcs + 0.0022 * low + 0.0025 * Noise.fbm(p.x * 11, p.y * 11 + p.z * 11, octaves: 2, seed: hutSeed &+ 2))
            return q
        }
        fabric.append(panel(hut, .torso), transform: chest)
        // Chest unit: controls in a hard housing on the front of the torso.
        let unit = Soft.box(SIMD3(-0.105, -0.29, 0.15), SIMD3(0.105, -0.165, 0.225), radius: 0.022, arc: 3)
        hard.add(unit, m.hard, transform: chest)
        hard.add(Soft.box(SIMD3(-0.088, -0.276, 0.22), SIMD3(0.04, -0.18, 0.229), radius: 0.006, arc: 2), m.dark, transform: chest)
        for (i, x) in [Float(0.06), 0.083].enumerated() {
            hard.add(Shapes.cylinder(from: SIMD3(x, -0.20 - Float(i) * 0.05, 0.224), to: SIMD3(x, -0.20 - Float(i) * 0.05, 0.24),
                                     radius: 0.011, segments: 14), m.dark, transform: chest)
        }
        hard.add(Shapes.cylinder(from: SIMD3(-0.06, -0.165, 0.19), to: SIMD3(-0.06, -0.15, 0.19), radius: 0.012, segments: 14),
                 m.metal, transform: chest)
        hard.add(Shapes.cylinder(from: SIMD3(0.0, -0.165, 0.19), to: SIMD3(0.0, -0.15, 0.19), radius: 0.012, segments: 14),
                 m.metal, transform: chest)

        // Backpack (life support): the hard clamshell inside a fitted cover of the suit's own woven
        // cloth, a little slack over it: its faces bellied and lumpy, creased where the cloth is pulled
        // round the corners, grimy where it is handled; a zip round the sides where the cover opens,
        // piped each side; cloth flaps over the side access panels and across the bottom of the back;
        // a quilted panel over the back, a hard cap on top, rails and vents. (A bare moulded shell read
        // as a plastic box.)
        let packLo = SIMD3<Float>(-0.222, -0.565, -0.398), packHi = SIMD3<Float>(0.222, 0.05, -0.152)
        let packSeed = seed &+ 71
        var packRNG = ContentRNG(seed: UInt64(packSeed))
        var packCover = SuitShapes.deformed(Soft.box(packLo, packHi, radius: 0.05, bulge: SIMD3(0.006, 0.006, 0.009), arc: 4,
                                                     middle: 12)) { p in
            let t = SuitShapes.smoothstep(packLo.y, packHi.y, p.y)
            // The cloth sags: the lower part bellies out a little more than the top.
            return SIMD3(p.x * (0.95 + 0.06 * t - 0.05 * t * t * t) * (1 + 0.025 * (1 - t)), p.y, p.z)
        }
        IG.lumpy(&packCover, seed: packSeed, amount: 0.0022, scale: 12)
        IG.wrinkle(&packCover, rng: &packRNG, count: 16, amount: 0.004, width: 0.022, centre: (packLo + packHi) / 2,
                   extent: (packHi - packLo) / 2)
        fabric.append(SuitShapes.painted(panel(packCover, .pack)) { p in
            let n = Noise.fbm(p.x * 12 + 2, p.y * 10 + p.z * 9, octaves: 4, seed: packSeed &+ 1)
            let grime = 0.45 * (1 - SuitShapes.smoothstep(packLo.y, packLo.y + 0.2, p.y + 0.05 * n))
                + 0.3 * max(0, n - 0.05) + 0.25 * SuitShapes.smoothstep(0.17, 0.215, abs(p.x)) * max(0, n + 0.25)
            return SIMD3(repeating: 0.95) * dusty(min(grime, 0.55))
        }, transform: chest)
        // The zip round the sides: dark teeth between two piped edges of the cover.
        var seamLoop: [SIMD3<Float>] = []
        for (x, y) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
            let ty = y > 0 ? Float(1) : 0
            let k: Float = (0.95 + 0.06 * ty - 0.05 * ty) * (1 + 0.025 * (1 - ty))
            seamLoop.append(SIMD3(x * (packHi.x * k + 0.006), y > 0 ? packHi.y + 0.006 : packLo.y - 0.006, -0.268))
        }
        hard.add(Soft.loop(seamLoop, radius: 0.0026, bend: 0.054, sides: 6), m.dark, transform: chest)
        for dz in [Float(-0.0065), 0.0065] {
            fabric.append(SuitShapes.painted(Soft.loop(seamLoop.map { $0 + SIMD3(0, 0, dz) }, radius: 0.0034, bend: 0.054, sides: 6)) { _ in
                SIMD3(repeating: 0.86)
            }, transform: chest)
        }
        // The flap across the bottom of the back, closed with two press studs, its lower edge lifting.
        do {
            var flap = SuitShapes.deformed(Soft.box(SIMD3(-0.17, -0.555, -0.006), SIMD3(0.17, -0.47, 0.0), radius: 0.003, arc: 2, middle: 14)) { p in
                let lift = 0.006 * pow(SuitShapes.smoothstep(-0.49, -0.555, p.y), 2) * (0.6 + 0.4 * sin(p.x * 20))
                return SIMD3(p.x, p.y, p.z - lift)
            }
            IG.lumpy(&flap, seed: packSeed &+ 3, amount: 0.0012, scale: 30)
            let at = chest * simd_float4x4(translation: SIMD3(0, 0, -0.414))
            fabric.append(SuitShapes.painted(flap) { p in SIMD3(repeating: 0.88) * dusty(0.3 * SuitShapes.smoothstep(-0.48, -0.55, p.y)) },
                          transform: at)
            for x in [Float(-0.12), 0.12] {
                hard.add(Shapes.cylinder(from: SIMD3(x, -0.53, -0.0065), to: SIMD3(x, -0.53, -0.0095), radius: 0.0055, segments: 12), m.metal,
                         transform: at)
            }
        }
        // Quilted cover on the back face.
        let cover = SuitShapes.deformed(Soft.box(SIMD3(-0.19, -0.52, -0.414), SIMD3(0.19, 0.0, -0.39), radius: 0.012,
                                                 bulge: SIMD3(0, 0, 0.004), arc: 2, middle: 6)) { p in
            // Puffed between the quilting lines.
            let q = abs(sin((p.y + 0.52) / 0.13 * .pi))
            return SIMD3(p.x, p.y, p.z - 0.004 * q * SuitShapes.smoothstep(-0.4, -0.414, p.z))
        }
        // Handled and leaned on: grimy towards the bottom, rubbed patches, fingerprints of dust at the edges.
        fabric.append(SuitShapes.painted(cover) { p in
            let n = Noise.fbm(p.x * 14 + 5, p.y * 11, octaves: 4, seed: seed &+ 33)
            let grime = 0.5 * (1 - SuitShapes.smoothstep(-0.52, -0.25, p.y + 0.06 * n)) + 0.35 * max(0, n - 0.1)
                + 0.3 * SuitShapes.smoothstep(0.15, 0.19, abs(p.x)) * max(0, n + 0.2)
            return SIMD3(repeating: 0.9) * dusty(min(grime, 0.6))
        }, transform: chest)
        // Tie-down webbing over the cover, with cam buckles, and press studs along its edges.
        for x in [Float(-0.1), 0.1] {
            fabric.append(SuitShapes.painted(Soft.box(SIMD3(x - 0.019, -0.53, -0.4215), SIMD3(x + 0.019, 0.03, -0.4135), radius: 0.003,
                                                      arc: 1)) { p in
                SIMD3(repeating: 0.72) * dusty(0.25 * (1 - SuitShapes.smoothstep(-0.53, -0.3, p.y)))
            }, transform: chest)
            hard.add(Soft.box(SIMD3(x - 0.024, -0.3, -0.428), SIMD3(x + 0.024, -0.262, -0.419), radius: 0.004, arc: 1), m.metal,
                     transform: chest)
            hard.add(Soft.box(SIMD3(x - 0.02, -0.296, -0.431), SIMD3(x + 0.02, -0.28, -0.426), radius: 0.003, arc: 1), m.dark,
                     transform: chest)
        }
        for k in 0..<9 {
            let y = -0.5 + Float(k) * 0.0625
            for x in [Float(-0.182), 0.182] {
                hard.add(Shapes.cylinder(from: SIMD3(x, y, -0.413), to: SIMD3(x, y, -0.419), radius: 0.0045, segments: 8), m.metal,
                         transform: chest)
            }
        }
        for k in 1..<4 {
            let y = -0.52 + Float(k) * 0.13
            fabric.append(SuitShapes.painted(Soft.tube([SIMD3(-0.185, y, -0.415), SIMD3(0.185, y, -0.415)], radius: 0.0022, sides: 5)) { _ in
                SIMD3(repeating: 0.7)
            }, transform: chest)
        }
        // Its stitched edge (a loop built flat, stood up onto the back face).
        fabric.append(SuitShapes.painted(Soft.piping(SIMD3(-0.19, 0, -0.26), SIMD3(0.19, 0, 0.26), y: 0, radius: 0.003,
                                                     cornerRadius: 0.012)) { _ in SIMD3(repeating: 0.75) },
                      transform: chest * simd_float4x4(translation: SIMD3(0, -0.26, -0.415))
                          * simd_float4x4(simd_quatf(angle: .pi / 2, axis: SIMD3(1, 0, 0))))
        hard.add(Soft.box(SIMD3(-0.15, 0.03, -0.36), SIMD3(0.15, 0.085, -0.2), radius: 0.025, arc: 3), m.hard, transform: chest)
        for s in [Float(1), -1] {
            let x = s * 0.24
            let handle = [SIMD3(s * 0.21, -0.07, -0.215), SIMD3(x, -0.07, -0.222), SIMD3(x, -0.27, -0.222),
                          SIMD3(s * 0.21, -0.27, -0.215)]
            hard.add(Soft.tube(handle, radius: 0.008, bend: 0.02, sides: 8), m.dark, transform: chest)
            for k in 0..<3 {
                let y = -0.49 + Float(k) * 0.024
                let x0 = s * 0.205, x1 = s * 0.218
                hard.add(SuitShapes.painted(Soft.box(SIMD3(min(x0, x1), y, -0.35), SIMD3(max(x0, x1), y + 0.009, -0.25),
                                                     radius: 0.003, arc: 1)) { _ in SIMD3(repeating: 0.4) }, m.hard, transform: chest)
            }
        }
        for x in [Float(-0.09), 0.09] {
            hard.add(Shapes.cylinder(from: SIMD3(x, packLo.y + 0.01, -0.3), to: SIMD3(x, packLo.y - 0.02, -0.3), radius: 0.016,
                                     segments: 12), m.dark, transform: chest)
        }

        // Backpack detail: access panels with fasteners on the sides, a vent grille under the cover, an
        // antenna stub and a status window on the cap, a caution placard on the cover.
        // The side access panels: an opening in the cover, its piped edge lying on the cloth and held
        // by press studs. (A separate flap stood off the side as a board.)
        func packSide(_ y: Float) -> Float {
            let t = SuitShapes.smoothstep(packLo.y, packHi.y, y)
            return packHi.x * (0.95 + 0.06 * t - 0.05 * t * t * t) * (1 + 0.025 * (1 - t)) + 0.0035
        }
        for sd in [Float(1), -1] {
            var loopPts: [SIMD3<Float>] = []
            for (y, z) in [(Float(-0.48), Float(-0.36)), (-0.48, -0.2), (-0.12, -0.2), (-0.12, -0.36)] {
                loopPts.append(SIMD3(sd * packSide(y), y, z))
            }
            fabric.append(SuitShapes.painted(Soft.loop(loopPts, radius: 0.0026, bend: 0.012, sides: 5)) { _ in SIMD3(repeating: 0.8) },
                          transform: chest)
            for (y, z) in [(Float(-0.465), Float(-0.345)), (-0.465, -0.215), (-0.135, -0.215), (-0.135, -0.345)] {
                let x = sd * packSide(y)
                hard.add(Shapes.cylinder(from: SIMD3(x - sd * 0.002, y, z), to: SIMD3(x + sd * 0.0035, y, z), radius: 0.0045, segments: 8),
                         m.metal, transform: chest)
            }
        }
        for k in 0..<7 {
            let x = -0.105 + Float(k) * 0.035
            hard.add(Soft.box(SIMD3(x - 0.011, -0.552, -0.405), SIMD3(x + 0.011, -0.53, -0.396), radius: 0.003, arc: 1), m.dark,
                     transform: chest)
        }
        hard.add(Shapes.cylinder(from: SIMD3(0.1, 0.08, -0.33), to: SIMD3(0.1, 0.13, -0.33), radius: 0.007, segments: 10), m.dark, transform: chest)
        hard.add(MeshBuilder.sphere(radius: 0.009, segments: 10, rings: 6, center: SIMD3(0.1, 0.132, -0.33)), m.dark, transform: chest)
        hard.add(Soft.box(SIMD3(-0.09, 0.083, -0.34), SIMD3(-0.02, 0.088, -0.3), radius: 0.003, arc: 1), m.dark, transform: chest)
        fabric.append(SuitShapes.painted(Soft.box(SIMD3(-0.17, -0.07, -0.42), SIMD3(-0.09, -0.03, -0.414), radius: 0.002, arc: 1)) { p in
            // Yellow with two dark bars of text.
            let bar = abs(abs(p.y + 0.05) - 0.007) < 0.0035
            return p.x > -0.16 && p.x < -0.1 && bar ? SIMD3(repeating: 0.08) : SIMD3(0.85, 0.66, 0.1)
        }, transform: chest)

        // Umbilicals: a corrugated, fabric-covered hose from each side of the pack, forward under the
        // arm to the chest unit, with anodised connectors (blue on the left, red on the right).
        for sd in [Float(1), -1] {
            // Slack: it hangs in a loop below the straight run between its two ends.
            let path: [SIMD3<Float>] = [SIMD3(sd * 0.2, -0.43, -0.2), SIMD3(sd * 0.236, -0.445, -0.12), SIMD3(sd * 0.248, -0.425, 0.0),
                                        SIMD3(sd * 0.214, -0.345, 0.13), SIMD3(sd * 0.135, -0.262, 0.196), SIMD3(sd * 0.112, -0.245, 0.195)]
            let world = path.map { chest.transformPoint($0) }
            let rings = SuitShapes.spine(world, hinge: chest.transformDirection(SIMD3(0, 1, 0)), bend: 0.05, step: 0.004)
            let hose = SuitShapes.sweep(rings, sides: 10) { sv, _ in 0.0115 + 0.0013 * max(0, sin(sv * 2 * .pi / 0.009)) }
            fabric.append(SuitShapes.painted(hose) { _ in SIMD3(0.55, 0.58, 0.66) })
            let tint = sd > 0 ? accents.leftWrist : accents.rightWrist
            let endDir = simd_normalize(world[5] - world[4])
            hard.add(SuitShapes.painted(SuitShapes.ring(centre: world[5] - endDir * 0.008, axis: endDir, radius: 0.012, tube: 0.006,
                                                        segments: 20, sides: 6, section: SIMD2(1, 1.6)), { _ in tint }), m.metal)
            hard.add(Shapes.cylinder(from: world[5] - endDir * 0.002, to: world[5] + endDir * 0.01, radius: 0.016, segments: 16), m.dark)
            let startDir = simd_normalize(world[1] - world[0])
            hard.add(Shapes.cylinder(from: world[0] - startDir * 0.01, to: world[0] + startDir * 0.012, radius: 0.016, segments: 16), m.dark)
        }

        // Shoulder straps: webbing from the top of the pack over each shoulder down to the chest unit,
        // with a buckle at the front.
        for sd in [Float(1), -1] {
            let path: [SIMD3<Float>] = [SIMD3(sd * 0.125, 0.0, -0.17), SIMD3(sd * 0.128, 0.088, -0.1), SIMD3(sd * 0.128, 0.1, 0.0),
                                        SIMD3(sd * 0.124, 0.082, 0.1), SIMD3(sd * 0.115, 0.0, 0.192), SIMD3(sd * 0.106, -0.15, 0.198)]
            let world = path.map { chest.transformPoint($0) }
            let rings = SuitShapes.spine(world, hinge: chest.transformDirection(SIMD3(1, 0, 0)), bend: 0.05, step: 0.008)
            let strap = SuitShapes.sweep(rings, sides: 12) { _, a in 1 / sqrt(pow(cos(a) / 0.019, 2) + pow(sin(a) / 0.0028, 2)) }
            fabric.append(SuitShapes.painted(strap) { _ in SIMD3(repeating: 0.7) })
            hard.add(Soft.box(SIMD3(sd * 0.106 - 0.022, -0.125, 0.195), SIMD3(sd * 0.106 + 0.022, -0.1, 0.206), radius: 0.004, arc: 1),
                     m.dark, transform: chest)
            hard.add(Soft.box(SIMD3(sd * 0.106 - 0.016, -0.12, 0.204), SIMD3(sd * 0.106 + 0.016, -0.105, 0.209), radius: 0.003, arc: 1),
                     m.metal, transform: chest)
            // The adjuster's spare end: pulled through the buckle and left hanging, curling off the chest.
            let tail: [SIMD3<Float>] = [SIMD3(sd * 0.106, -0.1, 0.212), SIMD3(sd * 0.104, -0.16, 0.214), SIMD3(sd * 0.11, -0.205, 0.222),
                                        SIMD3(sd * 0.122, -0.235, 0.236)]
            let tailRings = SuitShapes.spine(tail.map { chest.transformPoint($0) }, hinge: chest.transformDirection(SIMD3(1, 0, 0)), bend: 0.03,
                                             step: 0.006)
            fabric.append(SuitShapes.painted(SuitShapes.sweep(tailRings, sides: 10) { _, a in
                1 / sqrt(pow(cos(a) / 0.0165, 2) + pow(sin(a) / 0.0022, 2))
            }) { _ in SIMD3(repeating: 0.66) })
        }

        // Arms.
        for arm in [sk.leftArm, sk.rightArm] {
            let s = arm.side
            let dir = simd_normalize(arm.elbow - arm.shoulder)
            let start = arm.shoulder - dir * 0.045
            let hingeAxis = arm.upper.act(SIMD3(1, 0, 0))
            let rings = SuitShapes.spine([start, arm.shoulder, arm.elbow, arm.wrist], hinge: hingeAxis, bend: 0.06, step: 0.0045)
            let total = rings.last?.s ?? 1
            let sElbow = 0.045 + sk.body.upperArm
            let elbowBend = acos(min(1, simd_dot(dir, simd_normalize(arm.wrist - arm.elbow))))
            let gain = 0.4 + 1.6 * min(elbowBend, 0.9)
            let armSeed = seed &+ (s > 0 ? 37 : 53)
            let armRadius: (Float, Float) -> Float = { sv, a in
                var r = SuitShapes.profile([(0, 0.084), (0.05, 0.082), (0.17, 0.073), (sElbow - 0.03, 0.067),
                                            (sElbow + 0.02, 0.066), (sElbow + 0.1, 0.062), (total - 0.06, 0.053),
                                            (total, 0.048)], sv)
                r += SuitShapes.bellows(s: sv, a: a, centre: sElbow + 0.004, count: 5, pitch: 0.022, depth: 0.0068,
                                        inside: .pi / 2, bendGain: gain)
                // Upper-arm rotation bearing under the cloth.
                r += 0.0035 * exp(-pow((sv - 0.115) / 0.007, 2))
                let c = cos(a), sn = sin(a)
                let crease = Noise.fbm(c * 1.3 + sv * 3, sv * 38 + sn * 1.3, octaves: 3, seed: armSeed)
                let sag = Noise.fbm(c * 0.7, sv * 10 + sn * 0.7, octaves: 2, seed: armSeed &+ 3)
                r += 0.0025 * crease + 0.004 * sag
                // Pull lines running from the shoulder and the armpit down round the upper arm, sharp-crested.
                let pull = sin(sv * 22 + a * 2 + 2 * Noise.perlin(c, sv * 7 + sn, seed: armSeed &+ 5))
                r += 0.0055 * ridge(pull) * SuitShapes.smoothstep(0.02, 0.07, sv) * (1 - SuitShapes.smoothstep(0.15, 0.22, sv))
                // The sleeve's slack hanging in three long folds down the upper arm and the forearm.
                let hang = sin(3 * a + 5 * sv + 1.4 * Noise.perlin(c * 0.9, sv * 3 + sn * 0.9, seed: armSeed &+ 15))
                let upperHang = SuitShapes.smoothstep(0.17, 0.22, sv) * (1 - SuitShapes.smoothstep(sElbow - 0.07, sElbow - 0.03, sv))
                let foreHang = SuitShapes.smoothstep(sElbow + 0.06, sElbow + 0.11, sv) * (1 - SuitShapes.smoothstep(total - 0.1, total - 0.06, sv))
                r += ridge(hang) * (0.0055 * upperHang + 0.007 * foreHang)
                // Cloth bunched at the wrist.
                r += SuitShapes.bellows(s: sv, a: a, centre: total - 0.035, count: 2, pitch: 0.022, depth: 0.004,
                                        inside: .pi / 2, bendGain: 0.2)
                return r
            }
            let geo = panel(SuitShapes.sweep(rings, sides: 28, radius: armRadius), .arm)
            fabric.append(stripe(geo, from: arm.shoulder, along: dir, range: 0.16...0.188, accents: accents))
            // Seam along the back of the arm, and round it above and below the elbow.
            fabric.append(stripe(SuitShapes.seam(rings, angle: 1.5 * .pi, from: 0.07, to: total - 0.05, radius: armRadius),
                                 from: arm.shoulder, along: dir, range: 0.16...0.188, accents: accents))
            for sv in [sElbow - 0.075, sElbow + 0.075] {
                fabric.append(SuitShapes.seamRing(rings, at: sv, radius: armRadius))
            }
            // Patches on the outside of the upper arms, under the stripe: the mission-style emblem on the
            // right, an identification panel bordered in the stripe colour on the left. (Patch y runs down the arm.)
            let outside = chest.transformDirection(SIMD3(s, 0, 0))
            let sp: Float = 0.105
            let a0 = angle(on: rings, at: sp, facing: outside)
            if s < 0 {
                let r: Float = 0.04
                patches.append(patch(on: rings, radius: armRadius, s0: sp, a0: a0, half: SIMD2(r, r), round: true) { q in
                    emblem(SIMD2(q.x, -q.y), radius: r)
                })
            } else {
                let border = accents.stripe ?? SIMD3(0.3, 0.3, 0.3)
                patches.append(patch(on: rings, radius: armRadius, s0: sp, a0: a0, half: SIMD2(0.038, 0.026), round: false) { q in
                    if abs(q.x) > 0.033 || abs(q.y) > 0.021 { return border }
                    if abs(q.y - 0.006) < 0.004 && q.x > -0.026 && q.x < 0.018 { return SIMD3(repeating: 0.1) }
                    if abs(q.y + 0.008) < 0.0025 && q.x > -0.026 && q.x < 0.0 { return SIMD3(repeating: 0.25) }
                    return SIMD3(repeating: 0.78)
                })
            }
            // Shoulder: the bearing is under a padded cap of the outer garment.
            let capCentre = chest.transformPoint(SIMD3(s * 0.2, -0.045, -0.005))
            let capFrame = simd_float4x4(translation: capCentre) * simd_float4x4(simd_quatf(chest.upperLeft3x3))
            // Padded, and folded where the sleeve's cloth bunches over the bearing as the arm hangs. It is
            // sewn from two panels: a crown over the top and a band round the outside and down onto the
            // arm, each cut on its own grain, joined by a stitched seam, with a second seam down the
            // outside of the band. (One smooth ball with one texture read as sculpted clay up close.)
            func capShape(_ p: SIMD3<Float>) -> SIMD3<Float> {
                let folds = sin((p.y * 0.85 + p.z * 0.5) * 13 + 2.2 * Noise.perlin(p.x * 2 + 1, p.z * 2.5, seed: armSeed &+ 11))
                return SIMD3(p.x * 0.085, p.y * 0.078, p.z * 0.098) * (1 + 0.03 * Noise.perlin(p.x * 3 + 7, p.y * 3 + p.z * 3) + 0.018 * folds)
            }
            let seamEl: Float = 35 * .pi / 180
            let crown = capPanel(el: seamEl...(.pi / 2), rows: 5, segments: 32) { p in SIMD2(p.x * 0.085, p.z * 0.098) }
            let bandPanel = capPanel(el: (-.pi / 2)...seamEl, rows: 12, segments: 32) { p in
                SIMD2(atan2(p.z, p.x * s) * 0.09, asin(max(-1, min(1, p.y))) * 0.08)
            }
            fabric.append(panel(SuitShapes.deformed(crown, capShape), .shoulder), transform: capFrame)
            fabric.append(panel(SuitShapes.deformed(bandPanel, capShape), .shoulder), transform: capFrame)
            // The seams: a cord along each join, a little proud, stitched (darker dashes every 6 mm).
            func onCap(_ el: Float, _ az: Float) -> SIMD3<Float> {
                let p = SIMD3(cos(el) * sin(az), sin(el), cos(el) * cos(az))
                let q = capShape(p)
                return q + simd_normalize(q) * 0.0012
            }
            var ring: [SIMD3<Float>] = [], meridian: [SIMD3<Float>] = []
            let outer: Float = s > 0 ? .pi / 2 : -.pi / 2
            for k in 0...96 { ring.append(onCap(seamEl, outer + (Float(k) / 96 - 0.5) * 1.15 * .pi)) }
            for k in 0...26 { meridian.append(onCap(seamEl - Float(k) / 26 * 1.15, outer)) }
            for path in [ring, meridian] {
                fabric.append(stitchedCord(path, radius: 0.0017), transform: capFrame)
            }
            // Wrist disconnect: an anodised ring with a dark locking collar.
            let fdir = simd_normalize(arm.wrist - arm.elbow)
            let tint = s > 0 ? accents.leftWrist : accents.rightWrist
            hard.add(SuitShapes.painted(SuitShapes.ring(centre: arm.wrist - fdir * 0.006, axis: fdir, radius: 0.05, tube: 0.012,
                                                        segments: 32, sides: 8, section: SIMD2(1, 1.3)), { _ in tint }), m.metal)
            hard.add(SuitShapes.ring(centre: arm.wrist + fdir * 0.014, axis: fdir, radius: 0.047, tube: 0.008, segments: 32,
                                     sides: 6), m.dark)
            // Glove.
            gloves.append(buildGlove(grip: arm.grip, seed: seed &+ (s > 0 ? 71 : 89)), transform: arm.handMatrix)
            if s > 0 {
                // A checklist on the left cuff.
                let cuff = simd_float4x4(translation: arm.wrist - fdir * 0.09) * simd_float4x4(arm.fore)
                hard.add(Soft.box(SIMD3(-0.035, -0.035, 0.035), SIMD3(0.035, 0.035, 0.07), radius: 0.008, arc: 2), m.hard,
                         transform: cuff)
            }
        }

        // Neck ring and helmet.
        hard.add(SuitShapes.ring(centre: chest.transformPoint(SIMD3(0, 0.075, 0.02)), axis: chest.transformDirection(SIMD3(0, 1, 0.08)),
                                 radius: 0.138, tube: 0.02, segments: 48, sides: 10, section: SIMD2(1, 0.9)), m.metal)
        let helmet = buildHelmet(sk, m: m)
        hard.add(helmet.batch)
        out.lamps = helmet.lamps

        // Fabric: dust by height, the texture tile, one material.
        let dustSeed = seed &+ 101
        let fab = SuitShapes.painted(fabric) { p in dusty(dustAmount(p, sk, seed: dustSeed)) }
        // Keep stripe colours: multiply them back in.
        out.batch.add(fabricUV(mergeColors(fab, fabric)), m.fabric)
        // Gloves: soil on the palms and fingers from everything they picked up, the backs a little cleaner.
        let glo = SuitShapes.painted(gloves) { p in
            dusty(0.55 + 0.35 * Noise.fbm(p.x * 40, p.y * 40 + p.z * 40, octaves: 2, seed: dustSeed &+ 9))
        }
        out.batch.add(fabricUV(mergeColors(glo, gloves)), m.fabric)
        let pat = SuitShapes.painted(patches) { p in dusty(0.5 * dustAmount(p, sk, seed: dustSeed)) }
        out.batch.add(fabricUV(mergeColors(pat, patches)), m.fabric)
        out.batch.add(hard)
        return out
    }

    /// Multiplies the vertex colours of `b` into `a` (same vertices).
    private static func mergeColors(_ a: MeshGeometry, _ b: MeshGeometry) -> MeshGeometry {
        var out = a
        for i in out.vertices.indices {
            let ca = unpack(a.vertices[i].color), cb = unpack(b.vertices[i].color)
            out.vertices[i].color = ColorMath.packRGBA8(ca * cb)
        }
        return out
    }

    private static func unpack(_ c: UInt32) -> SIMD4<Float> {
        SIMD4(Float(c & 0xFF), Float((c >> 8) & 0xFF), Float((c >> 16) & 0xFF), Float((c >> 24) & 0xFF)) / 255
    }

    /// Colours a band of a limb (distance along `along` from `from` in `range`) with the stripe colour.
    private static func stripe(_ g: MeshGeometry, from: SIMD3<Float>, along: SIMD3<Float>, range: ClosedRange<Float>,
                               accents: Accents) -> MeshGeometry {
        guard let c = accents.stripe else { return g }
        return mergeColors(g, SuitShapes.painted(g) { p in
            let d = simd_dot(p - from, along)
            let k = SuitShapes.smoothstep(range.lowerBound - 0.003, range.lowerBound, d)
                * (1 - SuitShapes.smoothstep(range.upperBound, range.upperBound + 0.003, d))
            return SIMD3<Float>(repeating: 1) + (c - 1) * k
        })
    }

    // MARK: Boot

    private struct Boot {
        var batch = MeshBatch()
        var fabric = MeshGeometry()
        var sole: SIMD3<Float>
    }

    private static func buildBoot(_ leg: SuitSkeleton.Leg, s: Float, m: VisitorMaterials, sk: SuitSkeleton, seed: UInt32) -> Boot {
        let f = leg.foot
        var b = Boot(sole: f.transformPoint(.zero))
        // Lugged outsole (dark rubber), a grey moulded midsole, toe spring.
        func toeSpring(_ p: SIMD3<Float>) -> SIMD3<Float> {
            SIMD3(p.x, p.y + 0.016 * SuitShapes.smoothstep(0.13, 0.235, p.z) + 0.006 * SuitShapes.smoothstep(-0.05, -0.1, p.z), p.z)
        }
        let out = SuitShapes.deformed(Soft.box(SIMD3(-0.066, 0, -0.098), SIMD3(0.066, 0.024, 0.238), radius: 0.011,
                                               arc: 2, middle: 4), toeSpring)
        b.batch.add(out, m.rubber, transform: f)
        let mid = SuitShapes.deformed(Soft.box(SIMD3(-0.068, 0.02, -0.1), SIMD3(0.068, 0.046, 0.24), radius: 0.012,
                                               arc: 2, middle: 4), toeSpring)
        let bootDust = { (c: Float) -> (SIMD3<Float>) -> SIMD3<Float> in
            { p in dustyHard(SIMD3(repeating: c), 0.55 + 0.25 * Noise.fbm(p.x * 40 + 3, p.z * 40 + p.y * 30, octaves: 2, seed: seed)) }
        }
        b.batch.add(SuitShapes.painted(mid, bootDust(0.3)), m.hard, transform: f)
        // Lugs showing round the edge of the sole.
        var lugs = MeshGeometry()
        for i in 0..<14 {
            let z = -0.085 + Float(i) * 0.024
            for side in [Float(-1), 1] {
                let x = side * 0.066
                lugs.append(Soft.box(SIMD3(x - 0.006, -0.002, z - 0.007), SIMD3(x + 0.006, 0.014, z + 0.007), radius: 0.003, arc: 1))
            }
        }
        b.batch.add(SuitShapes.deformed(lugs, toeSpring), m.rubber, transform: f)
        // Upper: soft, lower towards the toe.
        let upper = SuitShapes.deformed(Soft.box(SIMD3(-0.059, 0.04, -0.088), SIMD3(0.059, 0.145, 0.212), radius: 0.042,
                                                 bulge: SIMD3(0.006, 0.008, 0), arc: 4, middle: 3)) { p in
            let t = SuitShapes.smoothstep(0.0, 0.2, p.z)
            return toeSpring(SIMD3(p.x * (1 - 0.06 * t), 0.04 + (p.y - 0.04) * (1 - 0.42 * t), p.z))
        }
        b.fabric.append(upper, transform: f)
        // Toe bumper and heel counter: dark moulded rubber.
        let toe = SuitShapes.deformed(Soft.box(SIMD3(-0.062, 0.038, 0.11), SIMD3(0.062, 0.08, 0.222), radius: 0.028, arc: 3), toeSpring)
        b.batch.add(SuitShapes.painted(toe, bootDust(0.12)), m.hard, transform: f)
        b.batch.add(SuitShapes.painted(Soft.box(SIMD3(-0.06, 0.038, -0.1), SIMD3(0.06, 0.09, -0.04), radius: 0.03, arc: 3),
                                       bootDust(0.12)), m.hard, transform: f)
        // Shaft along the shin, with a strap and the ankle bearing on top.
        let shin = simd_normalize(leg.knee - leg.ankle)
        let shaftBase = leg.ankle - shin * 0.05
        let shaft = SuitShapes.tube(from: shaftBase, to: leg.ankle + shin * 0.1, sides: 26, step: 0.006, caps: false) { sv, a in
            0.071 + 0.003 * sv / 0.15 + 0.0015 * Noise.fbm(cos(a) * 1.5, sv * 30 + sin(a) * 1.5, octaves: 2, seed: seed)
        }
        b.fabric.append(shaft)
        b.batch.add(SuitShapes.ring(centre: leg.ankle + shin * 0.025, axis: shin, radius: 0.074, tube: 0.007, segments: 32,
                                    sides: 6, section: SIMD2(0.6, 1.6)), m.dark)
        b.batch.add(SuitShapes.ring(centre: leg.ankle + shin * 0.105, axis: shin, radius: 0.074, tube: 0.01, segments: 32,
                                    sides: 8, section: SIMD2(0.8, 1.3)), m.dark)
        b.sole = f.transformPoint(SIMD3(0, -0.002, 0.07))
        return b
    }

    // MARK: Glove

    /// A left glove in the hand frame: origin at the wrist, -Y along the hand,
    /// palm towards -X, thumb towards +Z. `grip` curls the fingers.
    private static func buildGlove(grip: Float, seed: UInt32) -> MeshGeometry {
        var g = MeshGeometry()
        // Gauntlet from the wrist ring.
        g.append(SuitShapes.tube(from: SIMD3(0, 0.01, 0), to: SIMD3(0, -0.055, 0), sides: 20, step: 0.005, caps: false) { sv, a in
            0.049 - 0.07 * sv + 0.0015 * Noise.fbm(cos(a) * 1.4, sv * 40 + sin(a) * 1.4, octaves: 2, seed: seed)
        })
        // Palm and back of the hand (the back padded).
        let palm = SuitShapes.deformed(Soft.box(SIMD3(-0.022, -0.125, -0.046), SIMD3(0.024, -0.035, 0.045), radius: 0.019,
                                                bulge: SIMD3(0.006, 0, 0.002), arc: 3, middle: 2)) { p in
            // Narrower at the wrist.
            let k = 1 - 0.18 * SuitShapes.smoothstep(-0.07, -0.035, p.y)
            return SIMD3(p.x, p.y, p.z * k)
        }
        g.append(palm)
        // Fingers: three segments each, curled towards the palm.
        let curl: [Float] = [32, 52, 38].map { $0 * grip }
        let lengths: [Float] = [0.042, 0.028, 0.023]
        for (i, z) in [Float(-0.031), -0.0105, 0.0105, 0.031].enumerated() {
            let scale: Float = [0.86, 1.0, 0.97, 0.92][i]
            let spread = (Float(i) - 1.5) * 3.5 * .pi / 180
            var p = SIMD3<Float>(0.0, -0.118, z)
            var pts = [p + SIMD3(0, 0.012, 0)]
            var ang: Float = 0
            pts.append(p)
            for k in 0..<3 {
                ang += curl[k] * .pi / 180 * (0.9 + 0.2 * Float(i) / 3)
                let d = SIMD3<Float>(-sin(ang), -cos(ang) * cos(spread), sin(spread) * cos(ang))
                p += d * lengths[k] * scale
                pts.append(p)
            }
            g.append(Soft.tube(pts, radius: 0.0118, bend: 0.009, sides: 9, taper: 0.12))
        }
        // Thumb along the palm's front edge, turned in.
        let t0 = SIMD3<Float>(-0.012, -0.05, 0.04)
        let td = simd_normalize(SIMD3<Float>(-0.35 - 0.4 * grip, -0.62, 0.55 - 0.3 * grip))
        let t1 = t0 + td * 0.042
        let td2 = simd_normalize(td + SIMD3(-0.4 * grip, -0.2, -0.25 * grip))
        let t2 = t1 + td2 * 0.032
        g.append(Soft.tube([t0 - td * 0.01, t0, t1, t2], radius: 0.0135, bend: 0.01, sides: 9, taper: 0.12))
        // Grip pads on the palm side: darker.
        return SuitShapes.painted(g) { p in
            p.x < -0.017 && p.y < -0.04 ? SIMD3(repeating: 0.55) : SIMD3(repeating: 1)
        }
    }

    // MARK: Helmet

    private struct Helmet {
        var batch = MeshBatch()
        var lamps: [(position: SIMD3<Float>, direction: SIMD3<Float>)] = []
    }

    /// The visor opening in helmet angles (degrees): a rounded rectangle.
    static func inVisorOpening(_ az: Float, _ el: Float, scale: Float = 1) -> Bool {
        let a = az / (76 * scale), e = (el + 1) / (37 * scale)
        return a * a * a * a + e * e * e * e < 1
    }

    private static func buildHelmet(_ sk: SuitSkeleton, m: VisitorMaterials) -> Helmet {
        var h = Helmet()
        let c = SIMD3<Float>(0, sk.body.helmetAboveShoulders, 0.03)
        let frame = sk.chest
        let r = sk.body.helmetRadius
        // Shell: everything but the visor opening, down to the neck. Not a clean white ball: the
        // polycarbonate is scuffed and handled, finger-greyed round the visor and the lamps, with
        // a little soil dust on its lower edge.
        func dir(_ az: Float, _ el: Float) -> SIMD3<Float> {
            let a = az * .pi / 180, e = el * .pi / 180
            return SIMD3(cos(e) * sin(a), sin(e), cos(e) * cos(a))
        }
        let shell = SuitShapes.painted(SuitShapes.spherePatch(centre: c, radius: r, azimuthStep: 2, elevationStep: 2, elevation: -47...90) { az, el in
            !inVisorOpening(az, el, scale: 0.985)
        }) { p in
            let q = (p - c) / r
            let scuff = Noise.perlin(q.x * 9 + q.y * 3, q.z * 9 - q.y * 5, seed: 41) + 0.5 * Noise.perlin(q.x * 31 - q.z * 7, q.y * 29, seed: 42)
            let handled = max(0, 1 - simd_distance(q, simd_normalize(SIMD3(0, 0.2, 1))) / 0.9)
            let low = max(0, -0.35 - q.y) / 0.4
            let k = 0.97 + 0.035 * scuff - 0.07 * handled * (0.6 + 0.4 * scuff) - 0.12 * min(1, low)
            return SIMD3(k, k * 0.993, k * 0.98)
        }
        h.batch.add(shell, m.hard, transform: frame)
        // The moulding seam running fore and aft over the crown, a narrow raised rib.
        var seam: [SuitShapes.Ring] = []
        var seamArc: Float = 0
        let seamSteps = 64
        for i in 0...seamSteps {
            let th = (38 + Float(i) / Float(seamSteps) * 172) * .pi / 180   // from above the visor over to the back
            let n = SIMD3<Float>(0, sin(th), cos(th))
            let p = c + n * (r + 0.0006)
            if let last = seam.last { seamArc += simd_distance(p, last.centre) }
            let t = SIMD3<Float>(0, cos(th), -sin(th))
            seam.append(SuitShapes.Ring(centre: p, t: t, u: n, v: simd_cross(t, n), s: seamArc))
        }
        h.batch.add(SuitShapes.sweep(seam, sides: 10) { s, a in
            let taper = min(1, s / 0.02, (seamArc - s) / 0.02)
            return taper / sqrt(pow(cos(a) / 0.0018, 2) + pow(sin(a) / 0.0042, 2))
        }, m.hard, transform: frame)
        // The bottom edge of the shell: a rolled rim where it clips over the bubble's neck ring.
        var rim: [SuitShapes.Ring] = []
        var rimArc: Float = 0
        for i in 0...120 {
            let az = Float(i) / 120 * 360
            let p = c + dir(az, -47) * (r + 0.001)
            if let last = rim.last { rimArc += simd_distance(p, last.centre) }
            let u = dir(az, -47), t = simd_normalize(SIMD3(cos(az * .pi / 180), 0, -sin(az * .pi / 180)))
            rim.append(SuitShapes.Ring(centre: p, t: t, u: u, v: simd_cross(t, u), s: rimArc))
        }
        h.batch.add(SuitShapes.painted(SuitShapes.sweep(rim, sides: 10) { _, a in
            1 / sqrt(pow(cos(a) / 0.003, 2) + pow(sin(a) / 0.006, 2))
        }) { _ in SIMD3(repeating: 0.8) }, m.hard, transform: frame)
        // The visor's pivots, a round boss each side below and behind the lamps, a screw in each,
        // and the pull tab at the top centre of the visor's frame.
        for s in [Float(1), -1] {
            let n = dir(s * 99, -12)
            let at = simd_float4x4(translation: c + n * (r - 0.002)) * simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: n))
            let boss = Shapes.lathe([SIMD2(0, 0), SIMD2(0.021, 0), SIMD2(0.0235, 0.002), SIMD2(0.0235, 0.007), SIMD2(0.021, 0.0095),
                                     SIMD2(0.006, 0.0095), SIMD2(0.006, 0.011), SIMD2(0, 0.011)], segments: 40)
            h.batch.add(SuitShapes.painted(boss) { _ in SIMD3(repeating: 0.86) }, m.hard, transform: frame * at)
            h.batch.add(Shapes.cylinder(from: SIMD3(0, 0.0094, 0), to: SIMD3(0, 0.0118, 0), radius: 0.0052, segments: 24), m.metal,
                        transform: frame * at)
            h.batch.add(Shapes.box(SIMD3(-0.0045, 0.0117, -0.0007), SIMD3(0.0045, 0.0122, 0.0007)), m.dark, transform: frame * at)
        }
        let tabN = dir(0, 33)
        let tabAt = simd_float4x4(translation: c + tabN * (r + 0.001)) * simd_float4x4(simd_quatf(from: SIMD3(0, 0, 1), to: tabN))
        h.batch.add(Soft.box(SIMD3(-0.016, -0.011, -0.002), SIMD3(0.016, 0.004, 0.004), radius: 0.0018, arc: 2), m.dark,
                    transform: frame * tabAt)
        // Gold visor, a little proud of the bubble but inside the shell's lip.
        let visor = SuitShapes.spherePatch(centre: c + SIMD3(0, 0, 0.004), radius: r - 0.006, azimuthStep: 1.5, elevationStep: 1.5,
                                           elevation: -42...40) { az, el in inVisorOpening(az, el, scale: 1.04) }
        h.batch.add(visor, m.gold, transform: frame)
        // Lip of the shell round the opening.
        var lip: [SIMD3<Float>] = []
        for i in 0..<72 {
            let psi = Float(i) / 72 * 2 * .pi
            let cp = cos(psi), sp = sin(psi)
            let az = 76 * 0.985 * (cp < 0 ? -1 : 1) * sqrt(abs(cp))
            let el = -1 + 37 * 0.985 * (sp < 0 ? -1 : 1) * sqrt(abs(sp))
            let a = az * .pi / 180, e = el * .pi / 180
            lip.append(c + SIMD3(cos(e) * sin(a), sin(e), cos(e) * cos(a)) * (r + 0.001))
        }
        // A flat band lying on the shell, rounded at its edges.
        var lipRings: [SuitShapes.Ring] = []
        var arc: Float = 0
        for i in 0...lip.count {
            let p = lip[i % lip.count]
            if i > 0 { arc += simd_distance(p, lip[(i - 1) % lip.count]) }
            let t = simd_normalize(lip[(i + 1) % lip.count] - lip[(i + lip.count - 1) % lip.count])
            var u = simd_normalize(p - c)
            u = simd_normalize(u - t * simd_dot(u, t))
            lipRings.append(SuitShapes.Ring(centre: p, t: t, u: u, v: simd_cross(t, u), s: arc))
        }
        h.batch.add(SuitShapes.sweep(lipRings, sides: 12) { _, a in
            1 / sqrt(pow(cos(a) / 0.0055, 2) + pow(sin(a) / 0.012, 2))
        }, m.hard, transform: frame)
        // Lamps at the temples, shining forward and a little down.
        for s in [Float(1), -1] {
            let az: Float = s * 86, el: Float = 6
            let a = az * .pi / 180, e = el * .pi / 180
            let n = SIMD3<Float>(cos(e) * sin(a), sin(e), cos(e) * cos(a))
            let base = c + n * (r + 0.012)
            let fwd = SIMD3<Float>(0, -0.17, 1)
            let housing = simd_float4x4(translation: base) * simd_float4x4(simd_quatf(from: SIMD3(0, 0, 1), to: simd_normalize(fwd)))
            // A round housing turned on a lathe, fine enough to stay round in the visor close-up (a
            // rounded box with three-step corners showed as an octagon there).
            let body = Shapes.lathe([SIMD2(0, -0.045), SIMD2(0.008, -0.0447), SIMD2(0.0125, -0.0425), SIMD2(0.0153, -0.039),
                                     SIMD2(0.0168, -0.0345), SIMD2(0.017, -0.03), SIMD2(0.017, 0.024), SIMD2(0.0166, 0.0275),
                                     SIMD2(0.0158, 0.03), SIMD2(0, 0.03)], segments: 48)
                .transformed(by: simd_float4x4(simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(0, 0, 1))))
            h.batch.add(SuitShapes.painted(body) { _ in SIMD3(repeating: 0.55) }, m.hard, transform: frame * housing)
            h.batch.add(Shapes.cylinder(from: SIMD3(0, 0, 0.026), to: SIMD3(0, 0, 0.0325), radius: 0.0135, segments: 48), m.lampLens,
                        transform: frame * housing)
            h.batch.add(SuitShapes.ring(centre: SIMD3(0, 0, 0.031), axis: SIMD3(0, 0, 1), radius: 0.0145, tube: 0.0025,
                                        segments: 48, sides: 8), m.metal, transform: frame * housing)
            // Mount down to the shell.
            h.batch.add(Soft.box(SIMD3(-0.009, -0.006, -0.035), SIMD3(0.009, 0.006, 0.0), radius: 0.003, arc: 1), m.dark,
                        transform: frame * housing * simd_float4x4(translation: SIMD3(-s * 0.014, 0, 0)))
            let lens = (frame * housing).transformPoint(SIMD3(0, 0, 0.034))
            h.lamps.append((lens, simd_normalize(frame.transformDirection(fwd))))
        }
        return h
    }

    // MARK: Shadow stand-in

    /// The same build as the full figure without its surface detail, holding a camera at the
    /// chest. Under the 14° sun its shadow is 7 m long and every facet of a coarse polygon is
    /// stretched four times along it, so the limbs are smooth sweeps of the full figure's
    /// profiles, the helmet a fine sphere with its lamps, the backpack the real clamshell.
    private static func buildShadow(_ sk: SuitSkeleton, m: VisitorMaterials) -> Built {
        var out = Built()
        var g = MeshGeometry()
        let pelvis = sk.pelvis, chest = sk.chest
        let pelvisUp = pelvis.transformDirection(SIMD3(0, 1, 0))
        for (leg, s) in [(sk.left, Float(1)), (sk.right, Float(-1))] {
            let top = leg.hip + pelvisUp * 0.08 - pelvis.transformDirection(SIMD3(s * 0.012, 0, 0))
            let rings = SuitShapes.spine([top, leg.hip, leg.knee, leg.ankle], hinge: leg.hinge, bend: 0.075, step: 0.012)
            let total = rings.last?.s ?? 1
            let sKnee = 0.08 + sk.body.thigh
            g.append(SuitShapes.sweep(rings, sides: 20) { sv, a in
                SuitShapes.profile([(0, 0.125), (0.08, 0.124), (0.22, 0.117), (0.42, 0.105), (sKnee, 0.1),
                                    (sKnee + 0.08, 0.097), (sKnee + 0.2, 0.09), (total - 0.1, 0.078), (total, 0.072)], sv)
                    + SuitShapes.bellows(s: sv, a: a, centre: sKnee + 0.005, count: 5, pitch: 0.027, depth: 0.0085,
                                         inside: -.pi / 2, bendGain: 1)
            })
            // Boot: sole and upper, and the shaft up the shin.
            g.append(Soft.box(SIMD3(-0.067, 0, -0.1), SIMD3(0.067, 0.046, 0.24), radius: 0.012, arc: 2), transform: leg.foot)
            g.append(Soft.box(SIMD3(-0.059, 0.04, -0.088), SIMD3(0.059, 0.145, 0.212), radius: 0.042, arc: 3), transform: leg.foot)
            let shin = simd_normalize(leg.knee - leg.ankle)
            g.append(SuitShapes.tube(from: leg.ankle - shin * 0.05, to: leg.ankle + shin * 0.1, sides: 20, step: 0.03) { _, _ in 0.073 })
            out.soles.append(leg.foot.transformPoint(SIMD3(0, 0, 0.07)))
        }
        g.append(Soft.box(SIMD3(-0.195, -0.14, -0.145), SIMD3(0.195, 0.155, 0.142), radius: 0.11, arc: 4), transform: pelvis)
        g.append(Soft.box(SIMD3(-0.215, -0.335, -0.15), SIMD3(0.215, 0.075, 0.155), radius: 0.085, arc: 4), transform: chest)
        // Backpack with its cap, side handles and the bottom connectors.
        g.append(Soft.box(SIMD3(-0.222, -0.565, -0.414), SIMD3(0.222, 0.05, -0.152), radius: 0.05, arc: 3), transform: chest)
        g.append(Soft.box(SIMD3(-0.15, 0.03, -0.36), SIMD3(0.15, 0.085, -0.2), radius: 0.025, arc: 2), transform: chest)
        for sd in [Float(1), -1] {
            g.append(Soft.tube([SIMD3(sd * 0.21, -0.07, -0.215), SIMD3(sd * 0.24, -0.07, -0.222), SIMD3(sd * 0.24, -0.27, -0.222),
                                SIMD3(sd * 0.21, -0.27, -0.215)], radius: 0.008, bend: 0.02, sides: 6), transform: chest)
        }
        // Helmet and its lamps.
        let hc = SIMD3<Float>(0, sk.body.helmetAboveShoulders, 0.03)
        g.append(MeshBuilder.sphere(radius: sk.body.helmetRadius, segments: 40, rings: 22, center: hc), transform: chest)
        for sd in [Float(1), -1] {
            let a = sd * 86 * Float.pi / 180, e = 6 * Float.pi / 180
            let base = hc + SIMD3(cos(e) * sin(a), sin(e), cos(e) * cos(a)) * (sk.body.helmetRadius + 0.012)
            let housing = simd_float4x4(translation: base) * simd_float4x4(simd_quatf(from: SIMD3(0, 0, 1), to: simd_normalize(SIMD3(0, -0.17, 1))))
            g.append(Soft.box(SIMD3(-0.016, -0.018, -0.045), SIMD3(0.016, 0.018, 0.034), radius: 0.011, arc: 2), transform: chest * housing)
        }
        g.append(SuitShapes.ring(centre: chest.transformPoint(SIMD3(0, 0.075, 0.02)), axis: chest.transformDirection(SIMD3(0, 1, 0.08)),
                                 radius: 0.138, tube: 0.02, segments: 32, sides: 6))
        // Arms and mitts.
        for arm in [sk.leftArm, sk.rightArm] {
            let dir = simd_normalize(arm.elbow - arm.shoulder)
            let rings = SuitShapes.spine([arm.shoulder - dir * 0.045, arm.shoulder, arm.elbow, arm.wrist], hinge: arm.upper.act(SIMD3(1, 0, 0)),
                                         bend: 0.06, step: 0.012)
            let total = rings.last?.s ?? 1
            let sElbow = 0.045 + sk.body.upperArm
            g.append(SuitShapes.sweep(rings, sides: 16, caps: true) { sv, _ in
                SuitShapes.profile([(0, 0.084), (0.05, 0.082), (0.17, 0.073), (sElbow - 0.03, 0.067), (sElbow + 0.02, 0.066),
                                    (sElbow + 0.1, 0.062), (total - 0.06, 0.053), (total, 0.048)], sv)
            })
            let capCentre = chest.transformPoint(SIMD3(arm.side * 0.2, -0.045, -0.005))
            let capFrame = simd_float4x4(translation: capCentre) * simd_float4x4(simd_quatf(chest.upperLeft3x3))
            g.append(SuitShapes.deformed(MeshBuilder.sphere(radius: 1, segments: 20, rings: 12)) { SIMD3($0.x * 0.085, $0.y * 0.078, $0.z * 0.098) },
                     transform: capFrame)
            g.append(Soft.box(SIMD3(-0.022, -0.16, -0.046), SIMD3(0.024, -0.005, 0.045), radius: 0.019, arc: 2), transform: arm.handMatrix)
        }
        // The camera, held in both hands in front of the chest: body, lens and hood.
        let cam = 0.5 * (sk.leftArm.wrist + sk.rightArm.wrist) + chest.transformDirection(SIMD3(0, -0.04, 0.06))
        let camFrame = simd_float4x4(translation: cam) * simd_float4x4(simd_quatf(chest.upperLeft3x3))
        g.append(Soft.box(SIMD3(-0.07, -0.05, -0.05), SIMD3(0.07, 0.05, 0.05), radius: 0.012, arc: 2), transform: camFrame)
        g.append(Shapes.cylinder(from: SIMD3(0, 0, 0.05), to: SIMD3(0, 0, 0.12), radius: 0.035, segments: 24), transform: camFrame)
        g.append(Shapes.cylinder(from: SIMD3(0, 0, 0.12), to: SIMD3(0, 0, 0.15), radius: 0.042, segments: 24), transform: camFrame)
        out.camera = cam
        out.batch.add(g, m.shadowOnly)
        return out
    }
}
