// ltc_fit.swift — fits the linearly transformed cosine (LTC) tables used by
// AreaLights.h, and writes Sources/Nightfall/Passes/LTCTables.swift.
//
// Not part of the Swift package. Build and run from the repository root:
//
//   swiftc -Ounchecked Tools/LTCFit/ltc_fit.swift -o /tmp/ltc_fit && /tmp/ltc_fit
//
// Method (Heitz, Dupuy, Hill, Neubelt, "Real-Time Polygonal-Light Shading with
// Linearly Transformed Cosines", SIGGRAPH 2016, and Hill & Heitz 2016/2017):
//   For each (roughness, view angle) cell of a 64 x 64 grid, find the matrix M
//   such that the cosine lobe transformed by M best matches GGX * cos (the
//   BRDF of BRDF.h without Fresnel: D * G2 / (4 NdotV), height-correlated
//   Smith). The error is the cubed absolute difference integrated with
//   multiple importance sampling of both lobes; it is minimised with
//   Nelder-Mead over (m11, m22, m13) in a frame aligned with the BRDF's
//   average direction. Cells are parameterised like the shader looks them up:
//   u = perceptual roughness (alpha = u^2), v = sqrt(1 - cos(theta_v)).
//
//   Phase 3 (our addition): the cubic error is dominated by the peak, and the
//   fixed frame puts all of the LTC's light in the hemisphere around the
//   BRDF's average direction. At grazing views that hemisphere leaves out
//   light near the normal and behind the view (the BRDF's tail), so area
//   lights there came out 15-30 % too dark. Each cell is refitted over four
//   parameters (m11, m22, m13 and the frame's angle from the normal) to a sum
//   of two errors, each relative to the phase 2 fit: the error of the
//   integral over 288 spherical caps (96 directions x 3 sizes, each error
//   divided by brdf + cosine/2, so dim tails and bright peaks both count)
//   plus the cubic error (so the peak stays sharp). The table format does
//   not change: the inverse matrix still has four non-zero entries.
//
// Outputs, 64 x 64 RGBA float each:
//   matrix:    inverse(M) / inverse(M)[1][1]  stored as (m00, m02, m20, m22)
//              in column-major [column][row] order, so the shader rebuilds
//              Minv = columns((x, 0, y), (0, 1, 0), (z, 0, w))
//   amplitude: x = BRDF norm (directional albedo without Fresnel),
//              y = Fresnel weight (integral of BRDF*cos*(1-VdotH)^5),
//              z = 0, w = horizon-clipped sphere form factor scale, indexed
//              by (u = cos(elevation) * 0.5 + 0.5, v = form factor length);
//              computed by numerical integration of a clipped spherical cap.

import Foundation
import simd

let N = 64
// Samples per axis for the error integral, and the most Nelder-Mead steps per
// cell (LTC_SAMPLES / LTC_ITERATIONS override them, for experiments).
let sampleCount = Int(ProcessInfo.processInfo.environment["LTC_SAMPLES"] ?? "") ?? 32
let fitIterations = Int(ProcessInfo.processInfo.environment["LTC_ITERATIONS"] ?? "") ?? 100
let minAlpha = 0.00001

typealias V3 = SIMD3<Double>
typealias M3 = simd_double3x3

// MARK: - GGX BRDF * cos (no Fresnel)

func lambdaGGX(_ alpha: Double, _ cosTheta: Double) -> Double {
    if cosTheta >= 1 { return 0 }
    let tanTheta = sqrt(max(0, 1 - cosTheta * cosTheta)) / cosTheta
    let a = 1 / (alpha * tanTheta)
    return 0.5 * (-1 + sqrt(1 + 1 / (a * a)))
}

/// Returns BRDF * cos and the pdf of sampling L by GGX normal distribution sampling.
func evalBRDF(_ V: V3, _ L: V3, _ alpha: Double) -> (value: Double, pdf: Double) {
    if V.z <= 0 { return (0, 0) }
    let lambdaV = lambdaGGX(alpha, V.z)
    var G2 = 0.0
    if L.z > 0 {
        let lambdaL = lambdaGGX(alpha, L.z)
        G2 = 1 / (1 + lambdaV + lambdaL)
    }
    let H = simd_normalize(V + L)
    let sx = H.x / H.z, sy = H.y / H.z
    var D = 1 / (1 + (sx * sx + sy * sy) / (alpha * alpha))
    D = D * D
    D = D / (Double.pi * alpha * alpha * H.z * H.z * H.z * H.z)
    let pdf = abs(D * H.z / 4 / simd_dot(V, H))
    return (D * G2 / 4 / V.z, pdf)
}

func sampleBRDF(_ V: V3, _ alpha: Double, _ u1: Double, _ u2: Double) -> V3 {
    let phi = 2 * Double.pi * u1
    let r = alpha * sqrt(u2 / (1 - u2))
    let Nm = simd_normalize(V3(r * cos(phi), r * sin(phi), 1))
    return -V + 2 * Nm * simd_dot(Nm, V)
}

// MARK: - LTC

struct LTC {
    var magnitude = 1.0
    var fresnel = 1.0
    var m11 = 1.0, m22 = 1.0, m13 = 0.0
    var X = V3(1, 0, 0), Y = V3(0, 1, 0), Z = V3(0, 0, 1)
    var M = matrix_identity_double3x3
    var invM = matrix_identity_double3x3
    var detM = 1.0

    mutating func update() {
        let frame = M3(columns: (X, Y, Z))
        let params = M3(columns: (V3(m11, 0, 0), V3(0, m22, 0), V3(m13, 0, 1)))
        M = frame * params
        invM = M.inverse
        detM = abs(M.determinant)
    }

    func eval(_ L: V3) -> Double {
        let lo = simd_normalize(invM * L)
        let l = M * lo
        let len = simd_length(l)
        let jacobian = detM / (len * len * len)
        let D = max(0, lo.z) / Double.pi
        return magnitude * D / jacobian
    }

    func sample(_ u1: Double, _ u2: Double) -> V3 {
        let theta = acos(sqrt(u1))
        let phi = 2 * Double.pi * u2
        return simd_normalize(M * V3(sin(theta) * cos(phi), sin(theta) * sin(phi), cos(theta)))
    }
}

func computeError(_ ltc: LTC, _ V: V3, _ alpha: Double) -> Double {
    var error = 0.0
    for j in 0..<sampleCount {
        for i in 0..<sampleCount {
            let u1 = (Double(i) + 0.5) / Double(sampleCount)
            let u2 = (Double(j) + 0.5) / Double(sampleCount)
            do {   // importance sample the LTC
                let L = ltc.sample(u1, u2)
                let (b, pdfB) = evalBRDF(V, L, alpha)
                let l = ltc.eval(L)
                let pdfL = l / ltc.magnitude
                var e = abs(b - l)
                e = e * e * e
                error += e / (pdfL + pdfB)
            }
            do {   // importance sample the BRDF
                let L = sampleBRDF(V, alpha, u1, u2)
                let (b, pdfB) = evalBRDF(V, L, alpha)
                let l = ltc.eval(L)
                let pdfL = l / ltc.magnitude
                var e = abs(b - l)
                e = e * e * e
                error += e / (pdfL + pdfB)
            }
        }
    }
    return error / Double(sampleCount * sampleCount)
}

/// Norm, Fresnel weight and average direction of BRDF * cos.
func averageTerms(_ V: V3, _ alpha: Double) -> (norm: Double, fresnel: Double, dir: V3) {
    var norm = 0.0, fresnel = 0.0
    var dir = V3(0, 0, 0)
    for j in 0..<sampleCount {
        for i in 0..<sampleCount {
            let u1 = (Double(i) + 0.5) / Double(sampleCount)
            let u2 = (Double(j) + 0.5) / Double(sampleCount)
            let L = sampleBRDF(V, alpha, u1, u2)
            let (b, pdf) = evalBRDF(V, L, alpha)
            if pdf > 0 {
                let w = b / pdf
                let H = simd_normalize(V + L)
                norm += w
                fresnel += w * pow(1 - max(simd_dot(V, H), 0), 5)
                dir += w * L
            }
        }
    }
    let n = Double(sampleCount * sampleCount)
    dir.y = 0
    return (norm / n, fresnel / n, simd_normalize(dir))
}

// MARK: - Nelder-Mead

func nelderMead(start: [Double], delta: Double, tolerance: Double, maxIterations: Int, _ f: ([Double]) -> Double) -> [Double] {
    let dim = start.count
    var s = [[Double]](repeating: start, count: dim + 1)
    for i in 1...dim { s[i][i - 1] += delta }
    var fv = s.map(f)
    var lo = 0
    for _ in 0..<maxIterations {
        lo = 0
        var hi = 0, nh = 0
        for i in 1...dim {
            if fv[i] < fv[lo] { lo = i }
            if fv[i] > fv[hi] { nh = hi; hi = i } else if fv[i] > fv[nh] { nh = i }
        }
        let a = abs(fv[lo]), b = abs(fv[hi])
        if 2 * abs(a - b) < (a + b) * tolerance { break }
        var o = [Double](repeating: 0, count: dim)
        for i in 0...dim where i != hi { for k in 0..<dim { o[k] += s[i][k] } }
        for k in 0..<dim { o[k] /= Double(dim) }
        let r = (0..<dim).map { o[$0] + 1.0 * (o[$0] - s[hi][$0]) }
        let fr = f(r)
        if fr < fv[nh] {
            if fr < fv[lo] {
                let e = (0..<dim).map { o[$0] + 2.0 * (o[$0] - s[hi][$0]) }
                let fe = f(e)
                if fe < fr { s[hi] = e; fv[hi] = fe; continue }
            }
            s[hi] = r; fv[hi] = fr; continue
        }
        let c = (0..<dim).map { o[$0] - 0.5 * (o[$0] - s[hi][$0]) }
        let fc = f(c)
        if fc < fv[hi] { s[hi] = c; fv[hi] = fc; continue }
        for k in 0...dim where k != lo {
            for i in 0..<dim { s[k][i] = s[lo][i] + 0.5 * (s[k][i] - s[lo][i]) }
            fv[k] = f(s[k])
        }
    }
    return s[lo]
}

func fit(_ ltc: inout LTC, _ V: V3, _ alpha: Double, isotropic: Bool) {
    func apply(_ p: [Double], _ l: inout LTC) {
        let m11 = max(p[0], 1e-7), m22 = max(p[1], 1e-7)
        if isotropic { l.m11 = m11; l.m22 = m11; l.m13 = 0 } else { l.m11 = m11; l.m22 = m22; l.m13 = p[2] }
        l.update()
    }
    let base = ltc
    let best = nelderMead(start: [ltc.m11, ltc.m22, ltc.m13], delta: 0.05, tolerance: 1e-5, maxIterations: fitIterations) { p in
        var l = base
        apply(p, &l)
        return computeError(l, V, alpha)
    }
    apply(best, &ltc)
}

// MARK: - Table fitting

struct Cell {
    var M = matrix_identity_double3x3
    var magnitude = 1.0
    var fresnel = 0.0
    var ltc = LTC()
}

func viewAndAlpha(a: Int, t: Int) -> (V3, Double) {
    let x = Double(t) / Double(N - 1)
    let ct = 1 - x * x
    let theta = min(1.57, acos(ct))
    let V = V3(sin(theta), 0, cos(theta))
    let roughness = Double(a) / Double(N - 1)
    return (V, max(roughness * roughness, minAlpha))
}

var cells = [Cell](repeating: Cell(), count: N * N)
let startTime = Date()

// Phase 1: the normal-incidence column (t = 0), from rough to smooth; each fit
// starts from the previous (rougher) one. The lobe is isotropic here.
do {
    var ltc = LTC()
    for a in stride(from: N - 1, through: 0, by: -1) {
        let (V, alpha) = viewAndAlpha(a: a, t: 0)
        let avg = averageTerms(V, alpha)
        ltc.magnitude = avg.norm
        ltc.fresnel = avg.fresnel
        ltc.X = V3(1, 0, 0); ltc.Y = V3(0, 1, 0); ltc.Z = V3(0, 0, 1)
        if a == N - 1 {
            ltc.m11 = 1; ltc.m22 = 1
        } else {
            ltc.m11 = cells[a + 1].M[0][0]; ltc.m22 = cells[a + 1].M[1][1]
        }
        ltc.m13 = 0
        ltc.update()
        fit(&ltc, V, alpha, isotropic: true)
        cells[a] = Cell(M: ltc.M, magnitude: ltc.magnitude, fresnel: ltc.fresnel, ltc: ltc)
    }
}

// Phase 2: each roughness row independently, walking away from normal
// incidence; each fit starts from the previous view angle's parameters in a
// frame aligned with this cell's average BRDF direction.
let lock = NSLock()
let column0 = cells.map(\.ltc)
DispatchQueue.concurrentPerform(iterations: N) { a in
    var ltc = column0[a]
    var row: [(Int, Cell)] = []
    for t in 1..<N {
        let (V, alpha) = viewAndAlpha(a: a, t: t)
        let avg = averageTerms(V, alpha)
        ltc.magnitude = avg.norm
        ltc.fresnel = avg.fresnel
        let L = avg.dir
        ltc.X = V3(L.z, 0, -L.x); ltc.Y = V3(0, 1, 0); ltc.Z = L
        ltc.update()
        fit(&ltc, V, alpha, isotropic: false)
        row.append((a + t * N, Cell(M: ltc.M, magnitude: ltc.magnitude, fresnel: ltc.fresnel, ltc: ltc)))
    }
    lock.lock()
    for (i, c) in row { cells[i] = c }
    lock.unlock()
}
print(String(format: "fitted %d cells in %.1f s", N * N, Date().timeIntervalSince(startTime)))

// MARK: - Phase 3: refit against integrals over spherical caps

/// A cap on the sphere: its octagon (about the same solid angle, for the LTC
/// side), the BRDF integral over it and its cosine form factor (what a white
/// diffuse surface gets from it).
struct Cap { var octagon: [V3]; var brdf: Double; var cosine: Double }

func makeCaps(_ V: V3, _ alpha: Double) -> [Cap] {
    var caps: [Cap] = []
    let count = 96
    let radii = [max(0.6 * alpha, 0.02), 0.2, 0.45]
    for k in 0..<count {
        // Fibonacci directions over the upper hemisphere (z from 0.05 to 1).
        let z = 0.05 + 0.95 * (Double(k) + 0.5) / Double(count)
        let r = (1 - z * z).squareRoot(), phi = Double(k) * 2.399963229728653
        let d = V3(r * cos(phi), r * sin(phi), z)
        let t1 = simd_normalize(simd_cross(d, abs(d.z) > 0.99 ? V3(1, 0, 0) : V3(0, 0, 1))), t2 = simd_cross(d, t1)
        for rho in radii {
            // Octagon on the tangent plane at distance 1 with about the cap's solid angle.
            let tr = tan(rho) * 1.05390
            var oct: [V3] = []
            for i in 0..<8 { let a = Double(i) * .pi / 4; oct.append(d + (t1 * cos(a) + t2 * sin(a)) * tr) }
            // BRDF and cosine integrals over the cap (uniform in solid angle).
            let n = 20
            let omega = 2 * Double.pi * (1 - cos(rho))
            var b = 0.0, c = 0.0
            for j in 0..<n { for i in 0..<n {
                let ct = 1 - (1 - cos(rho)) * (Double(j) + 0.5) / Double(n)
                let st = (1 - ct * ct).squareRoot(), ph = 2 * Double.pi * (Double(i) + 0.5) / Double(n)
                let L = d * ct + (t1 * cos(ph) + t2 * sin(ph)) * st
                if L.z <= 0 { continue }
                b += evalBRDF(V, L, alpha).value
                c += L.z / Double.pi
            } }
            caps.append(Cap(octagon: oct, brdf: b * omega / Double(n * n), cosine: c * omega / Double(n * n)))
        }
    }
    return caps
}

func capError(_ ltc: LTC, _ caps: [Cap]) -> Double {
    var e = 0.0
    for c in caps {
        let l = ltc.magnitude * polygonFormFactor(c.octagon.map { ltc.invM * $0 })
        let r = (l - c.brdf) / (c.brdf + 0.5 * c.cosine + 1e-6)
        e += r * r
    }
    return e
}

do {
    let t3 = Date()
    let capIterations = Int(ProcessInfo.processInfo.environment["LTC_CAP_ITERATIONS"] ?? "") ?? 300
    let fitted = cells
    DispatchQueue.concurrentPerform(iterations: N) { a in
        // The mirror row (a = 0, alpha = 1e-5) keeps its phase 2 fit: no cap is
        // small enough to see a lobe that narrow, and the cubic error is not
        // reliable there at 32 x 32 samples (it swings by 10 orders of magnitude).
        if a == 0 { return }
        var row: [(Int, Cell)] = []
        var previous: [Double]? = nil
        for t in 0..<N {
            let (V, alpha) = viewAndAlpha(a: a, t: t)
            let caps = makeCaps(V, alpha)
            var ltc = fitted[a + t * N].ltc
            let base = ltc
            // Parameters: m11, m22, m13 and the frame's angle from the normal (in the xz plane).
            func apply(_ p: [Double], _ l: inout LTC) {
                l.m11 = max(p[0], 1e-7); l.m22 = max(p[1], 1e-7); l.m13 = p[2]
                l.Z = V3(sin(p[3]), 0, cos(p[3])); l.X = V3(l.Z.z, 0, -l.Z.x); l.Y = V3(0, 1, 0)
                l.update()
            }
            let own = [base.m11, base.m22, base.m13, atan2(base.Z.x, base.Z.z)]
            var phase2 = base
            apply(own, &phase2)
            let cap0 = max(capError(phase2, caps), 1e-12), cubic0 = max(computeError(phase2, V, alpha), 1e-30)
            // Start from the previous view angle's result or this cell's phase 2
            // fit, whichever matches the caps better.
            var start = own
            if let p = previous {
                var warm = base
                apply(p, &warm)
                if capError(warm, caps) <= capError(phase2, caps) { start = p }
            }
            func objective(_ p: [Double]) -> Double {
                var l = base
                apply(p, &l)
                return capError(l, caps) / cap0 + computeError(l, V, alpha) / cubic0
            }
            var best = nelderMead(start: start, delta: 0.05, tolerance: 1e-6, maxIterations: capIterations, objective)
            best = nelderMead(start: best, delta: 0.02, tolerance: 1e-6, maxIterations: capIterations, objective)
            apply(best, &ltc)
            previous = best
            row.append((a + t * N, Cell(M: ltc.M, magnitude: ltc.magnitude, fresnel: ltc.fresnel, ltc: ltc)))
        }
        lock.lock()
        for (i, c) in row { cells[i] = c }
        lock.unlock()
    }
    print(String(format: "cap refinement in %.1f s", Date().timeIntervalSince(t3)))
}

// MARK: - Horizon-clipped sphere table

/// Form factor of a spherical cap (half-angle sigma, centre at angle omega from
/// the normal) clipped to the upper hemisphere, divided by its unclipped
/// vector form factor length sin^2(sigma).
func clippedSphereScale(z: Double, len: Double) -> Double {
    if len <= 1e-6 { return max(z, 0) }
    let sigma = asin(sqrt(min(len, 1)))
    let omega = acos(max(-1, min(1, z)))
    let nu = 256, nphi = 512
    var clipped = 0.0
    var vec = V3(0, 0, 0)
    let c = V3(sin(omega), 0, cos(omega))
    let t1 = V3(cos(omega), 0, -sin(omega))
    let t2 = V3(0, 1, 0)
    let du = sigma / Double(nu), dphi = 2 * Double.pi / Double(nphi)
    for i in 0..<nu {
        let u = (Double(i) + 0.5) * du
        let w = sin(u) * du * dphi
        for j in 0..<nphi {
            let phi = (Double(j) + 0.5) * dphi
            let d = cos(u) * c + sin(u) * (cos(phi) * t1 + sin(phi) * t2)
            clipped += max(d.z, 0) * w
            vec += d * w
        }
    }
    let unclipped = simd_length(vec)
    return unclipped > 0 ? clipped / unclipped : max(z, 0)
}

var sphere = [Double](repeating: 0, count: N * N)
DispatchQueue.concurrentPerform(iterations: N) { j in
    var row = [Double](repeating: 0, count: N)
    for i in 0..<N {
        let z = 2 * Double(i) / Double(N - 1) - 1
        let len = Double(j) / Double(N - 1)
        row[i] = clippedSphereScale(z: z, len: len)
    }
    lock.lock()
    for i in 0..<N { sphere[i + j * N] = row[i] }
    lock.unlock()
}

// MARK: - Pack and write

var matrixData = [Float](repeating: 0, count: N * N * 4)
var amplitudeData = [Float](repeating: 0, count: N * N * 4)
var maxError = 0.0
for i in 0..<(N * N) {
    var m = cells[i].M
    // Drop the terms that are zero for an isotropic BRDF.
    m[0][1] = 0; m[1][0] = 0; m[2][1] = 0; m[1][2] = 0
    var inv = m.inverse
    let s = inv[1][1]
    inv = M3(columns: (inv[0] / s, inv[1] / s, inv[2] / s))
    matrixData[4 * i + 0] = Float(inv[0][0])
    matrixData[4 * i + 1] = Float(inv[0][2])
    matrixData[4 * i + 2] = Float(inv[2][0])
    matrixData[4 * i + 3] = Float(inv[2][2])
    amplitudeData[4 * i + 0] = Float(cells[i].magnitude)
    amplitudeData[4 * i + 1] = Float(cells[i].fresnel)
    amplitudeData[4 * i + 2] = 0
    amplitudeData[4 * i + 3] = Float(sphere[i])
    let a = i % N, t = i / N
    if t % 16 == 0 && a % 16 == 0 {
        let (V, alpha) = viewAndAlpha(a: a, t: t)
        maxError = max(maxError, computeError(cells[i].ltc, V, alpha))
    }
}
print(String(format: "sample error (max over a 4x4 subset): %.3g", maxError))
print("norm at roughness 1, normal incidence:", amplitudeData[4 * (N - 1)], " at roughness 0.5:", amplitudeData[4 * (N / 2)])

// MARK: - Optional check (LTC_CHECK=1): fitted LTC vs brute force on a polygon

/// Form factor of a polygon (vertices relative to the shading point), clipped
/// to the upper hemisphere, with exact edge integrals.
func polygonFormFactor(_ input: [V3]) -> Double {
    var clipped: [V3] = []
    for i in 0..<input.count {
        let a = input[i], b = input[(i + 1) % input.count]
        if a.z > 0 { clipped.append(a) }
        if (a.z > 0) != (b.z > 0) { clipped.append(a + (b - a) * (a.z / (a.z - b.z))) }
    }
    guard clipped.count >= 3 else { return 0 }
    var sum = 0.0
    for i in 0..<clipped.count {
        let v1 = simd_normalize(clipped[i]), v2 = simd_normalize(clipped[(i + 1) % clipped.count])
        let c = simd_cross(v1, v2)
        let s = simd_length(c)
        if s > 1e-12 { sum += acos(max(-1, min(1, simd_dot(v1, v2)))) * c.z / s }
    }
    return abs(sum) / (2 * Double.pi)
}

if ProcessInfo.processInfo.environment["LTC_CHECK"] != nil {
    var peakErrors: [Double] = [], tailErrors: [Double] = []
    func summary(_ e: [Double]) -> String {
        String(format: "mean %.3f worst %.3f", e.reduce(0, +) / Double(max(e.count, 1)), e.max() ?? 0)
    }
    for a in [16, 32, 51] {
        for t in [44, 52, 58, 63] {
            let (V, alpha) = viewAndAlpha(a: a, t: t)
            let ltc = cells[a + t * N].ltc
            let names = ["peak  ", "normal", "toV   "]
            let dirs = [V3(-V.x, 0, V.z), V3(0, 0, 1), V + V3(0, 0, 1)]
            for (k, d0) in dirs.enumerated() {
                let dir = simd_normalize(d0)
                let u = simd_normalize(simd_cross(dir, V3(0, 1, 0))), v = simd_cross(u, dir)
                let h = 0.25
                let corners = [dir - u * h - v * h, dir + u * h - v * h, dir + u * h + v * h, dir - u * h + v * h]
                var brute = 0.0
                let n = 300
                let dA = (2 * h / Double(n)) * (2 * h / Double(n))
                for j in 0..<n {
                    for i in 0..<n {
                        let q = dir + u * ((Double(i) + 0.5) / Double(n) * 2 - 1) * h + v * ((Double(j) + 0.5) / Double(n) * 2 - 1) * h
                        let d2 = simd_length_squared(q)
                        let L = q / d2.squareRoot()
                        if L.z <= 0 { continue }
                        brute += evalBRDF(V, L, alpha).value * abs(simd_dot(L, dir)) / d2 * dA
                    }
                }
                let ff = polygonFormFactor(corners.map { ltc.invM * $0 })
                let err = abs(ltc.magnitude * ff / max(brute, 1e-12) - 1)
                if k == 0 { peakErrors.append(err) } else { tailErrors.append(err) }
                print(String(format: "check u=%.2f t=%d %@: brute %.5f  ltc %.5f  ratio %.3f", Double(a) / Double(N - 1), t,
                             names[k], brute, ltc.magnitude * ff, ltc.magnitude * ff / max(brute, 1e-12)))
            }
        }
    }
    print("check summary |ratio - 1|: peak \(summary(peakErrors)); tail (normal, toV) \(summary(tailErrors))")
    exit(0)
}

func base64(_ data: [Float]) -> String {
    data.withUnsafeBytes { Data($0).base64EncodedString() }
}

let out = """
// LTCTables.swift — GENERATED by Tools/LTCFit/ltc_fit.swift. Do not edit by hand.
//
// Linearly transformed cosine fits of the GGX BRDF (BRDF.h: GGX D, height-
// correlated Smith G2, no Fresnel), 64 x 64 cells, u = perceptual roughness,
// v = sqrt(1 - cos(theta_v)). Fitted in this repository from first
// principles (see the tool for the method); nothing is downloaded.
//
//   matrix:    RGBA32Float, inverse LTC matrix terms (m00, m02, m20, m22) with m11 = 1
//   amplitude: RGBA32Float, x = BRDF norm, y = Fresnel weight, z = 0,
//              w = horizon-clipped sphere form factor scale (u = cos * 0.5 + 0.5, v = length)
//
// Both are little-endian Float32 arrays, row-major (cell u + v * 64), base64 encoded.

enum LTCTables {
    static let size = \(N)
    static let matrixBase64 = "\(base64(matrixData))"
    static let amplitudeBase64 = "\(base64(amplitudeData))"
}

"""
let outURL = URL(fileURLWithPath: "Sources/Nightfall/Passes/LTCTables.swift")
try out.write(to: outURL, atomically: true, encoding: .utf8)
print("wrote \(outURL.path)")
