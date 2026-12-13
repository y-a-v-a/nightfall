import DemoKit
import Foundation
import simd

/// What a rock is made of (reference 3.5): even-grained and vesicular basalt,
/// basalt speckled with white minerals, breccia; plus the glassy "solder" blebs.
enum RockKind: UInt8, Sendable { case basalt, vesicular, speckled, breccia, glass }

/// A rock on the ground (2D layout; heights come from the terrain at build time).
struct RockPlacement: Sendable {
    var position: SIMD2<Float>
    /// Full extents: length (along yaw), height, width (m).
    var size: SIMD3<Float>
    var yaw: Float
    /// Which of the unique rock shapes.
    var shape: Int
    /// Fraction of the height below the surface (0.12-0.6).
    var burial: Float
    var kind: RockKind
    /// Name of a mapped rock (reference 3.5), nil for the population.
    var name: String?
    /// A weathered, half-buried boulder (`RockMeshes.boulder`): worn fracture edges, its top
    /// under settled dust, instead of a fresh-looking block.
    var boulder: Bool = false

    var radius: Float { 0.5 * max(size.x, size.z) }
    var diameter: Float { max(size.x, size.z) }
    /// Height of the soil fillet banked against it.
    var filletHeight: Float { kind == .glass ? 0 : size.y * (0.12 + 0.1 * burial) }
    var filletWidth: Float { 0.25 * radius + 0.02 }
    var filletReach: Float { radius * 1.05 + 3 * filletWidth }
}

/// Rock size law (reference 3.5): cumulative N(>D) = 0.13 (D / 0.1 m)^-2.52 per m²
/// near the lander: a few per m² of 2-5 cm, 0.13 per m² over 10 cm, 4e-4 per m²
/// over 1 m (the mapped ≥ 1 m rocks are a lower bound of this). More in West
/// Crater's blocky rays and on its apron.
enum RockLaw {
    static let reference: Float = 0.13
    static let exponent: Float = 2.52

    static func cumulative(_ d: Float) -> Float { reference * pow(d / 0.1, -exponent) }

    /// Inverse of the truncated law: a diameter in [dmin, dmax) from u ∈ [0, 1).
    static func diameter(u: Float, dmin: Float, dmax: Float) -> Float {
        let a = pow(dmin, -exponent), b = pow(dmax, -exponent)
        return pow(a - u * (a - b), -1 / exponent)
    }
}

enum RockScatter {
    static let westCrater = SIMD2<Float>(527, 126)
    static let shapeCount = 40

    /// The rays of coarse blocks from West Crater: lines from its centre, one passing
    /// north of the lander (AS11-37-5468), one south of it; the LM landed between them.
    static let rayTargets: [SIMD2<Float>] = [SIMD2(-200, -150), SIMD2(-220, 140), SIMD2(-150, 360), SIMD2(-100, -360)]

    /// Rocks lie in clusters with bare stretches between (fragments of buried blocks broken up
    /// together, ejecta of the small craters), not evenly sown: a log-normal field at 3-20 m,
    /// scaled to a mean of 1 over the site and capped at `clumpingMax`.
    static let clumpingMax: Float = 9

    /// Clusters at three scales: fields of 10-20 m, patches of a few metres and knots of a metre
    /// (a broken block's fragments), so one view holds crowded knots and bare stretches.
    private static func clumpingRaw(_ p: SIMD2<Float>) -> Float {
        let n = Noise.fbm(p.x / 11 + 17.3, p.y / 11 - 5.1, octaves: 3, seed: 61)
            + 0.7 * Noise.perlin(p.x / 2.7 + 3.3, p.y / 2.7 - 1.1, seed: 62)
            + 0.55 * Noise.perlin(p.x / 0.9 - 1.7, p.y / 0.9 + 4.9, seed: 63)
        return exp(4.2 * n)
    }

    /// The scale that gives the capped field a mean of 1 (over a 340 m square round the site).
    static let clumpingNorm: Float = {
        var samples: [Float] = []
        samples.reserveCapacity(10_000)
        for j in 0..<100 { for i in 0..<100 { samples.append(clumpingRaw(SIMD2(Float(i) * 3.41 - 170, Float(j) * 3.37 - 170))) } }
        var k: Float = 1 / (samples.reduce(0, +) / Float(samples.count))
        for _ in 0..<6 {
            let mean = samples.reduce(0) { $0 + min(clumpingMax, $1 * k) } / Float(samples.count)
            k /= mean
        }
        return k
    }()

    static func clumping(_ p: SIMD2<Float>) -> Float {
        min(clumpingMax, clumpingRaw(p) * clumpingNorm)
    }

    /// Density multiplier for blocks ≥ ~0.3 m.
    static func blockDensity(_ p: SIMD2<Float>) -> Float {
        var m: Float = 1
        let dw = simd_distance(p, westCrater)
        // West Crater's blocky apron, ~250 m beyond the rim crest (rim at ~88 m).
        m += 40 * (1 - TMath.smoothstep(80, 340, dw)) * TMath.smoothstep(40, 90, dw) + 6 * (1 - TMath.smoothstep(0, 90, dw))
        for t in rayTargets {
            let (d, s) = TMath.segmentDistance(p, westCrater, t)
            let along = s * simd_distance(westCrater, t)
            let width = 6 + 0.025 * along
            m += 5 * exp(-(d / width) * (d / width)) * (1 - TMath.smoothstep(0.85, 1, s))
        }
        return m
    }

    /// Sparse blocks on distant swell crests, sharing existing instanced shapes.
    static func skylineBlocks() -> [RockPlacement] {
        var rng = SplitMix(seed: 0xFA4_B10C)
        return LunarTerrain.farSwells.enumerated().filter { $0.offset % 3 == 0 }.map { k, swell in
            let d = rng.range(2, 3.4)
            return RockPlacement(position: swell.centre - simd_normalize(swell.centre) * swell.width * 0.25,
                size: SIMD3(d, d * rng.range(0.65, 0.85), d * 0.8), yaw: rng.range(0, 2 * .pi),
                shape: k % 10, burial: 0.3, kind: .basalt, name: nil)
        }
    }

    /// The mapped rocks (reference 3.5, Pietrobon's map), the split boulders as two
    /// halves, and the block pile on Little West's floor.
    static func mapped() -> [RockPlacement] {
        var r: [RockPlacement] = []
        func rock(_ name: String, _ x: Float, _ z: Float, _ l: Float, _ h: Float, _ w: Float, yaw: Float, shape: Int,
                  burial: Float = 0.38, kind: RockKind = .basalt, boulder: Bool = false) {
            r.append(RockPlacement(position: SIMD2(x, z), size: SIMD3(l, h, w), yaw: yaw, shape: shape, burial: burial, kind: kind, name: name,
                                   boulder: boulder))
        }
        func split(_ name: String, _ x: Float, _ z: Float, _ l: Float, _ h: Float, _ w: Float, yaw: Float, gap: Float, shape: Int,
                   burial: Float = 0.35, boulder: Bool = false) {
            let dir = SIMD2<Float>(cos(yaw), sin(yaw))
            let half = (l - gap) * 0.5
            let off = dir * (half * 0.5 + gap * 0.5)
            r.append(RockPlacement(position: SIMD2(x, z) - off, size: SIMD3(half, h, w), yaw: yaw + 0.05, shape: shape,
                                   burial: burial, kind: .basalt, name: name + " (west half)", boulder: boulder))
            r.append(RockPlacement(position: SIMD2(x, z) + off, size: SIMD3(half * 0.95, h * 0.95, w), yaw: yaw - 0.08, shape: shape + 1,
                                   burial: burial, kind: .basalt, name: name + " (east half)", boulder: boulder))
        }
        // The two big rocks by the stage are old boulders, half sunk in the soil under a coat of dust
        // (in the 30 m and LROC views as fresh blocks they read as pale boxes).
        rock("gt7", 5.3, 2.3, 0.7, 0.4, 0.55, yaw: 0.4, shape: 0, burial: 0.48, boulder: true)
        split("gt8", 14.1, 6.4, 2.0, 0.4, 0.7, yaw: 0.3, gap: 0.12, shape: 1, burial: 0.48, boulder: true)
        // Angular fracture blocks (shapes 3 and 4 are worn, sub-rounded ones: in the down-sun
        // views beside our shadow they read as foam slabs).
        rock("gt9", 5.8, 13.4, 0.7, 0.3, 0.5, yaw: 1.1, shape: 6, kind: .vesicular)
        rock("gt10", 6.9, 14.9, 1.0, 0.4, 0.7, yaw: -0.5, shape: 8)
        split("gt11", -0.4, 25.9, 0.8, 0.35, 0.5, yaw: 0.9, gap: 0.08, shape: 3)
        split("gt2", 10.8, -24.4, 1.05, 0.4, 0.5, yaw: -0.7, gap: 0.06, shape: 7)
        rock("f", -25.3, -18.4, 0.5, 0.3, 0.4, yaw: 0.2, shape: 9, kind: .speckled)
        rock("r1", 21.9, 21.6, 0.5, 0.3, 0.4, yaw: 0.8, shape: 10)
        rock("r2", 22.2, 23.4, 0.75, 0.4, 0.5, yaw: -0.3, shape: 11)
        rock("r3", 23.2, 25.4, 0.8, 0.4, 0.55, yaw: 1.4, shape: 12, kind: .vesicular)
        rock("j2", 46.2, -10.2, 0.9, 0.5, 0.65, yaw: 0.5, shape: 13)
        rock("gt13", 49.0, -27.5, 1.0, 0.35, 0.7, yaw: -1.0, shape: 14, kind: .breccia)
        rock("p1", 40.8, 37.5, 1.0, 0.5, 0.7, yaw: 0.1, shape: 15)
        rock("p2", 41.9, 38.1, 0.55, 0.3, 0.4, yaw: 1.2, shape: 16)
        rock("p3", 40.1, 38.6, 0.45, 0.25, 0.35, yaw: 2.0, shape: 17)
        rock("o", 39.8, 47.3, 0.8, 0.4, 0.6, yaw: 0.7, shape: 18)
        rock("n", 48.7, 43.2, 0.6, 0.35, 0.45, yaw: -0.4, shape: 19, kind: .speckled)
        rock("z", -20.6, 46.0, 0.8, 0.3, 0.55, yaw: 0.0, shape: 20)
        rock("b", -28.7, 61.6, 2.5, 0.8, 1.3, yaw: 0.05, shape: 21, burial: 0.35)
        rock("q1", 300, 40, 3.2, 1.8, 2.5, yaw: 0.6, shape: 22)
        rock("q4", 365, 72, 2.6, 1.6, 2.2, yaw: -0.4, shape: 23)
        rock("w1", 455, 58, 4.0, 2.0, 3.0, yaw: 1.0, shape: 24, kind: .breccia)
        rock("w2", 548, 22, 3.4, 1.9, 2.6, yaw: 0.2, shape: 25)
        // Little West: a pile of large angular blocks on the floor, slightly off centre.
        let pile = SIMD2<Float>(71.6, -1.4)
        let blocks: [(Float, Float, Float, Float, Float)] = [
            (0, 0, 1.9, 1.1, 0.4), (1.3, 0.6, 1.3, 0.8, 1.6), (-1.1, 0.9, 1.1, 0.7, 2.4), (0.6, -1.2, 0.9, 0.6, 0.9),
            (-0.9, -0.8, 0.8, 0.5, 3.0), (2.1, -0.5, 0.7, 0.45, 2.2), (-2.0, 0.1, 0.6, 0.4, 0.3), (0.2, 1.8, 0.65, 0.4, 1.1),
            (1.6, 1.7, 0.5, 0.35, 2.7), (-1.6, 1.9, 0.45, 0.3, 0.6), (2.6, 0.9, 0.4, 0.3, 1.9), (-0.3, -2.1, 0.5, 0.3, 2.9),
        ]
        for (k, b) in blocks.enumerated() {
            rock("Little West block \(k + 1)", pile.x + b.0, pile.y + b.1, b.2, b.3, b.2 * 0.75, yaw: b.4, shape: 26 + k % 12,
                 burial: 0.2, kind: k % 4 == 3 ? .breccia : .basalt)
        }
        return r
    }

    /// The seeded population, from `dmin(p)` (finer near where cameras look) up to
    /// 3 m, in hashed cells. Mapped places stay clear. Glassy blebs go in the
    /// bottoms of a few fresh ~1 m craters near the lander.
    static func population(seed: UInt64, extent: Float, dmin: (SIMD2<Float>) -> Float, keepOut: [(SIMD2<Float>, Float)],
                           craters: CraterPopulation, mappedCraters: [MappedCrater]) -> [RockPlacement] {
        // Octaves of diameter from 2 cm to 3.2 m; cell size grows with the octave.
        let octaves: [(Float, Float, Float)] = (0..<8).map { k in
            let d0 = 0.02 * pow(2, Float(k))
            let d1 = d0 * 2
            let cell: Float = max(4, d0 * 40)
            return (d0, d1, cell)
        }
        var all: [[RockPlacement]] = Array(repeating: [], count: octaves.count)
        DispatchQueue.concurrentPerform(iterations: octaves.count) { k in
            let (d0, d1, cell) = octaves[k]
            // Small rocks only near the site; big ones out to `extent`.
            let reach = min(extent, d0 < 0.1 ? 140 : (d0 < 0.4 ? 700 : extent))
            let n = Int(ceil(reach / cell))
            var out: [RockPlacement] = []
            let meanPerCell = (RockLaw.cumulative(d0) - RockLaw.cumulative(d1)) * cell * cell
            for j in -n..<n {
                for i in -n..<n {
                    let c0 = SIMD2<Float>(Float(i), Float(j)) * cell
                    let centre = c0 + cell * 0.5
                    if simd_length(centre) > reach + cell { continue }
                    // Skip cells where even the octave's largest rock would be below the local minimum.
                    let localMin = dmin(centre)
                    if d1 < localMin * 0.7 { continue }
                    var rng = SplitMix(seed: seed ^ (UInt64(bitPattern: Int64(i)) &* 0x9E37_79B9_7F4A_7C15)
                                       ^ (UInt64(bitPattern: Int64(j)) &* 0xC2B2_AE3D_27D4_EB4F) ^ UInt64(k) &* 0x1656_67B1)
                    let density = d0 >= 0.2 ? blockDensity(centre) : 1 + 0.3 * (blockDensity(centre) - 1)
                    // Sow `clumpingMax` times as many and keep each with the local clumping
                    // (the metre blocks and the far field stay a plain random scatter).
                    let clumped = d0 < 0.5 && simd_length(centre) < 400
                    let mean = meanPerCell * density * (clumped ? clumpingMax : 1)
                    var count = Int(mean)
                    if rng.unit() < mean - Float(count) { count += 1 }
                    for _ in 0..<count {
                        let p = c0 + SIMD2(rng.unit(), rng.unit()) * cell
                        let d = RockLaw.diameter(u: rng.unit(), dmin: d0, dmax: d1)
                        let shape = Int(rng.unit() * Float(shapeCount)) % shapeCount
                        let yaw = rng.unit() * 2 * .pi
                        // Pebbles are chunky fragments, not flat discs: at a few centimetres a flat
                        // one half sunk in the soil showed as a paper scrap.
                        let flatU = rng.unit()
                        let flat = d < 0.12 ? 0.74 + 0.26 * flatU : 0.45 + 0.35 * flatU
                        let width = 0.6 + 0.35 * rng.unit()
                        // Rocks under half a metre sit deeper: many are humps half sunk in the soil.
                        // The smallest stand a little prouder, so they keep a lit side.
                        let burialU = rng.unit()
                        let burial = d < 0.08 ? 0.34 + 0.22 * burialU : (d < 0.5 ? 0.36 + 0.3 * burialU : 0.3 + 0.28 * burialU)
                        let kindU = rng.unit()
                        let keep = rng.unit()
                        guard d >= dmin(p) else { continue }
                        if clumped && keep * clumpingMax > clumping(p) { continue }
                        var blocked = false
                        for (c, r) in keepOut where simd_distance_squared(p, c) < (r + d * 0.5) * (r + d * 0.5) { blocked = true; break }
                        if blocked { continue }
                        // No boulders on the walls of the mapped craters near the lander (the map shows none),
                        // except Little West's floor pile, which is mapped.
                        if d > 0.25 {
                            var inCrater = false
                            for m in mappedCraters where m.diameter < 60 && m.normalisedDistance(p) < 1.1 { inCrater = true; break }
                            if inCrater { continue }
                        }
                        let kind: RockKind = kindU < 0.5 ? .basalt : (kindU < 0.75 ? .vesicular : (kindU < 0.9 ? .speckled : .breccia))
                        out.append(RockPlacement(position: p, size: SIMD3(d, d * flat, d * width), yaw: yaw, shape: shape,
                                                 burial: burial, kind: kind, name: nil))
                    }
                }
            }
            all[k] = out
        }
        var rocks = removeOverlaps(all.flatMap { $0 })
        // Solder blebs: glassy drops 2-10 cm in the bottoms of six or eight fresh ~1 m craters.
        var blebRng = SplitMix(seed: seed ^ 0xB1EB)
        let candidates = craters.craters(in: SIMD2(-40, -40), SIMD2(40, 40), minOctave: 2)
            .filter { $0.freshness > 0.55 && 2 * $0.radius > 0.6 && 2 * $0.radius < 1.6 && simd_length($0.centre) > 6 }
            .sorted { simd_length($0.centre) < simd_length($1.centre) }
        for c in candidates.prefix(8) {
            let n = 1 + Int(blebRng.unit() * 3)
            for _ in 0..<n {
                let a = blebRng.unit() * 2 * .pi
                let p = c.centre + SIMD2(cos(a), sin(a)) * c.radius * 0.25 * blebRng.unit()
                let d = 0.02 + 0.08 * blebRng.unit() * blebRng.unit()
                rocks.append(RockPlacement(position: p, size: SIMD3(d, d * 0.45, d * 0.8), yaw: blebRng.unit() * 6.28, shape: 0,
                                           burial: 0.2, kind: .glass, name: nil))
            }
        }
        // A sparse apron of angular fragments around fresh impacts. Use a
        // separate stream so changing ejecta never reshuffles the general field.
        var ejectaRng = SplitMix(seed: seed ^ 0xE1EC_7A)
        var aprons = craters.craters(in: SIMD2(-90, -90), SIMD2(90, 90), minOctave: 4)
            .filter { $0.freshness > 0.7 && $0.radius > 1 && $0.radius < 8 }
            .map { ($0.centre, SIMD2<Float>(repeating: $0.radius), $0.freshness) }
        aprons += mappedCraters.filter { $0.freshness > 0.55 && $0.diameter < 40 }
            .map { ($0.centre, $0.radii, $0.freshness) }
        for (centre, radii, fresh) in aprons {
            // Many small fragments and a few big ones (the same power law), crowded against the
            // rim and thinning outwards, in a few rays.
            let count = min(70, 14 + Int(10 * radii.x))
            let largest = min(0.45, max(0.08, 0.09 * radii.x))
            let rayPhase = ejectaRng.unit() * 2 * .pi
            for _ in 0..<count {
                var a = ejectaRng.unit() * 2 * .pi
                if ejectaRng.unit() < 0.6 { a = rayPhase + Float(Int(ejectaRng.unit() * 5)) * 1.257 + 0.25 * ejectaRng.gauss() }
                let p = centre + SIMD2(cos(a), sin(a)) * radii * (1.0 + 0.9 * pow(ejectaRng.unit(), 2.2))
                let d = RockLaw.diameter(u: ejectaRng.unit(), dmin: 0.03, dmax: largest)
                let flat = 0.5 + 0.35 * ejectaRng.unit(), yaw = ejectaRng.unit() * 2 * .pi
                let shape = Int(ejectaRng.unit() * Float(shapeCount)), kind: RockKind = ejectaRng.unit() < 0.5 ? .breccia : .basalt
                guard d >= 0.8 * dmin(p), !keepOut.contains(where: { simd_distance(p, $0.0) < $0.1 + d }) else { continue }
                rocks.append(RockPlacement(position: p, size: SIMD3(d, d * flat, d * 0.8), yaw: yaw, shape: shape,
                    burial: 0.3 + 0.15 * (1 - fresh), kind: kind, name: nil))
            }
        }
        return removeOverlaps(rocks)
    }
}

extension RockScatter {
    /// No rock inside a bigger one: a rock whose centre lies within a larger rock's outline (plus
    /// part of its own size) is dropped, so the population never stacks into piles of blobs.
    /// Pebbles under 6 cm are not checked against each other. Keeps the input order.
    static func removeOverlaps(_ rocks: [RockPlacement]) -> [RockPlacement] {
        let order = rocks.indices.sorted { a, b in
            rocks[a].diameter != rocks[b].diameter ? rocks[a].diameter > rocks[b].diameter : a < b
        }
        let cell: Float = 4                       // > the largest radius plus reach (3.2 m rocks)
        var grid: [SIMD2<Int32>: [Int]] = [:]
        var keep = [Bool](repeating: false, count: rocks.count)
        for i in order {
            let r = rocks[i]
            let c = SIMD2<Int32>(Int32(floor(r.position.x / cell)), Int32(floor(r.position.y / cell)))
            var clear = true
            search: for dz: Int32 in -1...1 {
                for dx: Int32 in -1...1 {
                    for j in grid[c &+ SIMD2(dx, dz)] ?? [] {
                        let b = rocks[j]
                        let reach = 0.95 * b.radius + 0.6 * r.radius
                        if simd_distance_squared(b.position, r.position) < reach * reach { clear = false; break search }
                    }
                }
            }
            guard clear else { continue }
            keep[i] = true
            if r.diameter >= 0.06 { grid[c, default: []].append(i) }
        }
        return rocks.indices.filter { keep[$0] }.map { rocks[$0] }
    }
}

/// Rocks in a grid, for the soil fillets the terrain banks against them.
struct RockFillets: Sendable {
    private let rocks: [RockPlacement]
    private let cell: Float = 1
    private let origin: SIMD2<Float>
    private let nx: Int, nz: Int
    private let starts: [Int32]
    private let items: [Int32]

    init(rocks all: [RockPlacement], extent: Float) {
        let rocks = all.filter { $0.diameter >= 0.06 && $0.filletHeight > 0 && abs($0.position.x) < extent && abs($0.position.y) < extent }
        self.rocks = rocks
        origin = SIMD2(-extent, -extent)
        nx = Int(2 * extent / cell) + 1
        nz = nx
        var buckets = [[Int32]](repeating: [], count: nx * nz)
        for (i, r) in rocks.enumerated() {
            let reach = r.filletReach
            let x0 = Int((r.position.x - reach - origin.x) / cell), x1 = Int((r.position.x + reach - origin.x) / cell)
            let z0 = Int((r.position.y - reach - origin.y) / cell), z1 = Int((r.position.y + reach - origin.y) / cell)
            for z in max(0, z0)...min(nz - 1, z1) where z0 <= z1 {
                for x in max(0, x0)...min(nx - 1, x1) where x0 <= x1 { buckets[z * nx + x].append(Int32(i)) }
            }
        }
        var s: [Int32] = [0]
        var it: [Int32] = []
        for b in buckets { it.append(contentsOf: b); s.append(Int32(it.count)) }
        starts = s
        items = it
    }

    /// Soil banked against the rocks at p (m), for a mesh of footprint `fp`.
    @inline(__always)
    func height(_ p: SIMD2<Float>, footprint fp: Float) -> Float {
        let fx = (p.x - origin.x) / cell, fz = (p.y - origin.y) / cell
        guard fx >= 0, fz >= 0 else { return 0 }
        let ix = Int(fx), iz = Int(fz)
        guard ix < nx, iz < nz else { return 0 }
        let b = iz * nx + ix
        let s0 = Int(starts[b]), s1 = Int(starts[b + 1])
        var h: Float = 0
        for k in s0..<s1 {
            let r = rocks[Int(items[k])]
            // Fillets fade in as the mesh resolves the rock (they used to switch on where the
            // footprint crossed half the rock's width, leaving a step in the ground there).
            let fade = TMath.smoothstep(1.5 * fp, 3 * fp, r.diameter)
            if fade <= 0 { continue }
            let d = p - r.position
            let c = cos(r.yaw), s = sin(r.yaw)
            let u = (d.x * c + d.y * s) / (0.5 * r.size.x), v = (d.x * s - d.y * c) / (0.5 * r.size.z)
            let e = sqrt(u * u + v * v)                       // 1 on the rock's outline
            let dist = (e - 0.9) * r.radius
            let w = r.filletWidth
            let f: Float = dist <= 0 ? 1 : exp(-dist / w)
            // Down to zero by the edge of the rock's grid reach (no step at a bucket boundary).
            let edge = 1 - TMath.smoothstep(0.5, 1, dist / (0.15 * r.radius + 3 * w))
            // A low supporting drift only. The mesh-fitted RockFillet carries the higher,
            // irregular contact; a full-height ellipse here would bury that contact line.
            h = max(h, 0.75 * r.filletHeight * f * edge * fade)
        }
        return h
    }
}
