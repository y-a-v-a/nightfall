import Foundation
import simd

/// Road classes, brightest first.
enum RoadClass: Int, Sendable, Comparable {
    case freeway = 0, boulevard, avenue, residential
    static func < (a: RoadClass, b: RoadClass) -> Bool { a.rawValue < b.rawValue }
}

/// One road as a polyline in world XZ.
struct Road: Sendable {
    var name: String
    var cls: RoadClass
    var points: [SIMD2<Float>]
    /// 0 = houses along it, 1 = brightest shopping strip.
    var commercial: Float
    /// Lanes per direction (traffic density).
    var lanes: Int
    /// The grid domain this road belongs to (generated grid streets only emit inside it); nil = any.
    var domain: Int?
    /// Named roads and freeways may cross hillside beyond the near zone (Sunset through Bel Air).
    var allowHills: Bool
    var isNamed: Bool
}

/// A street grid with its own orientation (the true N–S grid of central LA, the
/// rotated grids of Downtown, the Westside and Century City).
struct GridDomain: Sendable {
    var name: String
    var index: Int
    /// Local frame: `u` is the grid's "east" axis, `v` its "south" axis (world XZ unit vectors).
    var origin: SIMD2<Float>
    var u: SIMD2<Float>
    var v: SIMD2<Float>
    /// Extent in local coordinates.
    var minUV: SIMD2<Float>
    var maxUV: SIMD2<Float>
    /// Latitude bands (v ranges) with their residential spacing: (v from, v to, N–S street spacing, E–W street spacing).
    var bands: [(Float, Float, Float, Float)]
    /// Arterial spacing used to fill gaps between named arterials (≈ half a mile).
    var arterialSpacing: Float

    func local(_ p: SIMD2<Float>) -> SIMD2<Float> {
        let d = p - origin
        return SIMD2(simd_dot(d, u), simd_dot(d, v))
    }

    func world(_ l: SIMD2<Float>) -> SIMD2<Float> { origin + u * l.x + v * l.y }

    func containsLocal(_ l: SIMD2<Float>) -> Bool {
        l.x >= minUV.x && l.x <= maxUV.x && l.y >= minUV.y && l.y <= maxUV.y
    }

    static func rotated(name: String, index: Int, center: SIMD2<Float>, bearingOfNorth: Float, half: SIMD2<Float>,
                        nsSpacing: Float, ewSpacing: Float, arterial: Float) -> GridDomain {
        // Local "north" points at compass bearing `bearingOfNorth`; v = −north (south), u = east = rotate north 90° clockwise.
        let b = bearingOfNorth * .pi / 180
        let north = SIMD2<Float>(sin(b), -cos(b))
        let east = SIMD2<Float>(cos(b), sin(b))
        return GridDomain(name: name, index: index, origin: center, u: east, v: -north, minUV: -half, maxUV: half,
                          bands: [(-half.y, half.y, nsSpacing, ewSpacing)], arterialSpacing: arterial)
    }
}

/// A block between consecutive streets of one domain and band (local coordinates).
struct Block: Sendable {
    var domain: Int
    var lo: SIMD2<Float>
    var hi: SIMD2<Float>
    /// Class of the street on each side: west (u = lo), east, north (v = lo), south.
    var sides: (RoadClass, RoadClass, RoadClass, RoadClass)
    /// Commercial weight of each side's street.
    var sideCommercial: SIMD4<Float>
}

/// The city's roads and blocks, generated from `CityGeo` plus the grid rules of
/// reference 4.2–4.3 (arterials every ~0.4–0.9 km, residential streets every
/// ~93–100 m north–south and ~190–240 m east–west north of 3rd St; south of 3rd St
/// the long side of the blocks turns east–west at ~90–110 m).
struct RoadNetwork: Sendable {
    var domains: [GridDomain] = []
    var roads: [Road] = []
    var blocks: [Block] = []

    static let central = 0, westside = 1, downtown = 2, centuryCity = 3

    /// Which grid domain a world point belongs to (Downtown > Century City > Westside > central).
    func domainIndex(at p: SIMD2<Float>) -> Int {
        if domains[Self.downtown].containsLocal(domains[Self.downtown].local(p)) { return Self.downtown }
        if domains[Self.centuryCity].containsLocal(domains[Self.centuryCity].local(p)) { return Self.centuryCity }
        if p.x < -5800 { return Self.westside }
        return Self.central
    }

    static func build(era1960: Bool) -> RoadNetwork {
        var net = RoadNetwork()
        let centralDomain = GridDomain(name: "central", index: central, origin: .zero, u: SIMD2(1, 0), v: SIMD2(0, 1),
                                       minUV: SIMD2(-5800, -9000), maxUV: SIMD2(51000, 56000),
                                       bands: [(-9000, 3200, 97, 210), (3200, 56000, 210, 96)], arterialSpacing: 805)
        // The Westside (Santa Monica, West LA, Mar Vista, Culver City): its grid runs ~35° counter-clockwise
        // of north [E]; a simplification of several slightly different local grids.
        var west = GridDomain.rotated(name: "westside", index: westside, center: SIMD2(-12000, 9000), bearingOfNorth: -35,
                                      half: SIMD2(9000, 9000), nsSpacing: 110, ewSpacing: 200, arterial: 820)
        west.bands = [(-9000, 9000, 110, 200)]
        // Downtown: "north–south" streets at 37.5°, numbered streets at 127.6° (reference 4.3).
        let dtla = GridDomain.rotated(name: "downtown", index: downtown, center: SIMD2(11100, 5700), bearingOfNorth: 37.5,
                                      half: SIMD2(1800, 1500), nsSpacing: 135, ewSpacing: 210, arterial: 420)
        // Century City's own layout (Avenue of the Stars etc.), ~25° counter-clockwise [E].
        let cc = GridDomain.rotated(name: "century city", index: centuryCity, center: SIMD2(-4000, 4850), bearingOfNorth: -25,
                                    half: SIMD2(650, 750), nsSpacing: 220, ewSpacing: 240, arterial: 440)
        net.domains = [centralDomain, west, dtla, cc]

        // Named roads.
        for r in CityGeo.curvedRoads {
            net.roads.append(Road(name: r.name, cls: r.cls, points: r.points, commercial: r.commercial,
                                  lanes: r.cls == .boulevard ? 3 : 2, domain: nil, allowHills: true, isNamed: true))
        }
        for (name, x, z0, z1, cls, com) in CityGeo.northSouth {
            net.roads.append(Road(name: name, cls: cls, points: [SIMD2(x, z0), SIMD2(x, z1)], commercial: com,
                                  lanes: cls == .boulevard ? 3 : (cls == .avenue ? 2 : 1), domain: nil, allowHills: false, isNamed: true))
        }
        for (name, z, x0, x1, cls, com) in CityGeo.eastWest {
            net.roads.append(Road(name: name, cls: cls, points: [SIMD2(x0, z), SIMD2(x1, z)], commercial: com,
                                  lanes: cls == .boulevard ? 3 : 2, domain: nil, allowHills: false, isNamed: true))
        }
        for f in CityGeo.freeways where !(era1960 && f.modern) {
            net.roads.append(Road(name: f.name, cls: .freeway, points: f.points, commercial: 0, lanes: f.lanesPerDirection,
                                  domain: nil, allowHills: true, isNamed: true))
        }

        // Generated grid for each domain.
        for d in net.domains {
            net.generateGrid(d)
        }
        return net
    }

    /// Positions of named arterials in a domain's local frame (central only), with their coverage ranges.
    private func namedLines(_ d: GridDomain) -> (ns: [(Float, Float, Float)], ew: [(Float, Float, Float)]) {
        guard d.index == Self.central else { return ([], []) }
        var ns: [(Float, Float, Float)] = CityGeo.northSouth.map { ($0.1, $0.2, $0.3) }
        var ew: [(Float, Float, Float)] = CityGeo.eastWest.map { ($0.1, $0.2, $0.3) }
        // Straight runs of the curved named roads count as covered lines too.
        ew += [(689, -900, 4000), (1091, -1804, 9000), (1871, -1500, 7900), (2716, -2900, 7000), (3092, -2700, 8000),
               (4059, -1250, 2409), (4621, -5800, 9500), (5368, -5800, 9500), (6764, -5800, 9200), (-495, 2000, 6500),
               (-117, 600, 6200), (265, 806, 5623), (7231, -3500, 9282)]
        ns += [(-588, 650, 7231)]
        return (ns, ew)
    }

    private mutating func generateGrid(_ d: GridDomain) {
        let named = namedLines(d)
        // Arterial positions along u (N–S streets) and v (E–W streets): named first, then fill gaps.
        func fill(_ fixed: [Float], lo: Float, hi: Float, spacing: Float) -> [Float] {
            var pts = Array(Set(fixed.filter { $0 > lo && $0 < hi })).sorted()
            pts = [lo] + pts + [hi]
            var out: [Float] = []
            for i in 0..<(pts.count - 1) {
                let a = pts[i], b = pts[i + 1]
                if i > 0 { out.append(a) }
                let n = Int(((b - a) / spacing).rounded())
                if n >= 2 { for k in 1..<n { out.append(a + (b - a) * Float(k) / Float(n)) } }
            }
            return out
        }
        let nsFixed = named.ns.map { $0.0 }
        let ewFixed = named.ew.map { $0.0 }
        let artU = fill(nsFixed, lo: d.minUV.x, hi: d.maxUV.x, spacing: d.arterialSpacing)
        let artV = fill(ewFixed, lo: d.minUV.y, hi: d.maxUV.y, spacing: d.arterialSpacing)
        let namedU = Set(nsFixed), namedV = Set(ewFixed)

        // Generic arterials (the half-mile fill): alternate boulevard/avenue.
        for (i, u) in artU.enumerated() where !namedU.contains(u) {
            let cls: RoadClass = i % 2 == 0 ? .boulevard : .avenue
            roads.append(Road(name: "\(d.name) N–S arterial", cls: cls,
                              points: [d.world(SIMD2(u, d.minUV.y)), d.world(SIMD2(u, d.maxUV.y))],
                              commercial: cls == .boulevard ? 0.35 : 0.2, lanes: cls == .boulevard ? 3 : 2,
                              domain: d.index, allowHills: false, isNamed: false))
        }
        for (i, v) in artV.enumerated() where !namedV.contains(v) {
            let cls: RoadClass = i % 2 == 0 ? .boulevard : .avenue
            roads.append(Road(name: "\(d.name) E–W arterial", cls: cls,
                              points: [d.world(SIMD2(d.minUV.x, v)), d.world(SIMD2(d.maxUV.x, v))],
                              commercial: cls == .boulevard ? 0.35 : 0.2, lanes: cls == .boulevard ? 3 : 2,
                              domain: d.index, allowHills: false, isNamed: false))
        }
        // Named lines with limited ranges: outside their range the line continues as a residential street.
        func complement(_ lines: [(Float, Float, Float)], _ pos: Float, lo: Float, hi: Float) -> [(Float, Float)] {
            let cover = lines.filter { $0.0 == pos }.map { ($0.1, $0.2) }.sorted { $0.0 < $1.0 }
            var out: [(Float, Float)] = []
            var cur = lo
            for (a, b) in cover {
                if a > cur + 50 { out.append((cur, min(a, hi))) }
                cur = max(cur, b)
            }
            if cur < hi - 50 { out.append((cur, hi)) }
            return out
        }

        // Residential streets, per band.
        for (b0, b1, nsSpacing, ewSpacing) in d.bands {
            // N–S residential: subdivide between arterials.
            var nsAll: [Float] = []
            for i in 0..<(artU.count - 1) {
                let a = artU[i], b = artU[i + 1]
                nsAll.append(a)
                let n = max(1, Int(((b - a) / nsSpacing).rounded()))
                for k in 1..<n { nsAll.append(a + (b - a) * Float(k) / Float(n)) }
            }
            if let last = artU.last { nsAll.append(last) }
            var ewAll: [Float] = []
            let bandArt = [b0] + artV.filter { $0 > b0 && $0 < b1 } + [b1]
            for i in 0..<(bandArt.count - 1) {
                let a = bandArt[i], b = bandArt[i + 1]
                if i > 0 { ewAll.append(a) }
                let n = max(1, Int(((b - a) / ewSpacing).rounded()))
                for k in 1..<n { ewAll.append(a + (b - a) * Float(k) / Float(n)) }
            }
            let artUSet = Set(artU), artVSet = Set(artV)
            for u in nsAll where !artUSet.contains(u) {
                roads.append(Road(name: "\(d.name) street", cls: .residential,
                                  points: [d.world(SIMD2(u, b0)), d.world(SIMD2(u, b1))], commercial: 0, lanes: 1,
                                  domain: d.index, allowHills: false, isNamed: false))
            }
            for v in ewAll where !artVSet.contains(v) {
                roads.append(Road(name: "\(d.name) street", cls: .residential,
                                  points: [d.world(SIMD2(d.minUV.x, v)), d.world(SIMD2(d.maxUV.x, v))], commercial: 0, lanes: 1,
                                  domain: d.index, allowHills: false, isNamed: false))
            }
            // Named lines' uncovered stretches become residential streets.
            for u in namedU.sorted() where u > d.minUV.x && u < d.maxUV.x {
                for (z0, z1) in complement(named.ns, u, lo: b0, hi: b1) {
                    roads.append(Road(name: "\(d.name) street", cls: .residential, points: [d.world(SIMD2(u, z0)), d.world(SIMD2(u, z1))],
                                      commercial: 0, lanes: 1, domain: d.index, allowHills: false, isNamed: false))
                }
            }
            for v in namedV.sorted() where v > b0 && v < b1 {
                for (x0, x1) in complement(named.ew, v, lo: d.minUV.x, hi: d.maxUV.x) {
                    roads.append(Road(name: "\(d.name) street", cls: .residential, points: [d.world(SIMD2(x0, v)), d.world(SIMD2(x1, v))],
                                      commercial: 0, lanes: 1, domain: d.index, allowHills: false, isNamed: false))
                }
            }
            // Blocks.
            let us = Array(Set(nsAll)).sorted()
            let vs = Array(Set([b0] + ewAll + [b1])).sorted()
            func clsU(_ u: Float) -> (RoadClass, Float) {
                artUSet.contains(u) ? ((namedU.contains(u) ? .boulevard : .avenue), namedU.contains(u) ? 0.5 : 0.3) : (.residential, 0)
            }
            func clsV(_ v: Float) -> (RoadClass, Float) {
                artVSet.contains(v) ? ((namedV.contains(v) ? .boulevard : .avenue), namedV.contains(v) ? 0.5 : 0.3) : (.residential, 0)
            }
            for i in 0..<(us.count - 1) {
                for j in 0..<(vs.count - 1) {
                    let w = clsU(us[i]), e = clsU(us[i + 1]), n = clsV(vs[j]), s = clsV(vs[j + 1])
                    blocks.append(Block(domain: d.index, lo: SIMD2(us[i], vs[j]), hi: SIMD2(us[i + 1], vs[j + 1]),
                                        sides: (w.0, e.0, n.0, s.0), sideCommercial: SIMD4(w.1, e.1, n.1, s.1)))
                }
            }
        }
    }

    /// The named road with this name.
    func road(named name: String) -> Road? { roads.first { $0.name == name } }

    /// Z of a polyline road where it crosses `x` (nil if it does not).
    static func z(of road: Road, atX x: Float) -> Float? {
        for i in 0..<(road.points.count - 1) {
            let a = road.points[i], b = road.points[i + 1]
            if (a.x - x) * (b.x - x) <= 0 && a.x != b.x {
                return a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
            }
        }
        return nil
    }
}
