import DemoKit
import Foundation
import Nightfall
import simd

/// A small geographic atlas with spherical weather and surface detail.
enum EarthTexture {
    /// Equirectangular albedo of the Earth, RGBA8 sRGB, `width` x `width/2`.
    /// u = 0 is longitude 180° W, u = 1 is 180° E (u = 0.5 is Greenwich); v = 0 is the north pole.
    static func make(width: Int = 2048, seed: UInt64 = 1969) -> TextureAsset {
        TextureAsset(name: "Earth albedo", width: width, height: width / 2,
                     pixels: pixels(width: width, seed: seed))
    }

    /// True where there is land at (latitude, longitude) in degrees (north and east positive).
    static func isLand(latitude: Float, longitude: Float) -> Bool {
        guard latitude.isFinite, longitude.isFinite else { return false }
        let lat = min(90, max(-90, latitude))
        let lon = wrappedLongitude(longitude)
        let p = sphere(latitude: lat, longitude: lon)
        return coast(latitude: lat, longitude: lon, point: p, seed: foldedSeed(1969)) > 0
    }

    /// The raw pixels, for tests and debug dumps.
    static func pixels(width: Int, seed: UInt64) -> [UInt8] {
        precondition(width >= 4, "Earth texture width must be at least four")
        let height = width / 2, key = foldedSeed(seed)
        // Include both meridian endpoints, so the two border columns agree even at low resolutions.
        let longitudes = (0..<width).map { Float($0) / Float(width - 1) * 360 - 180 }
        let sinLon = longitudes.map { sin($0 * .pi / 180) }
        let cosLon = longitudes.map { cos($0 * .pi / 180) }
        var result = [UInt8](repeating: 255, count: width * height * 4)
        result.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            DispatchQueue.concurrentPerform(iterations: height) { y in
                let lat = 90 - Float(y) / Float(height - 1) * 180
                let phi = lat * .pi / 180, radius = max(0, cos(phi))
                for x in 0..<width {
                    let p = SIMD3(radius * cosLon[x], sin(phi), radius * sinLon[x])
                    let distance = coast(latitude: lat, longitude: longitudes[x], point: p, seed: key)
                    let surface = surfaceColor(latitude: lat, longitude: longitudes[x], point: p,
                                               distance: distance, seed: key)
                    let cloud = cloudOpacity(latitude: lat, point: p, inland: distance, seed: key)
                    let color = mix(surface, SIMD3(0.7, 0.72, 0.74), cloud)
                    let i = (y * width + x) * 4
                    for c in 0..<3 {
                        let index = Int(min(1, max(0, color[c])) * 4095 + 0.5)
                        base[i + c] = srgb[index]
                    }
                }
            }
        }
        return result
    }

    // Cell centres: 87.5° N to 87.5° S, 177.5° W to 177.5° E; # is land.
    // Five degrees per character. Small islands are deliberately enlarged to survive filtering.
    private static let atlas = """
    ........................................................................
    .......................########.........................................
    ............#########.##########......###.............####..............
    ##........#############.########.......###....###.....###########...####
    #..####################..########.....##################################
    ..###############..####...##...##....##################################.
    ....#####.#######...####...........##################################...
    ..........##############..........##.############################..#....
    ...........#######..####...........#############################........
    ...........###########............###.########################..#.......
    ............#########.............##..#.#####################..#........
    .............######...............##########################..#.........
    .............###...#.............##########################..#..........
    ..............##...###...........#####################..##..#...........
    ...............##.#..##..........###########.##....##...##..#...........
    ..................##.###.........############......#....##..#...........
    ...................#######.......############.......#..#..##.#..........
    ....................######............#######...........#.##.#..........
    ....................#######..........#######............#.##..####......
    ....................#########.........######.............##.#.####......
    ....................#########..........#####.#................###.......
    .....................#######...........####..#...............####.......
    ......................######...........####..#.............#######......
    ......................#####............####................########.....
    ......................####.............###.................########.....
    .....................####.......................................##.....#
    .....................###.........................................#....#.
    .....................##..............................................#..
    .....................##.................................................
    ........................................................................
    .......................##...............................................
    ......................##..........################....##############....
    ....................#####.......######################################..
    ......##################........####################################....
    ....##################################################################..
    ########################################################################
    """

    /// Signed distance in atlas cells, periodic in longitude, positive inland.
    private static let field: [Float] = {
        let rows = atlas.split(separator: "\n").map { Array($0.utf8) }
        precondition(rows.count == 36 && rows.allSatisfy { $0.count == 72 })
        let land = rows.flatMap { $0 }.map { $0 == 35 }
        return (0..<land.count).map { i in
            let x = i % 72, y = i / 72
            var nearest: Float = 16
            for yy in max(0, y - 4)...min(35, y + 4) {
                for dx in -4...4 {
                    let xx = (x + dx + 72) % 72
                    if land[yy * 72 + xx] != land[i] {
                        nearest = min(nearest, Float(dx * dx + (yy - y) * (yy - y)))
                    }
                }
            }
            return (sqrt(nearest) - 0.5) * (land[i] ? 1 : -1)
        }
    }()

    private static let srgb: [UInt8] = (0..<4096).map {
        UInt8(ColorMath.linearToSrgb(Float($0) / 4095) * 255 + 0.5)
    }

    private static func wrappedLongitude(_ longitude: Float) -> Float {
        let value = longitude.truncatingRemainder(dividingBy: 360)
        return value < -180 ? value + 360 : (value >= 180 ? value - 360 : value)
    }

    private static func sphere(latitude: Float, longitude: Float) -> SIMD3<Float> {
        let lat = latitude * .pi / 180, lon = longitude * .pi / 180
        let radius = max(0, cos(lat))
        return SIMD3(radius * cos(lon), sin(lat), radius * sin(lon))
    }

    private static func coast(latitude: Float, longitude: Float, point: SIMD3<Float>, seed: UInt32) -> Float {
        let x = (wrappedLongitude(longitude) + 180) / 5 - 0.5
        let y = min(35, max(0, (90 - latitude) / 5 - 0.5))
        let ix = Int(floor(x)), iy = Int(y), tx = x - floor(x), ty = y - Float(iy)
        let x0 = (ix + 72) % 72, x1 = (ix + 73) % 72, y1 = min(35, iy + 1)
        let a = mix(field[iy * 72 + x0], field[iy * 72 + x1], tx)
        let b = mix(field[y1 * 72 + x0], field[y1 * 72 + x1], tx)
        let d = mix(a, b, ty)
        return abs(d) < 0.5 ? d + fractal(point * 85, seed: seed, octaves: 3) * 0.22 : d
    }

    /// Linear reflectances; conversion to sRGB happens only when storing bytes.
    private static func surfaceColor(latitude: Float, longitude: Float, point: SIMD3<Float>,
                                     distance: Float, seed: UInt32) -> SIMD3<Float> {
        let lat = abs(latitude)
        let detail = fractal(point * 24, seed: seed &+ 19, octaves: 3)
        var color: SIMD3<Float>
        if distance <= 0 {
            let shelf = 1 - smooth(0, 0.9, -distance)
            color = mix(SIMD3(0.006, 0.022, 0.060), SIMD3(0.014, 0.065, 0.095), shelf)
            let ice = smooth(71, 83, lat + detail * 5)
            color = mix(color, SIMD3(0.65, 0.71, 0.74), ice)
        } else {
            let temperate = smooth(12, 45, lat)
            color = mix(SIMD3(0.025, 0.095, 0.032), SIMD3(0.10, 0.13, 0.065), temperate)
            // Dry belts are regional, leaving India, SE Asia and coastal forests green.
            let sahara = smooth(-20, -8, longitude) * (1 - smooth(45, 60, longitude))
                * smooth(10, 18, latitude) * (1 - smooth(30, 36, latitude))
            let australia = smooth(112, 122, longitude) * (1 - smooth(140, 153, longitude))
                * smooth(-36, -28, latitude) * (1 - smooth(-19, -12, latitude))
            let southwest = smooth(-120, -113, longitude) * (1 - smooth(-105, -98, longitude))
                * smooth(25, 30, latitude) * (1 - smooth(37, 42, latitude))
            let desert = min(1, max(sahara, max(australia, southwest)) + detail * 0.18)
            color = mix(color, SIMD3(0.38, 0.27, 0.13), desert)
            color = mix(color, SIMD3(0.17, 0.16, 0.12), smooth(51, 70, lat))
            color *= 1 + detail * 0.3
            let greenland = smooth(-65, -50, longitude) * (1 - smooth(-30, -18, longitude))
                * smooth(58, 68, latitude)
            let ice = max(greenland, latitude < 0 ? smooth(64, 74, lat) : smooth(73, 82, lat))
            color = mix(color, SIMD3(0.78, 0.82, 0.84), ice)
        }
        return color
    }

    /// A weather system: a low with its cloud, placed in the frame of `sphere`.
    ///
    /// A mid-latitude depression is a comma: a long frontal band trailing equatorward and west from
    /// the low, wound into a spiral head round the centre by the low's turning, and a broad cloud
    /// shield ahead of it, poleward and east. A tropical cyclone is a tight bright disc with spiral
    /// arms and an eye.
    private struct Cyclone {
        var centre: SIMD3<Float>
        /// Unit vectors east and north at the centre.
        var east: SIMD3<Float>
        var north: SIMD3<Float>
        /// Angular radius of the head (radians); every other size is in these radii.
        var radius: Float
        /// How far the centre is wound (radians, signed: `sphere` is a mirror, so the northern,
        /// anticlockwise lows turn negative here).
        var twist: Float
        /// +1 north, −1 south.
        var hemisphere: Float
        /// Length of the trailing front (radii) and how much it curves.
        var tail: Float
        var bend: Float
        var tropical: Bool
    }

    /// The weather of a July night (northern summer, southern winter). The storm tracks carry a
    /// family of depressions each, the southern one deeper and more of them; two tropical cyclones
    /// in the northern Pacific. Positions are jittered by the seed. The disc the Moon sees is the
    /// Pacific (the sub-lunar point is near 6° S, 153° W), so most of them are there.
    private static func cyclones(seed: UInt32) -> [Cyclone] {
        // (latitude, longitude, radius °, twist, tail, tropical)
        let table: [(Float, Float, Float, Float, Float, Bool)] = [
            // Northern storm track (summer: fewer and weaker).
            (52, -165, 9, 1.6, 2.6, false), (47, -128, 7, 1.3, 2.4, false), (58, -40, 8, 1.5, 2.8, false),
            (55, 150, 8, 1.4, 2.5, false), (60, 40, 7, 1.2, 2.2, false),
            // Southern storm track (winter: a depression every 50-70° of longitude).
            (-50, -170, 11, 1.9, 3.0, false), (-56, -118, 10, 1.7, 3.2, false), (-48, -72, 9, 1.6, 2.8, false),
            (-53, -15, 11, 1.8, 3.0, false), (-47, 45, 10, 1.7, 2.9, false), (-55, 100, 11, 1.9, 3.1, false),
            (-46, 148, 8, 1.5, 2.6, false),
            // Tropical cyclones: a typhoon east of the Philippines, a hurricane off Mexico.
            (17, 133, 3.4, 4.2, 0, true), (14, -114, 2.8, 3.8, 0, true),
        ]
        return table.enumerated().map { k, e in
            let j = SIMD2(noise(SIMD3(Float(k) * 3.7, 0.5, 1.5), seed: seed &+ 801), noise(SIMD3(1.5, Float(k) * 3.7, 0.5), seed: seed &+ 802))
            let lat = e.0 + j.x * (e.5 ? 2 : 4), lon = e.1 + j.y * (e.5 ? 4 : 10)
            let h: Float = lat > 0 ? 1 : -1
            let l = lon * .pi / 180, f = lat * .pi / 180
            return Cyclone(centre: sphere(latitude: lat, longitude: lon),
                           east: SIMD3(-sin(l), 0, cos(l)),
                           north: SIMD3(-sin(f) * cos(l), cos(f), -sin(f) * sin(l)),
                           radius: e.2 * .pi / 180, twist: -h * e.3, hemisphere: h, tail: e.4 * 1.25,
                           bend: 0.3 + 0.1 * j.x, tropical: e.5)
        }
    }

    private static let cycloneCache = CycloneCache()
    private final class CycloneCache: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [UInt32: [Cyclone]] = [:]
        func cyclones(_ seed: UInt32) -> [Cyclone] {
            lock.lock(); defer { lock.unlock() }
            if let v = stored[seed] { return v }
            let v = EarthTexture.cyclones(seed: seed)
            stored[seed] = v
            return v
        }
    }

    /// Rotates `p` about the axis `c` by `angle` (Rodrigues).
    @inline(__always)
    private static func rotate(_ p: SIMD3<Float>, about c: SIMD3<Float>, by angle: Float) -> SIMD3<Float> {
        let s = sin(angle), k = cos(angle)
        return p * k + simd_cross(c, p) * s + c * simd_dot(c, p) * (1 - k)
    }

    /// How much a band along the great circle from `a` to `b` covers `p`: `width` (radians) across, fading
    /// in over the first and out over the last `fade` of its length.
    @inline(__always)
    private static func band(_ p: SIMD3<Float>, from a: SIMD3<Float>, to b: SIMD3<Float>, width: Float, fade: Float = 0.15) -> Float {
        let n = simd_normalize(simd_cross(a, b))
        let across = simd_dot(p, n)
        guard abs(across) < width * 3 else { return 0 }
        let total = acos(min(1, simd_dot(a, b)))
        let along = atan2(simd_dot(simd_cross(a, p), n), simd_dot(a, p)) / total
        return exp(-pow(across / width, 2)) * smooth(-fade, fade, along) * (1 - smooth(1 - fade, 1 + fade, along))
    }

    /// Cloud cover in [0, 1], built as the weather is rather than as an even noise.
    ///
    ///   - The depressions of the storm tracks: comma clouds, a frontal band a few hundred km wide
    ///     trailing thousands of km equatorward and west, wound into a spiral head round the low, a
    ///     shield ahead; clear, cellular air behind them.
    ///   - The tropical cyclones: bright discs with spiral arms and an eye.
    ///   - The belts: the ITCZ a narrow line of convective clusters a few degrees north of the
    ///     equator, the South Pacific Convergence Zone slanting south-east from New Guinea, the
    ///     monsoon over India and South-East Asia; the subtropical highs and the deserts clear but for
    ///     trade cumulus and the stratocumulus decks off the western coasts.
    ///   - Fine cells and tufts that break every edge, so decks read as crisp shapes from afar.
    private static func cloudOpacity(latitude: Float, point: SIMD3<Float>, inland distance: Float, seed: UInt32) -> Float {
        let lat = abs(latitude)
        // The summer continents away from the monsoon have less stratiform cloud than the oceans.
        let inland = smooth(0, 2, distance)
        let lon = atan2(point.z, point.x) * 180 / .pi
        // Large, gentle warp so no band is ruler-straight.
        let w0 = point * 3.1
        let warp = SIMD3(noise(w0, seed: seed &+ 101), noise(w0 + SIMD3(7, 3, 11), seed: seed &+ 102),
                         noise(w0 + SIMD3(13, 9, 2), seed: seed &+ 103))
        let wp = simd_normalize(point + warp * 0.035)

        // Depressions and tropical cyclones. Each winds the texture it carries (`p`, the point the
        // breakup noise is read at) and lays its own cloud.
        var p = point
        var systems: Float = 0, core: Float = 0, eye: Float = 0, behind: Float = 0
        // Fronts are ragged: their edges wander and they break into segments along their length.
        let wobble = fractal(point * 11 + warp * 1.2, seed: seed &+ 701, octaves: 3)
        let breaks = noise(point * 26 + warp * 2, seed: seed &+ 702)
        for c in cycloneCache.cyclones(seed) {
            let d = simd_length(wp - c.centre)   // chord ≈ angle at these sizes
            let reach = c.tropical ? 4.5 : 1.2 + c.tail
            guard d < c.radius * reach else { continue }
            let x = d / c.radius
            // Wound hardest at the centre, less outwards: a straight band through the low becomes a
            // comma, its inner end wrapped into the head.
            let turn = c.twist * (0.75 * exp(-x * x) + 0.25 * exp(-x * x / 5))
            let q3 = rotate(wp, about: c.centre, by: turn)
            p = rotate(p, about: c.centre, by: turn)
            let u = simd_dot(q3 - c.centre, c.east) / c.radius, w = simd_dot(q3 - c.centre, c.north) / c.radius
            if c.tropical {
                // A dense disc, spiral arms out to ~3 radii, the eye.
                let theta = atan2(w, u)
                let arms = 0.5 + 0.5 * cos(2 * theta + c.hemisphere * 2.4 * log(max(x, 0.05)))
                core = max(core, exp(-x * x * 1.3))
                systems = max(systems, exp(-x * x * 1.3) * 0.9 + arms * exp(-x * x / 6) * 0.45)
                eye = max(eye, exp(-pow(d / (c.radius * 0.1), 2)))
                continue
            }
            // The trailing front: from the head, equatorward and a little west, curving east as it goes.
            let ax = SIMD2<Float>(-0.38, -0.925 * c.hemisphere)
            let along = u * ax.x + w * ax.y
            let acrossRaw = -u * ax.y + w * ax.x
            let across = acrossRaw + c.hemisphere * c.bend * along * along + wobble * 0.3
            let width = 0.27 + 0.2 * exp(-max(along, 0) * 1.2)
            let front = exp(-pow(across / width, 2)) * smooth(-0.4, 0.15, along) * (1 - smooth(c.tail * 0.55, c.tail, along)) * (1 - 0.45 * smooth(0.6, 1.6, along) * smooth(0, 0.4, breaks))
            // The head, poleward and west of the low (wound into a spiral by the turn above), and the
            // shield ahead of the warm front, poleward and east.
            let head = exp(-(pow(u + 0.15, 2) + pow(w - 0.35 * c.hemisphere, 2)) / 0.45)
            let shield = exp(-(pow(u - 0.85, 2) * 0.7 + pow(w - 0.45 * c.hemisphere, 2)) / 0.5)
            systems = max(systems, max(front, max(head * 0.95, shield * 0.7)))
            // Cold air behind the front (poleward and west of it): open cells, no deck.
            behind = max(behind, exp(-(pow(u + 1.1, 2) + pow(w + 0.3 * c.hemisphere, 2)) / 1.4) * (1 - front))
        }

        // Breakup: medium systems for the variety of real decks, cells and tufts for their texture.
        let zonal: Float = 1.4 + 1.2 * smooth(28, 45, lat) * (1 - smooth(68, 80, lat))
        let q = SIMD3(p.x, p.y * zonal, p.z)
        let masses = fractal(q * 5.5 + warp * 0.6, seed: seed &+ 211, octaves: 4)
        let cells = fractal(SIMD3(p.x, p.y * zonal * 0.8, p.z) * 38 + warp * 1.4, seed: seed &+ 307, octaves: 3)
        let fibres = fractal(SIMD3(p.x, p.y * 2.2, p.z) * 18 + warp * 0.8, seed: seed &+ 401, octaves: 3)
        let clusters = fractal(point * 9 + warp * 1.5, seed: seed &+ 601, octaves: 4) + 0.3 * masses

        // The belts (July).
        let itcz = exp(-pow((latitude - 7.5 - 3 * warp.x) / 4, 2))
        let spcz = band(wp, from: sphere(latitude: -6, longitude: 150), to: sphere(latitude: -30, longitude: -138), width: 0.055)
        func box(_ la0: Float, _ la1: Float, _ lo0: Float, _ lo1: Float) -> Float {
            smooth(la0 - 4, la0 + 2, latitude) * (1 - smooth(la1 - 2, la1 + 4, latitude))
                * smooth(lo0 - 6, lo0 + 3, lon) * (1 - smooth(lo1 - 3, lo1 + 6, lon))
        }
        let monsoon = box(8, 27, 68, 110)
        let deck = max(box(18, 34, -138, -118), max(box(-26, -6, -92, -74), box(-28, -10, -6, 12)))
        let desert = max(box(14, 33, -16, 58), max(box(-30, -18, 118, 142), box(24, 36, -118, -104)))
        let subtropics = smooth(13, 20, lat) * (1 - smooth(33, 40, lat))
        let storm = smooth(36, 46, lat) * (1 - smooth(66, 76, lat)) * (latitude < 0 ? 1.0 : 0.75)
        let polar = smooth(62, 72, lat) * (latitude < 0 ? 0.9 : 0.6)

        var weather: Float = -0.04
        // The systems, ragged inside: thin spots and brighter cores.
        weather += systems * (0.44 + 0.6 * masses + 0.05 * cells + 0.1 * fibres)
        weather += core * 0.25
        // Convective clusters: the ITCZ, the SPCZ, the monsoon.
        let convective = max(itcz, max(spcz * 0.9, monsoon * 0.8))
        weather += convective * (0.05 + 0.5 * smooth(-0.05, 0.35, clusters)) * (0.8 + 0.2 * cells)
        // Between the systems in the storm tracks: scattered masses and cirrus streaks, open cells behind fronts.
        weather += storm * (1 - inland * 0.5) * (0.0 + 0.4 * smooth(-0.05, 0.35, masses) + 0.1 * fibres) * (1 - 0.6 * systems)
        weather += behind * storm * smooth(-0.1, 0.3, masses) * 0.2
        // Trade cumulus over the subtropical oceans: from the Moon each cloud is far under a pixel, so a
        // field of them is a thin, soft veil in broad patches (drawn as cells ~170 km across, it read
        // as confetti); the stratocumulus decks off the western coasts, solid with soft breaks.
        weather += (1 - subtropics * 0.3) * (1 - inland * 0.5) * smooth(-0.1, 0.35, masses) * (0.1 + 0.04 * clusters)
        weather += deck * (0.2 + 0.16 * smooth(-0.2, 0.3, masses))
        weather -= subtropics * 0.08 + desert * 0.3
        weather += polar * (0.18 + 0.12 * masses)
        let density = weather + 0.1
        // Cloud has edges: from far off a deck ends within a few tens of kilometres, its margin
        // broken into tufts and streets, and inside it the tops are bright with only thin gaps.
        // The margin is a narrow threshold on the density, broken by fine cells (convective tops
        // ~20-60 km across, a few texels of the 4096 map), so an edge is a crisp, lumpy line and the
        // thin veils come apart into cells; a wide, smooth ramp drew every edge as a smear, and the
        // 400 mm view magnifies the map to about a texel a pixel.
        let tufts = fractal(SIMD3(p.x, p.y * zonal * 0.8, p.z) * 40 + warp * 2.2, seed: seed &+ 503, octaves: 3)
        let fine = noise(p * 110 + warp * 3, seed: seed &+ 509) * 0.65 + noise(p * 230 + warp * 5, seed: seed &+ 511) * 0.35
        let edged = density + 0.035 * tufts + 0.015 * cells + 0.045 * fine
        var cover = smooth(0.07, 0.125, edged) * (0.5 + 0.5 * smooth(0.12, 0.5, density))
        // Inside a deck: brighter tops and shadowed lanes between the cells.
        cover *= 0.92 + 0.08 * smooth(-0.5, 0.5, fine + 0.6 * cells)
        cover *= 1 - eye
        return cover
    }

    private static func foldedSeed(_ seed: UInt64) -> UInt32 {
        UInt32(truncatingIfNeeded: seed) ^ (UInt32(truncatingIfNeeded: seed >> 32) &* 0x9E37_79B9)
    }

    /// Value noise on a 3D lattice, shared by coasts, biomes and clouds.
    @inline(__always)
    private static func noise(_ p: SIMD3<Float>, seed: UInt32) -> Float {
        let f = p.rounded(.down), t = p - f
        let s = t * t * t * (t * (t * 6 - 15) + 10)
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        func value(_ dx: Int32, _ dy: Int32, _ dz: Int32) -> Float {
            var h = UInt32(bitPattern: x &+ dx) &* 0x8DA6_B343
                ^ UInt32(bitPattern: y &+ dy) &* 0xD816_3841
                ^ UInt32(bitPattern: z &+ dz) &* 0xCB1A_B31F ^ seed
            h ^= h >> 16; h = h &* 0x7FEB_352D; h ^= h >> 15
            h = h &* 0x846C_A68B; h ^= h >> 16
            return Float(h & 0xFFFF) * (2 / 65535) - 1
        }
        let a = mix(value(0, 0, 0), value(1, 0, 0), s.x)
        let b = mix(value(0, 1, 0), value(1, 1, 0), s.x)
        let c = mix(value(0, 0, 1), value(1, 0, 1), s.x)
        let d = mix(value(0, 1, 1), value(1, 1, 1), s.x)
        return mix(mix(a, b, s.y), mix(c, d, s.y), s.z)
    }

    @inline(__always)
    private static func fractal(_ point: SIMD3<Float>, seed: UInt32, octaves: Int) -> Float {
        var p = point, sum: Float = 0, amplitude: Float = 1, total: Float = 0
        for octave in 0..<octaves {
            sum += noise(p, seed: seed &+ UInt32(octave) &* 7919) * amplitude
            total += amplitude
            amplitude *= 0.5
            p = p * 2.03 + SIMD3(3.1, 1.7, 2.3)
        }
        return sum / total
    }

    @inline(__always)
    private static func mix<T: SIMD>(_ a: T, _ b: T, _ t: Float) -> T where T.Scalar == Float {
        a + (b - a) * t
    }

    @inline(__always)
    private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

    @inline(__always)
    private static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
