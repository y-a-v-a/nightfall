import DemoKit
import Foundation
import Nightfall
import simd

/// A field of creases, the shape of hand-crinkled foil. Each fold is a straight
/// crease: a tent (ridge or valley) whose sides are planes, faded out towards
/// the fold's ends. Summed, overlapping folds make the polyhedral facets of
/// crumpled Kapton and Mylar. Coordinates are 2D (metres on a sheet, or
/// texture units); either axis can wrap.
struct CrinkleField {
    struct Fold {
        var c: SIMD2<Float>
        var n: SIMD2<Float>      // across the crease
        var t: SIMD2<Float>      // along the crease
        var amp: Float           // height at the crease (+ ridge, − valley)
        var width: Float         // distance to where the tent's side reaches zero
        var halfLength: Float
    }

    private(set) var folds: [Fold] = []
    private var cell: Float
    private var grid: [SIMD2<Int32>: [Int32]] = [:]
    private let period: SIMD2<Float>?

    /// Folds scattered over `size` (from the origin) at `density` per m²; widths and lengths in
    /// metres; `slope` = crease height / width (facet tilt). `period` wraps both axes (textures).
    /// `sizeSkew` > 0 draws each fold's width and length together, log-uniformly over their
    /// ranges with the unit variate raised to `sizeSkew` (> 1: mostly small folds, a few big
    /// ones), so the facets between creases come in a wide range of sizes; 0 draws them
    /// uniformly and independently.
    init(size: SIMD2<Float>, density: Float, width: ClosedRange<Float>, length: ClosedRange<Float>,
         slope: ClosedRange<Float>, rng: inout ContentRNG, period: SIMD2<Float>? = nil, direction: SIMD2<Float>? = nil,
         directionBias: Float = 0, sizeSkew: Float = 0) {
        self.period = period
        cell = max(width.upperBound, length.upperBound) * 1.05
        let count = max(1, Int(size.x * size.y * density))
        // Margin so folds from outside reach the borders.
        let margin = period == nil ? cell : 0
        for _ in 0..<count {
            let c = SIMD2(rng.range(-margin, size.x + margin), rng.range(-margin, size.y + margin))
            var a = rng.range(0, .pi)
            if let d = direction, rng.chance(directionBias) {
                a = atan2(d.y, d.x) + .pi / 2 + rng.gauss() * 0.25
            }
            let t = SIMD2(cos(a), sin(a))
            var w = rng.range(width.lowerBound, width.upperBound)
            let s = rng.range(slope.lowerBound, slope.upperBound)
            let amp = (rng.chance(0.5) ? 1 : -1) * s
            var len = rng.range(length.lowerBound, length.upperBound)
            if sizeSkew > 0 {
                let k = pow(rng.unit(), sizeSkew)
                let jitter = rng.range(-0.15, 0.15)
                func logLerp(_ r: ClosedRange<Float>, _ x: Float) -> Float {
                    r.lowerBound * pow(r.upperBound / r.lowerBound, min(max(x, 0), 1))
                }
                w = logLerp(width, k)
                len = logLerp(length, k + jitter)
            }
            folds.append(Fold(c: c, n: SIMD2(-t.y, t.x), t: t, amp: amp * w, width: w, halfLength: len * 0.5))
        }
        for (i, f) in folds.enumerated() {
            let r = max(f.width, f.halfLength)
            var copies: [SIMD2<Float>] = [f.c]
            if let p = period {
                for dx in [-p.x, 0, p.x] { for dy in [-p.y, 0, p.y] where dx != 0 || dy != 0 { copies.append(f.c + SIMD2(dx, dy)) } }
            }
            for c in copies {
                let lo = SIMD2<Int32>(Int32(floor((c.x - r) / cell)), Int32(floor((c.y - r) / cell)))
                let hi = SIMD2<Int32>(Int32(floor((c.x + r) / cell)), Int32(floor((c.y + r) / cell)))
                guard hi.x >= lo.x, hi.y >= lo.y else { continue }
                for gx in lo.x...hi.x { for gy in lo.y...hi.y { grid[SIMD2(gx, gy), default: []].append(Int32(i)) } }
            }
        }
    }

    /// Height at `p`.
    func height(_ q: SIMD2<Float>) -> Float {
        var p = q
        if let per = period { p = SIMD2(p.x - per.x * floor(p.x / per.x), p.y - per.y * floor(p.y / per.y)) }
        let key = SIMD2<Int32>(Int32(floor(p.x / cell)), Int32(floor(p.y / cell)))
        guard let list = grid[key] else { return 0 }
        var h: Float = 0
        for i in list {
            let f = folds[Int(i)]
            var d = p - f.c
            if let per = period {
                d.x -= per.x * (d.x / per.x).rounded()
                d.y -= per.y * (d.y / per.y).rounded()
            }
            let across = abs(simd_dot(d, f.n))
            guard across < f.width else { continue }
            let along = abs(simd_dot(d, f.t)) / f.halfLength
            guard along < 1 else { continue }
            // Flat-topped window along the crease keeps the tent's sides planar over most of its length.
            let w = along < 0.55 ? 1 : 1 - Self.smooth((along - 0.55) / 0.45)
            h += f.amp * (1 - across / f.width) * w
        }
        return h
    }

    @inline(__always) static func smooth(_ x: Float) -> Float {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

/// The pillows of a quilted blanket (`Blanket.Style.standoff`). The blanket is held to the
/// structure at a regular staggered lattice of tie-downs (rows 0.7 × `standoff` apart, 1 ×
/// along them) and along its pinned borders, and the loft of its 25 layers pushes it out between
/// them: each tie-down pulls a dimple (a Gaussian 0.24 pitches along its row, 0.33 row spacings
/// across) into a sheet that would otherwise stand `billow` out, and the quilting stitched from
/// each tie-down to its diagonal neighbours pulls a soft valley (`stitchDepth`, `stitchWidth`),
/// so the sheet domes into diamond cushions, and comes down to the structure over the last
/// ~9 cm before a stud row and ~14 cm before a seam. The stitching itself, thread and buttons,
/// is in the quilt's texture (`LanderTextures.quiltMaps`), laid on this lattice (`lattice`).
/// (Dimples half a pitch long merged along each row into a trough: from 15 m the panel showed
/// soft horizontal bands; round dimples without stitching read as a blurred smudge.)
/// The cushions tilt sideways about as much as up and down; the night lamp, raking the panels
/// from the side, lights them as soft cushions (night hero, within a strip, linear std/mean
/// ~0.5), where the seam ramps had been steep enough to light up as lines. (A membrane solve
/// gave flat plateaus with pin-point funnels; a thick blanket bends more like a plate.) The loft varies slowly, so no two cells
/// stand out alike; the stud rows add a small scallop along the pinned borders. Coordinates are
/// sheet metres (u along the rows).
struct Pillows {
    let size: SIMD2<Float>
    private(set) var standoffs: [SIMD2<Float>] = []
    let pinned: Blanket.Edges
    let amplitude: Float
    /// A standoff's dimple radius along u and v (m): long along its row.
    let dimple: SIMD2<Float>
    let studs: Float, scallop: Float
    let seed: UInt32
    /// The lattice: standoff rows at v = `row0` + b × `rowStep` (b = 0, 1, …), the standoffs
    /// of row b at u = `phase` + (a + 0.5) × `pitch` with a whole (b even) or half (b odd).
    let row0: Float, rowStep: Float, rowCount: Int, pitch: Float, phase: Float
    /// The stitched diamonds between diagonal neighbours: how deep (a fraction of the local
    /// height) and wide (m, Gaussian radius) their valley is.
    static let stitchDepth: Float = 0.08, stitchWidth: Float = 0.03
    /// Standoffs bucketed on a grid for the lookup.
    private var cellSize: Float
    private var grid: [SIMD2<Int32>: [SIMD2<Float>]] = [:]

    init(size: SIMD2<Float>, style: Blanket.Style, pinned: Blanket.Edges, seed: UInt64) {
        self.size = size
        self.pinned = pinned
        studs = style.studs
        scallop = style.scallop
        var rng = ContentRNG(seed: seed)
        self.seed = UInt32(truncatingIfNeeded: rng.next())

        // Standoff rows across v: evenly between two pinned borders, stepping in from the pinned
        // one when the other hangs loose, centred when both do.
        let rows = Self.rows(size: size, style: style, pinned: pinned)
        row0 = rows.row0; rowStep = rows.step; rowCount = rows.count
        let s = style.standoff, step = abs(rows.step)
        let cols = max(1, Int((size.x / s).rounded()))
        let pitch = size.x / Float(cols)
        self.pitch = pitch
        let phase = rng.range(-0.15, 0.15) * pitch
        self.phase = phase
        // A manufactured blanket: the standoffs on the lattice, no jitter (the stitching between
        // them is in the quilt's texture, `LanderTextures.quiltMaps`, and must meet them).
        for r in 0..<rows.count {
            let v = rows.row0 + Float(r) * rows.step
            let shift: Float = r % 2 == 1 ? 0.5 : 0
            for k in -1...cols {
                let p = SIMD2((Float(k) + 0.5 + shift) * pitch + phase, v)
                guard p.x > 0.07, p.x < size.x - 0.07, p.y > 0.05, p.y < size.y - 0.05 else { continue }
                standoffs.append(p)
            }
        }
        let p0 = pinned.contains(.v0), p1 = pinned.contains(.v1)
        dimple = SIMD2(0.24 * pitch, 0.33 * step)
        cellSize = 3 * max(dimple.x, dimple.y)
        for p in standoffs {
            let key = SIMD2<Int32>(Int32(floor(p.x / cellSize)), Int32(floor(p.y / cellSize)))
            grid[key, default: []].append(p)
        }
        // A sheet too narrow to pillow that far stands out less.
        let span = min(size.x, size.y) * ((p0 && p1) || (!p0 && !p1) ? 1 : 2)
        amplitude = style.billow * min(1, pow(span / 0.35, 1.5))
    }

    /// The standoff rows of a sheet: evenly between two pinned borders, stepping in from the
    /// pinned one when the other hangs loose (`step` negative from the v1 border), centred when
    /// both do. Rows `row0` + b × `step`, b < `count` (0: too short to quilt).
    static func rows(size: SIMD2<Float>, style: Blanket.Style, pinned: Blanket.Edges) -> (row0: Float, step: Float, count: Int) {
        let step = style.standoff * 0.7
        let p0 = pinned.contains(.v0), p1 = pinned.contains(.v1)
        if p0 && p1 {
            let n = max(0, Int((size.y / step).rounded()) - 1)
            return (size.y / Float(n + 1), size.y / Float(n + 1), n)
        } else if p0 || p1 {
            var n = 0, t = step * 0.6
            while t <= size.y - 0.07 { n += 1; t += step }
            return p0 ? (step * 0.6, step, n) : (size.y - step * 0.6, -step, n)
        } else if size.y > 0.2 {
            let n = max(1, Int((size.y / step).rounded()))
            return (size.y * 0.5 / Float(n), size.y / Float(n), n)
        }
        return (0, step, 0)
    }

    /// Lattice coordinates of sheet point (u, v): a across the rows in pitches, b across them in
    /// row spacings; the standoffs sit at whole b, and whole a (b even) or half (b odd).
    func lattice(_ u: Float, _ v: Float) -> SIMD2<Float> {
        SIMD2((u - phase) / pitch - 0.5, (v - row0) / rowStep)
    }

    /// Distance (m) from (u, v) to the nearest stitch line: the quilting runs from each standoff
    /// to its diagonal neighbours in the rows either side, the lines a - b / 2 and a + b / 2
    /// whole, so the cushions are diamonds.
    func stitchDistance(_ u: Float, _ v: Float) -> Float {
        let l = lattice(u, v)
        let f1 = l.x - 0.5 * l.y, f2 = l.x + 0.5 * l.y
        let da = min(abs(f1 - f1.rounded()), abs(f2 - f2.rounded()))
        let step = abs(rowStep)
        return da * pitch * step / sqrt(0.25 * pitch * pitch + step * step)
    }

    /// How far a pinned border has let the sheet rise at (u, v), 0…1 (1 with none pinned).
    func borderRise(_ u: Float, _ v: Float) -> Float {
        // The stud rows (v borders) let it rise over ~9 cm; the seams (u borders) over ~14 cm, as
        // a steep ramp there tilts sideways, towards a lamp raking the panel, and lit up as a line.
        var k: Float = 1
        if pinned.contains(.u0) { k = min(k, CrinkleField.smooth(u / 0.14)) }
        if pinned.contains(.u1) { k = min(k, CrinkleField.smooth((size.x - u) / 0.14)) }
        if pinned.contains(.v0) { k = min(k, CrinkleField.smooth(v / 0.09)) }
        if pinned.contains(.v1) { k = min(k, CrinkleField.smooth((size.y - v) / 0.09)) }
        return k
    }

    /// Pillow height at (u, v): the loft less the standoffs' dimples, brought down at the pinned
    /// borders, plus the scallops between the studs (zero at each stud, `scallop` midway).
    func height(_ u: Float, _ v: Float) -> Float {
        let p = SIMD2(u, v)
        let key = SIMD2<Int32>(Int32(floor(u / cellSize)), Int32(floor(v / cellSize)))
        var pull: Float = 0
        for dx in Int32(-1)...1 {
            for dy in Int32(-1)...1 {
                guard let list = grid[SIMD2(key.x + dx, key.y + dy)] else { continue }
                for q in list {
                    let d = (p - q) / dimple
                    let r2 = simd_length_squared(d)
                    if r2 < 9 { pull += exp(-r2) }
                }
            }
        }
        let loft = 0.75 + 0.35 * Noise.fbm(u / 0.3, v / 0.3, octaves: 2, seed: seed)
        var h = amplitude * max(0.25, loft) * max(0, 1 - pull) * borderRise(u, v)
        // The stitching pulls a soft valley between the diamonds.
        if rowCount > 0 {
            let d = stitchDistance(u, v) / Self.stitchWidth
            h *= 1 - Self.stitchDepth * exp(-d * d)
        }
        guard scallop > 0 else { return h }
        func wave(_ t: Float, _ length: Float) -> Float {
            let n = max(2, Int((length / studs).rounded()))
            let pitch = (length - 0.1) / Float(n)
            let x = (t - 0.05) / pitch
            guard x > 0, x < Float(n) else { return 0.5 }
            return pow(abs(sin(.pi * x)), 0.7)
        }
        for (on, d, t, length) in [(pinned.contains(.v0), v, u, size.x), (pinned.contains(.v1), size.y - v, u, size.x),
                                   (pinned.contains(.u0), u, v, size.y), (pinned.contains(.u1), size.x - u, v, size.y)] where on && d < 0.1 {
            h += scallop * wave(t, length) * exp(-d / 0.03) * min(1, d / 0.006)
        }
        return h
    }
}

/// A bundle of black blanket wrapped round a fitting and taped (`LanderKit.bundle`): a rounded box
/// (superellipsoid, exponent 5-6.5) of its own proportions, leaning a little to one side, pressed
/// flat on 4-6 sides where it lies against the structure or was pressed by hand (planes cutting
/// 16-34 % into it, blended over ~1.5 cm), with 3-5 low fold lines across it (soft tent creases,
/// ridges and valleys) and the faintest crumple. (Rounder boxes with deeper folds and crumple, in
/// plain film, read in the earthrise's close-up as lumpy bin bags; at exponent 3.6-4.6, leaning
/// 4-9 cm, with 5-10 mm folds, they still read as bags in the hero.) The sheet over it runs u
/// round its girth (0…`size.x`) and v from the bottom pole to the top (0…`size.y`).
struct BlanketBundle {
    let centre: SIMD3<Float>
    let axes: (x: SIMD3<Float>, y: SIMD3<Float>, z: SIMD3<Float>)
    let radii: SIMD3<Float>
    let size: SIMD2<Float>
    /// Where the tape belt runs (fraction of v) and the tape strip over it (fraction of u).
    let belt: Float, strip: Float
    let tapeWidth: Float = 0.018
    private let exponent: Float
    private let lean: SIMD3<Float>
    private let planes: [(n: SIMD3<Float>, d: Float)]
    private let folds: [(m: SIMD3<Float>, e: SIMD3<Float>, halfAngle: Float, width: Float, amp: Float)]
    private let seed: UInt32
    /// How far the tape belt pulls the girth in (m), and how many gathers it makes round it.
    private let cinch: Float, gathers: Int

    init(centre: SIMD3<Float>, radii r: SIMD3<Float>, axis: SIMD3<Float>, seed: UInt64) {
        var rng = ContentRNG(seed: seed | 1)
        self.centre = centre
        let z = simd_normalize(axis)
        let (x0, y0) = Shapes.basis(z)
        let spin = rng.range(0, 2 * .pi)
        let x = x0 * cos(spin) + y0 * sin(spin), y = simd_cross(z, x)
        axes = (x, y, z)
        radii = r * SIMD3(rng.range(0.9, 1.1), rng.range(0.85, 1.05), rng.range(0.85, 1.0))
        exponent = rng.range(4.5, 5.5)
        let la = rng.range(0, 2 * .pi)
        lean = SIMD3(cos(la), sin(la), rng.range(-0.3, 0.3)) * rng.range(0.02, 0.05)
        var ps: [(n: SIMD3<Float>, d: Float)] = []
        for _ in 0..<(4 + rng.int(3)) {
            // Mostly round the sides and over the top; the bottom sits in the structure.
            let a = rng.range(0, 2 * .pi), el = rng.range(-0.35, 0.95)
            let n = simd_normalize(SIMD3(cos(a) * cos(el), sin(a) * cos(el), sin(el)))
            ps.append((n, rng.range(0.66, 0.84)))
        }
        planes = ps
        var fs: [(m: SIMD3<Float>, e: SIMD3<Float>, halfAngle: Float, width: Float, amp: Float)] = []
        for _ in 0..<(3 + rng.int(3)) {
            let e = simd_normalize(SIMD3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-0.4, 1)))
            var m = simd_cross(e, simd_normalize(SIMD3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 1))))
            if simd_length_squared(m) < 1e-4 { m = Shapes.basis(e).0 }
            m = simd_normalize(m)
            fs.append((m, e, rng.range(0.5, 1.2), rng.range(0.1, 0.2), (rng.chance(0.6) ? 1 : -1) * rng.range(0.003, 0.006)))
        }
        // Creases: narrower folds pressed in where the blanket was bunched up and tied, most of
        // them radiating from the neck. (With the broad folds alone the bundle was a smooth
        // stuffed pillow.)
        for _ in 0..<(3 + rng.int(3)) {
            let e = simd_normalize(SIMD3(rng.range(-1, 1), rng.range(-1, 1), rng.range(-1, 0.2)))
            var m = simd_cross(e, SIMD3(0, 0, 1))
            if simd_length_squared(m) < 1e-4 { m = Shapes.basis(e).0 }
            m = simd_normalize(m)
            let tilt = rng.range(-0.5, 0.5)
            m = simd_normalize(m + simd_cross(e, m) * tilt)
            fs.append((m, e, rng.range(0.35, 0.8), rng.range(0.04, 0.07), (rng.chance(0.8) ? -1 : 1) * rng.range(0.003, 0.006)))
        }
        folds = fs
        // Tied low round its neck with a narrow tape, not belted round the middle: a belt across the
        // girth halved it into two buns (a burger, earthrise).
        belt = rng.range(0.3, 0.38)
        strip = rng.unit()
        self.seed = UInt32(truncatingIfNeeded: rng.next())
        cinch = rng.range(0.016, 0.026)
        gathers = 11 + rng.int(6)
        let rm = max(radii.x, radii.y)
        size = SIMD2(2 * .pi * rm, .pi * radii.z)
    }

    /// The direction (local axes) of sheet point (u, v).
    func direction(_ u: Float, _ v: Float) -> SIMD3<Float> {
        let th = u / size.x * 2 * .pi, ph = min(max(v / size.y, 0), 1) * .pi
        return SIMD3(cos(th) * sin(ph), sin(th) * sin(ph), -cos(ph))
    }

    /// Distance from the centre along local direction `d` (unit).
    func radius(_ d: SIMD3<Float>) -> Float {
        let p = exponent
        let q = pow(abs(d.x) / radii.x, p) + pow(abs(d.y) / radii.y, p) + pow(abs(d.z) / radii.z, p)
        var r = pow(max(q, 1e-12), -1 / p) * (1 + simd_dot(d, lean))
        // Pressed flat: each plane at `d` × its own radius cuts the box, blended over ~1.5 cm.
        for pl in planes {
            let c = simd_dot(pl.n, d)
            guard c > 0.05 else { continue }
            let t = pl.d * (pow(max(pow(abs(pl.n.x) / radii.x, p) + pow(abs(pl.n.y) / radii.y, p) + pow(abs(pl.n.z) / radii.z, p), 1e-12),
                                -1 / p)) / c
            let k: Float = 0.012
            let h = max(k - abs(r - t), 0) / k
            r = min(r, t) - h * h * k / 4
        }
        // Fold lines: soft tents across the bundle, faded towards their ends.
        for f in folds {
            let s = simd_dot(d, f.m)
            guard abs(s) < f.width else { continue }
            let onPlane = d - f.m * s
            let l = simd_length(onPlane)
            guard l > 1e-4 else { continue }
            let along = acos(min(max(simd_dot(onPlane / l, f.e), -1), 1)) / f.halfAngle
            guard along < 1 else { continue }
            let w = along < 0.5 ? 1 : 1 - CrinkleField.smooth((along - 0.5) / 0.5)
            r += f.amp * (1 - abs(s) / f.width) * w
        }
        // The tape belt cinches the girth in, and the blanket gathers in short creases either side.
        let frac = acos(min(max(-d.z, -1), 1)) / .pi
        let near = (frac - belt) / 0.05
        let th = atan2(d.y, d.x)
        let gather = pow(abs(sin(th * Float(gathers) * 0.5 + 0.8 * Noise.fbm(th * 1.7, 0.3, octaves: 2, seed: seed &+ 3))), 0.6)
        r -= cinch * exp(-near * near)
        r += 0.006 * gather * exp(-abs(frac - belt) / 0.09) * min(1, abs(near))
        // Faintly lumpy. (3 mm with eight creases left no flat side 3 cm across: the creases make
        // the bunching now, and the sides stay taut between them.)
        r += 0.001 * Noise.fbm(d.x * 3 + d.z, d.y * 3 - d.z * 2, octaves: 3, seed: seed)
        return r
    }

    /// The point of the bundle's surface at sheet (u, v).
    func point(_ u: Float, _ v: Float) -> SIMD3<Float> {
        let d = direction(u, v)
        let p = d * radius(d)
        return centre + axes.x * p.x + axes.y * p.y + axes.z * p.z
    }

    /// The surface as a sheet base, lifted `out` along its normal (finite differences; the
    /// radial direction at the poles).
    func surface(out: Float) -> Blanket.Base {
        let me = self
        return { u, v in
            let p = me.point(u, v)
            let e: Float = 0.004
            let du = me.point(u + e, v) - me.point(u - e, v)
            let dv = me.point(u, min(v + e, me.size.y)) - me.point(u, max(v - e, 0))
            var n = simd_cross(du, dv)
            let radial = p - me.centre
            if simd_length_squared(n) < 1e-12 { n = radial }
            n = simd_normalize(n)
            if simd_dot(n, radial) < 0 { n = -n }
            return (p + n * out, n)
        }
    }
}

/// Builds crinkled blanket geometry: sheets over a parametric base surface,
/// displaced along its normal by creases, billows and lifted edges, and
/// flat-shaded so every facet catches the sun on its own.
enum Blanket {
    /// How a sheet is crinkled.
    struct Style {
        var density: Float = 70
        var width: ClosedRange<Float> = 0.04...0.13
        var length: ClosedRange<Float> = 0.10...0.34
        var slope: ClosedRange<Float> = 0.18...0.42
        /// Pillow height in the middle of the sheet (m) and its low-frequency lumps.
        var billow: Float = 0.025
        var lumps: Float = 0.012
        var lumpScale: Float = 0.35
        /// How far from a border the displacement is pinned down (taped seams).
        var pin: Float = 0.05
        /// Displacement left at a pinned border.
        var borderLift: Float = 0.004
        /// Grid spacing of the mesh.
        var cell: Float = 0.025
        /// Grid spacing along u if finer than `cell` (round a tube: a smooth outline without
        /// a dense mesh along it).
        var cellU: Float? = nil
        /// Random per-facet brightness variation (± fraction).
        var facetTint: Float = 0.10
        /// uv units per metre (texture repeat = 1 / scale metres).
        var uvScale: Float = 2
        /// Each sheet (not a tube's wrap) turns its uvs by up to this much (radians) either way, so
        /// a texture with a grain (the films' wrinkles) runs a little differently on every panel.
        var uvTwist: Float = 0
        /// Each sheet (not a tube's wrap) scales its uvs by up to e^±this, so the texture's crinkle
        /// is finer on one panel and coarser on the next (the films were crumpled by hand, sheet by
        /// sheet).
        var uvScaleJitter: Float = 0

        /// Crease direction preference: creases run along this (u, v) direction with probability `creaseBias`.
        var creaseAlong: SIMD2<Float>? = nil
        var creaseBias: Float = 0
        /// Fold size distribution (see `CrinkleField.init`): 0 = uniform.
        var sizeSkew: Float = 0
        /// Shared, averaged vertex normals instead of one flat normal per facet: the thick black
        /// blanket bends in soft folds (its normal map carries the wrinkles), where flat facets
        /// showed as triangular wedges in the highlights. Per-vertex tint variation then.
        var smooth = false
        /// Quilting (> 0): the blanket is held off the structure by standoffs on a staggered lattice
        /// this far apart (m) and by stud rows along its pinned borders, and the insulation's loft
        /// pushes it out between them (`Pillows`): cells domed up to ~0.8 × `billow`, dimpled at
        /// every standoff, saddles between neighbouring ones. 0: one sine pillow between the borders.
        var standoff: Float = 0
        /// Stud spacing along a pinned border (m) and how far the edge lifts between two studs.
        var studs: Float = 0.14
        var scallop: Float = 0.005
        /// A free (unpinned) border's hem: its outline wanders by up to this much (m) and it waves
        /// in and out by about as much.
        var hem: Float = 0
        /// Quilted, smooth sheets: the film is this much darker (log) down in a standoff's dimple
        /// and along the seams and stud rows than on a pillow's crown, a light-independent shade
        /// so the pillows still read under a sun square on, where their tilt hardly changes the
        /// shading (and is gentle under a raking lamp, where it does).
        var pillowShade: Float = 0

        /// Hand-crinkled Kapton: facets from a few centimetres to a quarter metre between sharp
        /// creases (many small folds, a few long ones), so a panel shows broad mirror patches
        /// where one big facet catches the sun beside clusters of small glints.
        static let foil = Style(density: 56, width: 0.025...0.24, length: 0.08...0.7, slope: 0.3...0.85, billow: 0.03, lumps: 0.008,
                                cell: 0.018, facetTint: 0.05, sizeSkew: 1.7)
        /// Big glossy facets (the forward face, pad tops).
        static let glossy = Style(density: 26, width: 0.04...0.32, length: 0.12...0.9, slope: 0.3...0.75, billow: 0.04,
                                  lumps: 0.01, cell: 0.022, facetTint: 0.05, sizeSkew: 1.4)
        /// Thick black blanket: quilted, swelling under a centimetre between standoffs ~30 cm apart
        /// and its stud rows, buckled in broad soft folds where it was pressed round the structure
        /// (the normal map carries the smaller wrinkles), its loose hems wavy. (Cushions 3-5 cm
        /// deep, darkened in every dimple, read with the old buttons as tufted upholstery; at 2.6 cm
        /// and darkened by 45 % they still did in the hero close-up.)
        static let black = Style(density: 16, width: 0.1...0.3, length: 0.3...0.9, slope: 0.03...0.07, billow: 0.015,
                                 lumps: 0.006, lumpScale: 0.3, cell: 0.024, facetTint: 0.03, smooth: true,
                                 standoff: 0.3, hem: 0.012, pillowShade: 0.22)
        /// Tight wraps on struts and rods: creases mostly along the tube, segments bulging.
        static let wrap = Style(density: 60, width: 0.02...0.07, length: 0.08...0.3, slope: 0.08...0.25, billow: 0.008,
                                lumps: 0.002, lumpScale: 0.2, pin: 0.03, borderLift: 0.002, cell: 0.016,
                                creaseAlong: SIMD2(0, 1), creaseBias: 0.6)
        /// Nearly flat (tape, sheet metal under thin film).
        static let taut = Style(density: 25, width: 0.04...0.12, length: 0.1...0.3, slope: 0.03...0.08, billow: 0.003,
                                lumps: 0.002, pin: 0.02, borderLift: 0.002, cell: 0.04, facetTint: 0.04)
    }

    /// Whether `sheet` lays this sheet out as a stitched quilt (`Pillows` with standoff rows):
    /// its uvs are then the quilt's lattice, for the quilt material.
    static func isQuilt(size: SIMD2<Float>, style: Style, pinned: Edges, wrapU: Bool) -> Bool {
        style.standoff > 0 && style.billow > 0 && !wrapU && Pillows.rows(size: size, style: style, pinned: pinned).count > 0
    }

    /// A base surface: position and unit normal at (u, v) metres.
    typealias Base = (Float, Float) -> (SIMD3<Float>, SIMD3<Float>)

    /// Which borders are pinned (taped) and which hang loose and curl.
    struct Edges: OptionSet {
        let rawValue: Int
        static let u0 = Edges(rawValue: 1)
        static let u1 = Edges(rawValue: 2)
        static let v0 = Edges(rawValue: 4)
        static let v1 = Edges(rawValue: 8)
        static let all: Edges = [.u0, .u1, .v0, .v1]
    }

    /// A crinkled sheet over `base`, (u, v) ∈ [0, size.x] × [0, size.y] metres.
    /// - `pinned`: borders taped down (displacement fades to `borderLift`); others stay free.
    /// - `wrapU`: u is periodic (tubes): the crease field wraps and no seam is pinned along u.
    /// - `extra`: an additional displacement (structure under the blanket, curled flaps).
    /// - `tint`: vertex colour (linear); facets vary around it.
    static func sheet(size: SIMD2<Float>, style: Style, rng: inout ContentRNG, pinned: Edges = .all, wrapU: Bool = false,
                      tint: SIMD3<Float> = SIMD3(1, 1, 1), base: Base, extra: ((Float, Float) -> Float)? = nil,
                      tintAt: ((SIMD3<Float>) -> SIMD3<Float>)? = nil) -> MeshGeometry {
        // CrinkleField's `direction` is across the crease.
        let across = style.creaseAlong.map { SIMD2($0.y, -$0.x) }
        let field = CrinkleField(size: size, density: style.density, width: style.width, length: style.length, slope: style.slope,
                                 rng: &rng, period: wrapU ? SIMD2(size.x, 1e6) : nil, direction: across, directionBias: style.creaseBias,
                                 sizeSkew: style.sizeSkew)
        let lumpSeed = UInt32(truncatingIfNeeded: rng.next())
        let uvOffset = SIMD2(rng.range(0, 7), rng.range(0, 7))
        // (Hashed, not drawn: the stream, and so every later sheet, stays as it was.)
        let twist = wrapU ? 0 : style.uvTwist * (2 * Hash.unit(0, 0, 5, seed: UInt64(lumpSeed)) - 1)
        let jitter = wrapU ? 1 : exp(style.uvScaleJitter * (2 * Hash.unit(0, 0, 6, seed: UInt64(lumpSeed)) - 1))
        let uvTurn = simd_float2x2(SIMD2(cos(twist), sin(twist)), SIMD2(-sin(twist), cos(twist))) * jitter
        let nu = max(1, Int((size.x / min(style.cell, style.cellU ?? style.cell)).rounded(.up)))
        let nv = max(1, Int((size.y / style.cell).rounded(.up)))
        let du = size.x / Float(nu), dv = size.y / Float(nv)
        let quilt = style.standoff > 0 && style.billow > 0 && !wrapU
            ? Pillows(size: size, style: style, pinned: pinned, seed: UInt64(lumpSeed) &* 0x9E37_79B9_7F4A_7C15 &+ 0x51) : nil
        let hemSeed = lumpSeed &* 2_654_435_761 &+ 17

        /// How far a free border's hem pulls in at u (0…1 of `style.hem`): its outline wanders.
        func hemCut(_ u: Float, _ edge: Int) -> Float {
            min(max(0.5 + 0.5 * Noise.fbm(u / 0.22, Float(edge) * 7.3, octaves: 2, seed: hemSeed), 0), 1)
        }

        func displacement(_ u: Float, _ v: Float) -> Float {
            if let q = quilt { return quiltDisplacement(u, v, q) }
            return sineDisplacement(u, v)
        }

        /// The quilted blanket: the solved pillows and the stud scallops, then the folds and lumps
        /// (faded out at the pinned borders as before), and the loose hems waving in and out.
        func quiltDisplacement(_ u: Float, _ v: Float, _ q: Pillows) -> Float {
            var dist: Float = .greatestFiniteMagnitude
            if pinned.contains(.u0) { dist = min(dist, u) }
            if pinned.contains(.u1) { dist = min(dist, size.x - u) }
            if pinned.contains(.v0) { dist = min(dist, v) }
            if pinned.contains(.v1) { dist = min(dist, size.y - v) }
            let k = dist == .greatestFiniteMagnitude ? 1 : CrinkleField.smooth(dist / style.pin)
            let lump = style.lumps * Noise.fbm(u / style.lumpScale, v / style.lumpScale, octaves: 3, seed: lumpSeed)
            let crease = field.height(SIMD2(u, v))
            var d = style.borderLift + q.height(u, v) + k * (lump + crease)
            // Loose hems: a slow wave in and out over the last ~8 cm.
            if style.hem > 0 {
                for (free, t, e) in [(!pinned.contains(.v0), v, 0), (!pinned.contains(.v1), size.y - v, 1),
                                     (!pinned.contains(.u0), u, 2), (!pinned.contains(.u1), size.x - u, 3)] where free && t < 0.08 {
                    let along = e < 2 ? u : v
                    let w = min(max(Noise.fbm(along / 0.18, Float(e) * 3.1 + 11, octaves: 2, seed: hemSeed &+ 1), -1), 1)
                    d += style.hem * w * (1 - CrinkleField.smooth(t / 0.08))
                }
            }
            d = max(d, style.borderLift * 0.5)
            if let e = extra { d += e(u, v) }
            return d
        }

        func sineDisplacement(_ u: Float, _ v: Float) -> Float {
            // Pinning: distance to the nearest pinned border.
            var dist: Float = .greatestFiniteMagnitude
            if pinned.contains(.u0) && !wrapU { dist = min(dist, u) }
            if pinned.contains(.u1) && !wrapU { dist = min(dist, size.x - u) }
            if pinned.contains(.v0) { dist = min(dist, v) }
            if pinned.contains(.v1) { dist = min(dist, size.y - v) }
            let k = dist == .greatestFiniteMagnitude ? 1 : CrinkleField.smooth(dist / style.pin)
            // Pillow: rises from the pinned borders.
            let pu = wrapU ? 1 : sin(.pi * min(max(u / size.x, 0), 1))
            let pv = sin(.pi * min(max(v / size.y, 0), 1))
            var pillow = style.billow * sqrt(max(0, pu * pv))
            if !pinned.contains(.v0) || !pinned.contains(.v1) { pillow = style.billow * sqrt(max(0, pu)) * (0.6 + 0.4 * pv) }
            let lump: Float
            if wrapU {
                // Periodic round the tube: sample the noise on a circle.
                let th = u / size.x * 2 * .pi, rr = size.x / (2 * .pi) / style.lumpScale
                lump = style.lumps * Noise.fbm(v / style.lumpScale + rr * cos(th), rr * sin(th), octaves: 3, seed: lumpSeed)
            } else {
                lump = style.lumps * Noise.fbm(u / style.lumpScale, v / style.lumpScale, octaves: 3, seed: lumpSeed)
            }
            let crease = field.height(SIMD2(u, v))
            var d = style.borderLift + k * (pillow + lump + crease)
            // Creases never push the sheet into what it covers.
            d = max(d, style.borderLift * 0.5)
            if let e = extra { d += e(u, v) }
            return d
        }

        // Jittered grid positions (borders stay on the borders).
        var grid = [SIMD3<Float>](repeating: .zero, count: (nu + 1) * (nv + 1))
        var uvs = [SIMD2<Float>](repeating: .zero, count: (nu + 1) * (nv + 1))
        var normals = [SIMD3<Float>](repeating: .zero, count: (nu + 1) * (nv + 1))
        var shade = [Float](repeating: 1, count: quilt != nil && style.pillowShade > 0 ? (nu + 1) * (nv + 1) : 0)
        for j in 0...nv {
            for i in 0...nu {
                var u = Float(i) * du, v = Float(j) * dv
                let edgeU = !wrapU && (i == 0 || i == nu), edgeV = j == 0 || j == nv
                let seamU = wrapU && (i == 0 || i == nu)
                // Hash the jitter on the (wrapped) grid index so a tube's seam columns agree.
                let ii = wrapU ? i % nu : i
                if !edgeU && !seamU { u += (Hash.unit(ii, j, 1, seed: UInt64(lumpSeed)) - 0.5) * du * 0.35 }
                if !edgeV { v += (Hash.unit(ii, j, 2, seed: UInt64(lumpSeed)) - 0.5) * dv * 0.35 }
                // A loose hem's outline wanders (the rows near it follow, fading in).
                if style.hem > 0 && !wrapU {
                    let s = v / size.y
                    if !pinned.contains(.v1) { v -= style.hem * hemCut(u, 1) * pow(s, 6) }
                    if !pinned.contains(.v0) { v += style.hem * hemCut(u, 0) * pow(1 - s, 6) }
                }
                let (p, n) = base(u, v)
                let idx = j * (nu + 1) + i
                grid[idx] = p + n * displacement(u, v)
                // A quilt's texture (`LanderTextures.quiltMaps`) repeats every two pitches and two
                // rows of its lattice, so its stitching meets the standoffs.
                if let q = quilt, q.rowCount > 0 { uvs[idx] = q.lattice(u, v) * 0.5 } else { uvs[idx] = (uvTurn * SIMD2(u, v) + uvOffset) * style.uvScale }
                normals[idx] = n
                if !shade.isEmpty, let q = quilt, q.amplitude > 0 {
                    shade[idx] = exp(-style.pillowShade * (1 - min(max(q.height(u, v) / (0.8 * q.amplitude), 0), 1)))
                }
            }
        }

        if style.smooth {
            return smoothMesh(grid: grid, uvs: uvs, normals: normals, nu: nu, nv: nv, wrapU: wrapU, style: style, tint: tint,
                              seed: UInt64(lumpSeed), tintAt: tintAt, shade: shade)
        }

        var g = MeshGeometry()
        g.vertices.reserveCapacity(nu * nv * 6)
        g.indices.reserveCapacity(nu * nv * 6)
        func emit(_ a: Int, _ b: Int, _ c: Int, _ ci: Int, _ cj: Int, _ half: Int) {
            let pa = grid[a], pb = grid[b], pc = grid[c]
            var fn = simd_cross(pb - pa, pc - pa)
            let len = simd_length(fn)
            guard len > 1e-10 else { return }
            fn /= len
            let ref = normals[a] + normals[b] + normals[c]
            var order = (a, b, c)
            if simd_dot(fn, ref) < 0 { fn = -fn; order = (a, c, b) }
            // Tangent from the uv gradient of this facet.
            let (i0, i1, i2) = order
            let e1 = grid[i1] - grid[i0], e2 = grid[i2] - grid[i0]
            let d1 = uvs[i1] - uvs[i0], d2 = uvs[i2] - uvs[i0]
            let det = d1.x * d2.y - d2.x * d1.y
            var tan = abs(det) > 1e-12 ? (e1 * d2.y - e2 * d1.y) / det : SIMD3<Float>(1, 0, 0)
            tan -= fn * simd_dot(fn, tan)
            if simd_length_squared(tan) < 1e-12 { tan = Shapes.basis(fn).0 }
            tan = simd_normalize(tan)
            let bit = abs(det) > 1e-12 ? (e2 * d1.x - e1 * d2.x) / det : simd_cross(fn, tan)
            let w: Float = simd_dot(simd_cross(fn, tan), bit) < 0 ? -1 : 1
            let k = 1 + (Hash.unit(ci, cj, half, seed: UInt64(lumpSeed) &+ 7) - 0.5) * 2 * style.facetTint
            var t = tint * k
            if let f = tintAt { t *= f((grid[i0] + grid[i1] + grid[i2]) / 3) }
            let col = ColorMath.packRGBA8(SIMD4(simd_clamp(t, SIMD3(repeating: 0), SIMD3(repeating: 1)), 1))
            let base = UInt32(g.vertices.count)
            for i in [i0, i1, i2] {
                g.vertices.append(Vertex(position: grid[i], normal: fn, tangent: SIMD4(tan, w), uv0: uvs[i], color: col))
            }
            g.indices += [base, base + 1, base + 2]
        }
        for j in 0..<nv {
            for i in 0..<nu {
                let a = j * (nu + 1) + i, b = a + 1, c = a + nu + 1, d = c + 1
                // Alternate the diagonal so the facets do not line up.
                if Hash.unit(i, j, 3, seed: UInt64(lumpSeed)) < 0.5 {
                    emit(a, b, d, i, j, 0); emit(a, d, c, i, j, 1)
                } else {
                    emit(a, b, c, i, j, 0); emit(b, d, c, i, j, 1)
                }
            }
        }
        return g
    }

    /// The grid as one indexed mesh with area-weighted vertex normals (oriented with the base
    /// surface) and tangents from the uv gradient; a tube's seam columns share their normals.
    private static func smoothMesh(grid: [SIMD3<Float>], uvs: [SIMD2<Float>], normals: [SIMD3<Float>], nu: Int, nv: Int,
                                   wrapU: Bool, style: Style, tint: SIMD3<Float>, seed: UInt64,
                                   tintAt: ((SIMD3<Float>) -> SIMD3<Float>)?, shade: [Float] = []) -> MeshGeometry {
        let count = grid.count
        var vn = [SIMD3<Float>](repeating: .zero, count: count)
        var vt = [SIMD3<Float>](repeating: .zero, count: count)
        var vb = [SIMD3<Float>](repeating: .zero, count: count)
        var tris: [UInt32] = []
        tris.reserveCapacity(nu * nv * 6)
        func face(_ a: Int, _ b: Int, _ c: Int) {
            let pa = grid[a], pb = grid[b], pc = grid[c]
            var fn = simd_cross(pb - pa, pc - pa)                 // area-weighted
            guard simd_length_squared(fn) > 1e-20 else { return }
            var order = (a, b, c)
            if simd_dot(fn, normals[a] + normals[b] + normals[c]) < 0 { fn = -fn; order = (a, c, b) }
            let (i0, i1, i2) = order
            let e1 = grid[i1] - grid[i0], e2 = grid[i2] - grid[i0]
            let d1 = uvs[i1] - uvs[i0], d2 = uvs[i2] - uvs[i0]
            let det = d1.x * d2.y - d2.x * d1.y
            if abs(det) > 1e-12 {
                let t = (e1 * d2.y - e2 * d1.y) / det, bt = (e2 * d1.x - e1 * d2.x) / det
                for i in [i0, i1, i2] { vt[i] += t; vb[i] += bt }
            }
            for i in [i0, i1, i2] { vn[i] += fn }
            tris += [UInt32(i0), UInt32(i1), UInt32(i2)]
        }
        for j in 0..<nv {
            for i in 0..<nu {
                let a = j * (nu + 1) + i, b = a + 1, c = a + nu + 1, d = c + 1
                if Hash.unit(i, j, 3, seed: seed) < 0.5 {
                    face(a, b, d); face(a, d, c)
                } else {
                    face(a, b, c); face(b, d, c)
                }
            }
        }
        if wrapU {
            for j in 0...nv {
                let a = j * (nu + 1), b = a + nu
                let n = vn[a] + vn[b], t = vt[a] + vt[b], bt = vb[a] + vb[b]
                vn[a] = n; vn[b] = n; vt[a] = t; vt[b] = t; vb[a] = bt; vb[b] = bt
            }
        }
        var g = MeshGeometry()
        g.vertices.reserveCapacity(count)
        for i in 0..<count {
            var n = vn[i]
            n = simd_length_squared(n) > 1e-24 ? simd_normalize(n) : normals[i]
            var t = vt[i] - n * simd_dot(n, vt[i])
            if simd_length_squared(t) < 1e-12 { t = Shapes.basis(n).0 }
            t = simd_normalize(t)
            let w: Float = simd_dot(simd_cross(n, t), vb[i]) < 0 ? -1 : 1
            let jj = i / (nu + 1), ii = wrapU ? (i % (nu + 1)) % nu : i % (nu + 1)
            let k = 1 + (Hash.unit(ii, jj, 4, seed: seed &+ 7) - 0.5) * 2 * style.facetTint
            var c = tint * k
            if !shade.isEmpty { c *= shade[i] }
            if let f = tintAt { c *= f(grid[i]) }
            let col = ColorMath.packRGBA8(SIMD4(simd_clamp(c, SIMD3(repeating: 0), SIMD3(repeating: 1)), 1))
            g.vertices.append(Vertex(position: grid[i], normal: n, tangent: SIMD4(t, w), uv0: uvs[i], color: col))
        }
        g.indices = tris
        return g
    }

    // MARK: Base surfaces

    /// A planar rectangle: origin corner, unit axes along u and v; the normal is cross(u, v).
    static func plane(origin: SIMD3<Float>, u: SIMD3<Float>, v: SIMD3<Float>) -> Base {
        let n = simd_normalize(simd_cross(u, v))
        return { a, b in (origin + u * a + v * b, n) }
    }

    /// A bilinear patch through four corners (p00 at u = v = 0, p10 at u = size.x, …),
    /// normal from the corner order. Used for the octagon faces and trapezoids.
    static func quadPatch(_ p00: SIMD3<Float>, _ p10: SIMD3<Float>, _ p01: SIMD3<Float>, _ p11: SIMD3<Float>,
                          size: SIMD2<Float>) -> Base {
        return { a, b in
            let s = a / size.x, t = b / size.y
            let p = (p00 * (1 - s) + p10 * s) * (1 - t) + (p01 * (1 - s) + p11 * s) * t
            let du = (p10 - p00) * (1 - t) + (p11 - p01) * t
            let dv = (p01 - p00) * (1 - s) + (p11 - p10) * s
            return (p, simd_normalize(simd_cross(du, dv)))
        }
    }

    /// A tube along a path segment from `a` to `b`: u = arc length round the tube (0 … 2πr),
    /// v = distance along the axis. `radius(v)` may vary along it.
    static func tube(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: @escaping (Float) -> Float) -> (Base, SIMD2<Float>) {
        let axis = b - a
        let len = simd_length(axis)
        let z = axis / max(len, 1e-6)
        var x = simd_cross(z, SIMD3(0, 1, 0))
        if simd_length_squared(x) < 1e-6 { x = simd_cross(z, SIMD3(1, 0, 0)) }
        x = simd_normalize(x)
        let y = simd_cross(z, x)
        let r0 = radius(0)
        let circumference = 2 * .pi * r0
        let base: Base = { u, v in
            let th = u / circumference * 2 * .pi
            let n = x * cos(th) + y * sin(th)
            return (a + z * v + n * radius(v), n)
        }
        return (base, SIMD2(circumference, len))
    }

    /// A crinkled foil wrap round a straight tube, with the wrap pinned at both ends.
    static func wrap(from a: SIMD3<Float>, to b: SIMD3<Float>, radius: Float, style: Style = .wrap, tint: SIMD3<Float>,
                     rng: inout ContentRNG, bulge: Float = 0.006, pinnedEnds: Bool = true) -> MeshGeometry {
        let (base, size) = tube(from: a, to: b, radius: { _ in radius })
        var s = style
        s.billow = bulge
        // Keep at least ~10 facets round small tubes.
        s.cell = min(style.cell, size.x / 10)
        // ... and at least 24 round, for a round outline close up (13 facets round the black
        // secondary struts read as low-poly beside the plaque).
        s.cellU = min(s.cell, size.x / 24)
        return sheet(size: size, style: s, rng: &rng, pinned: pinnedEnds ? [.v0, .v1] : [], wrapU: true, tint: tint, base: base)
    }
}
