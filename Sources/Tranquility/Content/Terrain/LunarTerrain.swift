import DemoKit
import Foundation
import Nightfall
import simd

/// The shape of the ground: the one source of truth for heights. Every
/// generator that puts something on the surface asks this model, so objects
/// stay on the ground whatever the terrain mesh resolution is.
///
/// Layers, in order (docs/reference/apollo-11-tranquility-base.md, sections 1 and 3):
///   1. the regional surface: undulation at 20-200 m and 0.6-1.4 km, low ridges that
///      break the near horizon at 100-400 m, the local 4.4° rise to the west under the
///      lander levelling out over ~10 m (never a ridge), dm-scale undulation near the cameras;
///   2. the mapped craters at their positions with morphology by freshness (Little West,
///      the overlapping Double Crater, α … ι), West Crater, C5, C7, the northern cluster
///      and Cat's Paw on the western skyline;
///   3. the seeded equilibrium crater population (`CraterPopulation`), kept out of the
///      footpads, the objects and the mapped area;
///   4. what the landing did (`SiteFeatures`): the scoured dish, radial streaks, pad
///      mounds, probe marks, the cable's scratches;
///   5. thousands of bootprints (`PrintField`) and the soil fillets against rocks;
///   6. the Moon's curvature, d² / 2R below the tangent plane at the lander.
///
/// `height(x:z:)` is the full-detail surface (objects stand on it). The mesh asks
/// `height(x:z:footprint:)`, which fades features smaller than the footprint so the
/// geometry does not alias. Deterministic for a fixed seed; safe to call from many
/// threads.
struct LunarTerrain: Sendable {
    /// A mapped crater in the simple form the first version exposed.
    struct Crater: Sendable {
        var centre: SIMD2<Float>
        var diameter: Float
        var depth: Float
        /// Rim height above the surroundings (m).
        var rim: Float
    }

    static let defaultSeed: UInt64 = 19_690_720
    static let shared = LunarTerrain(seed: defaultSeed)

    /// Footpad centres (reference 4.1 / 8).
    static let footpads = SiteFeatures.footpads
    /// The finest footprint the full-detail queries use (m).
    static let finestFootprint: Float = 0.003

    let seed: UInt64
    let mappedCraters: [MappedCrater]
    let population: CraterPopulation
    let features = SiteFeatures()
    let layout: TerrainLayout
    let printField: PrintField
    let fillets: RockFillets
    private let regionalOffset: Float

    /// Mapped craters (reference 3.6) in the simple form.
    var craters: [Crater] {
        mappedCraters.map { Crater(centre: $0.centre, diameter: $0.diameter, depth: $0.depth, rim: $0.shape.rim) }
    }

    init(seed: UInt64) {
        self.seed = seed
        regionalOffset = Self.regional(.zero)
        var mapped = Self.mappedCatalogue()
        // A younger crater cutting an older one replaces its interior: record the surface
        // it was punched into (the large-scale surface + older mapped craters) at its centre.
        for i in mapped.indices where mapped[i].replaces {
            let c = mapped[i].centre
            var h = Self.largeScale(c, d: simd_length(c), regionalOffset: regionalOffset)
            for j in 0..<i {
                let r = mapped[j].normalisedDistance(c)
                h += mapped[j].shape.profile(r)
            }
            mapped[i].reference = h
        }
        mappedCraters = mapped
        let discs = Self.exclusionDiscs()
        population = CraterPopulation(seed: UInt32(truncatingIfNeeded: seed &* 2_654_435_761),
                                      exclusions: CraterExclusions(discs: discs, mapped: mapped))
        layout = TerrainLayout(seed: seed, mapped: mapped, population: population)
        printField = PrintField(prints: layout.prints)
        fillets = RockFillets(rocks: layout.rocks, extent: 400)
    }

    // MARK: Public queries

    /// Height (m) of the surface at world (x, z), including the curvature drop.
    func height(x: Float, z: Float) -> Float {
        sample(SIMD2(x, z), footprint: Self.finestFootprint).height
    }

    /// Height with features smaller than about `footprint` metres faded out (for meshes).
    func height(x: Float, z: Float, footprint: Float) -> Float {
        sample(SIMD2(x, z), footprint: footprint).height
    }

    /// The ground a rock rests on: no prints and no fillets.
    func bedHeight(x: Float, z: Float, footprint: Float = 0.02) -> Float {
        sample(SIMD2(x, z), footprint: footprint, prints: false, fillets: false).height
    }

    /// Unit surface normal at (x, z), averaged over ~5 cm (bootprint ribs do not tip it).
    func normal(x: Float, z: Float) -> SIMD3<Float> {
        normal(x: x, z: z, step: 0.05, footprint: 0.05)
    }

    func normal(x: Float, z: Float, step e: Float, footprint: Float) -> SIMD3<Float> {
        let dx = height(x: x + e, z: z, footprint: footprint) - height(x: x - e, z: z, footprint: footprint)
        let dz = height(x: x, z: z + e, footprint: footprint) - height(x: x, z: z - e, footprint: footprint)
        return simd_normalize(SIMD3(-dx, 2 * e, -dz))
    }

    /// The point on the surface at (x, z).
    func point(x: Float, z: Float) -> SIMD3<Float> { SIMD3(x, height(x: x, z: z), z) }

    /// Linear albedo of the soil at (x, z): the mare colour with macro variation, fresh
    /// crater ejecta, the engine-swept zone, the blast halo and the trampled soil.
    func albedo(x: Float, z: Float) -> SIMD3<Float> {
        let s = sample(SIMD2(x, z), footprint: 0.02)
        return albedo(SIMD2(x, z), fresh: s.fresh, printInside: s.printInside)
    }

    struct Sample {
        var height: Float
        /// Fresh-crater ejecta weight (brighter), 0-1.
        var fresh: Float
        /// Inside a bootprint (darker caked soil), 0-1.
        var printInside: Float
    }

    // MARK: Composition

    func sample(_ p: SIMD2<Float>, footprint fp: Float, prints: Bool = true, fillets useFillets: Bool = true,
                curvature: Bool = true) -> Sample {
        let d2 = simd_length_squared(p)
        let d = sqrt(d2)
        var h = base(p, d: d, footprint: fp)
        var fresh: Float = 0
        for m in mappedCraters {
            let q = (p - m.centre) / m.radii
            let reach = m.shape.reach
            if abs(q.x) > reach || abs(q.y) > reach { continue }
            let angle = atan2(q.y, q.x)
            let phase = m.centre.x * 0.73 + m.centre.y * 0.37
            let irregular = 1 + 0.035 * sin(3 * angle + phase) + 0.02 * sin(7 * angle - phase)
            let r = simd_length(q) / irregular
            if r >= reach { continue }
            let radius = 0.5 * (m.radii.x + m.radii.y)
            var shape = m.shape
            if m.diameter < 20 {
                let wall = TMath.smoothstep(0.1, 0.65, r) * (1 - TMath.smoothstep(1, reach, r))
                shape.depth *= 1 + 0.12 * sin(angle + phase) * wall
                shape.crest *= 1 + 0.3 * sin(2 * angle - phase)
            }
            var delta = shape.profile(r, crestWidening: fp / radius * 0.5)
                + CraterPopulation.ejecta(q, r: r, radius: radius, freshness: m.freshness, footprint: fp)
            // Slumps, gullies and lobes down the walls of the fresher mapped craters of 8-60 m (a
            // smooth bowl wall read as out of focus from orbit).
            if m.diameter >= 8 && m.diameter < 60 && m.freshness > 0.3 && r > 0.2 && r < 1.3 {
                let band = TMath.smoothstep(0.2, 0.55, r) * (1 - TMath.smoothstep(0.95, 1.3, r))
                let fade = 1 - TMath.smoothstep(0.015 * radius, 0.05 * radius, fp)
                if band * fade > 0 {
                    let k = q * 5.5
                    let n = Noise.fbm(k.x + phase, k.y - phase, octaves: 3, seed: 47)
                        + 0.6 * Noise.perlin(q.x / r * 2.5 + phase, q.y / r * 2.5 + r * 3, seed: 48)
                    delta += band * fade * n * shape.depth * 0.07
                }
            }
            if m.replaces && r < 1 {
                let w = 1 - TMath.smoothstep(0.78, 1.0, r)
                h = TMath.lerp(h + delta, m.reference + delta, w)
            } else {
                h += delta
            }
            if m.freshness > 0.4 && r < 1.8 {
                fresh = max(fresh, (m.freshness - 0.4) / 0.6 * (1 - TMath.smoothstep(1.0, 1.8, r)) * TMath.smoothstep(0.5, 0.95, r))
            }
        }
        // The engine swept the ground within a few metres smooth: small craters subdued.
        let smallScale: Float = 0.3 + 0.7 * TMath.smoothstep(3, 9, d)
        let c = population.evaluate(p, footprint: fp, smallScale: smallScale)
        h += c.height
        fresh = max(fresh, c.fresh)
        h += features.height(p, footprint: fp)
        var inside: Float = 0
        if prints {
            // Prints and relief continue under the TV cable: it rests on them (the items lay it
            // on this surface in 3D, bridging small hollows), it did not wipe them out.
            let e = printField.evaluate(p, footprint: fp)
            h += e.height
            inside = e.inside
        }
        if useFillets { h += fillets.height(p, footprint: fp) }
        if curvature { h -= d2 / (2 * Site.moonRadius) }
        return Sample(height: h, fresh: fresh, printInside: inside)
    }

    /// The regional surface: two scales of undulation (km and 20-200 m).
    static func regional(_ p: SIMD2<Float>) -> Float {
        var u = Noise.fbm(p.x / 190, p.y / 190, octaves: 4, seed: 5) * 0.7
        u += Noise.perlin(p.x / 1400 + 0.37, p.y / 1400 + 0.61, seed: 6) * 6
        u += Noise.perlin(p.x / 640 + 0.13, p.y / 640 + 0.29, seed: 7) * 2.5
        return u
    }

    /// Low ridges 3-6 m high that break the near horizon (reference 3.7, "20, 30 feet"), and the
    /// broad rise of Cat's Paw's eastern rim on the western skyline.
    static let ridges: [(centre: SIMD2<Float>, length: Float, width: Float, height: Float, angle: Float)] = [
        (SIMD2(150, -175), 140, 38, 4.0, 0.5),
        (SIMD2(-165, 150), 110, 32, 3.2, -0.35),
        (SIMD2(215, 270), 170, 45, 5.0, 1.2),
        (SIMD2(-430, -250), 190, 55, 6.0, 0.15),
        (SIMD2(60, -330), 120, 35, 3.5, -0.9),
        (SIMD2(-300, 420), 160, 50, 4.5, 0.7),
        // Cat's Paw (reference 3.7): a rounded rise ~2 km long N–S, ~70 m high, ~6.3 km out; from the
        // site about 0.4° high (after the curvature drop) and ~18° wide, partly behind the nearer
        // rises. (Its rim as a ring of equal height stood on the skyline as a flat-topped mesa:
        // the near and far rims merge into one level line seen edge-on.)
        (SIMD2(-6300, 350), 1000, 650, 72, 0.5 * Float.pi),
    ]

    /// Broad, subdued relief beyond the mapped landing area. Unequal azimuths,
    /// ranges and widths avoid a ring-shaped embankment around the observer.
    static let farSwells: [(centre: SIMD2<Float>, width: Float, height: Float)] = {
        var rng = SplitMix(seed: 0xA110_FA4)
        return (0..<21).map { k in
            let angle = (Float(k) + rng.range(-0.3, 0.3)) * 2 * .pi / 21
            let distance = rng.range(240, 780)
            return (SIMD2(cos(angle), sin(angle)) * distance, rng.range(65, 155), rng.range(2.5, 7))
        }
    }()

    static func farRelief(_ p: SIMD2<Float>) -> Float {
        let weight = TMath.smoothstep(120, 190, simd_length(p))
        guard weight > 0 else { return 0 }
        var h: Float = 0
        for swell in farSwells {
            let q = (p - swell.centre) / swell.width
            let r2 = simd_length_squared(q)
            if r2 < 1 { h += swell.height * pow(1 - r2, 2) }
        }
        // Low, eroded distant crater shoulders, broken in height around their rims.
        for (c, radius) in [(SIMD2<Float>(420, -430), Float(130)), (SIMD2(-650, 540), Float(185)),
                            (SIMD2(180, 960), Float(210))] {
            let q = p - c
            let r = simd_length(q) / radius
            if r > 0.65 && r < 1.65 {
                let a = atan2(q.y, q.x)
                let rim = exp(-pow((r - 1.08) / 0.22, 2))
                h += 3.5 * rim * (0.75 + 0.18 * sin(3 * a) + 0.12 * cos(5 * a))
            }
        }
        return h * weight
    }

    /// Distance (m) over which the local slope under the lander levels out. Far out the rise is a
    /// constant ±0.077 L that depends on the direction only, which tilts the ground sideways by
    /// 0.077 L / d: at L = 20 that was 2.8° E–W under the PSEP (28.5 m north), and its levelled
    /// wings stood 6 cm too high on the downhill side. At 10 m it is 1.5° there, and the fitted
    /// slope within 8 m of the lander is still ~4°.
    static let localSlopeReach: Float = 10

    /// The surface without its decimetre detail: the regional undulation, the ridges and the
    /// local rise to the west.
    @inline(__always)
    static func largeScale(_ p: SIMD2<Float>, d: Float, regionalOffset: Float) -> Float {
        var u = regional(p) - regionalOffset + farRelief(p)
        for r in ridges {
            let q = p - r.centre
            if abs(q.x) > r.length + r.width || abs(q.y) > r.length + r.width { continue }
            let c = cos(r.angle), s = sin(r.angle)
            let a = (q.x * c + q.y * s) / r.length, b = (q.y * c - q.x * s) / r.width
            let k = a * a + b * b
            if k < 1 {
                let wobble = 0.75 + 0.25 * Noise.perlin(a * 2.3 + r.centre.x * 0.01, b * 0.7, seed: 17)
                u += r.height * (1 - k) * (1 - k) * wobble
            }
        }
        // The local 4.4° rise to the west under the lander (y = −0.077 x), levelling out with
        // distance: −0.077 · (x / d) · L · tanh(d / L) is the plane near the lander and eases to a
        // constant ±0.8 m far out, without turning back down. (The plane used to be faded out by
        // a weight, which made it rise and fall again: a 1 m ridge 15 m west of the lander whose
        // crest drew a straight line across every westward view, and which cut Double Crater's
        // east wall into a cliff.) The regional surface fades in from 5 m so it does not tip the pads.
        let L = localSlopeReach
        let plane: Float = d > 1e-3 ? -0.077 * p.x / d * L * tanh(d / L) : -0.077 * p.x
        let wRegional = TMath.smoothstep(5, 24, d)
        return plane + u * wRegional
    }

    @inline(__always)
    private func base(_ p: SIMD2<Float>, d: Float, footprint fp: Float) -> Float {
        var h = Self.largeScale(p, d: d, regionalOffset: regionalOffset)
        // Decimetre undulation and lumps, subdued in the engine-swept zone. Each fades only where
        // the mesh can no longer carry its own wavelength (the 2.6 m field used to vanish at 40 cm
        // cells, so the ground 15-60 m out was a flat, uniform expanse).
        let swept: Float = 0.45 + 0.55 * TMath.smoothstep(3, 8, d)
        if fp < 0.9 {
            h += Noise.fbm(p.x / 2.6, p.y / 2.6, octaves: 3, seed: 8) * 0.02 * (1 - TMath.smoothstep(0.3, 0.9, fp)) * swept
            if fp < 0.08 {
                h += Noise.fbm(p.x / 0.4, p.y / 0.4, octaves: 2, seed: 9) * 0.005 * (1 - TMath.smoothstep(0.03, 0.08, fp)) * swept
            }
        }
        // Low swells and shallow, long-degraded hollows of a few metres beyond the trampled site.
        let away = TMath.smoothstep(8, 16, d)
        if away > 0 && fp < 2.5 {
            let n = Noise.fbm(p.x / 6.5 + 3.1, p.y / 6.5 - 7.7, octaves: 2, seed: 81)
            h += 0.045 * n * away * (1 - TMath.smoothstep(1.2, 2.5, fp))
        }
        return h
    }

    /// Albedo from a sample's crater and print state.
    func albedo(_ p: SIMD2<Float>, fresh: Float, printInside: Float) -> SIMD3<Float> {
        let mare = SIMD3<Float>(0.095, 0.085, 0.072)
        var m: Float = 1
        // Macro variation, a few per cent at 3-60 m.
        m += 0.045 * Noise.fbm(p.x / 45, p.y / 45, octaves: 3, seed: 21) + 0.025 * Noise.fbm(p.x / 5, p.y / 5, octaves: 2, seed: 22)
        // Fresh crater ejecta are brighter (less space-weathered).
        m *= 1 + 0.2 * fresh
        // West Crater's blocky ejecta and rays: slightly brighter.
        let dw = simd_distance(p, RockScatter.westCrater)
        m *= 1 + 0.08 * (1 - TMath.smoothstep(90, 380, dw))
        // Broad mare patches and weathered ejecta remain visible between the
        // site and the skyline; their smooth boundaries survive the far mesh.
        let far = TMath.smoothstep(100, 220, simd_length(p))
        let patches = Noise.fbm(p.x / 170, p.y / 170, octaves: 3, seed: 230)
        var rays: Float = 0
        for target in RockScatter.rayTargets {
            let (distance, along) = TMath.segmentDistance(p, RockScatter.westCrater, target)
            rays += exp(-pow(distance / (12 + 30 * along), 2))
                * TMath.smoothstep(0, 0.1, along) * (1 - TMath.smoothstep(0.8, 1, along))
        }
        m *= 1 + far * (0.2 * patches + 0.055 * min(1, rays))
        m *= layout.siteMap(p)
        // Inside a fresh print: the dark-grey caked layer under the top dust.
        m *= 1 - 0.1 * printInside
        // Never saturated: the hue of mare soil, scaled.
        return mare * m
    }

    // MARK: Catalogue

    /// Mapped craters and large features, oldest first (reference 3.6, 3.7).
    static func mappedCatalogue() -> [MappedCrater] {
        func crater(_ name: String, _ x: Float, _ z: Float, _ d: Float, depth: Float, rim: Float, crest: Float, reach: Float,
                    fresh: Float, floor: Float = 0, wall: Float = 2, rx: Float? = nil, rz: Float? = nil, replaces: Bool = false) -> MappedCrater {
            var shape = CraterShape(depth: depth, rim: rim, floor: floor, wallPower: wall, crest: crest, reach: reach)
            if d < 20 {
                // Stable local morphology, independent of catalogue order and positions.
                let v = 0.5 + 0.5 * sin(x * 1.71 + z * 2.39)
                let u = 0.5 + 0.5 * sin(x * 2.13 - z * 0.91)
                shape.depth *= 0.9 + 0.2 * u
                shape.wallPower = max(1.3, wall - 0.35 + 0.9 * v)
                shape.crest *= 0.65 + 0.7 * u
                shape.floor = max(floor, (1 - fresh) * 0.16 * v)
            }
            return MappedCrater(name: name, centre: SIMD2(x, z), radii: SIMD2(rx ?? d / 2, rz ?? d / 2),
                                shape: shape, freshness: fresh, replaces: replaces)
        }
        return [
            // Far: Cat's Paw (~6 km, ~2 km across). The low hills it makes on the western skyline are
            // the rounded rise in `ridges`; the crater itself keeps only a low, broad rim, so its
            // rim does not stand on the skyline as a level-topped plateau.
            crater("Cat's Paw", -7000, 350, 2000, depth: 120, rim: 4, crest: 1.5, reach: 2.2, fresh: 0.1, floor: 0.35, wall: 1.7),
            // The northern cluster: rims that show as flat domes to the north.
            crater("north cluster 1", -320, -1520, 420, depth: 32, rim: 11, crest: 0.45, reach: 2.0, fresh: 0.15, floor: 0.3, wall: 1.8),
            crater("north cluster 2", 260, -1820, 360, depth: 26, rim: 9, crest: 0.45, reach: 2.0, fresh: 0.15, floor: 0.3, wall: 1.8),
            crater("north cluster 3", -880, -1300, 300, depth: 22, rim: 7, crest: 0.5, reach: 1.9, fresh: 0.1, floor: 0.3, wall: 1.8),
            crater("far east", 2100, 950, 600, depth: 40, rim: 12, crest: 0.5, reach: 2.0, fresh: 0.1, floor: 0.35, wall: 1.8),
            crater("far south-west", -1550, 1900, 520, depth: 35, rim: 10, crest: 0.5, reach: 2.0, fresh: 0.1, floor: 0.35, wall: 1.8),
            crater("far south-east", 1250, -2650, 800, depth: 55, rim: 15, crest: 0.5, reach: 2.0, fresh: 0.1, floor: 0.35, wall: 1.8),
            crater("far north-west", -2600, -900, 650, depth: 45, rim: 12, crest: 0.5, reach: 2.0, fresh: 0.1, floor: 0.35, wall: 1.8),
            // C5 and C7: the eroded rims Armstrong saw as hills ~200 m west.
            crater("C5", -300, -20, 200, depth: 16, rim: 3.5, crest: 0.5, reach: 1.9, fresh: 0.25, floor: 0.3, wall: 1.8),
            crater("C7", -270, 270, 140, depth: 11, rim: 2.5, crest: 0.6, reach: 1.8, fresh: 0.2, floor: 0.3, wall: 1.8),
            // West Crater: sharp-rimmed, blocky, 30 m deep, ejecta 250 m beyond the crest.
            crater("West Crater", 527, 126, 175, depth: 30, rim: 6, crest: 0.05, reach: 3.6, fresh: 1.0, floor: 0.28, wall: 1.7),
            // The shallow depression south of the PSEP.
            // (Its gentle north slope begins beyond the PSEP, which stands on level ground.)
            crater("south depression", 0, 98, 100, depth: 1.5, rim: 0, crest: 1.5, reach: 1.25, fresh: 0),
            // The large, very subdued crater NW of the LM (the TV stands off its north rim).
            crater("subdued NW", -20, -10, 15, depth: 0.4, rim: 0.05, crest: 1.2, reach: 1.5, fresh: 0.05),
            // Little West: steep-walled but shallow, raised rim, flat floor at the base of the regolith.
            // 33 m E–W × 38 m N–S, 4 m deep; Pan 5 at (56.1, 8.6) stands on its WSW rim crest.
            crater("Little West", 69.5, -3, 33, depth: 4, rim: 1.0, crest: 0.04, reach: 2.1, fresh: 0.8, floor: 0.45, wall: 1.5,
                   rx: 16.5, rz: 19),
            crater("C62", 48, -15, 13, depth: 1.3, rim: 0.25, crest: 0.25, reach: 1.9, fresh: 0.4),
            // Double Crater: the older eastern component (subdued, 10–15° inner eastern wall, a lobe to the south)…
            crater("Double Crater east", -7.4, 12.9, 13, depth: 0.9, rim: 0.12, crest: 0.5, reach: 1.6, fresh: 0.2, wall: 1.6),
            crater("Double Crater lobe", -6.8, 18.2, 7, depth: 0.3, rim: 0.03, crest: 1.0, reach: 1.4, fresh: 0.1, rx: 3.2, rz: 4.4),
            // … overlapped on its west by the younger, sharper western one. Still a bowl: inner walls
            // ≤ ~13°, so at the 14° Sun its east wall is dim rather than a pit of black shadow.
            crater("Double Crater west", -19.3, 9.6, 14, depth: 0.9, rim: 0.18, crest: 0.3, reach: 2.0, fresh: 0.55, wall: 1.5, replaces: true),
            crater("α", -2.6, -16.8, 8, depth: 0.55, rim: 0.22, crest: 0.18, reach: 2.0, fresh: 0.6),
            crater("β", 22.2, 0.7, 6.5, depth: 0.8, rim: 0.2, crest: 0.16, reach: 2.0, fresh: 0.7),
            crater("γ", 7.2, 10.3, 3, depth: 0.42, rim: 0.1, crest: 0.16, reach: 2.0, fresh: 0.8),
            crater("ζ", 3.6, -5.5, 4.4, depth: 0.25, rim: 0.04, crest: 0.6, reach: 1.6, fresh: 0.2),
            crater("θ", -14.5, -24.5, 5.3, depth: 0.72, rim: 0.18, crest: 0.16, reach: 2.0, fresh: 0.7),
            crater("η", -21.2, -21.5, 3.5, depth: 0.5, rim: 0.12, crest: 0.16, reach: 2.0, fresh: 0.7),
            crater("δ", -1.5, 19.5, 2.3, depth: 0.34, rim: 0.08, crest: 0.16, reach: 2.0, fresh: 0.7),
            crater("ε", -1.3, 22.9, 1.7, depth: 0.27, rim: 0.06, crest: 0.16, reach: 2.0, fresh: 0.7),
            crater("ι", 12.5, 31.9, 6.4, depth: 0.85, rim: 0.2, crest: 0.16, reach: 2.0, fresh: 0.7),
            crater("NW horizon (fresh)", -40, -57, 5, depth: 0.9, rim: 0.18, crest: 0.06, reach: 2.2, fresh: 0.9),
        ]
    }

    /// Discs round the footpads and the objects (reference 8) where random craters wider than
    /// `minDiameter` may not reach.
    static func exclusionDiscs() -> [CraterExclusions.Disc] {
        var d: [CraterExclusions.Disc] = footpads.map { CraterExclusions.Disc(centre: $0, radius: 0.6, minDiameter: 0.6) }
        // The soil-mechanics photograph isolates the boot on undisturbed fines.
        d.append(.init(centre: Traverses.famousPrint, radius: 0.55, minDiameter: 0.075))
        d.append(.init(centre: .zero, radius: 3.0, minDiameter: 0.6))       // under the stage
        let objects: [(SIMD2<Float>, Float)] = [
            (SIMD2(-8.3, -6.8), 0.6), (SIMD2(-9.6, -8.4), 1.4),               // flag and where it fell
            (SIMD2(-3.9, -7.1), 0.5), (SIMD2(-15.6, -19.0), 1.0),             // SWC, TV
            (SIMD2(-0.2, 28.5), 1.3), (SIMD2(-1.8, 21.5), 0.8),               // PSEP, LRRR
            (SIMD2(1.15, 23.05), 0.4), (SIMD2(-1.15, 21.8), 0.4),             // LRRR cover and fitting
            (SIMD2(-5.8, 1.2), 1.4), (SIMD2(-2.1, -1.3), 0.8), (SIMD2(-1.0, 2.1), 0.5),  // jettison area, MESA, bag
            (SIMD2(-3.5, -0.8), 1.0), (SIMD2(4.0, -0.6), 0.4),
        ]
        for (c, r) in objects { d.append(.init(centre: c, radius: r, minDiameter: 0.6)) }
        // Under the items' own footprints not even a small crater: they stand level.
        for f in ItemLayout.footprints { d.append(.init(centre: f.centre, radius: f.radius + 0.25, minDiameter: 0.15)) }
        return d
    }
}

/// Where things are on the ground, for tests and for the other generators:
/// the walked paths and their prints, the trampled-soil mask, the rocks.
struct TerrainLayout: Sendable {
    let prints: [Bootprint]
    let paths: [WalkPath]
    let treadFoci: [TerrainDetail.Focus]
    let rocks: [RockPlacement]
    let disturbanceMap: DisturbanceMap
    let features = SiteFeatures()

    static var shared: TerrainLayout { LunarTerrain.shared.layout }

    /// Today's visitor's path from the east-south-east to the hero camera (x, z).
    var modernPath: [SIMD2<Float>] { Traverses.modernPath }
    var workSpots: [WorkSpot] { Traverses.workSpots }

    init(seed: UInt64, mapped: [MappedCrater], population: CraterPopulation) {
        // Prints are deeper on the soft rims of small craters (reference 3.3).
        let softRim: (SIMD2<Float>) -> Float = { p in
            var k: Float = 1
            for m in mapped where m.diameter < 20 {
                let r = m.normalisedDistance(p)
                k += 0.9 * max(0, 1 - abs(r - 1) / 0.35) * min(1, m.freshness + 0.3)
            }
            return k
        }
        let walks = Traverses.generate(seed: seed, softRim: softRim)
        prints = walks.prints
        paths = walks.paths
        treadFoci = TerrainDetail.treadFoci(prints: walks.prints)
        disturbanceMap = DisturbanceMap(prints: walks.prints)
        var keepOut: [(SIMD2<Float>, Float)] = LunarTerrain.exclusionDiscs().map { ($0.centre, $0.radius) }
        keepOut.append((Traverses.famousPrint, 0.3))
        let mappedRocks = RockScatter.mapped()
        for r in mappedRocks { keepOut.append((r.position, r.radius + 0.1)) }
        let dm = disturbanceMap
        let population = RockScatter.population(seed: seed ^ 0x0C0B_B1E5, extent: 2400, dmin: { p in
            // Fewer loose pebbles where the soil was trampled (they were pressed in).
            let base = TerrainDetail.rockMinimum(p)
            return base * (1 + 1.5 * dm.sample(p))
        }, keepOut: keepOut, craters: population, mappedCraters: mapped)
        rocks = mappedRocks + population + RockScatter.skylineBlocks()
    }

    /// The trampled-soil mask at (x, z): 0 untouched … 1 printed all over.
    func disturbance(x: Float, z: Float) -> Float { disturbanceMap.sample(SIMD2(x, z)) }

    /// The site map: albedo multiplier from the engine-swept zone (brighter, streaked),
    /// the blast halo, the cable's scratch band and the trampled soil (15-30 % darker).
    func siteMap(_ p: SIMD2<Float>) -> Float {
        features.albedo(p) * (1 - 0.24 * disturbanceMap.sample(p))
    }

    func siteMap(x: Float, z: Float) -> Float { siteMap(SIMD2(x, z)) }

    func path(named name: String) -> WalkPath? { paths.first { $0.name == name } }

    func prints(of path: WalkPath) -> ArraySlice<Bootprint> { prints[path.printRange] }

    var mappedRocks: [RockPlacement] { rocks.filter { $0.name != nil } }
}
