import DemoKit
import Foundation
import simd

/// The ground of the whole scene as a height function, in world metres
/// (Y = height above sea level, X east, Z south; see `Site`).
///
/// Built from the reference's numbers:
///   - the house pad at 240 m and the measured drop south of it
///     (234 m under the slab edge, 205 m at 44 m, 178 m at 94 m, 119 m at Sunset),
///   - the flats' elevations (Sunset 119, Fountain 97, Santa Monica 81, Melrose 58,
///     Beverly 50.5, Wilshire 44, I-10 35, basin 30–40, Downtown 85–95),
///   - the foothill line of the Santa Monica Mountains / Hollywood Hills,
///   - Baldwin Hills (~150 m), Palos Verdes (San Pedro Hill ~450 m), Signal Hill,
///   - the coast of Santa Monica Bay and San Pedro Bay; the sea is Y = 0 with the
///     sea floor below it, and Catalina on the far horizon.
///
/// Thread-safe and deterministic: everything is either analytic or a grid
/// precomputed in `init`.
final class TerrainModel: @unchecked Sendable {
    static let shared = TerrainModel()

    // MARK: Site (reference frame numbers, converted to world on use)

    /// The house pad (reference-frame X/Z): terraces, pool and both wings.
    /// The terrain is held at `padHeight` inside it; the house geometry sits on top.
    static let padMin = SIMD2<Float>(-20.0, -3.0)
    static let padMax = SIMD2<Float>(7.2, 18.6)
    /// Ground level on the pad, just under the 0.25 m terrace slab (floor = 240).
    static let padHeight: Float = 239.7
    /// The pool footprint, expanded by 0.5 m. The terrain dips well below the pool
    /// floor here so the house's pool basin geometry is not covered.
    static let poolHoleMin = SIMD2<Float>(-13.8, 5.9)
    static let poolHoleMax = SIMD2<Float>(-0.9, 16.5)
    static let poolHoleHeight: Float = 236.4

    /// Woods Drive, the street along the north side of the house (reference-frame polyline).
    static let woodsDrive: [SIMD2<Float>] = [
        SIMD2(-125, -80), SIMD2(-110, -45), SIMD2(-85, -22), SIMD2(-55, -10), SIMD2(-20, -8.5),
        SIMD2(10, -8), SIMD2(40, -12), SIMD2(65, -25), SIMD2(85, -50), SIMD2(100, -85),
    ]

    // MARK: Flats

    /// Basin floor elevation along the house's meridian, as (Z south, elevation) pairs.
    /// Sourced points from the reference's tables plus [E] continuations.
    static let meridianProfile: [SIMD2<Float>] = [
        SIMD2(-3000, 160), SIMD2(441, 119), SIMD2(689, 97), SIMD2(1091, 81), SIMD2(1871, 58),
        SIMD2(2716, 50.5), SIMD2(4059, 44), SIMD2(7231, 35.3), SIMD2(9000, 32), SIMD2(12500, 36),
        SIMD2(17500, 38), SIMD2(22000, 28), SIMD2(28000, 22), SIMD2(33000, 18), SIMD2(60000, 10),
    ]

    /// The foot of the Santa Monica Mountains / Hollywood Hills as Z (south) for each X (east).
    /// North of this line is hillside. [E] from Sunset Blvd's course along the hills
    /// (reference 1, 4.2) and general geography: Malibu coast, Pacific Palisades,
    /// Brentwood, Bel Air, Beverly Hills, the Strip, Hollywood (Franklin Ave), Los Feliz.
    static let footLine: [SIMD2<Float>] = [
        SIMD2(-70000, 9000), SIMD2(-40000, 9600), SIMD2(-28000, 6600), SIMD2(-19000, 6500),
        SIMD2(-16000, 6000), SIMD2(-12000, 4600), SIMD2(-8000, 3300), SIMD2(-4500, 2350),
        SIMD2(-1800, 1150), SIMD2(-700, 620), SIMD2(0, 425), SIMD2(400, 300), SIMD2(1000, 170),
        SIMD2(1800, -150), SIMD2(2400, -430), SIMD2(3500, -640), SIMD2(5000, -900),
        SIMD2(6500, -1450), SIMD2(8000, -2300), SIMD2(10000, -2600), SIMD2(14000, -3000),
        SIMD2(70000, -6000),
    ]

    /// Crest height of the hills above their foot, by X. Hollywood Hills ~ 300–350 m
    /// above the flats (Mulholland ~450–500 m, Mt Lee 520 m); Santa Monica Mountains
    /// higher to the west (Topanga, Saddle Peak ~840 m).
    static let crestRise: [SIMD2<Float>] = [
        SIMD2(-70000, 520), SIMD2(-35000, 620), SIMD2(-22000, 700), SIMD2(-12000, 470),
        SIMD2(-6000, 400), SIMD2(-2000, 360), SIMD2(1500, 360), SIMD2(4500, 420),
        SIMD2(8000, 320), SIMD2(70000, 300),
    ]

    // MARK: Coast

    /// Coastline from the north-west (Malibu) to the south-east (Seal Beach), world XZ.
    /// Land is on the left of the direction of travel (north/east). [C] from lat/long of
    /// coastal points (Point Dume, Malibu, Santa Monica pier, Marina del Rey, Playa del
    /// Rey, Manhattan and Redondo piers, Palos Verdes, Point Fermin, the ports, Long Beach).
    static let coastline: [SIMD2<Float>] = [
        SIMD2(-75000, 9000), SIMD2(-45000, 11500), SIMD2(-40262, 10982), SIMD2(-37000, 9800),
        SIMD2(-28300, 7000), SIMD2(-19450, 6940), SIMD2(-16960, 7050), SIMD2(-13500, 8600),
        SIMD2(-11734, 10172), SIMD2(-9500, 12800), SIMD2(-8020, 15240), SIMD2(-7530, 15800),
        SIMD2(-5530, 20030), SIMD2(-3870, 24030), SIMD2(-2210, 28950), SIMD2(-2600, 31500),
        SIMD2(-3300, 33600), SIMD2(-4400, 36200), SIMD2(-3748, 39811), SIMD2(-1200, 41300),
        SIMD2(920, 40600), SIMD2(4300, 42800), SIMD2(7100, 43900), SIMD2(8300, 42000),
        SIMD2(10500, 40400), SIMD2(13500, 39600), SIMD2(16600, 38400), SIMD2(20000, 39000),
        SIMD2(24900, 40000), SIMD2(34100, 50000), SIMD2(60000, 72000),
    ]

    // Precomputed signed coast distance (m, positive on land) on a coarse grid.
    private let gridMin = SIMD2<Float>(-80000, -20000)
    private let gridCell: Float = 250
    private let gridSize = SIMD2<Int>(640, 480)   // 160 km × 120 km
    private var coastGrid: [Float] = []

    init() {
        buildCoastGrid()
    }

    // MARK: Public API

    /// Ground height (m above sea level) at world X/Z. Negative over the sea floor.
    func height(_ x: Float, _ z: Float) -> Float {
        let coast = coastDistance(x, z)
        var h = landHeight(x, z, coast: coast)
        // Site: the house pad and its drop, blended in near the house.
        let r = simd_length(SIMD2(x + 6, z - 8))
        if r < 450 {
            let s = siteHeight(x, z, generic: h)
            let w = smoothstep(180, 450, r)
            h = s + (h - s) * w
        }
        return h
    }

    /// Height of the open basin floor without hills (useful for placing city lights).
    func flatsHeight(_ x: Float, _ z: Float) -> Float {
        basinHeight(x, z)
    }

    /// Signed horizontal distance to the coastline (m): positive on land, negative at sea.
    func coastDistance(_ x: Float, _ z: Float) -> Float {
        let gx = (x - gridMin.x) / gridCell, gz = (z - gridMin.y) / gridCell
        if gx < 0 || gz < 0 || gx >= Float(gridSize.x - 1) || gz >= Float(gridSize.y - 1) {
            return exactCoastDistance(SIMD2(x, z))
        }
        let ix = Int(gx), iz = Int(gz)
        let fx = gx - Float(ix), fz = gz - Float(iz)
        let a = coastGrid[iz * gridSize.x + ix], b = coastGrid[iz * gridSize.x + ix + 1]
        let c = coastGrid[(iz + 1) * gridSize.x + ix], d = coastGrid[(iz + 1) * gridSize.x + ix + 1]
        return (a + (b - a) * fx) + ((c + (d - c) * fx) - (a + (b - a) * fx)) * fz
    }

    func isLand(_ x: Float, _ z: Float) -> Bool { coastDistance(x, z) > 0 && !isCatalinaSea(x, z) }

    /// 0 on the open flats, 1 on hillsides (mountains, Baldwin Hills, Palos Verdes,
    /// the ridge around the house). City grid streets avoid mask > 0.5.
    func hillMask(_ x: Float, _ z: Float) -> Float {
        let d = interp(Self.footLine, x) - z
        var m = smoothstep(-60, 220, d)
        m = max(m, baldwinWeight(x, z))
        m = max(m, palosVerdesWeight(x, z) * 1.1)
        m = max(m, elysianWeight(x, z))
        return min(1, m)
    }

    /// Distance (m) into the hills north of the foot line (negative on the flats).
    func distanceIntoHills(_ x: Float, _ z: Float) -> Float {
        interp(Self.footLine, x) - z
    }

    /// Surface normal from central differences (`step` metres).
    func normal(_ x: Float, _ z: Float, step: Float = 1) -> SIMD3<Float> {
        let hl = height(x - step, z), hr = height(x + step, z)
        let hd = height(x, z - step), hu = height(x, z + step)
        return simd_normalize(SIMD3(hl - hr, 2 * step, hd - hu))
    }

    // MARK: Pieces

    private func basinHeight(_ x: Float, _ z: Float) -> Float {
        var h = interp(Self.meridianProfile, z)
        // Gentle rise to the east towards Downtown (85–95 m at X ≈ 11 km, Z ≈ 5.5 km) and
        // Koreatown (~60 m), fading out to the south.
        h += 4.6 * min(14, max(0, x / 1000)) * smoothstep(21000, 7000, z)
        // The Westside flats sit a little higher under the mountains (Beverly Hills ~80 m).
        h += 5.0 * min(6, max(0, -x / 1000)) * smoothstep(9000, 2000, z)
        // Low-frequency undulation (±3 m) and small washes.
        h += 3.0 * Noise.fbm(x / 6000, z / 6000, octaves: 3, seed: 11)
        return max(h, 2)
    }

    private func landHeight(_ x: Float, _ z: Float, coast: Float) -> Float {
        var basin = basinHeight(x, z)
        // Beaches and bluffs: flats sink to a few metres near the shore.
        let beach = smoothstep(-20, 1600, coast)
        basin = 2.5 + (basin - 2.5) * beach

        var h = basin
        // Mountains / hills north of the foot line.
        let d = distanceIntoHills(x, z)
        if d > -400 {
            let foot = basinHeight(x, z + max(0, d))   // the flats' height where this hill column starts
            let rise = interp(Self.crestRise, x)
            let dd = max(0, d)
            // Rise profile: a gentle apron, then steep slopes, levelling at the crest ~2.5 km in;
            // north of ~6 km the San Fernando Valley side drops back (rarely seen).
            var shape = 1 - exp(-dd / 950)
            shape *= 1 - 0.55 * smoothstep(5500, 9000, dd)
            // Spurs and canyons running roughly north–south (perpendicular to the ridge).
            let ridges = Noise.ridged(x / 650, z / 1500 + 3.1, octaves: 5, seed: 7)
            let canyon = 0.42 + 0.78 * ridges
            let detail = Noise.fbm(x / 180, z / 180, octaves: 4, seed: 21) * 9 * smoothstep(0, 300, dd)
            let hill = foot + rise * shape * canyon + detail
            let edge = smoothstep(-400, 80, d)
            h = max(h, basin + (hill - basin) * edge)
        }
        // The spur the house sits on: a ridge running north from the pad, climbing at ~19 %
        // towards Mulholland, its flanks falling away into the canyons either side.
        if x > -400 && x < 400 && z < 60 && z > -750 {
            let wander = 25 * Noise.perlin(z / 300, 0.5, seed: 61)          // the crest line meanders
            let dx = x + 6 - wander * smoothstep(-60, -300, z)
            let spur = 241 + 0.19 * max(0, -z - 10) - 0.0019 * dx * dx
                + 5 * Noise.fbm(x / 70, z / 70, octaves: 3, seed: 62) * smoothstep(-40, -150, z)
            let fade = smoothstep(60, -20, z) * smoothstep(-750, -450, z)
            h = max(h, h + (spur - h) * fade)
        }
        // Baldwin Hills: an oil-field dome centred near the scenic overlook (~150 m).
        let bw = baldwinWeight(x, z)
        if bw > 0 { h = max(h, basin + bw * (112 + 18 * Noise.ridged(x / 500, z / 500, octaves: 3, seed: 5))) }
        // Palos Verdes: San Pedro Hill ~450 m; terraced slopes falling into the sea in cliffs.
        let pv = palosVerdesWeight(x, z)
        if pv > 0 {
            let pvh = 440 * pv * (0.75 + 0.35 * Noise.ridged(x / 1400, z / 1400, octaves: 4, seed: 9))
            h = max(h, basin + pvh)
        }
        // Signal Hill (~110 m) and Elysian Park / Mt Washington by Downtown.
        let sg = smoothBump(SIMD2(x, z), center: SIMD2(18644, 32824), radius: SIMD2(1400, 1100))
        if sg > 0 { h = max(h, basin + sg * 80) }
        let el = elysianWeight(x, z)
        if el > 0 { h = max(h, basin + el * (110 + 40 * Noise.ridged(x / 600, z / 600, octaves: 3, seed: 13))) }

        // Coast: land meets the sea; the sea floor shelves down offshore.
        if coast < 0 || isCatalinaSea(x, z) {
            let catalina = catalinaHeight(x, z)
            if catalina > -1 { return catalina }
            return -min(120, 3 + (-coast) * 0.012)
        }
        // Cliffs where hills meet the sea (Malibu, Palos Verdes): steep fall in the last ~120 m.
        let cliff = smoothstep(0, 140, coast)
        if h > basin + 5 { h = basin + (h - basin) * cliff }
        return h
    }

    /// The hand-shaped site around the house (world coordinates in, world height out).
    private func siteHeight(_ x: Float, _ z: Float, generic: Float) -> Float {
        let p = SIMD2(x, z)   // reference X/Z equal world X/Z
        let lo = Self.padMin, hi = Self.padMax
        // Pool hole.
        if p.x > Self.poolHoleMin.x && p.x < Self.poolHoleMax.x && p.y > Self.poolHoleMin.y && p.y < Self.poolHoleMax.y {
            return Self.poolHoleHeight
        }
        // Distance outside the pad, per side.
        let south = max(0, p.y - hi.y)
        let west = max(0, lo.x - p.x)
        let east = max(0, p.x - hi.x)
        let north = max(0, lo.y - p.y)
        let base = Self.padHeight

        // South: the measured profile (234 under the living-room slab edge at Z = 21.3,
        // 205 at Z ≈ 65, 178 at Z ≈ 115, 119 at Sunset, Z ≈ 441).
        let southProfile: [SIMD2<Float>] = [
            SIMD2(0, 0), SIMD2(0.6, -0.4), SIMD2(2.7, -5.7), SIMD2(10, -14), SIMD2(25, -24),
            SIMD2(46, -34.7), SIMD2(70, -48), SIMD2(96, -61.7), SIMD2(160, -80), SIMD2(260, -100),
            SIMD2(422, -120.7), SIMD2(600, -125),
        ]
        // West: the terrace is open to the cliff; a little gentler than the south face.
        let westProfile: [SIMD2<Float>] = [
            SIMD2(0, 0), SIMD2(0.6, -0.4), SIMD2(4, -6), SIMD2(15, -15), SIMD2(40, -27),
            SIMD2(90, -45), SIMD2(200, -70), SIMD2(400, -95),
        ]
        // East of the living wing: a narrow strip, then the slope towards the next ravine.
        let eastProfile: [SIMD2<Float>] = [
            SIMD2(0, 0), SIMD2(2, -0.6), SIMD2(8, -4.5), SIMD2(25, -14), SIMD2(60, -30),
            SIMD2(150, -55), SIMD2(400, -90),
        ]
        var h = base
        // The south drop starts at the pad edge (Z = 18.6, under the living room's cantilevered
        // last half bay), reaching the measured 234 m under the slab edge at Z = 21.3.
        // The west and east falls fade out north of the pad, where the hill rises behind the street.
        let northFade = 1 - smoothstep(0, 70, north)
        let dWest = interp(westProfile, west) * northFade
        let dEast = interp(eastProfile, east) * northFade
        var drop: Float = 0
        drop = min(drop, interp(southProfile, south))
        drop = min(drop, dWest)
        drop = min(drop, dEast)
        // Combine corner falls so the south-west corner falls in both directions.
        if west > 0 && south > 0 { drop = min(drop, dWest + interp(southProfile, south) * 0.6) }
        h += drop
        // North: Woods Drive runs at about pad level, then the hillside rises behind it.
        // Added to the side drops, so the north-east and north-west corners stay continuous.
        if north > 0 {
            let roadZ = interpPolylineZ(Self.woodsDrive, x: p.x)
            let behind = max(0, roadZ - 5 - p.y)             // metres north of the road's far edge
            let rise = 0.3 * smoothstep(0, 3, north) + 0.19 * behind   // matches the spur's grade
            h += rise
        }
        // Small-scale roughness off the pad (rock, terraced garden steps).
        let off = max(south, max(west, east))
        if off > 1 {
            h += Noise.fbm(x / 6, z / 6, octaves: 3, seed: 3) * 0.6 * smoothstep(1, 10, off)
            h += Noise.fbm(x / 30, z / 30, octaves: 3, seed: 4) * 3.5 * smoothstep(10, 60, off)
        }
        return h
    }

    private func baldwinWeight(_ x: Float, _ z: Float) -> Float {
        // Elongated NW–SE, about 4 km × 2.6 km.
        let c = SIMD2<Float>(-1300, 9300)
        let d = SIMD2(x, z) - c
        let a: Float = -0.6
        let r = SIMD2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a))
        return smoothBump(r, center: .zero, radius: SIMD2(2300, 1450))
    }

    private func palosVerdesWeight(_ x: Float, _ z: Float) -> Float {
        let c = SIMD2<Float>(900, 38900)
        let d = SIMD2(x, z) - c
        let a: Float = 0.25
        let r = SIMD2(d.x * cos(a) - d.y * sin(a), d.x * sin(a) + d.y * cos(a))
        return smoothBump(r, center: .zero, radius: SIMD2(6200, 4300))
    }

    private func elysianWeight(_ x: Float, _ z: Float) -> Float {
        smoothBump(SIMD2(x, z), center: SIMD2(11800, 2600), radius: SIMD2(1800, 1500))
    }

    /// Santa Catalina: a ridge ~34 km long, oriented WNW–ESE, Mt Orizaba ~645 m.
    private func catalinaHeight(_ x: Float, _ z: Float) -> Float {
        let a = SIMD2<Float>(-21726, 69102), b = SIMD2<Float>(6500, 86500)
        let p = SIMD2(x, z)
        let ab = b - a
        let t = simd_clamp(simd_dot(p - a, ab) / simd_dot(ab, ab), 0, 1)
        let q = a + ab * t
        let across = simd_distance(p, q)
        let halfWidth: Float = 2200 + 2500 * sin(t * .pi) * (t > 0.55 ? 1.4 : 0.8)
        guard across < halfWidth else { return -100 }
        let k = 1 - across / halfWidth
        let peak = 645 * (0.55 + 0.45 * exp(-pow((t - 0.62) / 0.18, 2)))
        return peak * pow(k, 0.8) * (0.7 + 0.3 * Noise.ridged(x / 900, z / 900, octaves: 3, seed: 17)) - 5
    }

    private func isCatalinaSea(_ x: Float, _ z: Float) -> Bool { z > 55000 }

    // MARK: Coast grid

    private func buildCoastGrid() {
        let w = gridSize.x, h = gridSize.y
        var grid = [Float](repeating: 0, count: w * h)
        let coast = Self.coastline
        grid.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: h) { j in
                for i in 0..<w {
                    let p = gridMin + SIMD2(Float(i), Float(j)) * gridCell
                    base[j * w + i] = Self.signedCoastDistance(p, coast)
                }
            }
        }
        coastGrid = grid
    }

    private func exactCoastDistance(_ p: SIMD2<Float>) -> Float { Self.signedCoastDistance(p, Self.coastline) }

    /// Distance to the coastline polyline, positive on the land side (left of travel = north/east).
    static func signedCoastDistance(_ p: SIMD2<Float>, _ line: [SIMD2<Float>]) -> Float {
        var best = Float.infinity
        var sign: Float = 1
        for i in 0..<(line.count - 1) {
            let a = line[i], b = line[i + 1]
            let ab = b - a
            let t = simd_clamp(simd_dot(p - a, ab) / simd_dot(ab, ab), 0, 1)
            let q = a + ab * t
            let d = simd_distance(p, q)
            if d < best {
                best = d
                // With X east and Z south, "left of travel" when looking down from +Y is cross(ab, ap) < 0.
                let cross = ab.x * (p.y - a.y) - ab.y * (p.x - a.x)
                sign = cross < 0 ? 1 : -1
            }
        }
        return best * sign
    }

    // MARK: Helpers

    func distanceToPolyline(_ p: SIMD2<Float>, _ line: [SIMD2<Float>]) -> Float {
        var best = Float.infinity
        for i in 0..<(line.count - 1) {
            let a = line[i], b = line[i + 1], ab = b - a
            let t = simd_clamp(simd_dot(p - a, ab) / simd_dot(ab, ab), 0, 1)
            best = min(best, simd_distance(p, a + ab * t))
        }
        return best
    }

    /// Z of an x-monotone polyline at `x`.
    func interpPolylineZ(_ line: [SIMD2<Float>], x: Float) -> Float { interp(line, x) }
}

// MARK: - Free helpers

@inline(__always)
func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
    let t = simd_clamp((x - e0) / (e1 - e0), 0, 1)
    return t * t * (3 - 2 * t)
}

/// Piecewise-linear interpolation through (x, y) pairs sorted by x; clamps at the ends.
func interp(_ table: [SIMD2<Float>], _ x: Float) -> Float {
    guard let first = table.first, let last = table.last else { return 0 }
    if x <= first.x { return first.y }
    if x >= last.x { return last.y }
    var lo = 0, hi = table.count - 1
    while hi - lo > 1 {
        let mid = (lo + hi) / 2
        if table[mid].x <= x { lo = mid } else { hi = mid }
    }
    let a = table[lo], b = table[hi]
    return a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
}

/// A smooth dome: 1 at the centre, 0 outside the ellipse of `radius`.
func smoothBump(_ p: SIMD2<Float>, center: SIMD2<Float>, radius: SIMD2<Float>) -> Float {
    let d = (p - center) / radius
    let r2 = simd_length_squared(d)
    guard r2 < 1 else { return 0 }
    let t = 1 - r2
    return t * t * (3 - 2 * t)
}
