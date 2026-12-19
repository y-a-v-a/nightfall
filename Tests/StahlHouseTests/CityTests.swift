import DemoKit
import Nightfall
import simd
@testable import StahlHouse
import XCTest

final class CityTests: XCTestCase {
    static let terrain = TerrainModel.shared
    static func config(_ era: LightingEra) -> StahlConfig {
        var c = StahlConfig()
        c.era = era
        c.debugDirectory = nil
        return c
    }
    /// Generated once per era and shared by the tests (≈ 0.2 s each).
    static let led = CityBuilder.generateLights(config: config(.led), terrain: terrain)
    static let sodium = CityBuilder.generateLights(config: config(.sodium), terrain: terrain)
    static let y1960 = CityBuilder.generateLights(config: config(.shulman1960), terrain: terrain)

    func testDeterministic() {
        let again = CityBuilder.generateLights(config: Self.config(.led), terrain: Self.terrain)
        XCTAssertEqual(again.list.count, Self.led.list.count)
        XCTAssertEqual(again.network.blocks.count, Self.led.network.blocks.count)
        func digest(_ l: CityLightList) -> Double {
            var s = 0.0
            for (i, d) in l.lights.enumerated() where i % 97 == 0 {
                s += Double(d.position.x) * 1e-3 + Double(d.position.z) * 7e-4 + Double(d.intensity) * Double(i % 13)
            }
            return s
        }
        XCTAssertEqual(digest(again.list), digest(Self.led.list))
    }

    func testLightCounts() {
        // Round 2 art direction cut the residential fill (house windows and side-street lamps hidden by
        // trees) about 3–5×, so the LED city is now ~0.45 M points rather than 1 M.
        let n = Self.led.list.count
        XCTAssertGreaterThanOrEqual(n, 300_000, "LED-era city should have 0.3–1.5 M distant lights")
        XCTAssertLessThanOrEqual(n, 1_500_000)
        // 1960 had far fewer lights than today.
        XCTAssertLessThan(Self.y1960.list.count, n)
        XCTAssertGreaterThan(Self.y1960.list.count, n / 4)
        // Every category that should exist does.
        var counts = [CityLightCategory: Int]()
        for c in Self.led.list.categories { counts[c, default: 0] += 1 }
        for cat: CityLightCategory in [.streetLight, .traffic, .residential, .commercial, .airport, .harbour, .beacon, .hillHouse, .refinery, .island] {
            XCTAssertGreaterThan(counts[cat, default: 0], 0, "no \(cat) lights")
        }
    }

    /// East–west roads at the reference's Z offsets (measured at X = 0 unless noted).
    func testBoulevardsAtReferenceZ() {
        let net = Self.led.network
        let expected: [(String, Float, Float)] = [
            ("Sunset Blvd", 0, 441), ("Fountain Ave", 0, 689), ("Santa Monica Blvd", 0, 1091),
            ("Melrose Ave", 0, 1871), ("Beverly Blvd", 0, 2716), ("W 3rd St", 0, 3092),
            ("Wilshire Blvd", 0, 4059), ("Olympic Blvd", 0, 4621), ("Pico Blvd", 0, 5368),
            ("Venice Blvd", 0, 6764), ("I-10", 0, 7231), ("Franklin Ave", 3000, -495),
        ]
        for (name, x, z) in expected {
            guard let road = net.road(named: name) else { XCTFail("missing \(name)"); continue }
            guard let rz = RoadNetwork.z(of: road, atX: x) else { XCTFail("\(name) does not cross X=\(x)"); continue }
            XCTAssertEqual(rz, z, accuracy: 15, name)
        }
        // Wilshire reaches Downtown at the reference bearing (118.9°).
        if let w = net.road(named: "Wilshire Blvd"), let z = RoadNetwork.z(of: w, atX: 10123) {
            XCTAssertEqual(z, 5593, accuracy: 60)
        }
    }

    /// North–south avenues at the reference's X offsets.
    func testAvenuesAtReferenceX() {
        let net = Self.led.network
        let expected: [(String, Float)] = [
            ("Doheny Dr", -1804), ("Robertson Blvd", -1253), ("Crescent Heights Blvd", 399), ("Fairfax Ave", 806),
            ("La Brea Ave", 2409), ("Highland Ave", 2905), ("Western Ave", 5623), ("Vermont Ave", 7240),
        ]
        for (name, x) in expected {
            let pieces = net.roads.filter { $0.name == name }
            XCTAssertFalse(pieces.isEmpty, "missing \(name)")
            for r in pieces { for p in r.points { XCTAssertEqual(p.x, x, accuracy: 1, name) } }
        }
    }

    /// The light pattern follows the roads: Wilshire (Z 4059) is much brighter than a residential
    /// street of the generated grid (Z 4256), and a mid-block line (Z 4208) is nearly dark.
    func testLightsFollowBoulevards() {
        let l = Self.led.list
        var wilshire: Float = 0, residential: Float = 0, midBlock: Float = 0
        // Between Fairfax (806, a bright leading line whose lamps cross every Z band) and Gardner St (1562).
        for (i, d) in l.lights.enumerated() where l.categories[i] == .streetLight && d.position.x > 850 && d.position.x < 1520 {
            if abs(d.position.z - 4059) < 20 { wilshire += d.intensity }
            if abs(d.position.z - 4256) < 20 { residential += d.intensity }
            if abs(d.position.z - 4208) < 20 { midBlock += d.intensity }
        }
        XCTAssertGreaterThan(wilshire, 2 * residential)
        XCTAssertGreaterThan(residential, 3 * midBlock)
    }

    /// Intensity hierarchy: a named boulevard lamp is at least 10× a residential lamp, the generated
    /// secondary avenues sit between them, and the leading line (La Cienega) is the brightest arterial.
    func testRoadClassHierarchy() {
        let p = SIMD2<Float>(1000, 6000)   // City of LA, 4000 K
        func cd(_ c: RoadClass) -> Float {
            CityPhotometry.streetLamp(c, era: .led, at: p, pick: 0.5, jitter: 0.5).1
        }
        XCTAssertGreaterThan(cd(.boulevard), 10 * cd(.residential))
        XCTAssertGreaterThan(cd(.boulevard), 1.5 * cd(.avenue))
        XCTAssertGreaterThan(cd(.avenue), 4 * cd(.residential))
        // Lamps on La Cienega (x ≈ −600, south of Wilshire) out-shine the generated boulevards' lamps.
        let l = Self.led.list
        var lead: [Float] = [], other: [Float] = []
        for (i, d) in l.lights.enumerated() where l.categories[i] == .streetLight && d.position.z > 4500 && d.position.z < 7000 {
            if abs(d.position.x + 600) < 30 { lead.append(d.intensity) } else { other.append(d.intensity) }
        }
        XCTAssertGreaterThan(lead.count, 50)
        let leadMean = lead.reduce(0, +) / Float(lead.count), otherMax = other.sorted()[Int(Float(other.count) * 0.9)]
        XCTAssertGreaterThan(leadMean, otherMax, "the leading line should be brighter than 90 % of the other lamps")
    }

    /// Residential lights thin out with distance (canopy hides them at grazing angles).
    func testResidentialThinsWithDistance() {
        let l = Self.led.list
        var near = 0, far = 0
        for (i, d) in l.lights.enumerated() where l.categories[i] == .residential {
            let r = simd_length(SIMD2(d.position.x, d.position.z))
            if r > 3_000 && r < 5_000 { near += 1 }
            if r > 13_000 && r < 15_000 { far += 1 }
        }
        // The far ring has ~5× the area; with ~2.5× lower visibility it should still hold fewer than 3× the near count.
        XCTAssertGreaterThan(near, 0)
        XCTAssertLessThan(Float(far) / Float(near), 3)
    }

    /// Lit city windows stay at believable luminance and most windows are dark.
    func testWindowLuminance() {
        for era in [LightingEra.led, .shulman1960] {
            let scene = Scene()
            _ = CityMaterials(scene: scene, era: era)
            var count = 0
            for m in scene.materials where m.name.hasPrefix("city.") {
                guard let w = m.proceduralWindows else { continue }
                count += 1
                XCTAssertLessThanOrEqual(w.luminance, 200, m.name)
                XCTAssertGreaterThanOrEqual(w.luminance, 5, m.name)
                XCTAssertLessThanOrEqual(w.litFraction, 0.5, m.name)
                XCTAssertGreaterThanOrEqual(w.frameFraction, 0.25, "\(m.name): windows should be small within their cells")
                XCTAssertLessThanOrEqual(m.emissiveLuminance, 3, m.name)
            }
            XCTAssertGreaterThanOrEqual(count, 15)
        }
    }

    func testAllLightsInsideEmissionMap() {
        let lo = CityEmissionMap.boundsMin, hi = CityEmissionMap.boundsMax
        for era in [Self.led, Self.y1960] {
            let outside = era.list.lights.filter { $0.position.x < lo.x || $0.position.x > hi.x || $0.position.z < lo.y || $0.position.z > hi.y }
            XCTAssertEqual(outside.count, 0)
        }
    }

    /// No lights at sea except harbour, pier, boats, oil islands and Catalina.
    func testNoLightsInTheSea() {
        let allowed: Set<CityLightCategory> = [.harbour, .pier, .boat, .island]
        let l = Self.led.list
        var bad = [CityLightCategory: Int]()
        for (i, d) in l.lights.enumerated() where !allowed.contains(l.categories[i]) {
            if Self.terrain.coastDistance(d.position.x, d.position.z) < -30 { bad[l.categories[i], default: 0] += 1 }
        }
        XCTAssertTrue(bad.isEmpty, "lights at sea: \(bad)")
    }

    /// The era switch changes the colours: sodium is amber, LED whiter, 1960 mercury-blue-green and incandescent.
    func testEraColours() {
        func mean(_ l: CityLightList) -> SIMD3<Float> {
            var s = SIMD3<Float>.zero
            var n: Float = 0
            for (i, d) in l.lights.enumerated() where l.categories[i] == .streetLight { s += d.color; n += 1 }
            return s / max(1, n)
        }
        let led = mean(Self.led.list), sodium = mean(Self.sodium.list), old = mean(Self.y1960.list)
        // The LED era keeps ~9 % of arterial stretches on old sodium and has 2700–3000 K jurisdictions, so
        // its mean is warmer than pure 4000 K; sodium is still far more amber.
        XCTAssertGreaterThan(sodium.x / sodium.z, 1.7 * led.x / led.z, "sodium should be much more amber than LED")
        XCTAssertGreaterThan(simd_length(old - led), 0.05)
        XCTAssertGreaterThan(simd_length(old - sodium), 0.05)
    }

    /// 1960: no I-10 or I-405, no Century City towers.
    func testEra1960Network() {
        XCTAssertNil(Self.y1960.network.road(named: "I-405"))
        XCTAssertNil(Self.y1960.network.road(named: "I-10"))
        XCTAssertNotNil(Self.y1960.network.road(named: "US-101"))
        let towers1960 = CityGeo.towers.filter { !$0.modern }
        XCTAssertTrue(towers1960.contains { $0.name.contains("City Hall") })
        XCTAssertFalse(towers1960.contains { simd_distance($0.position, SIMD2(-4000, 4850)) < 800 })
    }

    /// The emission map holds upward luminance: 5 lm up per cd over a texel's area / π.
    /// The ground bounce warms the colour but keeps the luminance.
    func testEmissionMapUnits() {
        let p = SIMD3<Float>(1000, 100, 9000)
        let map = CityEmissionMap.render(lights: [DistantLight(position: p, color: SIMD3(1, 1, 1), intensity: 1000, size: 1, flickerSeed: 0)])
        let texel = (CityEmissionMap.boundsMax - CityEmissionMap.boundsMin) / Float(CityEmissionMap.resolution)
        let sum = map.reduce(SIMD3<Float>.zero, +)
        let expected = CityEmissionMap.upwardFluxPerCandela * 1000 / (.pi * texel.x * texel.y)
        XCTAssertEqual(ColorMath.luminance(sum), expected, accuracy: expected * 0.01)
        let tint = CityEmissionMap.groundTint
        XCTAssertEqual(ColorMath.luminance(tint), 1, accuracy: 1e-4)
        XCTAssertEqual(sum.x / sum.y, tint.x / tint.y, accuracy: 1e-3)
        XCTAssertEqual(sum.z / sum.y, tint.z / tint.y, accuracy: 1e-3)
        XCTAssertGreaterThan(tint.x, tint.y)
        XCTAssertLessThan(tint.z, tint.y)
    }
}
