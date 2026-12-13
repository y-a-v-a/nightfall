import Foundation
import simd

/// The land's own detail at the Earth texture's ~10 km texels, for the hemisphere the Moon sees:
/// the mountain belts (ridged, darker rock, snow on the high and the cold ones), the salt pans and
/// lakes, dune fields streaking the deserts, river valleys threading the wet lowlands. Without it
/// the continents were soft blobs of two or three colours (earth.png, Australia and New Guinea).
enum EarthTerrain {
    /// A mountain belt along a polyline of (longitude, latitude): `width` degrees from its crest
    /// line to its foot, `height` 0…1 (how dark and rugged; snow above ~0.7 or at high latitude).
    struct Belt {
        var line: [SIMD2<Float>]
        var width: Float
        var height: Float
        /// Bounding box (lon0, lat0, lon1, lat1), the width included.
        var bounds: SIMD4<Float>

        init(_ v: [Float], width: Float, height: Float) {
            line = stride(from: 0, to: v.count - 1, by: 2).map { SIMD2(v[$0], v[$0 + 1]) }
            self.width = width
            self.height = height
            let lo = line.reduce(SIMD2<Float>(repeating: 999)) { simd_min($0, $1) }
            let hi = line.reduce(SIMD2<Float>(repeating: -999)) { simd_max($0, $1) }
            let m = width * 2.5
            bounds = SIMD4(lo.x - m / 0.35, lo.y - m, hi.x + m / 0.35, hi.y + m)
        }
    }

    static let belts: [Belt] = [
        // The Andes and the Cordillera from Alaska to Mexico.
        Belt([-73.5, 10.0, -74.5, 5.0, -77.8, 0.0, -78.5, -5.0, -75.5, -11.0, -71.0, -15.5, -68.5, -18.0, -67.8, -23.0,
              -69.3, -28.0, -70.0, -33.0, -71.0, -38.0, -72.0, -43.0, -73.2, -48.0, -73.0, -52.0], width: 2.4, height: 1),
        Belt([-152.0, 62.0, -141.0, 61.0, -131.0, 57.0, -121.0, 51.0, -114.0, 47.0, -110.0, 43.5, -106.0, 39.5, -106.0, 35.0],
             width: 2.6, height: 0.8),
        Belt([-122.0, 48.5, -121.8, 45.0, -122.0, 42.0, -120.5, 39.0, -118.5, 36.0], width: 1.0, height: 0.8),     // Cascades, Sierra Nevada
        Belt([-108.0, 29.5, -105.5, 25.5, -104.0, 22.0, -103.0, 20.0, -99.0, 18.5, -96.0, 17.0], width: 1.4, height: 0.6),   // Sierra Madre
        Belt([-100.5, 26.0, -99.0, 22.0, -97.5, 19.5], width: 0.9, height: 0.5),
        Belt([-92.0, 15.5, -89.0, 14.5, -86.0, 13.5, -84.0, 10.0, -82.0, 8.8], width: 0.9, height: 0.5),           // Central America
        Belt([-155.0, 62.5, -150.0, 63.3, -145.0, 63.0], width: 1.0, height: 0.9),                                  // Alaska Range
        Belt([-160.0, 68.0, -150.0, 68.3, -142.0, 69.0], width: 1.0, height: 0.7),                                  // Brooks Range
        // Australia: the Great Dividing Range down the east, the low ranges of the interior.
        Belt([142.6, -11.0, 143.3, -14.0, 145.3, -16.5, 145.6, -18.5, 146.8, -20.5, 148.2, -23.0, 150.0, -25.5, 151.5, -28.0,
              152.0, -29.5, 151.6, -31.5, 150.3, -33.5, 149.2, -35.5, 148.3, -36.5, 146.5, -37.2, 144.0, -37.4], width: 1.3, height: 0.45),
        Belt([132.0, -23.6, 134.0, -23.8, 135.5, -23.7], width: 0.4, height: 0.35),          // MacDonnell
        Belt([129.5, -26.0, 131.5, -26.2, 133.0, -26.1], width: 0.35, height: 0.3),          // Musgrave
        Belt([138.0, -33.0, 138.6, -31.5, 139.3, -30.3], width: 0.45, height: 0.35),         // Flinders
        Belt([116.5, -22.5, 118.0, -22.6, 119.5, -22.8], width: 0.6, height: 0.4),           // Hamersley
        Belt([124.5, -16.8, 126.0, -16.3, 127.5, -15.8], width: 1.0, height: 0.25),          // Kimberley
        Belt([132.5, -12.8, 134.0, -13.2], width: 0.7, height: 0.2),                         // Arnhem escarpment
        Belt([146.0, -41.6, 146.3, -42.6], width: 0.6, height: 0.45),                        // Tasmania
        // New Guinea's central cordillera; the islands' spines.
        Belt([132.5, -1.2, 134.5, -3.3, 137.0, -4.0, 139.5, -4.5, 141.5, -5.2, 143.5, -5.8, 145.5, -6.3, 147.0, -7.5,
              148.5, -9.0, 150.0, -10.2], width: 1.1, height: 0.9),
        Belt([130.5, 31.5, 132.0, 33.5, 134.5, 34.8, 136.5, 35.8, 138.0, 36.0, 139.5, 37.5, 140.5, 39.5, 140.8, 41.5,
              142.5, 43.5, 143.0, 44.5], width: 0.8, height: 0.7),                           // Japan
        Belt([120.8, 22.0, 121.3, 24.5], width: 0.5, height: 0.8),                           // Taiwan
        Belt([121.0, 18.0, 121.0, 16.0, 121.5, 14.0], width: 0.6, height: 0.6),              // Luzon
        Belt([125.5, 9.5, 125.0, 7.0], width: 0.6, height: 0.5),                             // Mindanao
        Belt([116.5, 6.3, 115.5, 4.0, 114.5, 2.0, 113.5, 0.8], width: 0.9, height: 0.6),     // Borneo
        Belt([95.5, 5.0, 98.0, 2.5, 100.5, -1.0, 102.5, -3.5, 104.5, -5.5], width: 0.6, height: 0.6),   // Sumatra
        Belt([120.0, -1.0, 121.0, -2.5], width: 0.6, height: 0.5),                           // Sulawesi
        Belt([156.5, 51.5, 158.5, 54.0, 160.5, 56.5, 162.0, 58.5], width: 0.8, height: 0.7), // Kamchatka
        Belt([119.5, 42.5, 121.0, 47.5, 122.5, 51.0], width: 1.2, height: 0.4),             // Greater Khingan
        Belt([133.0, 44.0, 138.0, 48.5], width: 1.0, height: 0.4),                           // Sikhote-Alin
        Belt([104.0, 34.0, 112.0, 33.5], width: 1.2, height: 0.6),                           // Qinling
        Belt([167.0, -46.0, 169.0, -44.0, 171.0, -43.0, 173.0, -41.8], width: 0.6, height: 0.9),   // Southern Alps
        Belt([175.5, -41.0, 176.5, -39.0, 178.0, -37.8], width: 0.5, height: 0.5),
    ]

    /// A lake or salt pan: an ellipse (semi-axes in degrees, `angle` from east, anticlockwise),
    /// its shore frayed by noise.
    struct Lake {
        var lat: Float, lon: Float, a: Float, b: Float, angle: Float
        var salt: Bool
    }

    static let lakes: [Lake] = [
        // Australia's salt pans: dry white crusts in July, Eyre the largest.
        Lake(lat: -28.4, lon: 137.3, a: 0.55, b: 0.35, angle: 20, salt: true),
        Lake(lat: -29.3, lon: 137.4, a: 0.2, b: 0.12, angle: 0, salt: true),
        Lake(lat: -30.9, lon: 137.9, a: 0.85, b: 0.12, angle: 80, salt: true),       // Torrens
        Lake(lat: -31.5, lon: 135.9, a: 0.5, b: 0.18, angle: 70, salt: true),        // Gairdner
        Lake(lat: -30.7, lon: 139.8, a: 0.5, b: 0.1, angle: 85, salt: true),         // Frome
        Lake(lat: -22.5, lon: 128.7, a: 0.45, b: 0.3, angle: 0, salt: true),         // Mackay
        Lake(lat: -24.8, lon: 130.5, a: 0.6, b: 0.1, angle: 5, salt: true),          // Amadeus
        Lake(lat: -26.2, lon: 122.6, a: 0.45, b: 0.15, angle: 10, salt: true),       // Carnegie
        Lake(lat: -23.5, lon: 122.8, a: 0.25, b: 0.2, angle: 0, salt: true),         // Disappointment
        Lake(lat: -29.1, lon: 119.6, a: 0.4, b: 0.15, angle: -30, salt: true),       // Barlee
        Lake(lat: -20.2, lon: -67.6, a: 0.55, b: 0.4, angle: 0, salt: true),         // Salar de Uyuni
        Lake(lat: 41.1, lon: -112.5, a: 0.6, b: 0.25, angle: -60, salt: true),       // Great Salt Lake
        Lake(lat: 11.6, lon: -85.4, a: 0.6, b: 0.25, angle: -40, salt: false),       // Nicaragua
        Lake(lat: -15.8, lon: -69.4, a: 0.5, b: 0.2, angle: -40, salt: false),       // Titicaca
        Lake(lat: 45.0, lon: 132.4, a: 0.35, b: 0.25, angle: 0, salt: false),        // Khanka
    ]

    /// Ridged multifractal (0…1): sharp crests and branching valleys, as mountains are.
    @inline(__always) static func ridged(_ p: SIMD3<Float>, seed: UInt32, octaves: Int) -> Float {
        var q = p, sum: Float = 0, amp: Float = 1, total: Float = 0, weight: Float = 1
        for o in 0..<octaves {
            let n = 1 - abs(EarthTexture.gnoise(q, seed: seed &+ UInt32(o) &* 7919) / 1.5)
            let r = n * n * weight
            sum += r * amp
            total += amp
            weight = min(max(r * 1.6, 0), 1)
            amp *= 0.5
            q = q * 2.07 + SIMD3(1.3, 4.1, 2.9)
        }
        return sum / total
    }

    /// How much of a mountain belt lies at (latitude, longitude): 0 off it, 1 on its crest, and
    /// the belt's `height`.
    static func belt(latitude: Float, longitude: Float) -> (cover: Float, height: Float) {
        var best: Float = 0, height: Float = 0
        let c = max(cos(latitude * .pi / 180), 0.05)
        for b in belts {
            guard longitude >= b.bounds.x, longitude <= b.bounds.z, latitude >= b.bounds.y, latitude <= b.bounds.w else { continue }
            var d: Float = 1e9
            for k in 0..<(b.line.count - 1) {
                let a = b.line[k], e = b.line[k + 1]
                let pa = SIMD2((longitude - a.x) * c, latitude - a.y), ba = SIMD2((e.x - a.x) * c, e.y - a.y)
                let t = min(1, max(0, simd_dot(pa, ba) / max(simd_dot(ba, ba), 1e-6)))
                d = min(d, simd_length(pa - ba * t))
            }
            let cover = 1 - EarthTexture.smooth(0.25, 1, d / b.width)
            if cover > best { best = cover; height = b.height }
        }
        return (best, height)
    }

    /// How much of a lake or salt pan covers the point (0…1), and whether it is salt.
    static func lake(latitude: Float, longitude: Float, point p: SIMD3<Float>, seed: UInt32) -> (cover: Float, salt: Bool) {
        let c = max(cos(latitude * .pi / 180), 0.05)
        for l in lakes {
            let dx = (longitude - l.lon) * c, dy = latitude - l.lat
            guard abs(dy) < l.a * 1.6, abs(dx) < l.a * 1.6 else { continue }
            let ang = l.angle * .pi / 180
            let u = (dx * cos(ang) + dy * sin(ang)) / l.a, v = (-dx * sin(ang) + dy * cos(ang)) / l.b
            let r = sqrt(u * u + v * v) + 0.35 * EarthTexture.gfbm(p * 400, seed: seed &+ 1301, octaves: 3)
            let cover = 1 - EarthTexture.smooth(0.85, 1.0, r)
            if cover > 0 { return (cover, l.salt) }
        }
        return (0, false)
    }

    /// The land's colour from its broad biome colour `base`: relief, mountains, deserts' dunes and
    /// pans, rivers. `dry` 0 wet … 1 desert, `distance` km inland.
    static func detail(base: SIMD3<Float>, latitude: Float, longitude: Float, point p: SIMD3<Float>, dry: Float,
                       distance: Float, seed: UInt32) -> SIMD3<Float> {
        var c = base
        let lat = abs(latitude)
        // Relief everywhere a little: hills and valleys of 10-100 km shade and tint the land.
        let hills = ridged(p * 70, seed: seed &+ 1201, octaves: 4)
        let mottle = EarthTexture.gfbm(p * 45, seed: seed &+ 1203, octaves: 5)
        // Mountain belts: bare rock and scrub, darker in the valleys, lighter on the crests and
        // their sunward faces; snow on the high ones in the cold.
        let (belt, height) = belt(latitude: latitude, longitude: longitude)
        if belt > 0 {
            let crest = ridged(p * 160, seed: seed &+ 1207, octaves: 5)
            let rough = belt * (0.5 + 0.5 * height)
            let rock = mix(SIMD3<Float>(0.13, 0.115, 0.095), SIMD3<Float>(0.21, 0.18, 0.14), dry)
            c = mix(c, rock * (0.55 + 0.9 * crest), rough * 0.75)
            // Forested ranges stay green in their valleys.
            c = mix(c, base * 0.7, rough * (1 - dry) * 0.35 * (1 - crest))
            // Snow lies on the high ranges in the cold only: the southern winter's Andes and
            // Southern Alps, Alaska's and Kamchatka's peaks; on the tropical ranges (New Guinea's
            // glaciers are a few km²) it would be a white seam down every island.
            let cold = min(smooth(52, 62, lat) + (latitude < 0 ? smooth(28, 40, lat) : 0), 1)
            let snow = cold * smooth(0.45, 0.85, height) * smooth(0.45, 0.75, crest + 0.25 * belt) * belt
            c = mix(c, SIMD3(0.70, 0.72, 0.76), min(snow, 0.85))
        }
        // Deserts: dune fields streaked along the wind (sand ridges tens of km long, ~10 km apart
        // in their streets), gibber plains of darker stone between them, pale pans and claypans.
        if dry > 0.4 {
            let east = SIMD3<Float>(-p.z, 0, p.x)
            let along = simd_dot(p, east), north = p.y
            let streak = EarthTexture.gnoise(SIMD3(along * 60, north * 520, 0.5 + along * 4), seed: seed &+ 1211)
            let fields = smooth(-0.1, 0.4, EarthTexture.gfbm(p * 18, seed: seed &+ 1213, octaves: 3))
            let gibber = smooth(0.0, 0.5, EarthTexture.gfbm(p * 30 + SIMD3(3, 1, 2), seed: seed &+ 1215, octaves: 4))
            let desert = smooth(0.4, 0.8, dry)
            c *= 1 + desert * (0.12 * streak * fields)
            c = mix(c, c * SIMD3(0.62, 0.62, 0.68), desert * gibber * (1 - fields) * 0.6)
            c = mix(c, SIMD3(0.42, 0.37, 0.30), desert * smooth(0.35, 0.6, -mottle) * 0.35)
        }
        // Rivers and their valleys in the wetter lowlands: the zero lines of a warped noise, a
        // dark green thread a texel or so wide, more of them the wetter the land.
        let wet = (1 - smooth(0.25, 0.6, dry)) * smooth(30, 120, distance) * (1 - belt)
        if wet > 0 {
            let warpR = SIMD3(EarthTexture.gnoise(p * 20, seed: seed &+ 1221), EarthTexture.gnoise(p * 20 + 4, seed: seed &+ 1222), 0) * 0.02
            let n = EarthTexture.gfbm((p + warpR) * 55, seed: seed &+ 1223, octaves: 3)
            let river = 1 - smooth(0.0, 0.05, abs(n))
            c = mix(c, base * SIMD3(0.55, 0.7, 0.6), river * wet * 0.6)
        }
        // Salt pans and lakes.
        let (pan, salt) = lake(latitude: latitude, longitude: longitude, point: p, seed: seed)
        if pan > 0 {
            let crust = SIMD3<Float>(0.62, 0.60, 0.56) * (0.85 + 0.25 * mottle)
            c = mix(c, salt ? crust : SIMD3(0.02, 0.035, 0.05), pan)
        }
        // And the grain of the land at the texel (~10 km): soils, scarps, burn scars and
        // vegetation patches. (Without it Australia's interior changed by 3 % from one texel to
        // the next: smooth paint between the hills.)
        let grain = EarthTexture.gfbm(p * 420, seed: seed &+ 1213, octaves: 3)
        return simd_max(c * (0.82 + 0.36 * hills) * (1 + 0.18 * mottle) * (1 + 0.16 * grain), .zero)
    }

    @inline(__always) static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { EarthTexture.smooth(a, b, x) }
    @inline(__always) static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
}
