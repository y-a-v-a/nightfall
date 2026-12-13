import DemoKit
import Foundation
import Nightfall
import simd

/// The Earth of 21 July 1969 as the Moon saw it: geography (`EarthGeography`), the surface's
/// colours, and the weather as optical depth and cloud-top height. `make` is the plain albedo map
/// (clouds over the surface); `EarthLighting.lit` bakes the sunlit disc as Tranquility Base sees it.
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
        return coast(latitude: lat, longitude: lon, point: sphere(latitude: lat, longitude: lon), seed: foldedSeed(1969)) > 0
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
                    let s = sample(latitude: lat, longitude: longitudes[x], point: p, seed: key)
                    let a = cloudAlbedo(s.cloud.tau)
                    let color = s.surface.albedo * (1 - a) + cloudWhite * a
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

    /// What lies at one point: the surface and the cloud over it.
    struct Sample {
        var surface: Surface
        var cloud: Cloud
    }

    struct Surface {
        /// Linear diffuse albedo.
        var albedo: SIMD3<Float>
        /// Open water (0…1): where the sun glints.
        var water: Float
    }

    struct Cloud {
        /// Optical depth (visible).
        var tau: Float
        /// Height of the tops (km).
        var top: Float
    }

    /// The colour of a thick cloud's top (linear, before its albedo).
    static let cloudWhite = SIMD3<Float>(0.93, 0.94, 0.96)

    /// A cloud's albedo from its optical depth: two-stream, asymmetry 0.85 ((1 - g) τ / (2 + (1 - g) τ)).
    /// Thin veils are nearly clear, a stratocumulus deck (τ ~ 10) reflects about 40 %, a
    /// cumulonimbus top (τ ~ 80) 85 %.
    @inline(__always) static func cloudAlbedo(_ tau: Float) -> Float {
        let t = max(tau, 0) * 0.15
        return t / (2 + t)
    }

    static func sample(latitude: Float, longitude: Float, point p: SIMD3<Float>, seed key: UInt32) -> Sample {
        let distance = coast(latitude: latitude, longitude: longitude, point: p, seed: key)
        return Sample(surface: surface(latitude: latitude, longitude: longitude, point: p, distance: distance, seed: key),
                      cloud: cloud(latitude: latitude, point: p, inland: distance, seed: key))
    }

    static let srgb: [UInt8] = (0..<4096).map {
        UInt8(ColorMath.linearToSrgb(Float($0) / 4095) * 255 + 0.5)
    }

    static func wrappedLongitude(_ longitude: Float) -> Float {
        let value = longitude.truncatingRemainder(dividingBy: 360)
        return value < -180 ? value + 360 : (value >= 180 ? value - 360 : value)
    }

    static func sphere(latitude: Float, longitude: Float) -> SIMD3<Float> {
        let lat = latitude * .pi / 180, lon = longitude * .pi / 180
        let radius = max(0, cos(lat))
        return SIMD3(radius * cos(lon), sin(lat), radius * sin(lon))
    }

    /// Signed distance to the coast (km, positive inland), roughened by fractal noise within
    /// ~40 km of it: capes, bays and the odd islet at the scale of a few texels.
    static func coast(latitude: Float, longitude: Float, point: SIMD3<Float>, seed: UInt32) -> Float {
        let d = EarthGeography.distance(latitude: latitude, longitude: longitude)
        guard abs(d) < 60 else { return d }
        return d + fractal(point * 140, seed: seed, octaves: 4) * 24 + noise(point * 600, seed: seed &+ 3) * 4
    }

    // MARK: The surface

    /// A soft box in latitude and longitude (degrees), 1 inside, fading over `soft` degrees.
    @inline(__always) static func box(_ latitude: Float, _ longitude: Float, _ la0: Float, _ la1: Float, _ lo0: Float, _ lo1: Float,
                                      soft: Float = 4) -> Float {
        smooth(la0 - soft, la0 + soft, latitude) * (1 - smooth(la1 - soft, la1 + soft, latitude))
            * smooth(lo0 - soft, lo0 + soft, longitude) * (1 - smooth(lo1 - soft, lo1 + soft, longitude))
    }

    /// Linear reflectances of the ground and the sea in July, and where there is open water.
    static func surface(latitude: Float, longitude: Float, point p: SIMD3<Float>, distance: Float, seed: UInt32) -> Surface {
        let lat = abs(latitude), lon = longitude
        let detail = fractal(p * 40, seed: seed &+ 19, octaves: 4)
        let fine = fractal(p * 260, seed: seed &+ 23, octaves: 3)
        if distance <= 0 {
            // Deep water is dark and blue (the air above adds its own blue: `EarthLighting`); colder,
            // greener and darker towards the poles, paler over the shelves and reefs.
            var c = mix(SIMD3<Float>(0.006, 0.015, 0.042), SIMD3<Float>(0.008, 0.018, 0.032), smooth(30, 55, lat))
            c *= 1 + 0.12 * detail
            let shelfWidth: Float = 60 + 160 * max(box(latitude, lon, -10, 12, 99, 120), box(latitude, lon, -16, -7, 130, 142),
                                                   box(latitude, lon, 21, 27, -80, -73, soft: 1.5), box(latitude, lon, 32, 40, 118, 127))
            let shelf = 1 - smooth(0, shelfWidth, -distance)
            let tropical = 1 - smooth(25, 35, lat)
            c = mix(c, mix(SIMD3<Float>(0.020, 0.040, 0.050), SIMD3<Float>(0.030, 0.085, 0.095), tropical), shelf * (0.6 + 0.3 * detail))
            // Sea ice: in July the Antarctic pack reaches 58-64° S, the Arctic's has drawn back to
            // about 75° N, Hudson Bay's breaking up.
            let edge = latitude < 0 ? 61 + 3 * sin(longitude * .pi / 90 + 1) + 2.5 * detail : 76 + 3 * detail
            var ice = smooth(edge - 1.5, edge + 3, lat + 1.5 * fine)
            if latitude > 0 { ice = max(ice, 0.55 * box(latitude, lon, 55, 66, -95, -77, soft: 2)) }
            // Leads and floes: the pack is broken towards its edge.
            ice *= smooth(-0.45, 0.25, fine * 0.8 + detail * 0.6 + (smooth(edge, edge + 8, lat) - 0.5) * 0.8)
            c = mix(c, SIMD3(0.55, 0.60, 0.66) * (0.9 + 0.15 * detail), ice)
            return Surface(albedo: c, water: 1 - ice)
        }
        // Land. Ice sheets first: Antarctica, Greenland's interior.
        let greenland = box(latitude, lon, 60, 84, -73, -12, soft: 1)
        if latitude < -60 || greenland * smooth(15, 70, distance) > 0.5 {
            return Surface(albedo: SIMD3(0.80, 0.83, 0.87) * (0.96 + 0.05 * detail), water: 0)
        }
        // Dryness (0 wet … 1 desert): the dry belts by region, roughened.
        var dry = max(box(latitude, lon, 14, 32, -17, 60, soft: 3),                  // Sahara, Arabia
                      box(latitude, lon, -31, -19, 118, 141, soft: 5),               // Australia's deserts
                      box(latitude, lon, 30, 42, -119, -108, soft: 3) * 0.85,        // Great Basin, Mojave, Sonora
                      box(latitude, lon, 23, 32, -114, -104, soft: 2.5) * 0.8,       // north-west Mexico, Baja
                      box(latitude, lon, -30, -4, -81, -69.5, soft: 1.2),            // the Peruvian and Atacama coast
                      box(latitude, lon, -52, -38, -71, -63, soft: 2) * 0.75,        // Patagonia
                      box(latitude, lon, 37, 47, 92, 114, soft: 3) * 0.9,            // the Gobi
                      box(latitude, lon, -28, -18, 13, 26, soft: 3) * 0.8)           // the Kalahari and Namib
        // Semi-arid: the Great Plains' west, Australia's rim, the Chaco, Mongolia's steppe, the Sahel.
        let semi = max(box(latitude, lon, 31, 50, -106, -99, soft: 3), box(latitude, lon, -35, -14, 113, 150, soft: 4),
                       box(latitude, lon, -28, -20, -64, -58, soft: 2), box(latitude, lon, 44, 52, 92, 120, soft: 4),
                       box(latitude, lon, 11, 17, -15, 38, soft: 3), box(latitude, lon, -12, -4, -43, -36, soft: 2))
        dry = max(dry, 0.5 * semi)
        // Australia in detail: the wet east coast and Tasmania, the forested south-west corner, the
        // tropical north's savanna (the dry season: olive, not desert).
        if lon > 112, lon < 155, latitude < -9, latitude > -45 {
            let eastCoast = box(latitude, lon, -39, -15, 145, 155, soft: 1.5) * (1 - smooth(60, 260, distance))
            let southWest = box(latitude, lon, -35.5, -31, 114, 118.5, soft: 1) * (1 - smooth(80, 250, distance))
            let north = smooth(-19, -15, latitude) * 0.45
            dry = min(dry, 1 - 0.8 * max(eastCoast, southWest, box(latitude, lon, -44, -40.5, 144, 149, soft: 0.5)))
            dry = min(dry, max(1 - north * 1.2, 0.45))
        }
        let dryNoise = gfbm(p * 22, seed: seed &+ 29, octaves: 5)
        dry = min(1, max(dry + 0.2 * dryNoise + 0.05 * fine, 0))
        let rainforest = (1 - smooth(8, 15, lat)) * (1 - dry)
        let boreal = smooth(48, 54, lat) * (1 - smooth(63, 69, lat))
        let tundra = smooth(62, 70, lat)
        var c = mix(SIMD3<Float>(0.050, 0.075, 0.035), SIMD3<Float>(0.024, 0.052, 0.022), rainforest)   // temperate / tropical forest
        c = mix(c, SIMD3(0.030, 0.045, 0.026), boreal)
        c = mix(c, SIMD3(0.10, 0.10, 0.075), tundra)
        c = mix(c, SIMD3(0.13, 0.12, 0.075), smooth(0.25, 0.55, dry))                           // steppe and savanna
        // Australia's deserts are red (deeper in the sand ridges of the centre and west, browner on
        // the stony plains), the American ones tan, the Atacama grey-brown; the Nullarbor's
        // limestone plain a pale buff.
        let red = box(latitude, lon, -32, -16, 115, 142, soft: 4)
        let tone = gfbm(p * 12 + SIMD3(1, 2, 3), seed: seed &+ 31, octaves: 4)
        let redSand = mix(SIMD3<Float>(0.38, 0.20, 0.095), SIMD3<Float>(0.27, 0.17, 0.10), smooth(-0.1, 0.5, tone))
        var sand = mix(SIMD3<Float>(0.34, 0.26, 0.16), redSand, red)
        sand = mix(sand, SIMD3(0.40, 0.35, 0.26), box(latitude, lon, -32.3, -30.4, 124.5, 132, soft: 0.8))
        c = mix(c, sand, smooth(0.55, 0.9, dry))
        c = EarthTerrain.detail(base: c, latitude: latitude, longitude: lon, point: p, dry: dry, distance: distance, seed: seed)
        c = mix(c, SIMD3(0.78, 0.81, 0.85), greenland)   // Greenland's coast under its ice
        return Surface(albedo: simd_max(c, .zero), water: 0)
    }

    // MARK: The weather

    /// A weather system: a low with its cloud, placed in the frame of `sphere`.
    ///
    /// A mid-latitude depression is a comma: a long frontal band trailing equatorward and west from
    /// the low, wound into a spiral head round the centre by the low's turning, and a broad cloud
    /// shield ahead of it, poleward and east. A tropical cyclone is a tight bright disc with spiral
    /// arms and an eye.
    struct Cyclone {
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
    static func cyclones(seed: UInt32) -> [Cyclone] {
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

    /// The cloud over a point: optical depth and the height of its tops, built as the weather is,
    /// each kind of cloud with its own texture and height:
    ///
    ///   - The depressions of the storm tracks: comma clouds, a frontal band a few hundred km wide
    ///     trailing thousands of km equatorward and west, wound into a spiral head round the low, a
    ///     shield ahead; thick and streaked along the flow, tops at 6-10 km. Behind them, in the cold
    ///     air over the sea, scattered cumulus in broken streets.
    ///   - The tropical cyclones: a dense disc with spiral arms and an eye, tops at 15 km.
    ///   - The ITCZ, the South Pacific Convergence Zone and the monsoon: clusters of cumulonimbus,
    ///     each a bright knot with an anvil of thin cirrus round it.
    ///   - The stratocumulus decks off the western coasts: a grey-white sheet, its cells far under a
    ///     pixel and showing only as a soft mottle, frayed into ragged patches at its edge, tops at
    ///     1.5 km.
    ///   - The subtropical highs and the deserts: clear but for a thin veil of trade cumulus.
    ///   - Cirrus streaks and scattered masses in the storm tracks, low cloud over the polar seas.
    ///
    /// Edges come from noise of 30-300 km, not from texel-scale noise: a deck's margin is soft over
    /// a few tens of kilometres, not dithered. Everything is smooth gradient noise, domain-warped
    /// twice so the masses swirl and stretch along the flow: no cellular noise, whose cells and
    /// creases (billowy |noise|) read from the Moon as cracked tiles.
    static func cloud(latitude: Float, point: SIMD3<Float>, inland distance: Float, seed: UInt32) -> Cloud {
        let lat = abs(latitude)
        // The summer continents away from the monsoon have less stratiform cloud than the oceans.
        let inland = smooth(0, 250, distance)
        let lon = atan2(point.z, point.x) * 180 / .pi
        // Large, gentle warp so no band is ruler-straight.
        let w0 = point * 3.1
        let warp = SIMD3(gnoise(w0, seed: seed &+ 101), gnoise(w0 + SIMD3(7, 3, 11), seed: seed &+ 102),
                         gnoise(w0 + SIMD3(13, 9, 2), seed: seed &+ 103))
        let wp = simd_normalize(point + warp * 0.035)

        // Depressions and tropical cyclones. Each winds the texture it carries (`p`, the point the
        // noise is read at) and lays its own cloud.
        var p = point
        var systems: Float = 0, core: Float = 0, eye: Float = 0, behind: Float = 0, head: Float = 0
        // Fronts are ragged: their edges wander and they break into segments along their length.
        let wobble = gfbm(point * 11 + warp * 1.2, seed: seed &+ 701, octaves: 3)
        let breaks = gnoise(point * 26 + warp * 2, seed: seed &+ 702)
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
                let arms = 0.5 + 0.5 * cos(2 * theta + c.hemisphere * 2.4 * log(max(x, 0.05)) + 1.5 * wobble)
                // (A dense disc of 1.3 radii read as a blown-out white ball; the central dense
                // overcast is smaller, the arms carry the rest.)
                core = max(core, exp(-x * x * 2.2) * (0.7 + 0.3 * arms))
                systems = max(systems, exp(-x * x * 1.6) * 0.8 + arms * exp(-x * x / 6) * 0.55)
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
            let hd = exp(-(pow(u + 0.15, 2) + pow(w - 0.35 * c.hemisphere, 2)) / 0.45)
            let shield = exp(-(pow(u - 0.85, 2) * 0.7 + pow(w - 0.45 * c.hemisphere, 2)) / 0.5)
            systems = max(systems, max(front, max(hd * 0.95, shield * 0.7)))
            head = max(head, hd)
            // Cold air behind the front (poleward and west of it): scattered cumulus, no deck.
            behind = max(behind, exp(-(pow(u + 1.1, 2) + pow(w + 0.3 * c.hemisphere, 2)) / 1.4) * (1 - front))
        }

        // Texture, read in the wound frame `p` after a second, finer warp (swirls and eddies of a
        // few hundred km, so no edge runs straight and the masses curl): masses (~1000 km down to
        // ~150 km), medium (~250 km down to ~10 km: the fractal edges, wispy where the cloud thins
        // out), streaks along the flow, cluster scale, and the fine texture inside the cloud. All
        // smooth gradient noise, nothing cellular: from the Moon a pixel is ~9 km, and the |noise|
        // puffs and ridges this had (stratocumulus cells, cumulus towers, open-cell walls at
        // 45-110 km) read as blocky cracked tiles, and texel-sized puffs as grain. The
        // convective cells are far under a pixel; they show only as the decks' smooth mottling.
        let s1 = p * 8 + warp * 0.8
        let eddy = SIMD3(gfbm(s1, seed: seed &+ 221, octaves: 3), gfbm(s1 + SIMD3(5.2, 1.3, 7.7), seed: seed &+ 222, octaves: 3),
                         gfbm(s1 + SIMD3(2.1, 8.4, 3.3), seed: seed &+ 223, octaves: 3))
        let pw = p + eddy * 0.04
        let zonal: Float = 1.4 + 1.2 * smooth(28, 45, lat) * (1 - smooth(68, 80, lat))
        let q = SIMD3(pw.x, pw.y * zonal, pw.z)
        let masses = gfbm(q * 5.5 + warp * 0.6, seed: seed &+ 211, octaves: 4)
        let medium = gfbm(SIMD3(pw.x, pw.y * zonal * 0.8, pw.z) * 24 + warp * 1.4, seed: seed &+ 307, octaves: 6, gain: 0.55)
        let fibres = gfbm(SIMD3(pw.x, pw.y * 3.0, pw.z) * 20 + warp * 0.8, seed: seed &+ 401, octaves: 5)
        let clusters = gfbm(point * 9 + warp * 1.5, seed: seed &+ 601, octaves: 4) + 0.3 * masses
        let detail = gfbm(pw * 80 + warp * 3, seed: seed &+ 509, octaves: 4)
        // Bright knots of 50-150 km: the towers in a convective cluster, the thicker parts of a deck.
        let knots = gfbm(pw * 45 + warp * 2, seed: seed &+ 913, octaves: 4)

        // The belts (July).
        let itcz = exp(-pow((latitude - 7.5 - 3 * warp.x) / 4, 2))
        let spcz = band(wp, from: sphere(latitude: -6, longitude: 150), to: sphere(latitude: -30, longitude: -138), width: 0.055)
        let monsoon = box(latitude, lon, 8, 27, 68, 110, soft: 4)
        let mexico = box(latitude, lon, 12, 26, -108, -92, soft: 3) * smooth(0, 120, distance)
        let deck = max(box(latitude, lon, 18, 34, -138, -118, soft: 4), box(latitude, lon, -26, -6, -92, -74, soft: 4),
                       box(latitude, lon, -28, -10, -6, 12, soft: 4), box(latitude, lon, -34, -22, 100, 113, soft: 3) * 0.6)
        let desert = max(box(latitude, lon, 14, 33, -16, 58, soft: 4), box(latitude, lon, -30, -18, 118, 142, soft: 4),
                         box(latitude, lon, 24, 36, -118, -104, soft: 4))
        let subtropics = smooth(13, 20, lat) * (1 - smooth(33, 40, lat))
        let storm = smooth(36, 46, lat) * (1 - smooth(66, 76, lat)) * (latitude < 0 ? 1.0 : 0.75)
        let polar = smooth(62, 72, lat) * (latitude < 0 ? 0.9 : 0.6)

        var tau: Float = 0, weighted: Float = 0
        func add(_ t: Float, top: Float) {
            let t = max(t, 0)
            tau += t
            weighted += t * top
        }
        // The systems: thick, streaked, brighter cores; their edges fractal, frayed into wisps where
        // the medium noise's finer octaves dip under the threshold.
        let sysEdge = systems + 0.26 * medium + 0.06 * detail + 0.08 * fibres
        let sysCover = smooth(0.26, 0.42, sysEdge)
        add(sysCover * (4 + 30 * smooth(0.35, 0.95, sysEdge + 0.25 * masses)) * (0.8 + 0.3 * fibres + 0.2 * detail),
            top: 6 + 3 * systems + 2 * head)
        add(core * 40 * smooth(-0.2, 0.4, detail + 0.3 * medium + 0.5), top: 15)
        // Convective clusters: towers of cumulonimbus, bright and rounded, under a spread of anvil
        // cirrus; the towers rise out of their anvils in soft knots, the anvils fray downwind.
        let convective = max(itcz, spcz * 0.9, monsoon * 0.85, mexico * 0.7)
        let cluster = convective * smooth(-0.25, 0.2, clusters + 0.15 * medium)
        let tower = smooth(0.05, 0.55, knots + 0.35 * clusters)
        add(cluster * (8 + 2 * fibres + 26 * tower * (0.75 + 0.4 * detail)), top: 11 + 4 * tower)
        // Stratocumulus decks: a smooth grey-white sheet mottled by its cells (far under a pixel),
        // brighter where thicker, breaking at its edge into ragged lobes and streets of cloud.
        let deckD = deck * (0.75 + 0.45 * medium + 0.25 * masses) + 0.25 * subtropics * smooth(0.1, 0.5, masses) * (1 - inland)
        add(smooth(0.3, 0.5, deckD + 0.25 * medium + 0.1 * knots) * (6 + 9 * smooth(-0.3, 0.5, knots + 0.6 * medium))
                * (0.7 + 0.55 * detail), top: 1.5)
        // The cold air behind the fronts: a thin mottled sheet of cumulus.
        add(behind * storm * (1 - inland) * smooth(-0.15, 0.25, masses) * (1.5 + 3 * smooth(-0.2, 0.5, detail + 0.5 * medium)), top: 2.5)
        // The storm tracks between the systems: scattered masses, and cirrus streaks.
        add(storm * (1 - inland * 0.5) * (1 - 0.7 * systems) * smooth(-0.05, 0.3, masses + 0.3 * medium) * (4 + 8 * smooth(-0.2, 0.4, detail)),
            top: 4)
        let cirrus = smooth(0.15, 0.55, fibres + 0.3 * masses) * (0.4 * storm + 0.6 * convective + 0.25)
        add(cirrus * 1.8 * (0.6 + 0.6 * detail), top: 10)
        // Trade cumulus: from the Moon each cloud is far under a pixel, so a field of them is a thin
        // veil in broad, soft patches, with clear sea between them.
        add((1 - subtropics * 0.5) * (1 - inland * 0.5) * smooth(0, 0.4, masses) * 2.8 * smooth(-0.1, 0.45, medium + 0.3 * masses),
            top: 2)
        // Polar seas: low cloud.
        add(polar * (2 + 6 * smooth(-0.2, 0.4, masses + 0.3 * medium)), top: 2)
        // Clear skies over the subtropical highs and the deserts.
        let top = tau > 1e-4 ? weighted / tau : 2
        let clearing = 1 - 0.6 * desert - 0.25 * subtropics * (1 - deck)
        tau *= max(clearing, 0) * (1 - eye)
        return Cloud(tau: tau, top: min(max(top, 0.5), 16))
    }

    static func foldedSeed(_ seed: UInt64) -> UInt32 {
        UInt32(truncatingIfNeeded: seed) ^ (UInt32(truncatingIfNeeded: seed >> 32) &* 0x9E37_79B9)
    }

    // MARK: Noise

    @inline(__always) private static func hash(_ x: Int32, _ y: Int32, _ z: Int32, _ seed: UInt32) -> UInt32 {
        var h = UInt32(bitPattern: x) &* 0x8DA6_B343 ^ UInt32(bitPattern: y) &* 0xD816_3841 ^ UInt32(bitPattern: z) &* 0xCB1A_B31F ^ seed
        h ^= h >> 16; h = h &* 0x7FEB_352D; h ^= h >> 15
        h = h &* 0x846C_A68B; h ^= h >> 16
        return h
    }

    /// Value noise on a 3D lattice, shared by coasts, biomes and clouds.
    @inline(__always)
    static func noise(_ p: SIMD3<Float>, seed: UInt32) -> Float {
        let f = p.rounded(.down), t = p - f
        let s = t * t * t * (t * (t * 6 - 15) + 10)
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        func value(_ dx: Int32, _ dy: Int32, _ dz: Int32) -> Float {
            Float(hash(x &+ dx, y &+ dy, z &+ dz, seed) & 0xFFFF) * (2 / 65535) - 1
        }
        let a = mix(value(0, 0, 0), value(1, 0, 0), s.x)
        let b = mix(value(0, 1, 0), value(1, 1, 0), s.x)
        let c = mix(value(0, 0, 1), value(1, 0, 1), s.x)
        let d = mix(value(0, 1, 1), value(1, 1, 1), s.x)
        return mix(mix(a, b, s.y), mix(c, d, s.y), s.z)
    }

    /// Gradient (Perlin) noise on a 3D lattice, about −1…1 (scaled to the value noise's spread). Its
    /// lumps have no lattice-aligned plateaus and steps, which in the value noise's octaves drew the
    /// clouds from the Moon as tiles of cracked paving.
    @inline(__always)
    static func gnoise(_ p: SIMD3<Float>, seed: UInt32) -> Float {
        let f = p.rounded(.down), t = p - f
        let s = t * t * t * (t * (t * 6 - 15) + 10)
        let x = Int32(f.x), y = Int32(f.y), z = Int32(f.z)
        @inline(__always) func g(_ dx: Int32, _ dy: Int32, _ dz: Int32) -> Float {
            let h = hash(x &+ dx, y &+ dy, z &+ dz, seed)
            let gx = Float(h & 0x3FF) * (2 / 1023) - 1
            let gy = Float((h >> 10) & 0x3FF) * (2 / 1023) - 1
            let gz = Float((h >> 20) & 0x3FF) * (2 / 1023) - 1
            return gx * (t.x - Float(dx)) + gy * (t.y - Float(dy)) + gz * (t.z - Float(dz))
        }
        let a = mix(g(0, 0, 0), g(1, 0, 0), s.x)
        let b = mix(g(0, 1, 0), g(1, 1, 0), s.x)
        let c = mix(g(0, 0, 1), g(1, 0, 1), s.x)
        let d = mix(g(0, 1, 1), g(1, 1, 1), s.x)
        return mix(mix(a, b, s.y), mix(c, d, s.y), s.z) * 1.5
    }

    /// Octaves of `gnoise` (lacunarity ~2, gain `gain`), normalised to about −1…1.
    @inline(__always)
    static func gfbm(_ point: SIMD3<Float>, seed: UInt32, octaves: Int, gain: Float = 0.5) -> Float {
        var p = point, sum: Float = 0, amplitude: Float = 1, total: Float = 0
        for octave in 0..<octaves {
            sum += gnoise(p, seed: seed &+ UInt32(octave) &* 7919) * amplitude
            total += amplitude
            amplitude *= gain
            p = p * 2.07 + SIMD3(3.1, 1.7, 2.3)
        }
        return sum / total
    }

    @inline(__always)
    static func fractal(_ point: SIMD3<Float>, seed: UInt32, octaves: Int) -> Float {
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
    static func mix<T: SIMD>(_ a: T, _ b: T, _ t: Float) -> T where T.Scalar == Float {
        a + (b - a) * t
    }

    @inline(__always)
    static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }

    @inline(__always)
    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(1, max(0, (x - a) / (b - a)))
        return t * t * (3 - 2 * t)
    }
}
