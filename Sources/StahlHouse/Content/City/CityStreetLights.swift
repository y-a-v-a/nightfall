import DemoKit
import Foundation
import Nightfall
import simd

/// Lights that follow the roads: lamps, traffic, signals, storefronts, signs, billboards.
enum CityStreetLights {
    /// Eye position used to decide which way cars face (house terrace).
    static let viewer = SIMD3<Float>(0, 241.6, 0)

    struct Context: @unchecked Sendable {
        let mask: CityMask
        let terrain: TerrainModel
        let era: LightingEra
        let seed: UInt64
    }

    /// Lights for road `index`.
    static func lights(for road: Road, index: Int, ctx: Context) -> CityLightList {
        var out = CityLightList()
        let pts = road.points
        guard pts.count >= 2 else { return out }
        // Arc-length table.
        var cum: [Float] = [0]
        for i in 1..<pts.count { cum.append(cum[i - 1] + simd_distance(pts[i], pts[i - 1])) }
        let total = cum.last!
        func sample(_ s: Float) -> (SIMD2<Float>, SIMD2<Float>) {
            var lo = 0, hi = cum.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if cum[m] <= s { lo = m } else { hi = m } }
            let seg = max(1e-3, cum[hi] - cum[lo])
            let t = simd_clamp((s - cum[lo]) / seg, 0, 1)
            let dir = simd_normalize(pts[hi] - pts[lo])
            return (pts[lo] + (pts[hi] - pts[lo]) * t, dir)
        }
        let era = ctx.era
        let seed = ctx.seed &+ UInt64(index) &* 0x9E37_79B9
        func rnd(_ a: Int, _ b: Int) -> Float { Hash.unit(a, b, index, seed: seed) }

        // --- Street lamps ---
        // Boulevards carry lamps in opposite pairs at an even pitch, so they read as two strings of beads;
        // avenues are staggered; residential streets have a lamp on one side, often hidden by street trees.
        // Three tiers of arterial: the named boulevards on top, then named avenues and the generated
        // half-mile boulevards (lit like avenues), then the generated secondary avenues (dimmer still).
        let lead = leadingLine(road)
        let lampClass: RoadClass = (!road.isNamed && road.cls == .boulevard) ? .avenue : road.cls
        let tierScale: Float = (!road.isNamed && road.cls == .avenue) ? 0.55 : 1
        let spacing: Float, lateral: Float, layout: LampLayout, poleH: Float
        switch lampClass {
        case .freeway: spacing = 75; lateral = 0; layout = .single; poleH = 12
        case .boulevard: spacing = era == .shulman1960 ? 48 : 40; lateral = 12; layout = .paired; poleH = 9.5
        case .avenue: spacing = era == .shulman1960 ? 55 : 42; lateral = 10; layout = lead ? .paired : .staggered; poleH = 9
        case .residential: spacing = era == .shulman1960 ? 68 : 52; lateral = 6; layout = .oneSide; poleH = 7.5
        }
        // The street running straight away from the house is the photograph's leading line: a little brighter.
        let leadBoost: Float = (lead ? 1.5 : 1) * tierScale
        var k = 0
        var s = rnd(0, 0) * spacing
        while s < total {
            defer { s += spacing; k += 1 }
            let (p, dir) = sample(s)
            let lod = CityMask.lodFactor(p)
            let minorThin = road.cls == .residential ? lod : max(1, lod / 2)
            if k % minorThin != 0 { continue }
            // Freeways: only some stretches are lit (interchanges and urban sections), in ~600 m runs.
            if road.cls == .freeway && Hash.unit(Int(s / 600), index, 77, seed: seed) < 0.45 { continue }
            // Residential streets: dead lamps, and lamps hidden from the hills by street-tree canopy.
            if road.cls == .residential && rnd(k, 1) > CityMask.canopyVisibility(p, near: 0.4, far: 0.1) { continue }
            let right = SIMD2<Float>(-dir.y, dir.x)
            let stretch = Hash.unit(Int(s / 1200), index, 78, seed: seed)
            let sides: [Float]
            switch layout {
            case .single: sides = [0]
            case .paired: sides = [1, -1]
            case .staggered: sides = [k % 2 == 0 ? 1 : -1]
            case .oneSide: sides = [(Int(s / 220) % 2 == 0) ? 1 : -1]
            }
            for (n, side) in sides.enumerated() {
                let q = p + right * (lateral * side)
                guard ctx.mask.allows(road, at: q) else { continue }
                let (color, cd) = CityPhotometry.streetLamp(lampClass, era: era, at: q, pick: rnd(k, 2 + n * 10), jitter: rnd(k, 3 + n * 10),
                                                            stretch: stretch)
                let y = ctx.terrain.height(q.x, q.y) + poleH
                out.add(SIMD3(q.x, y, q.y), color, cd * Float(minorThin) * leadBoost, size: 0.35, seed: rnd(k, 4 + n * 10),
                        road.cls == .freeway ? .freewayLight : .streetLight)
            }
        }

        // --- Traffic ---
        var carSpacing: Float
        switch road.cls {
        case .freeway: carSpacing = 15
        case .boulevard: carSpacing = lead ? 32 : (road.isNamed ? 45 : 80)
        case .avenue: carSpacing = lead ? 50 : 110
        case .residential: carSpacing = 900
        }
        if era == .shulman1960 { carSpacing *= 1.6 }
        if road.cls == .freeway { carSpacing *= 4 / Float(max(1, road.lanes)) }
        let ledShare: Float = era == .led ? 0.45 : 0
        for direction in [Float(1), -1] {
            var c = 0
            var s = rnd(10, direction > 0 ? 1 : 2) * carSpacing
            while s < total {
                let step = carSpacing * (0.35 + 1.3 * rnd(c, direction > 0 ? 11 : 12))
                defer { s += step; c += 1 }
                let (p, dir0) = sample(s)
                let lod = CityMask.lodFactor(p)
                if c % lod != 0 { continue }
                let dir = dir0 * direction
                let right = SIMD2<Float>(-dir.y, dir.x)
                let laneW: Float = road.cls == .freeway ? 3.6 : 3.3
                let lane = Float(Int(rnd(c, 13) * Float(max(1, road.lanes))))
                let q = p + right * (1.8 + laneW * (lane + 0.5) * (road.cls == .residential ? 0.4 : 1))
                guard ctx.mask.allows(road, at: q) else { continue }
                let y = ctx.terrain.height(q.x, q.y) + 0.8
                let toViewer = simd_normalize(SIMD2(viewer.x - q.x, viewer.z - q.y))
                let cosv = simd_dot(dir, toViewer)
                let vary = 0.7 + 0.6 * rnd(c, 14)
                // Coming towards the house: white headlights. Going away: red tail lights. Side-on: some of each.
                let showHead = cosv > 0.35 || (cosv > -0.35 && rnd(c, 17) < 0.5)
                if showHead {
                    let col = era == .shulman1960 ? ColorMath.blackbody(kelvin: 3000)
                        : (rnd(c, 15) < ledShare ? CityPhotometry.headlightLED : CityPhotometry.headlightHalogen)
                    let head = CityPhotometry.headlightPair(cosToViewer: cosv)
                    out.add(SIMD3(q.x, y, q.y), col, head * vary * Float(lod), size: 0.5, seed: rnd(c, 16), .traffic)
                } else {
                    let tail = CityPhotometry.tailPair(cosToViewer: cosv)
                    out.add(SIMD3(q.x, y, q.y), CityPhotometry.tailRed, tail * vary * Float(lod), size: 0.5, seed: rnd(c, 16), .traffic)
                }
            }
        }

        // --- Shops, signs, billboards along commercial roads ---
        guard road.cls != .freeway else { return out }
        let baseCommercial = road.commercial
        var j = 0
        s = rnd(20, 0) * 25
        while s < total {
            defer { s += 22; j += 1 }
            let (p, dir) = sample(s)
            let (hot, colourful) = hotSpot(p)
            let w = min(1, baseCommercial + hot * 0.6) * (road.cls == .residential ? 0.15 : 1)
            guard w > 0.05 else { continue }
            let lod = CityMask.lodFactor(p)
            if j % lod != 0 { continue }
            let right = SIMD2<Float>(-dir.y, dir.x)
            for (sideIndex, side) in [Float(1), -1].enumerated() {
                let r0 = rnd(j, 30 + sideIndex)
                guard r0 < w * 0.65 else { continue }
                let q = p + right * (side * (16 + 6 * rnd(j, 32 + sideIndex)))
                guard ctx.mask.isFlats(q), !ctx.mask.inVoid(q) else { continue }
                let ground = ctx.terrain.height(q.x, q.y)
                let r1 = rnd(j, 34 + sideIndex)
                let lf = Float(lod)
                // Strips read by their colour: fewer white shop windows, more signs.
                if r1 < 0.4 {
                    // Lit shop window / storefront (dimmer than the street lamps in front of it).
                    let col = rnd(j, 36) < 0.5 ? ColorMath.blackbody(kelvin: 3200) : ColorMath.blackbody(kelvin: 4500)
                    let cd = (100 + 350 * rnd(j, 37)) * (0.5 + hot)
                    out.add(SIMD3(q.x, ground + 3, q.y), col, cd * lf, size: 2, seed: rnd(j, 38), .commercial)
                } else if r1 < 0.4 + 0.45 * (0.5 + colourful) {
                    // Sign: neon / LED in signage colours.
                    let neonBias: Float = era == .shulman1960 ? 1.4 : 1
                    let col = CityPhotometry.signColors[Int(rnd(j, 39) * Float(CityPhotometry.signColors.count)) % CityPhotometry.signColors.count]
                    let cd = (120 + 900 * rnd(j, 40)) * (0.6 + hot) * neonBias
                    out.add(SIMD3(q.x, ground + 5 + 3 * rnd(j, 41), q.y), col, cd * lf, size: 1.2, seed: rnd(j, 42), .commercial)
                } else if w > 0.5 && rnd(j, 43) < (hot > 0.7 ? 0.5 : 0.12) {
                    // Billboard (the Sunset Strip is lined with them).
                    let col = rnd(j, 44) < 0.6 ? ColorMath.blackbody(kelvin: 5500) : CityPhotometry.signColors[Int(rnd(j, 45) * 8) % 8]
                    let cd: Float = 5_000 + 7_000 * rnd(j, 46)
                    out.add(SIMD3(q.x, ground + 12 + 6 * rnd(j, 47), q.y), col, cd * lf, size: 6, seed: rnd(j, 48), .billboard)
                }
            }
        }
        return out
    }

    enum LampLayout { case single, paired, staggered, oneSide }

    /// The arterials that run straight south from below the house: La Cienega (0.6 km west, 21 km long,
    /// right of the vanishing point in the `shulman` and `terrace` views, where the city shows through
    /// the glass) and Fairfax (0.8 km east, left of it in `terrace`). They are the photographs' leading
    /// lines: paired lamps, 1.5× brighter heads and denser traffic.
    static let leadingRoads: Set<String> = ["La Cienega Blvd", "Fairfax Ave"]

    static func leadingLine(_ road: Road) -> Bool { road.isNamed && leadingRoads.contains(road.name) }

    /// Hot-spot brightness (0–1) and colourfulness at a point.
    static func hotSpot(_ p: SIMD2<Float>) -> (Float, Float) {
        var b: Float = 0, c: Float = 0
        for (_, center, radius, bright, colour) in CityGeo.hotSpots {
            let d = simd_distance(p, center)
            if d < radius {
                let w = 1 - smoothstep(0, radius, d)
                if w * bright > b { b = w * bright; c = colour }
            }
        }
        return (b, c)
    }

    /// Points where two arterials (boulevards/avenues, not freeways) cross.
    static func arterialCrossings(_ roads: [Road]) -> [SIMD2<Float>] {
        var segs: [(SIMD2<Float>, SIMD2<Float>)] = []
        for r in roads where r.cls == .boulevard || r.cls == .avenue {
            for i in 0..<(r.points.count - 1) { segs.append((r.points[i], r.points[i + 1])) }
        }
        // Bucket segments by 2 km cells.
        let cell: Float = 2000
        var buckets: [SIMD2<Int32>: [Int]] = [:]
        for (i, s) in segs.enumerated() {
            let lo = simd_min(s.0, s.1), hi = simd_max(s.0, s.1)
            let a = SIMD2<Int32>(Int32(floor(lo.x / cell)), Int32(floor(lo.y / cell)))
            let b = SIMD2<Int32>(Int32(floor(hi.x / cell)), Int32(floor(hi.y / cell)))
            for x in a.x...b.x { for y in a.y...b.y { buckets[SIMD2(x, y), default: []].append(i) } }
        }
        var out: [SIMD2<Float>] = []
        var seen = Set<SIMD2<Int32>>()
        for (_, list) in buckets.sorted(by: { ($0.key.x, $0.key.y) < ($1.key.x, $1.key.y) }) {
            for a in 0..<list.count {
                for b in (a + 1)..<max(a + 1, list.count) {
                    let (p1, p2) = segs[list[a]], (p3, p4) = segs[list[b]]
                    let d1 = p2 - p1, d2 = p4 - p3
                    let den = d1.x * d2.y - d1.y * d2.x
                    guard abs(den) > 1e-3 else { continue }
                    let w = p3 - p1
                    let t = (w.x * d2.y - w.y * d2.x) / den
                    let u = (w.x * d1.y - w.y * d1.x) / den
                    guard t >= 0, t <= 1, u >= 0, u <= 1 else { continue }
                    let x = p1 + d1 * t
                    let key = SIMD2<Int32>(Int32(x.x / 40), Int32(x.y / 40))
                    if seen.insert(key).inserted { out.append(x) }
                }
            }
        }
        return out
    }

    /// Traffic signals and gas stations at arterial crossings.
    static func intersectionLights(_ crossings: [SIMD2<Float>], ctx: Context) -> CityLightList {
        var out = CityLightList()
        for (i, c) in crossings.enumerated() {
            guard ctx.mask.isFlats(c), !ctx.mask.inVoid(c) else { continue }
            let lod = CityMask.lodFactor(c)
            if i % lod != 0 { continue }
            let g = ctx.terrain.height(c.x, c.y)
            // Four signal heads; each shows one aspect.
            for k in 0..<4 {
                let a = Float(k) * .pi / 2 + 0.785
                let p = c + SIMD2(cos(a), sin(a)) * 11
                let r = Hash.unit(i, k, 5, seed: ctx.seed)
                let col = r < 0.46 ? CityPhotometry.signalRed : (r < 0.92 ? CityPhotometry.signalGreen : CityPhotometry.signalAmber)
                out.add(SIMD3(p.x, g + 5.5, p.y), col, 45 * Float(lod), size: 0.2, seed: r, .signal)
            }
            // Gas station canopy on ~12 % of corners.
            if Hash.unit(i, 9, 9, seed: ctx.seed) < 0.12 {
                let corner = SIMD2<Float>(Hash.unit(i, 10, 9, seed: ctx.seed) < 0.5 ? 30 : -30, Hash.unit(i, 11, 9, seed: ctx.seed) < 0.5 ? 30 : -30)
                for m in 0..<6 {
                    let p = c + corner + SIMD2(Float(m % 3) * 8 - 8, Float(m / 3) * 10 - 5)
                    out.add(SIMD3(p.x, g + 5, p.y), ColorMath.blackbody(kelvin: 5200), 450 * Float(lod), size: 1.5,
                            seed: Hash.unit(i, m, 12, seed: ctx.seed), .gasStation)
                }
                // The brand sign.
                let sc = CityPhotometry.signColors[Int(Hash.unit(i, 13, 9, seed: ctx.seed) * 5)]
                out.add(SIMD3(c.x + corner.x * 1.4, g + 8, c.y + corner.y * 1.4), sc, 600 * Float(lod), size: 1.5, seed: 0.3, .gasStation)
            }
        }
        return out
    }
}
