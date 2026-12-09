import DemoKit
import Foundation
import Nightfall
import simd

/// Lights of special places: LAX, the port, refineries, the pier, stadiums,
/// hillside houses beyond the near zone, mountain-top masts, Catalina, ships.
enum CityFeatures {
    typealias Ctx = CityStreetLights.Context

    static func all(ctx: Ctx) -> [CityLightList] {
        // Each job is independent; run them in parallel and keep the order fixed.
        let jobs: [(Ctx) -> CityLightList] = [airport, port, refineries, pier, stadiums, landmarks, catalinaAndShips]
        var results = [CityLightList](repeating: CityLightList(), count: jobs.count + hillJobs)
        results.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: jobs.count + hillJobs) { i in
                base[i] = i < jobs.count ? jobs[i](ctx) : hillHouses(ctx: ctx, strip: i - jobs.count)
            }
        }
        return results
    }

    private static func ground(_ ctx: Ctx, _ p: SIMD2<Float>) -> Float { max(0, ctx.terrain.height(p.x, p.y)) }

    // MARK: LAX

    static func airport(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        let c = CityGeo.lax.center
        let hdg = CityGeo.lax.heading * .pi / 180
        let u = SIMD2<Float>(sin(hdg), -cos(hdg))          // along the runways, towards 083° (east)
        let n = SIMD2<Float>(-u.y, u.x)                    // across
        let y0: Float = 37
        let modern = ctx.era != .shulman1960
        var k = 0
        func h(_ a: Int) -> Float { Hash.unit(a, k, 41, seed: ctx.seed) }
        for (ri, rw) in CityGeo.laxRunways.enumerated() {
            if !modern && ri == 0 { continue }   // the northernmost runway came later
            let rc = c + SIMD2(150, rw.offset)
            let half = rw.length / 2
            // Edge lights (HIRL, white; the last 600 m amber), every 60 m both sides.
            var s = -half
            while s <= half {
                for side: Float in [-1, 1] {
                    let p = rc + u * s + n * (side * 23)
                    let amber = s < -half + 600   // caution zone towards the west end for westward landings
                    out.add(SIMD3(p.x, y0 + 0.4, p.y), amber ? SIMD3(1, 0.7, 0.2) : ColorMath.blackbody(kelvin: 3200), 200,
                            size: 0.3, seed: h(Int(s)), .airport)
                }
                s += 60
            }
            // Centreline every 30 m (white, red near the end).
            s = -half
            while s <= half {
                let p = rc + u * s
                let red = s < -half + 300
                out.add(SIMD3(p.x, y0 + 0.1, p.y), red ? SIMD3(1, 0.1, 0.05) : ColorMath.blackbody(kelvin: 3500), 60, size: 0.2, seed: 0.1, .airport)
                s += 30
            }
            // Thresholds: green bars at the east (landing) end, red at the west end.
            for m in -6...6 {
                let pe = rc + u * half + n * (Float(m) * 3.5)
                let pw = rc - u * half + n * (Float(m) * 3.5)
                out.add(SIMD3(pe.x, y0 + 0.4, pe.y), SIMD3(0.1, 1, 0.3), 300, size: 0.3, seed: 0.2, .airport)
                out.add(SIMD3(pw.x, y0 + 0.4, pw.y), SIMD3(1, 0.05, 0.03), 150, size: 0.3, seed: 0.2, .airport)
            }
            // Approach lighting (ALSF-2) east of the threshold: a bar every 30 m for 730 m.
            for b in 1...24 {
                let base = rc + u * (half + Float(b) * 30)
                let gy = max(ground(ctx, base), y0 - 5) + 1
                for m in -2...2 {
                    let p = base + n * (Float(m) * 1.2)
                    out.add(SIMD3(p.x, gy, p.y), ColorMath.blackbody(kelvin: 3300), 900, size: 0.3, seed: 0.3, .airport)
                }
                // Sequenced flashers ("the rabbit"), time-averaged.
                out.add(SIMD3(base.x, gy + 0.5, base.y), ColorMath.blackbody(kelvin: 6500), 400, size: 0.3, seed: Float(b) / 24, .airport)
            }
            // Parallel taxiways with blue edge lights.
            for side: Float in [-1, 1] {
                var t = -half
                while t <= half {
                    for e: Float in [-11, 11] {
                        let p = rc + u * t + n * (side * 160 + e)
                        out.add(SIMD3(p.x, y0 + 0.3, p.y), SIMD3(0.15, 0.3, 1.0), 6, size: 0.2, seed: 0.4, .airport)
                    }
                    t += 45
                }
            }
            k += 1
        }
        // Central terminal area between the two runway complexes: apron masts, terminal glow, garages.
        let tc = c + SIMD2(500, 0)
        for m in 0..<220 {
            let r = SIMD2(Hash.unit(m, 1, 42, seed: ctx.seed) - 0.5, Hash.unit(m, 2, 42, seed: ctx.seed) - 0.5)
            let p = tc + u * (r.x * 2200) + n * (r.y * 500)
            let isMast = m % 3 == 0
            let col = isMast ? ColorMath.blackbody(kelvin: modern ? 4200 : 3000) : ColorMath.blackbody(kelvin: 3000 + 1500 * Hash.unit(m, 3, 42, seed: ctx.seed))
            out.add(SIMD3(p.x, y0 + (isMast ? 25 : 8), p.y), col, isMast ? 2_000 : 500, size: isMast ? 0.8 : 2, seed: Hash.unit(m, 4, 42, seed: ctx.seed), .airport)
        }
        if modern {
            // The Theme Building, and the coloured LAX gateway pylons along Century Blvd and Sepulveda.
            let theme = c + SIMD2(850, 0)
            for m in 0..<8 {
                let a = Float(m) / 8 * 2 * .pi
                out.add(SIMD3(theme.x + 30 * cos(a), y0 + 20, theme.y + 30 * sin(a)), SIMD3(0.7, 0.3, 1.0), 900, size: 2, seed: 0.5, .airport)
            }
            let pylonColors: [SIMD3<Float>] = [SIMD3(1, 0.1, 0.5), SIMD3(0.2, 0.4, 1), SIMD3(0.6, 0.2, 1), SIMD3(1, 0.5, 0.1), SIMD3(0.1, 1, 0.6)]
            for m in 0..<15 {
                let p = SIMD2<Float>(-1650 + Float(m) * 45, 17330)
                out.add(SIMD3(p.x, ground(ctx, p) + 15, p.y), pylonColors[m % 5], 2_000, size: 3, seed: Float(m) / 15, .airport)
            }
        }
        return out
    }

    // MARK: Port, bridge, oil islands

    static func port(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        let modern = ctx.era != .shulman1960
        for (ti, (c, half)) in CityGeo.portTerminals.enumerated() {
            if !modern && ti == 1 { continue }   // Pier 400 is landfill from the 1990s
            // High masts on a 120 m grid.
            let nx = Int(half.x * 2 / 120), nz = Int(half.y * 2 / 120)
            for i in 0...nx {
                for j in 0...nz {
                    let r = Hash.unit(i, j, ti, seed: ctx.seed)
                    if r < 0.15 { continue }
                    let p = c - half + SIMD2(Float(i) * 120, Float(j) * 120) + SIMD2(r * 30, 0)
                    let sodium = ctx.era == .sodium || (ctx.era == .led && r < 0.35) || !modern
                    let col = sodium ? Photometry.sodium : ColorMath.blackbody(kelvin: 4300)
                    out.add(SIMD3(p.x, 3 + 30, p.y), col, modern ? 4_000 : 1_500, size: 1, seed: r, .harbour)
                }
            }
            // Container cranes along the south wharf edge: boom floods and a red obstruction light on top.
            guard modern || ti % 2 == 0 else { continue }
            let cranes = Int(half.x * 2 / 65)
            for m in 0..<cranes {
                let p = SIMD2(c.x - half.x + Float(m) * 65 + 30, c.y + half.y - 10)
                out.add(SIMD3(p.x, modern ? 78 : 45, p.y), SIMD3(1, 0.05, 0.03), 32.5, size: 0.4, seed: Float(m) * 0.13, .harbour)
                out.add(SIMD3(p.x, modern ? 42 : 30, p.y + 15), ColorMath.blackbody(kelvin: 5000), 1_500, size: 1, seed: 0.6, .harbour)
            }
        }
        // Vincent Thomas Bridge (1963, so not in 1960): blue LEDs along the main cables, white deck lights.
        if modern {
            let (a, b) = CityGeo.vincentThomasBridge
            for m in 0...80 {
                let t = Float(m) / 80
                let p = a + (b - a) * t
                let sag = 110 - 55 * (1 - pow(2 * t - 1, 2))
                for side: Float in [-1, 1] {
                    let q = p + simd_normalize(SIMD2(-(b - a).y, (b - a).x)) * (side * 9)
                    out.add(SIMD3(q.x, sag, q.y), SIMD3(0.15, 0.3, 1.0), 250, size: 0.4, seed: t, .harbour)
                }
                if m % 4 == 0 { out.add(SIMD3(p.x, 57, p.y), ColorMath.blackbody(kelvin: 4000), 300, size: 0.4, seed: t, .harbour) }
            }
            for end in [a, b] { out.add(SIMD3(end.x, 112, end.y), SIMD3(1, 0.05, 0.03), 400, size: 0.4, seed: 0.7, .harbour) }
            // Long Beach International Gateway (cable-stayed, white-lit towers, 156 m).
            for tower in [SIMD2<Float>(13150, 38750), SIMD2<Float>(13650, 38800)] {
                for hgt in stride(from: Float(60), through: 150, by: 15) {
                    out.add(SIMD3(tower.x, hgt, tower.y), ColorMath.blackbody(kelvin: 5500), 600, size: 1, seed: 0.8, .harbour)
                }
                out.add(SIMD3(tower.x, 157, tower.y), SIMD3(1, 0.05, 0.03), 400, size: 0.4, seed: 0.9, .harbour)
            }
            // The Queen Mary (in Long Beach since 1967): deck outline and red funnels.
            let qm = SIMD2<Float>(16800, 39550)
            for m in 0..<40 {
                let p = qm + SIMD2(Float(m) * 7.5 - 150, 0)
                out.add(SIMD3(p.x, 20, p.y), ColorMath.blackbody(kelvin: 2700), 120, size: 0.5, seed: 0.1, .harbour)
            }
            for f in 0..<3 { out.add(SIMD3(qm.x - 40 + Float(f) * 40, 45, qm.y), SIMD3(1, 0.2, 0.05), 900, size: 3, seed: 0.2, .harbour) }
            // THUMS oil islands, lit in colours.
            for (i, island) in CityGeo.oilIslands.enumerated() {
                for m in 0..<14 {
                    let a = Float(m) / 14 * 2 * .pi
                    let p = island + SIMD2(cos(a), sin(a)) * 70
                    let col = m % 3 == 0 ? SIMD3<Float>(0.6, 0.2, 1.0) : (m % 3 == 1 ? SIMD3<Float>(0.2, 0.5, 1.0) : ColorMath.blackbody(kelvin: 4000))
                    out.add(SIMD3(p.x, 20 + Float(m % 4) * 10, p.y), col, 700, size: 1.5, seed: Float(i) * 0.1, .harbour)
                }
            }
        }
        // Angels Gate lighthouse (green) at the breakwater.
        out.add(SIMD3(8400, 22, 42800), SIMD3(0.1, 1, 0.3), 1_500, size: 0.5, seed: 0.3, .harbour)
        return out
    }

    // MARK: Refineries

    static func refineries(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        for (ri, (_, c, half)) in CityGeo.refineries.enumerated() {
            let n = Int(half.x * half.y / 900)
            for m in 0..<n {
                let r1 = Hash.unit(m, 1, ri, seed: ctx.seed), r2 = Hash.unit(m, 2, ri, seed: ctx.seed), r3 = Hash.unit(m, 3, ri, seed: ctx.seed)
                // Process units cluster; tank farms (dark) fill the rest.
                let p = c + SIMD2((r1 - 0.5) * 2 * half.x, (r2 - 0.5) * 2 * half.y)
                if Noise.fbm(p.x / 500, p.y / 500, octaves: 2, seed: UInt32(ri)) < -0.1 { continue }
                if ctx.terrain.coastDistance(p.x, p.y) < 20 { continue }
                let sodium = ctx.era != .led || r3 < 0.5
                let col = sodium ? Photometry.sodium : ColorMath.blackbody(kelvin: 4500)
                let hgt = 4 + 50 * r3 * r3
                out.add(SIMD3(p.x, ground(ctx, p) + hgt, p.y), col, 120 + 300 * r3, size: 0.4, seed: r1, .refinery)
            }
            // Flare stack (lit on this night at the biggest two) and red stack lights.
            if ri < 2 {
                let f = c + SIMD2(half.x * 0.6, -half.y * 0.4)
                out.add(SIMD3(f.x, ground(ctx, f) + 75, f.y), SIMD3(1.0, 0.45, 0.1), 15_000, size: 4, seed: 0.5, .refinery)
            }
            for s in 0..<4 {
                let p = c + SIMD2(Float(s) * 120 - 180, 0)
                out.add(SIMD3(p.x, ground(ctx, p) + 60, p.y), SIMD3(1, 0.05, 0.03), 32.5, size: 0.3, seed: Float(s) * 0.2, .beacon)
            }
        }
        return out
    }

    // MARK: Santa Monica Pier

    static func pier(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        let shore = SIMD2<Float>(-11500, 10110)
        let dir = SIMD2<Float>(sin(230 * Float.pi / 180), -cos(230 * Float.pi / 180))
        for m in 0..<24 {
            let p = shore + dir * (Float(m) * 20)
            for side: Float in [-1, 1] {
                let q = p + SIMD2(-dir.y, dir.x) * (side * 12)
                out.add(SIMD3(q.x, 12, q.y), ColorMath.blackbody(kelvin: 3200), 200, size: 0.5, seed: 0.1, .pier)
            }
        }
        if ctx.era != .shulman1960 {
            // Pacific Park's solar Ferris wheel (1996, renewed 2008): a ring of coloured LEDs.
            let w = shore + dir * 230 + SIMD2(-dir.y, dir.x) * 10
            let colors: [SIMD3<Float>] = [SIMD3(1, 0.1, 0.4), SIMD3(0.2, 0.4, 1), SIMD3(1, 0.7, 0.1), SIMD3(0.2, 1, 0.5), SIMD3(0.7, 0.2, 1)]
            for m in 0..<48 {
                let a = Float(m) / 48 * 2 * .pi
                let p = w + dir * (26 * cos(a))
                out.add(SIMD3(p.x, 34 + 26 * sin(a), p.y), colors[m % 5], 1_500, size: 0.8, seed: Float(m) / 48, .pier)
            }
            for spoke in 0..<8 {
                let a = Float(spoke) / 8 * 2 * .pi
                for r in 1...4 {
                    let p = w + dir * (Float(r) * 6 * cos(a))
                    out.add(SIMD3(p.x, 34 + Float(r) * 6 * sin(a), p.y), colors[spoke % 5], 600, size: 0.5, seed: 0.3, .pier)
                }
            }
            // The roller coaster's outline.
            for m in 0..<30 {
                let p = shore + dir * (150 + Float(m) * 4) + SIMD2(-dir.y, dir.x) * (-15)
                out.add(SIMD3(p.x, 15 + 8 * sin(Float(m) * 0.5), p.y), SIMD3(1, 0.3, 0.6), 300, size: 0.5, seed: 0.4, .pier)
            }
        }
        return out
    }

    // MARK: Stadiums

    static func stadiums(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        // In May 1960 the Dodgers still played at the Coliseum (Dodger Stadium opened in 1962).
        let lit = ctx.era == .shulman1960 ? CityGeo.coliseum : CityGeo.dodgerStadium
        let g = ground(ctx, lit)
        for m in 0..<8 {
            let a = Float(m) / 8 * 2 * .pi + 0.2
            let p = lit + SIMD2(cos(a), sin(a)) * 190
            out.add(SIMD3(p.x, g + 45, p.y), ColorMath.blackbody(kelvin: ctx.era == .shulman1960 ? 3400 : 5600), 40_000, size: 4, seed: 0.1, .stadium)
        }
        // The lit bowl (seats, concourses).
        for m in 0..<200 {
            let a = Hash.unit(m, 1, 61, seed: ctx.seed) * 2 * .pi
            let r = 120 + 60 * Hash.unit(m, 2, 61, seed: ctx.seed)
            let p = lit + SIMD2(cos(a), sin(a)) * r
            out.add(SIMD3(p.x, g + 10 + 20 * Hash.unit(m, 3, 61, seed: ctx.seed), p.y), ColorMath.blackbody(kelvin: 4000), 250, size: 2, seed: 0.2, .stadium)
        }
        if ctx.era != .shulman1960 {
            // SoFi Stadium: the canopy glows (geometry); a ring of perimeter lights around it.
            let s = CityGeo.sofiStadium
            for m in 0..<60 {
                let a = Float(m) / 60 * 2 * .pi
                let p = s + SIMD2(cos(a) * 190, sin(a) * 160)
                out.add(SIMD3(p.x, ground(ctx, p) + 12, p.y), ColorMath.blackbody(kelvin: 5000), 900, size: 1, seed: 0.3, .stadium)
            }
        }
        return out
    }

    // MARK: Landmarks and masts

    static func landmarks(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        let modern = ctx.era != .shulman1960
        // Griffith Observatory: lit white building and domes on its ridge.
        let o = CityGeo.griffithObservatory
        let og = ground(ctx, o)
        for m in 0..<50 {
            let p = o + SIMD2(Float(m % 10) * 9 - 45, Float(m / 10) * 8 - 20)
            out.add(SIMD3(p.x, og + 6 + Float(m % 3) * 4, p.y), ColorMath.blackbody(kelvin: 3800), 260, size: 2, seed: 0.1, .landmark)
        }
        // The Getty Center (1997) on its hilltop.
        if modern {
            let gc = CityGeo.gettyCenter
            for m in 0..<120 {
                let p = gc + SIMD2((Hash.unit(m, 1, 71, seed: ctx.seed) - 0.5) * 420, (Hash.unit(m, 2, 71, seed: ctx.seed) - 0.5) * 260)
                out.add(SIMD3(p.x, ground(ctx, p) + 6, p.y), ColorMath.blackbody(kelvin: 3300), 200, size: 2, seed: 0.2, .landmark)
            }
        }
        // Antenna masts with red obstruction lights: Mt Lee (behind the Hollywood Sign), Mt Wilson, San Pedro Hill.
        func mast(_ p: SIMD2<Float>, height: Float, levels: Int, flashing: Bool) {
            let g = ground(ctx, p)
            for l in 1...levels {
                let hgt = height * Float(l) / Float(levels)
                out.add(SIMD3(p.x, g + hgt, p.y), SIMD3(1, 0.04, 0.02), (l == levels && flashing) ? 400 : 32.5, size: 0.4,
                        seed: Hash.unit(Int(p.x), Int(p.y), l, seed: ctx.seed), .beacon)
            }
        }
        mast(CityGeo.mountLee + SIMD2(30, -40), height: 45, levels: 2, flashing: true)
        for m in 0..<14 {
            let p = CityGeo.mountWilson + SIMD2(Float(m % 5) * 90 - 180, Float(m / 5) * 110 - 100)
            mast(p, height: 60 + Float(m % 4) * 35, levels: 3, flashing: true)
        }
        mast(CityGeo.sanPedroHill, height: 40, levels: 2, flashing: false)
        mast(SIMD2(11800, 2300), height: 50, levels: 2, flashing: false)        // Elysian Park
        mast(SIMD2(-9800, -1800), height: 60, levels: 2, flashing: true)        // Santa Monica Mountains ridge
        mast(SIMD2(-1300, 9200), height: 40, levels: 1, flashing: false)        // Baldwin Hills
        // Point Vicente lighthouse: a rotating beacon, written as its time-averaged intensity.
        out.add(SIMD3(CityGeo.pointVicente.x, 56, CityGeo.pointVicente.y), ColorMath.blackbody(kelvin: 5000), 3_000, size: 0.5, seed: 0.5, .harbour)
        return out
    }

    // MARK: Catalina and ships

    static func catalinaAndShips(ctx: Ctx) -> CityLightList {
        var out = CityLightList()
        // Two Harbors (189°, ~75 km) and Avalon (mostly hidden behind Palos Verdes).
        let twoHarbors = Site.xz(bearing: 189, distance: 75_000)
        for m in 0..<22 {
            let p = twoHarbors + SIMD2(Float(m % 6) * 25 - 60, Float(m / 6) * 20 - 30)
            out.add(SIMD3(p.x, 5 + Float(m % 3) * 6, p.y), ColorMath.blackbody(kelvin: 2800), 150, size: 1, seed: 0.1, .island)
        }
        let avalon = SIMD2<Float>(3969, 84176)
        for m in 0..<260 {
            let r = SIMD2(Hash.unit(m, 1, 81, seed: ctx.seed) - 0.5, Hash.unit(m, 2, 81, seed: ctx.seed) - 0.5)
            let p = avalon + r * SIMD2(900, 600)
            out.add(SIMD3(p.x, 8 + 60 * max(0, r.y + 0.5), p.y), ColorMath.blackbody(kelvin: 2900), 120, size: 1, seed: r.x, .island)
        }
        // Ships at anchor off Long Beach: deck floods, masthead and anchor lights.
        for (i, s) in CityGeo.anchoredShips.enumerated() {
            let yaw = Hash.unit(i, 1, 82, seed: ctx.seed) * .pi
            let ax = SIMD2<Float>(cos(yaw), sin(yaw))
            for m in 0..<16 {
                let p = s + ax * (Float(m) * 16 - 120)
                out.add(SIMD3(p.x, 22, p.y), ColorMath.blackbody(kelvin: 4200), 350, size: 0.6, seed: 0.2, .boat)
            }
            out.add(SIMD3(s.x, 48, s.y), ColorMath.blackbody(kelvin: 5000), 200, size: 0.4, seed: 0.3, .boat)
        }
        // A few fishing and pleasure boats in Santa Monica Bay.
        for i in 0..<7 {
            let p = SIMD2<Float>(-17000 + Float(i) * 2200, 13000 + 1800 * Hash.unit(i, 2, 83, seed: ctx.seed) + Float(i) * 900)
            guard ctx.terrain.coastDistance(p.x, p.y) < -600 else { continue }
            out.add(SIMD3(p.x, 6, p.y), ColorMath.blackbody(kelvin: 4500), 60, size: 0.3, seed: 0.4, .boat)
            out.add(SIMD3(p.x + 3, 3, p.y), SIMD3(1, 0.05, 0.03), 12, size: 0.2, seed: 0.4, .boat)
            out.add(SIMD3(p.x - 3, 3, p.y), SIMD3(0.1, 1, 0.3), 12, size: 0.2, seed: 0.4, .boat)
        }
        return out
    }

    // MARK: Hillside houses beyond the near zone

    static let hillJobs = 16

    /// Sparse warm house lights and rare street lamps on the hills more than 1.5 km from the house:
    /// the Santa Monica Mountains and Hollywood Hills, Baldwin Hills, Palos Verdes, Elysian Park, Signal Hill.
    static func hillHouses(ctx: Ctx, strip: Int) -> CityLightList {
        var out = CityLightList()
        let step: Float = 55
        // Region split into horizontal strips (one per job).
        let x0: Float = -45_000, x1: Float = 16_000, z0: Float = -7_000, z1: Float = 46_000
        let nz = Int((z1 - z0) / step)
        let per = (nz + hillJobs - 1) / hillJobs
        for j in (strip * per)..<min(nz, (strip + 1) * per) {
            let z = z0 + Float(j) * step
            var x = x0
            var i = 0
            while x < x1 {
                defer { x += step; i += 1 }
                // Cheap rejection before touching the terrain: the hill bands only.
                let p = SIMD2(x + (Hash.unit(i, j, 1, seed: ctx.seed) - 0.5) * step, z + (Hash.unit(i, j, 2, seed: ctx.seed) - 0.5) * step)
                let inMain = p.y < 13_000
                let inPV = p.y > 33_000 && p.y < 45_000 && p.x > -6000 && p.x < 8500
                let inBaldwin = p.y > 7500 && p.y < 11_500 && p.x > -4000 && p.x < 2000
                let inSignal = simd_distance(p, SIMD2(18644, 32824)) < 1500
                guard inMain || inPV || inBaldwin || inSignal else { continue }
                guard ctx.mask.isFarHill(p) || (inSignal && ctx.terrain.isLand(p.x, p.y)) else { continue }
                if ctx.mask.inVoid(p) { continue }
                let lod = CityMask.lodFactor(p)
                if (i + j) % lod != 0 { continue }
                let depth = max(0, ctx.terrain.distanceIntoHills(p.x, p.y))
                var prob: Float
                if inMain {
                    prob = 0.04 + 0.42 * exp(-depth / 1300)
                    // Griffith Park: dark.
                    if p.x > 4800 && p.x < 9800 && p.y > -5500 && p.y < -1200 { prob *= 0.03 }
                    // Malibu: houses cling to the coast.
                    if p.x < -17_000 { prob = ctx.terrain.coastDistance(p.x, p.y) < 700 ? 0.35 : 0.03 }
                    // Upper ridges of the Santa Monica Mountains (state parks) are nearly empty.
                    if depth > 3500 { prob *= 0.25 }
                } else if inPV {
                    prob = 0.3
                    if simd_distance(p, SIMD2(1900, 37700)) < 1800 { prob = 0.03 }   // Rolling Hills: no street lights, few houses visible
                } else if inBaldwin {
                    prob = (p.x > 0 || p.y > 10_300) ? 0.32 : 0.02                     // View Park / Windsor Hills vs the oil field
                } else {
                    prob = 0.5
                }
                // Neighbourhoods cluster along canyon roads.
                let cluster = Noise.fbm(p.x / 700, p.y / 700, octaves: 3, seed: 91) * 0.5 + 0.5
                prob *= smoothstep(0.3, 0.7, cluster) * 1.6
                let r = Hash.unit(i, j, 3, seed: ctx.seed)
                guard r < prob else { continue }
                let g = ctx.terrain.height(p.x, p.y)
                let n = 1 + Int(Hash.unit(i, j, 4, seed: ctx.seed) * 2.5)
                for m in 0..<n {
                    let q = p + SIMD2(Float(m) * 6 - 6, Float(m % 2) * 5)
                    let col = ColorMath.blackbody(kelvin: 2300 + 900 * Hash.unit(i, j, 5 + m, seed: ctx.seed))
                    let cd = (12 + 45 * Hash.unit(i, j, 8 + m, seed: ctx.seed)) * Float(lod)
                    out.add(SIMD3(q.x, g + 3 + Float(m) * 2, q.y), col, cd, size: 1, seed: r, .hillHouse)
                }
                // An occasional hill street lamp.
                if Hash.unit(i, j, 12, seed: ctx.seed) < 0.06 {
                    let (col, cd) = CityPhotometry.streetLamp(.residential, era: ctx.era, at: p, pick: Hash.unit(i, j, 13, seed: ctx.seed),
                                                              jitter: Hash.unit(i, j, 14, seed: ctx.seed))
                    out.add(SIMD3(p.x + 10, g + 7, p.y), col, cd * Float(lod), size: 0.35, seed: r, .streetLight)
                }
            }
        }
        return out
    }
}
