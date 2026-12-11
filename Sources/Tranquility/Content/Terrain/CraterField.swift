import DemoKit
import Foundation
import simd

/// The shape of one crater, in units of its radius. `profile(r)` is the height
/// change relative to the surroundings at normalised distance r = d / R.
///
/// Interior: a bowl `-depth + (depth + rim) t^n` with `t` measured from the edge
/// of an optional flat floor (fraction `floor` of the radius). Exterior: the
/// rim falls off as an ejecta blanket to zero at `reach` radii. The two meet at
/// the rim crest through a smooth minimum whose width (`crest`, in radii) is
/// what separates a sharp fresh rim from a soft, degraded one.
struct CraterShape: Sendable {
    var depth: Float
    var rim: Float
    var floor: Float = 0
    var wallPower: Float = 2
    var crest: Float = 0.08
    var reach: Float = 2.2

    @inline(__always)
    func profile(_ r: Float, crestWidening: Float = 0) -> Float {
        if r >= reach { return 0 }
        let t = max(0, (r - floor) / (1 - floor))
        let tn: Float = wallPower == 2 ? t * t : pow(t, wallPower)
        let inner = -depth + (depth + rim) * tn
        // Ejecta: a cubic falloff from the crest to `reach`; inside the crest it
        // keeps rising so the smooth minimum has something to meet.
        // (The inner branch meets the ejecta's slope at the crest: no crease there.)
        let outer: Float
        if r >= 1 {
            let s = 1 - (r - 1) / (reach - 1)
            outer = rim * s * s * s
        } else {
            let u = 1 - r
            outer = rim + 3 * rim / (reach - 1) * u + (depth + rim) * 2.5 * u * u
        }
        // The crest rounding fades out before `reach`, so the profile reaches 0 there
        // continuously (a rounded crest must not leave a step at the ejecta's edge).
        let fadeOut = 1 - TMath.smoothstep(1, reach, r)
        let k = (crest + crestWidening) * (depth + rim) * fadeOut
        return TMath.smin3(inner, outer, 1.5 * k)
    }
}

/// A crater at a fixed position: the mapped ones round the lander (reference 3.6)
/// and the large features out to the horizon.
struct MappedCrater: Sendable {
    var name: String
    var centre: SIMD2<Float>
    /// Radii along x (east) and z (south).
    var radii: SIMD2<Float>
    var shape: CraterShape
    /// 0 = old and subdued, 1 = fresh (rim albedo, rocks, solder blebs).
    var freshness: Float
    /// When true the interior replaces what was there before (a younger crater
    /// cutting an older one) instead of adding to it.
    var replaces: Bool = false
    /// Height of the pre-impact surface at the centre (filled in at init for `replaces`).
    var reference: Float = 0

    var diameter: Float { radii.x + radii.y }
    var depth: Float { shape.depth }

    @inline(__always)
    func normalisedDistance(_ p: SIMD2<Float>) -> Float {
        let d = (p - centre) / radii
        return simd_length(d)
    }
}

/// One crater of the statistical population.
struct PopulationCrater: Sendable {
    var centre: SIMD2<Float>
    var radius: Float
    var shape: CraterShape
    var freshness: Float
    /// Elongation and azimuthal rim variation.
    var stretch: SIMD2<Float>
    /// Unit vector of the long axis.
    var axis: SIMD2<Float>
    var harmonic: SIMD4<Float>
}

/// The crater population: an equilibrium size-frequency distribution
/// N(>D) = 0.034 D^-2 per m² (reference 3.4, Minton et al. 2019, applied to
/// Apollo 11), generated on the fly from hashed cells so heights stay
/// deterministic, need no storage and parallelise freely.
///
/// Diameters are split in octaves [D_k, 2 D_k) with D_k = 0.075 m · 2^k. Each
/// octave lives on a grid of cells 8 D_k wide holding a Poisson number of
/// craters (mean 0.034 · 0.75 · 64 = 1.63). A query visits only the cells
/// whose craters can reach it.
///
/// Below ~10 m the octaves are thinned (`keep`): the equilibrium law counts every
/// crater, but most small ones are degraded past seeing, and at full density the
/// soil reads as a sponge. In AS11-40-5878, 5903 and 5961 the soil between the prints
/// is powder with only an occasional small pit.
struct CraterPopulation: Sendable {
    static let coefficient: Float = 0.034
    static let smallestOctave: Float = 0.075
    static let octaves = 11                     // 0.075 m … 153.6 m
    static let cellFactor: Float = 8
    /// Mean craters per cell (before thinning).
    static let lambda: Float = coefficient * 0.75 * cellFactor * cellFactor
    /// Fraction of each octave's craters kept: 7.5-15 cm … 4.8-9.6 m, then all.
    static let keep: [Float] = [0.04, 0.07, 0.16, 0.35, 0.6, 0.7, 0.85, 1, 1, 1, 1]
    /// Ejecta reach of the freshest crater, in radii (bounds the query).
    static let maxReach: Float = 2.6

    let seed: UInt32
    let exclusions: CraterExclusions
    private let poissonCDF: [Float]

    init(seed: UInt32, exclusions: CraterExclusions) {
        self.seed = seed
        self.exclusions = exclusions
        var cdf: [Float] = []
        var p = exp(-Self.lambda), acc: Float = 0
        for k in 0..<12 {
            acc += p
            cdf.append(acc)
            p *= Self.lambda / Float(k + 1)
        }
        poissonCDF = cdf
    }

    static func octaveDiameter(_ k: Int) -> Float { smallestOctave * Float(1 << k) }
    static func cellSize(_ k: Int) -> Float { octaveDiameter(k) * cellFactor }

    /// The craters generated in cell (i, j) of octave k (before exclusions are applied
    /// they are all there; excluded ones come back nil).
    @inline(__always)
    func forEachCrater(octave k: Int, cell i: Int32, _ j: Int32, _ body: (PopulationCrater) -> Void) {
        var state = TMath.hash(i, j, seed ^ UInt32(k) &* 0x632B_E5AB)
        let u0 = TMath.next(&state)
        var n = 0
        while n < poissonCDF.count - 1 && u0 > poissonCDF[n] { n += 1 }
        guard n > 0 else { return }
        let s = Self.cellSize(k)
        let d0 = Self.octaveDiameter(k)
        for _ in 0..<n {
            let cx = (Float(i) + TMath.next(&state)) * s
            let cz = (Float(j) + TMath.next(&state)) * s
            // Power law within the octave: P(>D) ∝ D^-2 between D0 and 2 D0.
            let diameter = d0 / sqrt(1 - 0.75 * TMath.next(&state))
            let kind = TMath.next(&state)
            let a = TMath.next(&state), b = TMath.next(&state)
            let c = TMath.next(&state), e = TMath.next(&state)
            if TMath.next(&state) >= Self.keep[k] { continue }
            let crater = Self.makeCrater(centre: SIMD2(cx, cz), diameter: diameter, kind: kind, a: a, b: b, c: c, e: e)
            if exclusions.allows(crater) { body(crater) }
        }
    }

    /// Morphology by freshness (reference 3.4, "most subdued, some sharp"): ~10 % fresh
    /// (d/D 0.14-0.19, sharp rims), ~30 % moderately degraded (0.07-0.11, soft rims),
    /// ~60 % subdued (0.035-0.06, barely rimmed shallow bowls). (The reference's 10/40/50
    /// recipe is an estimate; at that mix the 1-10 m craters read as stamped dishes from
    /// the overview, which the photographs do not show.) Craters wider than ~20 m reach
    /// the base of the regolith (3-6 m) and get flat floors.
    static func makeCrater(centre: SIMD2<Float>, diameter: Float, kind: Float, a: Float, b: Float, c: Float, e: Float) -> PopulationCrater {
        // Local craters also vary within each age class; retain the broad profiles
        // above 40 m and beyond the site so regional relief and mapped blocks stay put.
        let local = diameter < 40 && simd_length_squared(centre) < 150 * 150
        var shape = CraterShape(depth: 0, rim: 0)
        var fresh: Float
        if kind < 0.10 {
            fresh = 0.75 + 0.25 * a
            shape.depth = diameter * (0.14 + 0.05 * a)
            shape.rim = diameter * (0.022 + 0.01 * b)
            shape.crest = local ? 0.025 + 0.065 * c : 0.055
            shape.wallPower = local ? 1.65 + 1.15 * e : 2
            shape.floor = local ? 0.12 * b * b : 0
            shape.reach = 2.0 + 0.3 * b
        } else if kind < 0.40 {
            fresh = 0.25 + 0.25 * a
            shape.depth = diameter * (0.07 + 0.04 * a)
            shape.rim = diameter * (0.008 + 0.009 * a * b)
            shape.crest = 0.35 + 0.3 * b
            shape.reach = 1.6 + 0.3 * b
            shape.wallPower = local ? 1.35 + 1.25 * e : 1.8
            shape.floor = local ? 0.18 * c * c : 0
        } else {
            fresh = 0.12 * a
            shape.depth = diameter * (0.035 + 0.025 * a)
            shape.rim = diameter * 0.002 * b
            shape.crest = 1.3 + 0.6 * b
            shape.reach = 1.45 + 0.2 * b
            shape.wallPower = local ? 1.3 + 0.85 * e : 1.7
            shape.floor = local ? 0.2 * c : 0
        }
        // Regolith 3-6 m thick: bigger craters get a flat floor and steeper walls.
        let regolith: Float = 4.5
        if shape.depth > regolith * 0.8 && diameter < 400 {
            shape.floor = min(0.55, 0.25 + 0.3 * (shape.depth / regolith - 0.8))
            shape.depth = min(shape.depth, regolith + 0.06 * diameter)
            shape.wallPower = 1.6
        }
        // Slight elongation and an uneven rim, so no two look stamped from one die.
        // Subdued ones merge into irregular shallow depressions: more elongated.
        let elong: Float = kind < 0.4 ? 0.12 : 0.35
        let stretch = SIMD2<Float>(1 + elong * (c - 0.5), 1 - elong * (c - 0.5))
        let harmonic = SIMD4<Float>(0.25 * (e - 0.5) * 2, 0.25 * (a - 0.5) * 2, 0.18 * (b - 0.5) * 2, 0.18 * (c - 0.5) * 2)
        let angle = e * 6.2832 + a * 3.1
        return PopulationCrater(centre: centre, radius: diameter * 0.5, shape: shape, freshness: fresh,
                                stretch: stretch, axis: SIMD2(cos(angle), sin(angle)), harmonic: harmonic)
    }

    /// Height change and fresh-ejecta albedo weight at p from all craters wider
    /// than about `footprint` (smaller ones fade out so the mesh does not alias).
    @inline(__always)
    func evaluate(_ p: SIMD2<Float>, footprint: Float, smallScale: Float) -> (height: Float, fresh: Float) {
        var h: Float = 0
        var bright: Float = 0
        for k in 0..<Self.octaves {
            let dmax = Self.octaveDiameter(k) * 2
            // Fade in from D = fp to D = 2.5 fp.
            if dmax < footprint { continue }
            let s = Self.cellSize(k)
            let reach = Self.maxReach * dmax * 0.5
            let fx = p.x / s, fz = p.y / s
            let ix = Int32(floor(fx)), iz = Int32(floor(fz))
            let rx = fx - Float(ix), rz = fz - Float(iz)
            let m = reach / s
            let x0: Int32 = rx < m ? ix - 1 : ix, x1: Int32 = rx > 1 - m ? ix + 1 : ix
            let z0: Int32 = rz < m ? iz - 1 : iz, z1: Int32 = rz > 1 - m ? iz + 1 : iz
            let octaveScale: Float = dmax < 4 ? smallScale : 1
            var cz = z0
            while cz <= z1 {
                var cx = x0
                while cx <= x1 {
                    forEachCrater(octave: k, cell: cx, cz) { c in
                        let rel = p - c.centre
                        let rot = SIMD2<Float>(rel.x * c.axis.x + rel.y * c.axis.y, rel.y * c.axis.x - rel.x * c.axis.y)
                        let d = rot / (c.stretch * c.radius)
                        let r2 = simd_length_squared(d)
                        let reachR = c.shape.reach
                        guard r2 < reachR * reachR * 1.2 else { return }
                        let radial = sqrt(r2)
                        let angle = atan2(d.y, d.x)
                        let irregular = 1 + 0.055 * sin(3 * angle + c.harmonic.x * 17) + 0.035 * sin(5 * angle + c.harmonic.y * 23)
                        let r = radial / irregular
                        let diameter = 2 * c.radius
                        let fade = TMath.smoothstep(footprint, 2.5 * footprint, diameter) * octaveScale
                        guard fade > 0 else { return }
                        // Uneven rim: second and third azimuthal harmonics.
                        // (Faded in from 0.3 to 0.7 of the radius: no step inside the bowl.)
                        let local = c.radius < 20 && simd_length_squared(c.centre) < 150 * 150
                        var rimScale: Float = 1
                        if r > 0.3 {
                            let inv = 1 / max(local ? radial : r, 1e-4)
                            let cs = d.x * inv, sn = d.y * inv
                            let c2 = cs * cs - sn * sn, s2 = 2 * cs * sn
                            let c3 = cs * (4 * cs * cs - 3), s3 = sn * (3 - 4 * sn * sn)
                            let wobble = c.harmonic.x * c2 + c.harmonic.y * s2 + c.harmonic.z * c3 + c.harmonic.w * s3
                            rimScale = 1 + wobble * TMath.smoothstep(0.3, 0.7, r)
                        }
                        var shape = c.shape
                        shape.rim *= rimScale
                        // Off-centre settling and slumped walls: preserve the centre and
                        // outer reach while breaking the rotationally uniform bowl.
                        if local {
                            let slope = sin(angle + c.harmonic.z * 29)
                            let wall = TMath.smoothstep(0.1, 0.65, r) * (1 - TMath.smoothstep(1, shape.reach, r))
                            shape.depth *= 1 + (0.08 + 0.1 * (1 - c.freshness)) * slope * wall
                            shape.crest *= 1 + 0.35 * sin(angle * 2 + c.harmonic.w * 31)
                        }
                        let widen = footprint / max(c.radius, 1e-4) * 0.5
                        h += (shape.profile(r, crestWidening: widen)
                              + Self.ejecta(d, r: r, radius: c.radius, freshness: c.freshness, footprint: footprint)) * fade
                        if c.freshness > 0.5 && r < 1.8 {
                            bright += (c.freshness - 0.5) * 2 * (1 - TMath.smoothstep(1.05, 1.8, r)) * TMath.smoothstep(0.6, 0.95, r) * fade
                        }
                    }
                    cx += 1
                }
                cz += 1
            }
        }
        return (h, min(bright, 1))
    }

    /// Discontinuous-looking clumps in a continuous height field: resolved ejecta
    /// sits outside the rim, leaving the inward wall's lighting cue unambiguous.
    static func ejecta(_ q: SIMD2<Float>, r: Float, radius: Float, freshness: Float, footprint: Float) -> Float {
        guard freshness > 0.5, r > 0.85, r < 1.9 else { return 0 }
        let resolved = 1 - TMath.smoothstep(0.06, 0.16, footprint / radius)
        let envelope = TMath.smoothstep(0.85, 1.03, r) * (1 - TMath.smoothstep(1.15, 1.9, r))
        let noise = max(0, Noise.perlin(q.x * 17, q.y * 17, seed: 891) - 0.05)
        return min(radius, 3) * 0.035 * freshness * envelope * noise * noise * resolved
    }

    /// Every crater of octave ≥ `minOctave` whose centre lies in the rectangle (for tests,
    /// rocks and blebs). Exclusions applied.
    func craters(in lo: SIMD2<Float>, _ hi: SIMD2<Float>, minOctave: Int = 0) -> [PopulationCrater] {
        var out: [PopulationCrater] = []
        for k in minOctave..<Self.octaves {
            let s = Self.cellSize(k)
            let i0 = Int32(floor(lo.x / s)), i1 = Int32(floor(hi.x / s))
            let j0 = Int32(floor(lo.y / s)), j1 = Int32(floor(hi.y / s))
            for j in j0...j1 {
                for i in i0...i1 {
                    forEachCrater(octave: k, cell: i, j) { c in
                        if c.centre.x >= lo.x && c.centre.x < hi.x && c.centre.y >= lo.y && c.centre.y < hi.y { out.append(c) }
                    }
                }
            }
        }
        return out
    }
}

/// Where random craters may not go: the footpads and the objects the crew left
/// (no crater lip through a footpad), the mapped area (the map already holds
/// the larger craters there), inside mapped craters, and big craters near the site.
struct CraterExclusions: Sendable {
    struct Disc: Sendable { var centre: SIMD2<Float>; var radius: Float; var minDiameter: Float }
    var discs: [Disc]
    var mapped: [MappedCrater]

    @inline(__always)
    func allows(_ c: PopulationCrater) -> Bool {
        let diameter = 2 * c.radius
        let dist2 = simd_length_squared(c.centre)
        // Large craters (> 150 m) stay clear of the site; the listed ones are mapped.
        if diameter > 150 && dist2 < 1200 * 1200 { return false }
        if dist2 > 90 * 90 {
            if diameter < 20 { return true }
            for m in mapped where m.diameter > 60 {
                let r = simd_distance(c.centre, m.centre) / (m.diameter * 0.5)
                if r < 1.25 && diameter > 0.15 * m.diameter { return false }
            }
            return true
        }
        let dist = sqrt(dist2)
        // The map holds the craters wider than ~3 m within 45 m of the lander.
        if diameter > 3 && dist < 45 + 15 * TMath.smoothstep(3, 8, diameter) { return false }
        if diameter > 8 && dist < 80 { return false }
        let reach = c.radius * 1.3
        // The TV cable lies in trampled, scuffed soil: no small crater under it.
        if diameter >= 0.15 && diameter < 1.5 {
            let b = SiteFeatures.cableBounds
            let p = c.centre
            if p.x > b.0.x, p.y > b.0.y, p.x < b.1.x, p.y < b.1.y,
               abs(SiteFeatures().cableDistance(p).across) < 0.45 + reach { return false }
        }
        for d in discs where diameter >= d.minDiameter {
            if simd_distance(c.centre, d.centre) < d.radius + reach { return false }
        }
        for m in mapped {
            let r = simd_distance(c.centre, m.centre) / (m.diameter * 0.5)
            if r < 1.3 && diameter > 0.3 * m.diameter { return false }
        }
        return true
    }
}
