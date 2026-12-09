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
        /// The hand-held camera's centre (shadow figure only).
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
    }

    static func build(_ sk: SuitSkeleton, detail: Detail, m: VisitorMaterials, accents: Accents = .companion,
                      seed: UInt32 = 1) -> Built {
        switch detail {
        case .full: return buildFull(sk, m: m, accents: accents, seed: seed)
        case .shadow: return buildShadow(sk, m: m)
        }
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
        var a = 1.0 * (1 - SuitShapes.smoothstep(0.2, 0.66, y + 0.14 * patch))
        a += 0.6 * (1 - SuitShapes.smoothstep(0.5, 1.05, y + 0.2 * patch)) * (0.55 + 0.6 * patch)
        a += 0.15 * max(0, patch) * (1 - SuitShapes.smoothstep(0.9, 1.4, y))
        for leg in [sk.left, sk.right] {
            let fwd = leg.foot.transformDirection(SIMD3(0, 0, 1))
            let k = leg.knee + fwd * 0.08
            let d = simd_distance(p, k)
            a += 0.55 * exp(-d * d / (0.075 * 0.075)) * (0.8 + 0.4 * patch)
        }
        a += 0.06 + 0.05 * fine
        return min(max(a, 0), 1)
    }

    /// Scales metre uvs to the fabric texture's tile.
    static func fabricUV(_ g: MeshGeometry) -> MeshGeometry {
        var out = g
        let k = 1 / VisitorMaterials.weaveTile
        for i in out.vertices.indices { out.vertices[i].uv0 *= k }
        return out
    }

    // MARK: Full figure

    private static func buildFull(_ sk: SuitSkeleton, m: VisitorMaterials, accents: Accents, seed: UInt32) -> Built {
        var out = Built()
        var fabric = MeshGeometry()     // dust applied at the end by position
        var gloves = MeshGeometry()     // dustier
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
                // Cloth bunching above the boot.
                r += SuitShapes.bellows(s: sv, a: a, centre: total - 0.075, count: 3, pitch: 0.03, depth: 0.0055,
                                        inside: .pi / 2, bendGain: 0.3)
                // Creases: long round the leg, short along it (fabric folds across a tube).
                let c = cos(a), sn = sin(a)
                let crease = Noise.fbm(c * 1.4 + sv * 3, sv * 34 + sn * 1.4, octaves: 3, seed: legSeed)
                let sag = Noise.fbm(c * 0.7, sv * 9 + sn * 0.7, octaves: 2, seed: legSeed &+ 3)
                // Diagonal pull folds on the thigh from the crotch to the outside of the knee.
                let diag = sin((sv * 26 + a * 1.6) + 2.0 * Noise.perlin(c * 1.1, sv * 6 + sn * 1.1, seed: legSeed &+ 7))
                r += 0.0018 * diag * (1 - SuitShapes.smoothstep(0.25, sKnee - 0.04, sv)) * SuitShapes.smoothstep(0.08, 0.16, sv)
                r += 0.0042 * crease + 0.005 * sag
                return r
            }
            let geo = SuitShapes.sweep(rings, sides: 32, radius: legRadius)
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
            // Boot.
            let boot = buildBoot(leg, s: s, m: m, sk: sk, seed: seed)
            hard.add(boot.batch)
            fabric.append(boot.fabric)
            out.soles.append(boot.sole)
        }

        // Lower torso (brief): a soft rounded block over the hips, narrowing at the crotch.
        let brief = SuitShapes.deformed(Soft.box(SIMD3(-0.195, -0.14, -0.145), SIMD3(0.195, 0.155, 0.142), radius: 0.11,
                                                 bulge: SIMD3(0.01, 0, 0.018), arc: 5, middle: 3)) { p in
            let k = 1 - 0.13 * SuitShapes.smoothstep(0.02, -0.14, p.y)
            return SIMD3(p.x * k, p.y, p.z * (1 - 0.05 * SuitShapes.smoothstep(0.02, -0.14, p.y)))
        }
        fabric.append(brief, transform: pelvis)

        // Waist bearing between the brief and the hard upper torso.
        let waist = pelvis.transformPoint(SIMD3(0, sk.body.waistAboveHips + 0.005, 0))
        let waistAxis = simd_normalize(pelvisUp + chest.transformDirection(SIMD3(0, 1, 0)))
        let waistRef = chest.transformDirection(SIMD3(1, 0, 0))
        hard.add(SuitShapes.ring(centre: waist, axis: waistAxis, radius: 0.168, tube: 0.017, segments: 56, sides: 10,
                                 scale: SIMD2(1.12, 0.86), reference: waistRef, section: SIMD2(0.8, 1.3)), m.metal)
        hard.add(SuitShapes.ring(centre: waist + waistAxis * 0.03, axis: waistAxis, radius: 0.166, tube: 0.008,
                                 segments: 56, sides: 6, scale: SIMD2(1.12, 0.86), reference: waistRef), m.dark)

        // Hard upper torso under the fabric: wider at the shoulders, the chest rounded forward.
        let hut = SuitShapes.deformed(Soft.box(SIMD3(-0.215, -0.335, -0.15), SIMD3(0.215, 0.075, 0.155), radius: 0.085,
                                               bulge: SIMD3(0.006, 0, 0.022), arc: 5, middle: 3)) { p in
            let k = 0.83 + 0.17 * SuitShapes.smoothstep(-0.335, -0.06, p.y)
            // Shoulders slope down from the neck.
            let slope = -0.035 * SuitShapes.smoothstep(0.06, 0.2, abs(p.x)) * SuitShapes.smoothstep(-0.05, 0.075, p.y)
            return SIMD3(p.x * k, p.y + slope, p.z)
        }
        fabric.append(hut, transform: chest)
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

        // Backpack (life support): a hard clamshell, its two halves split by a dark seam,
        // a quilted cloth cover over the back, a cap on top, rails and vents on the sides.
        let packLo = SIMD3<Float>(-0.222, -0.565, -0.398), packHi = SIMD3<Float>(0.222, 0.05, -0.152)
        let shell = SuitShapes.deformed(Soft.box(packLo, packHi, radius: 0.05, bulge: SIMD3(0.003, 0.004, 0.006), arc: 4,
                                                 middle: 3)) { p in
            let t = SuitShapes.smoothstep(packLo.y, packHi.y, p.y)
            return SIMD3(p.x * (0.95 + 0.06 * t - 0.05 * t * t * t), p.y, p.z)
        }
        hard.add(shell, m.hard, transform: chest)
        // The clamshell seam: a loop round the sides.
        var seamLoop: [SIMD3<Float>] = []
        for (x, y) in [(Float(-1), Float(-1)), (1, -1), (1, 1), (-1, 1)] {
            let ty = y > 0 ? Float(1) : 0
            let k: Float = 0.95 + 0.06 * ty - 0.05 * ty
            seamLoop.append(SIMD3(x * (packHi.x * k + 0.002), y > 0 ? packHi.y + 0.002 : packLo.y - 0.002, -0.268))
        }
        hard.add(Soft.loop(seamLoop, radius: 0.0045, bend: 0.05, sides: 6), m.dark, transform: chest)
        // Quilted cover on the back face.
        let cover = SuitShapes.deformed(Soft.box(SIMD3(-0.19, -0.52, -0.414), SIMD3(0.19, 0.0, -0.39), radius: 0.012,
                                                 bulge: SIMD3(0, 0, 0.004), arc: 2, middle: 6)) { p in
            // Puffed between the quilting lines.
            let q = abs(sin((p.y + 0.52) / 0.13 * .pi))
            return SIMD3(p.x, p.y, p.z - 0.004 * q * SuitShapes.smoothstep(-0.4, -0.414, p.z))
        }
        fabric.append(SuitShapes.painted(cover) { _ in SIMD3(repeating: 0.9) }, transform: chest)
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
                r += 0.0034 * crease + 0.0035 * sag
                // Cloth bunched at the wrist.
                r += SuitShapes.bellows(s: sv, a: a, centre: total - 0.035, count: 2, pitch: 0.022, depth: 0.004,
                                        inside: .pi / 2, bendGain: 0.2)
                return r
            }
            let geo = SuitShapes.sweep(rings, sides: 28, radius: armRadius)
            fabric.append(stripe(geo, from: arm.shoulder, along: dir, range: 0.16...0.188, accents: accents))
            // Seam along the back of the arm, and round it above and below the elbow.
            fabric.append(stripe(SuitShapes.seam(rings, angle: 1.5 * .pi, from: 0.07, to: total - 0.05, radius: armRadius),
                                 from: arm.shoulder, along: dir, range: 0.16...0.188, accents: accents))
            for sv in [sElbow - 0.075, sElbow + 0.075] {
                fabric.append(SuitShapes.seamRing(rings, at: sv, radius: armRadius))
            }
            // Shoulder: the bearing is under a padded cap of the outer garment.
            let capCentre = chest.transformPoint(SIMD3(s * 0.2, -0.045, -0.005))
            let capFrame = simd_float4x4(translation: capCentre) * simd_float4x4(simd_quatf(chest.upperLeft3x3))
            let cap = SuitShapes.deformed(MeshBuilder.sphere(radius: 1, segments: 28, rings: 16)) { p in
                SIMD3(p.x * 0.085, p.y * 0.078, p.z * 0.098) * (1 + 0.03 * Noise.perlin(p.x * 3 + 7, p.y * 3 + p.z * 3))
            }
            fabric.append(cap, transform: capFrame)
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
        let glo = SuitShapes.painted(gloves) { p in
            dusty(0.42 + 0.3 * Noise.fbm(p.x * 40, p.y * 40 + p.z * 40, octaves: 2, seed: dustSeed &+ 9))
        }
        out.batch.add(fabricUV(mergeColors(glo, gloves)), m.fabric)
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
        b.batch.add(SuitShapes.painted(mid) { _ in SIMD3(repeating: 0.3) }, m.hard, transform: f)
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
        b.batch.add(SuitShapes.painted(toe) { _ in SIMD3(repeating: 0.12) }, m.hard, transform: f)
        b.batch.add(SuitShapes.painted(Soft.box(SIMD3(-0.06, 0.038, -0.1), SIMD3(0.06, 0.09, -0.04), radius: 0.03, arc: 3)) { _ in
            SIMD3(repeating: 0.12)
        }, m.hard, transform: f)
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
        // Shell: everything but the visor opening, down to the neck.
        let shell = SuitShapes.spherePatch(centre: c, radius: r, azimuthStep: 2.5, elevationStep: 2.5, elevation: -47...90) { az, el in
            !inVisorOpening(az, el, scale: 0.985)
        }
        h.batch.add(shell, m.hard, transform: frame)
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
            h.batch.add(SuitShapes.painted(Soft.box(SIMD3(-0.016, -0.018, -0.045), SIMD3(0.016, 0.018, 0.03), radius: 0.011,
                                                    arc: 3)) { _ in SIMD3(repeating: 0.55) }, m.hard, transform: frame * housing)
            h.batch.add(Shapes.cylinder(from: SIMD3(0, 0, 0.026), to: SIMD3(0, 0, 0.0325), radius: 0.0135, segments: 18), m.lampLens,
                        transform: frame * housing)
            h.batch.add(SuitShapes.ring(centre: SIMD3(0, 0, 0.031), axis: SIMD3(0, 0, 1), radius: 0.0145, tube: 0.0025,
                                        segments: 18, sides: 5), m.metal, transform: frame * housing)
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
