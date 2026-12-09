import DemoKit
import Foundation
import Nightfall
import simd

/// Lights inside the blocks between streets: house windows and porch lights (dim,
/// warm, sparse and irregular), parking lots, car dealerships, industrial yards,
/// lit school fields.
enum CityBlockLights {
    static func lights(for block: Block, index: Int, ctx: CityStreetLights.Context) -> CityLightList {
        var out = CityLightList()
        let net = ctx.mask.network
        let d = net.domains[block.domain]
        let lo = block.lo, hi = block.hi
        let centerL = (lo + hi) * 0.5
        let center = d.world(centerL)
        let seed = ctx.seed ^ 0xB10C
        func rnd(_ a: Int, _ b: Int) -> Float { Hash.unit(a, b, index, seed: seed) }

        guard net.domainIndex(at: center) == block.domain else { return out }
        let cornersOK = [lo, SIMD2(hi.x, lo.y), hi, SIMD2(lo.x, hi.y)].map { ctx.mask.isFlats(d.world($0)) }
        let centerOK = ctx.mask.isFlats(center)
        if !centerOK && !cornersOK.contains(true) { return out }
        let partial = !centerOK || cornersOK.contains(false)
        if ctx.mask.inVoid(center) { return out }
        let lod = CityMask.lodFactor(center)
        let lf = Float(lod)
        let ground = ctx.terrain.height(center.x, center.y)
        let industrial = ctx.mask.industrialWeight(center)
        let size = hi - lo

        func ok(_ w: SIMD2<Float>) -> Bool {
            !partial || (ctx.mask.isFlats(w) && net.domainIndex(at: w) == block.domain && !ctx.mask.inVoid(w))
        }

        // Industrial: warehouse wall packs and yard floods, mostly sodium even today.
        if industrial > 0.5 || block.domain == RoadNetwork.downtown && rnd(0, 1) < 0.15 {
            let perimeter = 2 * (size.x + size.y)
            let n = Int(perimeter / 45)
            for k in 0..<n where k % lod == 0 && rnd(k, 2) < 0.45 {
                let t = Float(k) / Float(max(1, n)) * perimeter
                let l = perimeterPoint(lo: lo + 8, hi: hi - 8, t: t)
                let w = d.world(l)
                guard ok(w) else { continue }
                let sodium = ctx.era != .led || rnd(k, 3) < 0.55
                let col = sodium ? Photometry.sodium : ColorMath.blackbody(kelvin: 4500)
                out.add(SIMD3(w.x, ground + 6, w.y), col, (180 + 300 * rnd(k, 4)) * lf, size: 0.6, seed: rnd(k, 5), .industrial)
            }
            return out
        }

        // Downtown blocks: lit lobbies and garage entrances (offices themselves are geometry).
        if block.domain == RoadNetwork.downtown {
            for k in 0..<6 where rnd(k, 6) < 0.6 {
                let l = lo + SIMD2(rnd(k, 7), rnd(k, 8)) * size
                let w = d.world(l)
                out.add(SIMD3(w.x, ground + 4, w.y), ColorMath.blackbody(kelvin: 3800), (200 + 500 * rnd(k, 9)) * lf, size: 2, seed: rnd(k, 10), .commercial)
            }
            return out
        }

        // Sides: (start, end, inward normal) in local coordinates, with the street class and commercial weight.
        let sides: [(SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, RoadClass, Float)] = [
            (SIMD2(lo.x, lo.y), SIMD2(lo.x, hi.y), SIMD2(1, 0), block.sides.0, block.sideCommercial.x),
            (SIMD2(hi.x, lo.y), SIMD2(hi.x, hi.y), SIMD2(-1, 0), block.sides.1, block.sideCommercial.y),
            (SIMD2(lo.x, lo.y), SIMD2(hi.x, lo.y), SIMD2(0, 1), block.sides.2, block.sideCommercial.z),
            (SIMD2(lo.x, hi.y), SIMD2(hi.x, hi.y), SIMD2(0, -1), block.sides.3, block.sideCommercial.w),
        ]
        let longIsU = size.x > size.y
        let (hot, _) = CityStreetLights.hotSpot(center)
        let dense = hot > 0.2 || center.y < 3200 && center.x > -1900 && center.x < 7000   // apartments: WeHo, Hollywood, Koreatown
        // From the hills most houses are hidden by trees, hedges and their own eaves, and curtains are
        // drawn: about one lot in ten shows a light near the hills, one in twenty-five far out.
        // The blocks between the arterials should stay mostly dark.
        let visibleP: Float = CityMask.canopyVisibility(center, near: 0.1, far: 0.04) * (ctx.era == .shulman1960 ? 0.8 : 1) * (dense ? 1.6 : 1)

        for (si, (a, b, inward, cls, _)) in sides.enumerated() {
            let along = simd_distance(a, b)
            let dir = simd_normalize(b - a)
            if cls != .residential {
                // Arterial frontage: shops (lit by the road generator); sometimes a parking lot or a dealership behind.
                let r = rnd(si, 20)
                if r < 0.11 {
                    let lot = parkingLot(a: a, dir: dir, inward: inward, along: along, k: si, rnd: rnd)
                    for (m, l) in lot.enumerated() where m % lod == 0 {
                        let w = d.world(l)
                        guard ok(w) else { continue }
                        let col = ctx.era == .led ? ColorMath.blackbody(kelvin: rnd(m, 21) < 0.6 ? 4000 : 3000)
                            : (ctx.era == .sodium ? Photometry.sodium : Photometry.mercury)
                        out.add(SIMD3(w.x, ground + 9, w.y), col, 300 * lf, size: 0.6, seed: rnd(m, 22), .parking)
                    }
                } else if cls == .boulevard && r < 0.14 {
                    // Car dealership: rows of bright metal-halide poles over the lot.
                    let start = a + dir * (along * 0.2) + inward * 12
                    for m in 0..<12 where m % lod == 0 {
                        let alongOffset: Float = Float(m % 4) * 22
                        let inOffset: Float = Float(m / 4) * 18
                        let l: SIMD2<Float> = start + dir * alongOffset + inward * inOffset
                        let w = d.world(l)
                        guard ok(w) else { continue }
                        out.add(SIMD3(w.x, ground + 10, w.y), ColorMath.blackbody(kelvin: 4300), 900 * lf, size: 0.8, seed: rnd(m, 23), .dealership)
                    }
                }
                continue
            }
            // Only the long sides carry most houses; short sides get the corner lots.
            let isLong = (longIsU && (si >= 2)) || (!longIsU && si < 2)
            let pitch: Float = isLong ? 15 : 30
            let n = Int(along / pitch)
            for k in 0..<n {
                let idx = k * 4 + si
                if idx % lod != 0 { continue }
                guard rnd(idx, 30) < visibleP else { continue }
                let setback: Float = 9 + 6 * rnd(idx, 31)
                let l = a + dir * ((Float(k) + 0.5) * pitch) + inward * setback
                let w = d.world(l)
                guard ok(w) else { continue }
                let r = rnd(idx, 32)
                let col: SIMD3<Float>
                if r < 0.06 { col = ColorMath.blackbody(kelvin: 7500) }                       // television
                else if r < 0.16 && ctx.era == .led { col = ColorMath.blackbody(kelvin: 4500) } // LED porch
                else { col = ColorMath.blackbody(kelvin: 2300 + 800 * rnd(idx, 33)) }
                let porch = rnd(idx, 34) < 0.3
                // A window seen through foliage or curtains: 5–20 cd; a porch lantern 15–35 cd.
                let cd: Float = porch ? 15 + 20 * rnd(idx, 35) : 5 + 15 * rnd(idx, 35)
                let h: Float = dense ? 2 + 9 * rnd(idx, 36) : (porch ? 2.2 : 2 + 3 * rnd(idx, 36))
                out.add(SIMD3(w.x, ground + h, w.y), col, cd * lf, size: 1, seed: rnd(idx, 37), .residential)
            }
        }

        // A lit school or park sports field, now and then.
        if rnd(0, 40) < 0.0016 && size.x > 150 && size.y > 80 {
            for m in 0..<6 {
                let l = centerL + SIMD2(Float(m % 3 - 1) * size.x * 0.33, Float(m / 3) * size.y * 0.6 - size.y * 0.3)
                let w = d.world(l)
                guard ok(w), ctx.mask.isFlats(w) else { continue }
                out.add(SIMD3(w.x, ground + 22, w.y), ColorMath.blackbody(kelvin: 5000), 8_000 * lf, size: 1.5, seed: rnd(m, 41), .stadium)
            }
        }
        return out
    }

    private static func perimeterPoint(lo: SIMD2<Float>, hi: SIMD2<Float>, t: Float) -> SIMD2<Float> {
        let w = hi.x - lo.x, h = hi.y - lo.y
        var s = t.truncatingRemainder(dividingBy: max(1, 2 * (w + h)))
        if s < w { return SIMD2(lo.x + s, lo.y) }
        s -= w
        if s < h { return SIMD2(hi.x, lo.y + s) }
        s -= h
        if s < w { return SIMD2(hi.x - s, hi.y) }
        s -= w
        return SIMD2(lo.x, hi.y - s)
    }

    private static func parkingLot(a: SIMD2<Float>, dir: SIMD2<Float>, inward: SIMD2<Float>, along: Float, k: Int,
                                   rnd: (Int, Int) -> Float) -> [SIMD2<Float>] {
        let start = a + dir * (along * (0.15 + 0.5 * rnd(k, 50))) + inward * 25
        let cols = 2 + Int(rnd(k, 51) * 3), rows = 1 + Int(rnd(k, 52) * 2)
        var out: [SIMD2<Float>] = []
        for r in 0..<rows { for c in 0..<cols { out.append(start + dir * (Float(c) * 30) + inward * (Float(r) * 30)) } }
        return out
    }
}
