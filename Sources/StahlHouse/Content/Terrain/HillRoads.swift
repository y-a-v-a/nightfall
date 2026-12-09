import DemoKit
import Foundation
import simd

/// A street in the hills near the house. `points` carry the road surface height (world Y).
struct HillRoad {
    var points: [SIMD3<Float>]
    var width: Float
    /// Has street lamps.
    var lit: Bool
    /// Carries through traffic (more cars).
    var busy: Bool = false
    var name: String

    var length: Float {
        zip(points, points.dropFirst()).reduce(0) { $0 + simd_distance(SIMD2($1.0.x, $1.0.z), SIMD2($1.1.x, $1.1.z)) }
    }
}

/// Generates the winding hill streets of the Hollywood Hills within 1.5 km of
/// the house. Streets there mostly follow the contours along spurs and
/// canyons, so they are traced as iso-height lines of the terrain (marching
/// squares), smoothed, cut into pieces and thinned. Each is a level shelf cut
/// into the slope; `RoadIndex` flattens the terrain under them.
enum HillRoads {
    static let zoneRadius: Float = 1500
    /// Keep streets this far from the Stahl House pad centre (the site has its own street).
    static let siteClearance: Float = 85
    static let siteCenter = SIMD2<Float>(-6, 9)

    static func generate(terrain: TerrainModel, seed: UInt64) -> [HillRoad] {
        // Height grid over the zone.
        let cell: Float = 8
        let lo = SIMD2<Float>(-1600, -1600)
        let nx = 401, nz = 376   // to x = 1600, z = 1400
        var h = [Float](repeating: 0, count: nx * nz)
        h.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: nz) { j in
                for i in 0..<nx {
                    base[j * nx + i] = terrain.height(lo.x + Float(i) * cell, lo.y + Float(j) * cell)
                }
            }
        }
        var roads: [HillRoad] = [woodsDrive(terrain: terrain)]
        var level: Float = 132
        var levelIndex = 0
        while level < 470 {
            let lines = contours(h, nx: nx, nz: nz, origin: lo, cell: cell, level: level)
            for (k, line) in lines.enumerated() {
                // Skip small closed loops (knolls): a street does not circle a hilltop.
                let len = polylineLength(line)
                if let a = line.first, let b = line.last, simd_distance(a, b) < 40, len < 900 { continue }
                var smooth = resample(chaikin(chaikin(chaikin(line))), spacing: 9)
                // Moving average: real hill streets do not follow every small gully.
                for _ in 0..<3 where smooth.count > 4 {
                    var s = smooth
                    for i in 2..<(smooth.count - 2) { s[i] = (smooth[i - 2] + smooth[i - 1] + smooth[i] + smooth[i + 1] + smooth[i + 2]) / 5 }
                    smooth = s
                }
                for piece in validRuns(smooth, terrain: terrain) {
                    // The curving, lit hill road at the lower right of Shulman's frame (bearing ~195–215°,
                    // 200–450 m out, on the lower slope): always kept, always lit, busier.
                    let inShulmanCorner = piece.contains { p in
                        let b = Site.bearing(of: p), r = simd_length(p)
                        return b > 195 && b < 215 && r > 200 && r < 450
                    } && level < 200
                    // Thin out: keep about half of the pieces, deterministically.
                    let keep = Hash.unit(levelIndex, k, Int(piece.count), seed: seed)
                    if keep > 0.55 && !inShulmanCorner { continue }
                    for part in split(piece, maxLength: 900) where polylineLength(part) > 140 {
                        // Smoothing moved the line slightly off its contour, so take the ground height
                        // under each point and smooth the grade along the street (gentle climbs, small cuts).
                        var pts = part.map { SIMD3($0.x, terrain.height($0.x, $0.y) + 0.12, $0.y) }
                        for _ in 0..<6 where pts.count > 6 {
                            var s = pts
                            for i in 3..<(pts.count - 3) { s[i].y = (pts[i - 3].y + pts[i - 2].y + pts[i - 1].y + pts[i].y + pts[i + 1].y + pts[i + 2].y + pts[i + 3].y) / 7 }
                            pts = s
                        }
                        let lit = inShulmanCorner || Hash.unit(levelIndex, k, 7, seed: seed) < 0.65
                        let width: Float = inShulmanCorner || Hash.unit(levelIndex, k, 9, seed: seed) < 0.3 ? 7.5 : 6.0
                        roads.append(HillRoad(points: pts, width: width, lit: lit, busy: inShulmanCorner,
                                              name: "hill.\(levelIndex).\(k)"))
                    }
                }
            }
            level += 21
            levelIndex += 1
        }
        return roads
    }

    /// Woods Drive along the north side of the house, draped on the site terrain.
    static func woodsDrive(terrain: TerrainModel) -> HillRoad {
        let pts = resample(chaikin(chaikin(TerrainModel.woodsDrive)), spacing: 4)
        var road = pts.map { p in SIMD3(p.x, terrain.height(p.x, p.y), p.y) }
        // Smooth the profile so the road does not follow small bumps.
        for _ in 0..<4 {
            var s = road
            for i in 1..<(road.count - 1) { s[i].y = (road[i - 1].y + 2 * road[i].y + road[i + 1].y) / 4 }
            road = s
        }
        return HillRoad(points: road, width: 6.5, lit: true, name: "woods-drive")
    }

    /// Parts of a contour that lie on the hillside inside the zone and clear of the site.
    static func validRuns(_ line: [SIMD2<Float>], terrain: TerrainModel) -> [[SIMD2<Float>]] {
        var runs: [[SIMD2<Float>]] = []
        var current: [SIMD2<Float>] = []
        for p in line {
            let r = simd_length(p)
            let ok = r < zoneRadius - 30 && simd_distance(p, siteCenter) > siteClearance
                && terrain.hillMask(p.x, p.y) > 0.6 && terrain.distanceIntoHills(p.x, p.y) > 90
            if ok { current.append(p) } else {
                if current.count > 1 { runs.append(current) }
                current = []
            }
        }
        if current.count > 1 { runs.append(current) }
        return runs
    }

    // MARK: Polyline helpers

    static func chaikin(_ p: [SIMD2<Float>]) -> [SIMD2<Float>] {
        guard p.count > 2 else { return p }
        var out = [p[0]]
        for i in 0..<(p.count - 1) {
            out.append(p[i] * 0.75 + p[i + 1] * 0.25)
            out.append(p[i] * 0.25 + p[i + 1] * 0.75)
        }
        out.append(p[p.count - 1])
        return out
    }

    static func polylineLength(_ p: [SIMD2<Float>]) -> Float {
        zip(p, p.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) }
    }

    static func resample(_ p: [SIMD2<Float>], spacing: Float) -> [SIMD2<Float>] {
        guard p.count > 1 else { return p }
        var out = [p[0]]
        var carry: Float = 0
        for i in 0..<(p.count - 1) {
            let a = p[i], b = p[i + 1]
            let len = simd_distance(a, b)
            guard len > 1e-4 else { continue }
            var t = spacing - carry
            while t <= len {
                out.append(a + (b - a) * (t / len))
                t += spacing
            }
            carry = len - (t - spacing)
        }
        if let last = p.last, simd_distance(out.last!, last) > spacing * 0.3 { out.append(last) }
        return out
    }

    static func split(_ p: [SIMD2<Float>], maxLength: Float) -> [[SIMD2<Float>]] {
        var parts: [[SIMD2<Float>]] = []
        var cur: [SIMD2<Float>] = []
        var len: Float = 0
        for q in p {
            if let last = cur.last { len += simd_distance(last, q) }
            cur.append(q)
            if len > maxLength {
                parts.append(cur)
                cur = [q]
                len = 0
            }
        }
        if cur.count > 1 { parts.append(cur) }
        return parts
    }

    // MARK: Marching squares

    /// Iso-lines of `level` through the height grid, chained into polylines (world XZ).
    static func contours(_ h: [Float], nx: Int, nz: Int, origin: SIMD2<Float>, cell: Float, level: Float) -> [[SIMD2<Float>]] {
        // Edge keys: horizontal edge (i,j)-(i+1,j) → 2·(j·nx+i); vertical edge (i,j)-(i,j+1) → 2·(j·nx+i)+1.
        func hKey(_ i: Int, _ j: Int) -> Int { 2 * (j * nx + i) }
        func vKey(_ i: Int, _ j: Int) -> Int { 2 * (j * nx + i) + 1 }
        func point(_ key: Int) -> SIMD2<Float> {
            let base = key / 2
            let i = base % nx, j = base / nx
            let a = h[j * nx + i]
            let (i2, j2) = key % 2 == 0 ? (i + 1, j) : (i, j + 1)
            let b = h[j2 * nx + i2]
            let t = simd_clamp((level - a) / (b - a), 0, 1)
            let pa = origin + SIMD2(Float(i), Float(j)) * cell
            let pb = origin + SIMD2(Float(i2), Float(j2)) * cell
            return pa + (pb - pa) * t
        }
        var segs: [(Int, Int)] = []
        for j in 0..<(nz - 1) {
            for i in 0..<(nx - 1) {
                var c = 0
                if h[j * nx + i] > level { c |= 1 }
                if h[j * nx + i + 1] > level { c |= 2 }
                if h[(j + 1) * nx + i + 1] > level { c |= 4 }
                if h[(j + 1) * nx + i] > level { c |= 8 }
                let e0 = hKey(i, j), e1 = vKey(i + 1, j), e2 = hKey(i, j + 1), e3 = vKey(i, j)
                switch c {
                case 1, 14: segs.append((e3, e0))
                case 2, 13: segs.append((e0, e1))
                case 3, 12: segs.append((e3, e1))
                case 4, 11: segs.append((e1, e2))
                case 6, 9: segs.append((e0, e2))
                case 7, 8: segs.append((e3, e2))
                case 5: segs.append((e3, e0)); segs.append((e1, e2))
                case 10: segs.append((e0, e1)); segs.append((e2, e3))
                default: break
                }
            }
        }
        // Chain segments through shared edge keys.
        var adjacency: [Int: [Int]] = [:]
        for (k, s) in segs.enumerated() {
            adjacency[s.0, default: []].append(k)
            adjacency[s.1, default: []].append(k)
        }
        var used = [Bool](repeating: false, count: segs.count)
        var lines: [[SIMD2<Float>]] = []
        for start in 0..<segs.count where !used[start] {
            used[start] = true
            var keys = [segs[start].0, segs[start].1]
            // Extend forward from the last key, then backward from the first.
            for direction in 0..<2 {
                var end = direction == 0 ? keys.last! : keys.first!
                while let next = adjacency[end]?.first(where: { !used[$0] }) {
                    used[next] = true
                    let s = segs[next]
                    end = s.0 == end ? s.1 : s.0
                    if direction == 0 { keys.append(end) } else { keys.insert(end, at: 0) }
                }
            }
            if keys.count >= 4 { lines.append(keys.map(point)) }
        }
        return lines
    }
}

/// Spatial index over the hill roads: distance queries and the terrain cut.
final class RoadIndex: @unchecked Sendable {
    struct Segment {
        var a: SIMD3<Float>
        var b: SIMD3<Float>
        var halfWidth: Float
    }

    let segments: [Segment]
    private let cell: Float = 24
    private var grid: [Int: [Int32]] = [:]

    init(roads: [HillRoad]) {
        var segs: [Segment] = []
        for r in roads {
            for (a, b) in zip(r.points, r.points.dropFirst()) { segs.append(Segment(a: a, b: b, halfWidth: r.width / 2)) }
        }
        segments = segs
        for (k, s) in segs.enumerated() {
            let reach = s.halfWidth + 10
            let lo = simd_min(SIMD2(s.a.x, s.a.z), SIMD2(s.b.x, s.b.z)) - reach
            let hi = simd_max(SIMD2(s.a.x, s.a.z), SIMD2(s.b.x, s.b.z)) + reach
            for gz in Int(floor(lo.y / cell))...Int(floor(hi.y / cell)) {
                for gx in Int(floor(lo.x / cell))...Int(floor(hi.x / cell)) {
                    grid[key(gx, gz), default: []].append(Int32(k))
                }
            }
        }
    }

    private func key(_ gx: Int, _ gz: Int) -> Int { (gz + 100_000) * 200_003 + (gx + 100_000) }

    /// Nearest road: horizontal distance beyond the road edge (negative on the road) and the road height there.
    func nearest(_ x: Float, _ z: Float) -> (edgeDistance: Float, height: Float)? {
        guard let list = grid[key(Int(floor(x / cell)), Int(floor(z / cell)))] else { return nil }
        var best: (Float, Float)?
        let p = SIMD2(x, z)
        for k in list {
            let s = segments[Int(k)]
            let a = SIMD2(s.a.x, s.a.z), b = SIMD2(s.b.x, s.b.z), ab = b - a
            let t = simd_clamp(simd_dot(p - a, ab) / max(simd_dot(ab, ab), 1e-6), 0, 1)
            let d = simd_distance(p, a + ab * t) - s.halfWidth
            if best == nil || d < best!.0 { best = (d, s.a.y + (s.b.y - s.a.y) * t) }
        }
        return best.map { (edgeDistance: $0.0, height: $0.1) }
    }

    /// Terrain height with the road shelves cut and filled in: flat under the road and a
    /// 1.5 m shoulder, blending back to the natural slope over 7 m.
    func adjust(_ x: Float, _ z: Float, _ h: Float) -> Float {
        guard let n = nearest(x, z) else { return h }
        let w = 1 - smoothstep(1.5, 8.5, n.edgeDistance)
        let target = n.height - 0.15
        return h + (target - h) * w
    }
}
