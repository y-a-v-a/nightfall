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
                    let cloud = cloudOpacity(latitude: lat, point: p, seed: key)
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

    private static func cloudOpacity(latitude: Float, point: SIMD3<Float>, seed: UInt32) -> Float {
        let q = point * 2.6
        let warp = SIMD3(noise(q, seed: seed &+ 101), noise(q + SIMD3(7, 3, 11), seed: seed &+ 102),
                         noise(q + SIMD3(13, 9, 2), seed: seed &+ 103))
        // Tangential displacement curls weather systems a little, without a longitude seam or
        // polar pinch. Large systems set where cloud is; a finer field breaks it into cells
        // and streets, so the decks have ragged, translucent edges instead of painted swirls.
        let curled = point * 5.5 + simd_cross(point, warp) * 1.0 + warp * 0.4
        let systems = fractal(curled, seed: seed &+ 211, octaves: 4)
        let cells = fractal(point * 31 + warp * 1.6, seed: seed &+ 307, octaves: 5)
        let weather = systems * 0.8 + cells * 0.5
        let lat = abs(latitude)
        let itcz = 1 - smooth(3, 15, lat)
        let subtropics = smooth(12, 23, lat) * (1 - smooth(28, 38, lat))
        let stormBelt = smooth(30, 45, lat) * (1 - smooth(60, 75, lat))
        let threshold: Float = 0.005 - itcz * 0.13 + subtropics * 0.14 - stormBelt * 0.06
        let density = weather - threshold + 0.095
        return smooth(-0.04, 0.34, density) * (0.6 + 0.4 * smooth(0.1, 0.5, density))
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
