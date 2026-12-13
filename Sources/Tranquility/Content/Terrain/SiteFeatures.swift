import Foundation
import simd

/// What the landing and the crew did to the ground besides their prints
/// (reference 3.2, 4.2): the scoured dish under the engine with its radial
/// streaks, the mounds the footpads pushed up as they skidded south, the probe
/// drag marks and the −Y probe's gouge, the TV cable's scratches, the core-tube
/// holes. Heights are relative to the surface; `albedo` is a multiplier.
struct SiteFeatures: Sendable {
    static let footpads: [SIMD2<Float>] = [SIMD2(-4.14, 0.98), SIMD2(4.14, -0.98), SIMD2(-0.98, -4.14), SIMD2(0.98, 4.14)]
    static let padRadius: Float = 0.47
    /// The pads that carried a probe (+Y, −Y, −Z) and the bearing the probes trail to.
    static let probePads: [SIMD2<Float>] = [SIMD2(-0.98, -4.14), SIMD2(0.98, 4.14), SIMD2(4.14, -0.98)]
    static let probeDirection = SIMD2<Float>(sin(350 * Float.pi / 180), -cos(350 * Float.pi / 180))
    /// The −Y probe's gouge, ending under the engine bell.
    static let gouge: (SIMD2<Float>, SIMD2<Float>) = (SIMD2(0.55, 2.9), SIMD2(0.12, 0.35))
    /// The TV cable from the MESA, past the flag's north-east side, to the tripod: the
    /// items' guide line (the route's centre without its loops, points ~0.5 m apart), for
    /// the thin scratches its loops left as they were dragged. The cable itself is laid on
    /// the finished surface by the items (`TVCable`).
    static let cable: [SIMD2<Float>] = ItemLayout.cableGuide
    static let coreHoles: [SIMD2<Float>] = [SIMD2(-3.5, -6.5), SIMD2(-5.2, -8.9)]

    /// Radius of the engine-swept zone in direction `dir` (unit, xz): ~6 m, ~10 m to the north.
    @inline(__always)
    static func sweptRadius(_ dir: SIMD2<Float>) -> Float {
        let north = max(0, -dir.y)
        return 6 + 4 * north * north
    }

    /// Radial streak pattern under the bell: −1…1, constant along each ray, varying round it.
    @inline(__always)
    static func streak(_ p: SIMD2<Float>, r: Float) -> Float {
        let a = atan2(p.y, p.x) / (2 * Float.pi)
        let fine = TMath.periodicNoise(a, period: 420, seed: 11)
        let mid = TMath.periodicNoise(a, period: 150, seed: 12)
        let len = 3.5 + 6 * TMath.periodicNoise(a, period: 90, seed: 13)       // each streak's length
        let env = TMath.smoothstep(0.6, 1.2, r) * (1 - TMath.smoothstep(len * 0.7, len, r))
        return ((fine - 0.5) * 1.4 + (mid - 0.5) * 0.8) * env
    }

    /// Height change at p for a mesh of footprint `fp`.
    @inline(__always)
    func height(_ p: SIMD2<Float>, footprint fp: Float) -> Float {
        let r2 = simd_length_squared(p)
        var h: Float = 0
        if r2 < 26 * 26 {
            let r = sqrt(r2)
            // The scoured dish under the nozzle: 0.1 m deep, ~2.5 m wide.
            h -= 0.10 * exp(-r2 / 1.15)
            // Radial grooves and ridges (a few mm) out to the swept radius.
            if fp < 0.06 && r < 10 {
                let dir = p / max(r, 1e-4)
                let edge = 1 - TMath.smoothstep(Self.sweptRadius(dir) * 0.6, Self.sweptRadius(dir), r)
                h += 0.004 * Self.streak(p, r: r) * edge * (1 - TMath.smoothstep(0.02, 0.06, fp))
            }
            for pad in Self.footpads {
                let d = p - pad
                let dl2 = simd_length_squared(d)
                guard dl2 < 1.6 * 1.6 else { continue }
                let dl = sqrt(dl2)
                // Imprint of the pad dish (25-75 mm penetration): a shallow flat dent.
                h -= 0.03 * (1 - TMath.smoothstep(0.38, 0.52, dl))
                // The mound pushed up on the south side as the pad skidded south.
                // Its crest lies 8 cm beyond the pad's lip (r 0.47), so the lip stays a whole ring.
                let south = d.y - 0.58
                h += 0.075 * exp(-(south * south) / 0.018) * exp(-(d.x * d.x) / 0.16) * TMath.smoothstep(0.47, 0.58, d.y)
            }
            // A suggestion of the +Y pad's first touch, half a pad diameter north of it.
            let first = p - (Self.footpads[2] + SIMD2(0, -0.47))
            h -= 0.012 * (1 - TMath.smoothstep(0.3, 0.48, simd_length(first)))
            // Probe drag marks: furrows under the bent probes trailing north.
            for pad in Self.probePads {
                let a = pad + Self.probeDirection * 0.4, b = pad + Self.probeDirection * 2.0
                let (d, t) = TMath.segmentDistance(p, a, b)
                if d < 0.06 {
                    let w = max(0.018, fp * 0.7)
                    let depth = 0.012 * (0.6 + 0.4 * t)
                    h -= depth * max(0, 1 - (d / w) * (d / w))
                    h += 0.004 * max(0, 1 - abs(d - w * 1.3) / (w * 0.6))
                }
            }
            do {
                let (d, t) = TMath.segmentDistance(p, Self.gouge.0, Self.gouge.1)
                if d < 0.1 {
                    let w = max(0.03, fp * 0.7)
                    let depth = 0.022 * TMath.smoothstep(0, 0.15, t) * (1 - TMath.smoothstep(0.85, 1, t))
                    h -= depth * max(0, 1 - (d / w) * (d / w))
                    h += 0.006 * max(0, 1 - abs(d - w * 1.4) / (w * 0.7)) * TMath.smoothstep(0, 0.15, t)
                }
            }
            // The TV cable's loops scraping the ground: thin scratch lines in a 0.5 m band.
            if fp < 0.05 {
                let d = cableDistance(p)
                if abs(d.across) < 0.3 {
                    var s: Float = 0
                    for k in 0..<5 {
                        let offset = (Float(k) - 2) * 0.09 + 0.03 * sin(d.along * (1.3 + Float(k) * 0.4) + Float(k))
                        let w: Float = 0.008
                        let x = (d.across - offset) / w
                        let on = TMath.periodicNoise(d.along / 40, period: 60 + k * 7, seed: UInt32(20 + k))
                        s += max(0, 1 - x * x) * TMath.smoothstep(0.35, 0.6, on)
                    }
                    h -= 0.0025 * min(s, 1) * (1 - TMath.smoothstep(0.02, 0.05, fp))
                }
            }
            // The overshoes' beds: each pressed a shallow dent as it settled and pushed the soil up
            // into a low, lumpy lip round it (in the ground itself, so lip and soil are one surface).
            if fp < 0.03 {
                let fade = 1 - TMath.smoothstep(0.012, 0.03, fp)
                for bed in Self.shoeBeds where simd_distance_squared(p, bed.centre) < 0.36 * 0.36 {
                    h += Self.shoeBed(p, bed) * fade
                }
            }
            if fp < 0.03 {
                for c in Self.coreHoles {
                    let d = simd_distance(p, c)
                    if d < 0.06 { h -= 0.12 * (1 - TMath.smoothstep(0.012, 0.022, d)) + 0.004 * max(0, 1 - abs(d - 0.03) / 0.02) }
                }
            }
        }
        return h
    }

    static let shoeBeds = ItemLayout.shoeBeds

    /// Height change at p for one overshoe's bed: a dent 7 mm deep with a soft wall at the edge of
    /// the patch it rests on, and outside it a lip up to 5 mm high and ~2 cm wide, lumpier on some
    /// sides than others.
    @inline(__always)
    static func shoeBed(_ p: SIMD2<Float>, _ b: ItemLayout.ShoeBed) -> Float {
        let q = p - b.centre
        let along = simd_dot(q, b.axis), across = q.y * b.axis.x - q.x * b.axis.y
        let e = SIMD2(along / b.half.x, across / b.half.y)
        let r = simd_length(e)
        guard r < 2.4 else { return 0 }
        // Metres outside the patch's outline, along the ray from its centre.
        let outside = (r - 1) * simd_length(q) / max(r, 1e-4)
        let ang = atan2(e.y, e.x)
        let lump = 0.6 + 0.4 * sin(3 * ang + b.phase) * sin(2 * ang + 1.7 * b.phase + 0.5)
        let dent = -0.007 * (1 - TMath.smoothstep(-0.025, 0.004, outside))
        let lip = 0.005 * lump * exp(-pow((outside - 0.011) / 0.01, 2))
        return dent + lip
    }

    /// Signed distance across the cable route and distance along it.
    @inline(__always)
    func cableDistance(_ p: SIMD2<Float>) -> (across: Float, along: Float) {
        var best = Float.greatestFiniteMagnitude, across: Float = 0, along: Float = 0, acc: Float = 0
        let c = Self.cable
        for i in 0..<(c.count - 1) {
            let a = c[i], b = c[i + 1]
            let ab = b - a
            let len = simd_length(ab)
            let t = min(max(simd_dot(p - a, ab) / (len * len), 0), 1)
            let q = a + ab * t
            let d = simd_distance(p, q)
            if d < best {
                best = d
                let n = SIMD2<Float>(-ab.y, ab.x) / len
                across = simd_dot(p - q, n)
                along = acc + t * len
            }
            acc += len
        }
        return (best < 1 ? across : 1e3, along)
    }

    /// Bounds of the cable route, grown by 0.5 m (cheap rejection).
    static let cableBounds: (SIMD2<Float>, SIMD2<Float>) = {
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in cable { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        return (lo - 0.5, hi + 0.5)
    }()

    /// Albedo multiplier from the engine, the blast and the cable (prints are separate).
    @inline(__always)
    func albedo(_ p: SIMD2<Float>) -> Float {
        let r2 = simd_length_squared(p)
        guard r2 < 110 * 110 else { return 1 }
        let r = sqrt(r2)
        // The faint orbital blast halo: +5 % fading out by ~100 m.
        var m: Float = 1 + 0.05 * (1 - TMath.smoothstep(12, 100, r))
        if r < 11 {
            let dir = p / max(r, 1e-4)
            let swept = 1 - TMath.smoothstep(Self.sweptRadius(dir) * 0.55, Self.sweptRadius(dir), r)
            // Lighter, smoother, radially streaked; "singed and baked" in the middle.
            m += swept * (0.10 + 0.07 * Self.streak(p, r: r)) + 0.04 * exp(-r2 / 2)
        }
        if r < 30 {
            let d = cableDistance(p)
            if abs(d.across) < 0.3 { m *= 1 - 0.07 * (1 - TMath.smoothstep(0.1, 0.3, abs(d.across))) }
            for pad in Self.probePads {
                let (dd, _) = TMath.segmentDistance(p, pad + Self.probeDirection * 0.4, pad + Self.probeDirection * 2.0)
                if dd < 0.08 { m *= 0.9 + 0.1 * TMath.smoothstep(0.02, 0.08, dd) }
            }
        }
        return m
    }
}

/// The trampled-soil mask: how much of the ground round each point was walked on,
/// rasterised from the prints at 5 cm and blurred over ~15 cm (kicked soil).
struct DisturbanceMap: Sendable {
    let origin: SIMD2<Float>
    let cell: Float
    let nx: Int, nz: Int
    let values: [Float]

    init(prints: [Bootprint], cell: Float = 0.05) {
        self.cell = cell
        guard !prints.isEmpty else { origin = .zero; nx = 1; nz = 1; values = [0]; return }
        var lo = SIMD2<Float>(repeating: .greatestFiniteMagnitude), hi = -lo
        for p in prints { lo = simd_min(lo, p.centre); hi = simd_max(hi, p.centre) }
        lo -= 1.5; hi += 1.5
        origin = lo
        let nx = Int(ceil((hi.x - lo.x) / cell)), nz = Int(ceil((hi.y - lo.y) / cell))
        self.nx = nx; self.nz = nz
        var acc = [Float](repeating: 0, count: nx * nz)
        for p in prints {
            let c = cos(p.heading), s = sin(p.heading)
            let ix0 = Int((p.centre.x - 0.2 - lo.x) / cell), ix1 = Int((p.centre.x + 0.2 - lo.x) / cell)
            let iz0 = Int((p.centre.y - 0.2 - lo.y) / cell), iz1 = Int((p.centre.y + 0.2 - lo.y) / cell)
            let weight: Float = p.sole == .modern ? 0.5 : 1
            for iz in max(0, iz0)...min(nz - 1, iz1) {
                for ix in max(0, ix0)...min(nx - 1, ix1) {
                    let q = lo + SIMD2(Float(ix) + 0.5, Float(iz) + 0.5) * cell - p.centre
                    let u = q.x * c + q.y * s, v = q.x * s - q.y * c
                    if abs(u) < 0.17 && abs(v) < 0.08 { acc[iz * nx + ix] += weight }
                }
            }
        }
        // Two box passes of radius 3 cells each way: ~15 cm of kicked soil round the prints.
        func blur(_ a: [Float], radius: Int) -> [Float] {
            var tmp = a, out = a
            for z in 0..<nz {
                var run: Float = 0
                for x in -radius...radius { run += a[z * nx + min(max(x, 0), nx - 1)] }
                for x in 0..<nx {
                    tmp[z * nx + x] = run / Float(2 * radius + 1)
                    run += a[z * nx + min(x + radius + 1, nx - 1)] - a[z * nx + max(x - radius, 0)]
                }
            }
            for x in 0..<nx {
                var run: Float = 0
                for z in -radius...radius { run += tmp[min(max(z, 0), nz - 1) * nx + x] }
                for z in 0..<nz {
                    out[z * nx + x] = run / Float(2 * radius + 1)
                    run += tmp[min(z + radius + 1, nz - 1) * nx + x] - tmp[max(z - radius, 0) * nx + x]
                }
            }
            return out
        }
        let b = blur(blur(acc, radius: 3), radius: 3)
        values = b.map { 1 - exp(-1.6 * $0) }
    }

    /// 0 = untouched, 1 = trampled all over (bilinear).
    @inline(__always)
    func sample(_ p: SIMD2<Float>) -> Float {
        let fx = (p.x - origin.x) / cell - 0.5, fz = (p.y - origin.y) / cell - 0.5
        guard fx >= 0, fz >= 0, fx < Float(nx - 1), fz < Float(nz - 1) else { return 0 }
        let ix = Int(fx), iz = Int(fz)
        let tx = fx - Float(ix), tz = fz - Float(iz)
        let i = iz * nx + ix
        let a = values[i] + (values[i + 1] - values[i]) * tx
        let b = values[i + nx] + (values[i + nx + 1] - values[i + nx]) * tx
        return a + (b - a) * tz
    }
}
