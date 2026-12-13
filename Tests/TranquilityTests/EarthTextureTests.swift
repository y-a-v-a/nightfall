import DemoKit
import Foundation
import Metal
import Nightfall
import simd
@testable import Tranquility
import XCTest

final class EarthTextureTests: XCTestCase {
    func testGeography() {
        let land: [(Float, Float)] = [(-25, 134), (23, 10), (-10, -55), (62, 100), (38, -98), (-80, 0),
                                      (74, -40), (54, -3), (37, 138), (-5, 140), (-20, 47), (-43, 172)]
        let ocean: [(Float, Float)] = [(0, -150), (30, -40), (-30, 80), (-55, -120)]
        for (lat, lon) in land {
            XCTAssertTrue(EarthTexture.isLand(latitude: lat, longitude: lon), "land at \(lat), \(lon)")
        }
        for (lat, lon) in ocean {
            XCTAssertFalse(EarthTexture.isLand(latitude: lat, longitude: lon), "ocean at \(lat), \(lon)")
        }
        XCTAssertEqual(EarthTexture.isLand(latitude: 38, longitude: -98),
                       EarthTexture.isLand(latitude: 38, longitude: 262))
    }

    func testLandArea() {
        var land: Double = 0, total: Double = 0
        for y in 0..<180 {
            let lat = 89.5 - Float(y), weight = cos(Double(lat) * .pi / 180)
            for x in 0..<360 {
                total += weight
                if EarthTexture.isLand(latitude: lat, longitude: Float(x) - 179.5) { land += weight }
            }
        }
        XCTAssertGreaterThan(land / total, 0.24)
        XCTAssertLessThan(land / total, 0.34)
    }

    func testTextureAndGenerationTime() throws {
        let start = Date()
        let asset = EarthTexture.make()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(asset.width, 2048)
        XCTAssertEqual(asset.height, 1024)
        XCTAssertEqual(asset.format, .rgba8Unorm_srgb)
        XCTAssertTrue(asset.generateMipmaps)
        guard case .pixels(let bytes) = asset.source else { return XCTFail("Expected CPU pixels") }
        XCTAssertEqual(bytes.count, 2048 * 1024 * 4)
        XCTAssertTrue(stride(from: 3, to: bytes.count, by: 4).allSatisfy { bytes[$0] == 255 })
        #if !DEBUG
        XCTAssertLessThan(elapsed, 2, "2048-wide release generation took \(elapsed) seconds")
        #endif
        print("Earth texture 2048 generation: \(elapsed) seconds")
        try writeDebugPNG(asset)
    }

    func testDeterminismAndSeed() {
        let bytes = EarthTexture.pixels(width: 128, seed: 1969)
        XCTAssertEqual(bytes, EarthTexture.pixels(width: 128, seed: 1969))
        XCTAssertNotEqual(bytes, EarthTexture.pixels(width: 128, seed: 1970))
        XCTAssertNotEqual(bytes, EarthTexture.pixels(width: 128, seed: 1969 + (1 << 32)))
        XCTAssertEqual(EarthTexture.pixels(width: 5, seed: 1969).count, 5 * 2 * 4)
    }

    func testSeamAndPoles() {
        let width = 256, height = width / 2
        let bytes = EarthTexture.pixels(width: width, seed: 1969)
        for y in 0..<height {
            for c in 0..<4 {
                let a = Int(bytes[(y * width) * 4 + c]), b = Int(bytes[(y * width + width - 1) * 4 + c])
                XCTAssertLessThanOrEqual(abs(a - b), 1, "longitude seam at row \(y)")
            }
        }
        for y in [0, height - 1] {
            for x in 1..<width {
                for c in 0..<3 {
                    XCTAssertLessThanOrEqual(abs(Int(bytes[(y * width + x) * 4 + c])
                                                - Int(bytes[y * width * 4 + c])), 1)
                }
            }
        }
    }

    func testCloudFreeOceanIsBluerThanLand() {
        let width = 256, height = width / 2
        let bytes = EarthTexture.pixels(width: width, seed: 1969)
        var oceanBlue: Double = 0, landBlue: Double = 0
        var oceanWeight: Double = 0, landWeight: Double = 0
        var cloudy: Double = 0, oceanArea: Double = 0
        for y in 0..<height {
            let lat = 90 - Float(y) / Float(height - 1) * 180
            guard abs(lat) < 60 else { continue }
            let weight = cos(Double(lat) * .pi / 180)
            for x in 0..<width {
                let i = (y * width + x) * 4
                let r = Double(bytes[i]), g = Double(bytes[i + 1]), b = Double(bytes[i + 2])
                let land = EarthTexture.isLand(latitude: lat, longitude: Float(x) / Float(width - 1) * 360 - 180)
                if !land {
                    oceanArea += weight
                    // Blue > 110 is above any clear shelf water; it detects a cloud contribution.
                    if b > 110 { cloudy += weight }
                }
                // Exclude bright clouds and ice, selecting the visible surface in cloud gaps.
                guard max(r, max(g, b)) < 110 else { continue }
                let blueExcess = b - (r + g) * 0.5
                if land {
                    landBlue += blueExcess * weight
                    landWeight += weight
                } else {
                    oceanBlue += blueExcess * weight
                    oceanWeight += weight
                }
            }
        }
        XCTAssertGreaterThan(oceanWeight, 100)
        XCTAssertGreaterThan(landWeight, 100)
        XCTAssertGreaterThan(oceanBlue / oceanWeight, landBlue / landWeight + 15)
        // (0.25, was 0.45: this counts cloud of optical depth above ~2.5 only; the weather now
        // spends more of its cloud on thin veils of trade cumulus and cirrus, under the threshold,
        // and on thick systems and towers, and leaves the subtropical highs clear.)
        XCTAssertGreaterThan(cloudy / oceanArea, 0.25)
        XCTAssertLessThan(cloudy / oceanArea, 0.70)
        print("Cloud-covered nonpolar ocean fraction: \(cloudy / oceanArea)")
    }

    /// The traced coastlines of the near side: the islands and peninsulas the five-degree atlas
    /// could not draw, and the seas between them.
    func testNearSideCoastlines() {
        let land: [(Float, Float)] = [(-42, 146.5), (19.6, -155.5), (36, 138), (43.5, 142.5), (-7.5, 110.5), (0, 114), (-2.5, 120),
                                      (16, 121), (-39, 176), (26, -111.75), (-53.5, -70), (-17.8, 178)]
        let sea: [(Float, Float)] = [(-40, 145.5), (38, 133), (36, 124), (35, -122.5), (28, -111.7), (-32, 170), (-10, 135),
                                     (12, 97), (-8, 152), (63, -90)]
        for (lat, lon) in land { XCTAssertTrue(EarthTexture.isLand(latitude: lat, longitude: lon), "land at \(lat), \(lon)") }
        for (lat, lon) in sea { XCTAssertFalse(EarthTexture.isLand(latitude: lat, longitude: lon), "sea at \(lat), \(lon)") }
        // The coast is sharp: half a degree out from it the distance has changed sign.
        XCTAssertGreaterThan(EarthGeography.distance(latitude: -25, longitude: 135), 300)
        XCTAssertLessThan(EarthGeography.distance(latitude: -25, longitude: 112.6), -40)
    }

    /// The weather is cloud of many kinds, not one white paint: thin veils and thick decks, low and
    /// high tops, clear subtropical highs, and a dense ITCZ band.
    func testCloudOpticalDepthAndHeightVary() {
        let key = EarthTexture.foldedSeed(1969)
        var taus: [Float] = [], tops: [Float] = []
        var itcz: Float = 0, itczN: Float = 0, highs: Float = 0, highsN: Float = 0
        for y in 0..<90 {
            let lat = 89 - Float(y) * 2
            for x in 0..<180 {
                let lon = Float(x) * 2 - 179
                let p = EarthTexture.sphere(latitude: lat, longitude: lon)
                let c = EarthTexture.cloud(latitude: lat, point: p, inland: -500, seed: key)
                taus.append(c.tau)
                if c.tau > 2 { tops.append(c.top) }
                if lon > 140 || lon < -120 {
                    if abs(lat - 7) < 3 { itcz += c.tau; itczN += 1 }
                    if abs(lat - 25) < 3 && lon > -170 && lon < -130 { highs += c.tau; highsN += 1 }
                }
            }
        }
        taus.sort(); tops.sort()
        let thin = Float(taus.filter { $0 > 0.3 && $0 < 3 }.count) / Float(taus.count)
        let thick = Float(taus.filter { $0 > 15 }.count) / Float(taus.count)
        print("cloud: thin \(thin), thick \(thick), tops 10th/90th \(tops[tops.count / 10]) / \(tops[tops.count * 9 / 10])")
        XCTAssertGreaterThan(thin, 0.1, "thin veils")
        XCTAssertGreaterThan(thick, 0.04, "thick systems and towers")
        XCTAssertLessThan(tops[tops.count / 10], 3, "low cloud")
        XCTAssertGreaterThan(tops[tops.count * 9 / 10], 6, "high tops")
        XCTAssertGreaterThan(itcz / itczN, 2.5 * highs / highsN, "the ITCZ is cloudier than the subtropical high")
    }

    /// The disc as Tranquility Base sees it (`EarthLighting`): the map × max(μ0, 0) is what the
    /// renderer draws. The day side darkens gradually into a soft band into black at the
    /// terminator, not held bright to it and cut off; the
    /// air brightens the clear sea towards the lit limb, blue; the sea glints round the specular point.
    func testLitEarthTerminatorLimbAndGlint() {
        let width = 384, height = width / 2
        let config = TranquilityConfig()
        let view = SkyBuilder.earthView(config: config)
        let values = EarthLighting.radiance(width: width, seed: config.seed, view: view)
        XCTAssertEqual(values.count, width * height * 4)
        let sun = simd_normalize(view.sun), C = simd_normalize(view.toward)
        let half = simd_normalize(sun - C)
        let key = EarthTexture.foldedSeed(config.seed)
        var band = SIMD3<Float>(repeating: 0), mid = SIMD3<Float>(repeating: 0), centre = SIMD3<Float>(repeating: 0)
        var limb = SIMD3<Float>(repeating: 0), limbN: Float = 0, centreN: Float = 0
        // Mean drawn luminance by the sun's height (μ0).
        let lumBins: [ClosedRange<Float>] = [0...0.02, 0.02...0.06, 0.06...0.12, 0.12...0.25, 0.25...0.5, 0.7...1]
        var lumSum = [Float](repeating: 0, count: lumBins.count), lumN = [Float](repeating: 0, count: lumBins.count)
        var glint: [Float] = [], ring: [Float] = [], away: [Float] = []
        for j in 0..<height {
            for i in 0..<width {
                let g = EarthLighting.View.texel(i, j, width: width)
                let N = view.normal(latitude: g.lat, longitude: g.lon)
                let mu0 = simd_dot(N, sun), muV = simd_dot(N, -C)
                let k = (j * width + i) * 4
                let v = SIMD3(Float(values[k]), Float(values[k + 1]), Float(values[k + 2]))
                XCTAssertTrue(v.x.isFinite && v.min() >= 0, "texel \(i), \(j): \(v)")
                guard muV > 0, mu0 > 0 else { continue }
                let drawn = v * mu0
                let lum = 0.2126 * drawn.x + 0.7152 * drawn.y + 0.0722 * drawn.z
                for (k, r) in lumBins.enumerated() where r.contains(mu0) { lumSum[k] += lum; lumN[k] += 1 }
                if mu0 < 0.03 { band += drawn }
                if mu0 > 0.4 && mu0 < 0.6 { mid += drawn }
                // Clear sea near the specular point and at the same sun height well away from it.
                let p = EarthTexture.sphere(latitude: g.lat, longitude: g.lon)
                let s = EarthTexture.sample(latitude: g.lat, longitude: g.lon, point: p, seed: key)
                guard s.surface.water > 0.99, s.cloud.tau < 0.3 else { continue }
                // Clear sea: towards the limb (the air's path long) and at the middle of the disc.
                if mu0 > 0.3 && muV > 0.15 && muV < 0.35 { limb += drawn; limbN += 1 }
                if mu0 > 0.3 && muV > 0.85 { centre += drawn; centreN += 1 }
                guard mu0 > 0.5 else { continue }
                let off = acos(min(simd_dot(N, half), 1)) * 180 / .pi
                if off < 6 { glint.append(drawn.y) } else if off > 8 && off < 15 { ring.append(drawn.y) } else if off > 25 { away.append(drawn.y) }
            }
        }
        print("lit Earth: band \(band), mid \(mid), limb \(limb), centre \(centre); glint \(glint.count), away \(away.count)")
        // The day side darkens gradually into the terminator: brightness falls steadily with the
        // sun's height over the last 30° and on into a soft band into black, not held up to the
        // terminator and cut off there (a dome sliced with a knife).
        let mean = lumBins.indices.map { k in lumSum[k] / max(lumN[k], 1) }
        print("lit Earth by μ0 \(lumBins): \(mean)")
        for k in 1..<lumBins.count { XCTAssertGreaterThan(mean[k], 1.15 * mean[k - 1], "brighter with the sun higher: \(mean)") }
        XCTAssertLessThan(mean[0], 0.03 * mean[5], "black at the terminator")
        XCTAssertLessThan(mean[1], 0.15 * mean[5], "a soft twilight band")
        XCTAssertLessThan(mean[4], 0.75 * mean[5], "dimmer over the last 30°")
        XCTAssertLessThan((band.x + band.y + band.z) / max(mid.x + mid.y + mid.z, 1e-6), 0.1)
        // Towards the lit limb the air's own light brightens the clear sea, and it is blue.
        XCTAssertGreaterThan(limbN, 3)
        XCTAssertGreaterThan(centreN, 3)
        limb /= max(limbN, 1); centre /= max(centreN, 1)
        XCTAssertGreaterThan(limb.z, 1.4 * centre.z, "the air brightens towards the limb")
        XCTAssertGreaterThan(limb.z, 2 * limb.x, "a blue limb, not a white one")
        // The glint.
        XCTAssertGreaterThan(glint.count, 3)
        XCTAssertGreaterThan(away.count, 3)
        // A compact glint: bright clear sea within 6° of the specular point (in the waves' normals;
        // the specular point itself lies under a cluster, so its brightest clear patch, not the
        // mean: the core is ~2° and most of the 6° is the dark sea round it), the sea 8-15° off no
        // brighter than far from it (with the broad lobe it was a haze over all of it).
        let maxGlint = glint.max() ?? 0, meanAway = away.reduce(0, +) / Float(max(away.count, 1))
        let meanRing = ring.reduce(0, +) / Float(max(ring.count, 1))
        print("glint: brightest \(maxGlint), 8-15° off \(meanRing), away \(meanAway)")
        XCTAssertGreaterThan(maxGlint, 3 * meanAway, "the sea glints round the specular point")
        XCTAssertGreaterThan(ring.count, 3)
        XCTAssertLessThan(meanRing, 1.5 * meanAway, "a compact glint, not a broad haze")
    }

    /// The terminator is narrow: the day side follows the cosine down to the last few degrees (no
    /// broad fade dimming its last 13°, a vignette), then dies over ~3-5° to black before μ0 = 0,
    /// where the renderer cuts it off; high cloud tops keep the light a little longer than the sea.
    func testNarrowTerminatorWithLitCloudTops() {
        XCTAssertEqual(EarthLighting.twilight(0), 0)
        XCTAssertEqual(EarthLighting.twilight(0, cloudTop: 14), 0, "black at the terminator, even the highest tops")
        XCTAssertEqual(EarthLighting.twilight(0.09), 1, accuracy: 1e-4, "no fade 5° in")
        XCTAssertGreaterThan(EarthLighting.twilight(0.035), 0.2)
        XCTAssertLessThan(EarthLighting.twilight(0.035), 0.8)
        XCTAssertGreaterThan(EarthLighting.twilight(0.03, cloudTop: 12), EarthLighting.twilight(0.03) + 0.2,
                             "the high tops catch the last light")
        // Drawn brightness at 8-15° from the terminator against the middle of the day side: the
        // cosine's ~0.2, not dimmed further by the fade.
        let width = 256
        let config = TranquilityConfig()
        let view = SkyBuilder.earthView(config: config)
        let values = EarthLighting.radiance(width: width, seed: config.seed, view: view)
        let sun = simd_normalize(view.sun), C = simd_normalize(view.toward)
        var low: Float = 0, lowN: Float = 0, high: Float = 0, highN: Float = 0
        for j in 0..<(width / 2) {
            for i in 0..<width {
                let g = EarthLighting.View.texel(i, j, width: width)
                let N = view.normal(latitude: g.lat, longitude: g.lon)
                let mu0 = simd_dot(N, sun)
                guard simd_dot(N, -C) > 0.3, mu0 > 0 else { continue }
                let k = (j * width + i) * 4
                let lum = (0.2126 * Float(values[k]) + 0.7152 * Float(values[k + 1]) + 0.0722 * Float(values[k + 2])) * mu0
                if mu0 > 0.14 && mu0 < 0.26 { low += lum / mu0; lowN += 1 }
                if mu0 > 0.7 { high += lum / mu0; highN += 1 }
            }
        }
        XCTAssertGreaterThan(lowN, 10)
        XCTAssertGreaterThan(highN, 10)
        // Per unit μ0 (the albedo the disc shows), 8-15° from the terminator is not darker than
        // the middle by more than the air's reddening and the scene's variety.
        print("terminator: ρ/μ0 at μ0 0.14-0.26 \(low / lowN), above 0.7 \(high / highN)")
        XCTAssertGreaterThan(low / lowN, 0.6 * high / highN, "the day side fades too early")
    }

    /// The continents have their terrain at the texture's resolution: mountain belts, salt pans,
    /// dune fields and river valleys, not soft blobs of one colour.
    func testLandHasTerrainDetail() {
        let key = EarthTexture.foldedSeed(19_690_720)
        func albedo(_ lat: Float, _ lon: Float) -> SIMD3<Float> {
            let p = EarthTexture.sphere(latitude: lat, longitude: lon)
            let d = EarthTexture.coast(latitude: lat, longitude: lon, point: p, seed: key)
            return EarthTexture.surface(latitude: lat, longitude: lon, point: p, distance: d, seed: key).albedo
        }
        func lum(_ c: SIMD3<Float>) -> Float { simd_dot(c, SIMD3(0.2126, 0.7152, 0.0722)) }
        // Australia's interior at ~10 km: varied, a texture of light and dark, not one paint.
        var values: [Float] = []
        for y in 0..<60 {
            for x in 0..<80 {
                let lat = -20 - Float(y) * 0.1, lon = 124 + Float(x) * 0.1
                values.append(lum(albedo(lat, lon)))
            }
        }
        let mean = values.reduce(0, +) / Float(values.count)
        let sd = sqrt(values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count))
        // Texel to texel, too: the next sample 0.1° on.
        var step: Float = 0
        for i in 1..<values.count where i % 80 != 0 { step += abs(values[i] - values[i - 1]) }
        step /= Float(values.count - 60)
        print("Australia's interior: mean \(mean), sd \(sd), mean step \(step)")
        XCTAssertGreaterThan(sd / mean, 0.15, "a blob of one colour")
        XCTAssertGreaterThan(step / mean, 0.04, "no detail at the texel scale")
        // Lake Eyre's salt is pale against the red desert round it.
        XCTAssertGreaterThan(lum(albedo(-28.4, 137.3)), 1.5 * lum(albedo(-27.0, 133.0)), "Lake Eyre")
        // New Guinea's cordillera: rock and snow-free forest differ from the lowland forest.
        XCTAssertNotEqual(albedo(-4.5, 139.5), albedo(-7.5, 140.5))
        let (onBelt, _) = EarthTerrain.belt(latitude: -4.5, longitude: 139.5)
        XCTAssertGreaterThan(onBelt, 0.8, "the cordillera's crest")
        XCTAssertEqual(EarthTerrain.belt(latitude: -27, longitude: 133).cover, 0, "the desert is not a range")
    }

    /// The clouds are made of smooth gradient noise, not cells: no cracks. Along a line through
    /// the Pacific's weather, 10 km steps, the cloud's albedo (what the disc shows) seldom dips
    /// in a sharp V a step wide between brighter neighbours, as it did along every crease of the
    /// billowy |noise| that drew the masses as cracked tiles.
    func testCloudsAreSmoothNotCellular() {
        let key = EarthTexture.foldedSeed(19_690_720)
        var a: [Float] = []
        for i in 0..<6000 {
            // Along the southern storm track's fronts and on up through the tropics.
            let lat = -50 + Float(i) * 0.09 * 0.25, lon = -175 + Float(i) * 0.09
            let p = EarthTexture.sphere(latitude: lat, longitude: lon)
            a.append(EarthTexture.cloudAlbedo(EarthTexture.cloud(latitude: lat, point: p, inland: -500, seed: key).tau))
        }
        func cracks(_ a: [Float]) -> (cloudy: Int, cracks: Int) {
            var cloudy = 0, cracks = 0
            for i in 2..<(a.count - 2) {
                guard min(a[i - 2], a[i + 2]) > 0.2 else { continue }
                cloudy += 1
                if a[i] < a[i - 1] - 0.06 && a[i] < a[i + 1] - 0.06 { cracks += 1 }
            }
            return (cloudy, cracks)
        }
        var d1: Float = 0
        for i in 1..<a.count { d1 += abs(a[i] - a[i - 1]) }
        d1 /= Float(a.count - 1)
        let (cloudy, n) = cracks(a)
        let rate = Float(n) / Float(max(cloudy, 1))
        // The control: the billowy |noise| the masses were made of (cells of ~50-100 km), as thick cloud.
        var control: [Float] = []
        for i in 0..<6000 {
            let lat = -50 + Float(i) * 0.09 * 0.25, lon = -175 + Float(i) * 0.09
            var q = EarthTexture.sphere(latitude: lat, longitude: lon) * 80, sum: Float = 0, amp: Float = 1, total: Float = 0
            for o in 0..<4 {
                let v = EarthTexture.noise(q, seed: key &+ UInt32(o) &* 7919)
                sum += (sqrt(v * v + 0.0225) - 0.15) * amp
                total += amp; amp *= 0.5; q = q * 2.03 + SIMD3(3.1, 1.7, 2.3)
            }
            control.append(EarthTexture.cloudAlbedo(4 + 30 * min(sum / total * 2.2, 1)))
        }
        let c = cracks(control)
        let controlRate = Float(c.cracks) / Float(max(c.cloudy, 1))
        print("cloud albedo: mean |Δ| \(d1), \(cloudy) cloudy steps, \(n) one-step cracks (\(rate)); billowy control \(controlRate)")
        XCTAssertGreaterThan(controlRate, 3 * rate + 0.002, "the measure sees the old cells' creases")
        XCTAssertGreaterThan(d1, 0.002, "no texture at all")
        XCTAssertGreaterThan(cloudy, 300, "the line crosses cloud")
        XCTAssertLessThan(rate, 0.01, "cracks: the cloud breaks into cells")
    }

    /// Opt-in dump, shared with the content texture helpers.
    private func writeDebugPNG(_ asset: TextureAsset) throws {
        guard let directory = ProcessInfo.processInfo.environment["TRANQ_DEBUG_DIR"] else { return }
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let path = URL(fileURLWithPath: directory).appendingPathComponent("earth-albedo.png").path
        TextureGen.writePNG(asset, to: path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }
}
