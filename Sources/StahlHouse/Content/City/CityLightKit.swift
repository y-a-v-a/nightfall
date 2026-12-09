import DemoKit
import Foundation
import Nightfall
import simd

/// What a city light is, for tests, previews and statistics.
enum CityLightCategory: UInt8, CaseIterable, Sendable {
    case streetLight, freewayLight, traffic, signal, commercial, billboard, residential, parking, dealership,
         gasStation, stadium, industrial, harbour, pier, boat, airport, beacon, hillHouse, landmark, island, refinery
}

/// Lights being generated, with their categories kept alongside.
struct CityLightList: Sendable {
    var lights: [DistantLight] = []
    var categories: [CityLightCategory] = []

    mutating func add(_ p: SIMD3<Float>, _ color: SIMD3<Float>, _ cd: Float, size: Float, seed: Float, _ cat: CityLightCategory) {
        lights.append(DistantLight(position: p, color: color, intensity: cd, size: size, flickerSeed: seed))
        categories.append(cat)
    }

    mutating func append(_ other: CityLightList) {
        lights.append(contentsOf: other.lights)
        categories.append(contentsOf: other.categories)
    }

    var count: Int { lights.count }
}

/// Photometric assumptions for the city lights.
///
/// `DistantLight.intensity` is the luminous intensity (cd) **towards a viewer on
/// the hills**: the house sees almost the whole basin from 1–15° above each lamp's
/// horizontal plane. For a street lamp that is the high-angle tail of its
/// distribution (lens glare) plus the lit pavement around it seen at a grazing
/// angle, so it is written as `lumens × visibleFraction / 4π`, where
/// `visibleFraction` (≈ the fraction an isotropic lamp would put in that
/// direction) depends on the optic:
///   - LED cobra head (semi-cutoff, 2010s): 0.35
///   - HPS with a drop (sag) lens (1975–2010): 0.45
///   - 1960 open-bowl incandescent / mercury "electroliers": 0.7
/// Lamp flux: LED arterial 12,000 lm, residential 5,000 lm; HPS 250 W arterial
/// 27,500 lm, 100 W residential 9,500 lm; 1960 incandescent residential 4,000 lm,
/// mercury 175 W 7,000 lm and 400 W 21,000 lm on boulevards.
enum CityPhotometry {
    static func candela(lumens: Float, visibleFraction: Float) -> Float { lumens * visibleFraction / (4 * .pi) }

    /// Colour and intensity of a street lamp for a road class, an era and the city it stands in.
    /// `pick` and `jitter` are uniform random numbers in [0, 1).
    ///
    /// What makes the view read as Los Angeles is the hierarchy: arterial lamps are bright (tall poles,
    /// wide pavement, glare from the lens seen from above, and nothing in front of them), while
    /// residential lamps are low-output cut-off heads under street trees, so most of their light never
    /// reaches the hills. Hence the per-class visible fractions below; a boulevard lamp ends up about
    /// 20× (4.3 stops) brighter than a residential one.
    ///
    /// `stretch` is a random number shared by a ~1.2 km stretch of road. Old lamps (HPS, metal halide)
    /// survive in whole stretches, not as single dots.
    static func streetLamp(_ cls: RoadClass, era: LightingEra, at p: SIMD2<Float>, pick: Float, jitter: Float,
                           stretch: Float = 1) -> (SIMD3<Float>, Float) {
        let major = cls == .boulevard || cls == .freeway
        // Lamp flux and visible fraction per road class (LED era; older eras scale from these).
        let (ledLumens, ledFraction): (Float, Float)
        switch cls {
        case .freeway: (ledLumens, ledFraction) = (16_000, 0.32)
        case .boulevard: (ledLumens, ledFraction) = (14_000, 0.55)
        case .avenue: (ledLumens, ledFraction) = (9_000, 0.45)
        case .residential: (ledLumens, ledFraction) = (4_500, 0.08)
        }
        let classScale = ledFraction / 0.45   // relative visibility against an arterial sag-lens head
        switch era {
        case .led:
            // City of LA chose 4000 K; LA County (unincorporated) 2700 K; West Hollywood and Beverly Hills
            // assumed 3000 K; other cities 3000–4000 K. Old sodium survives in stretches, metal halide here and there.
            if stretch < (cls == .residential ? 0.05 : 0.09) {
                let hps: Float = cls == .residential ? 9_500 : 27_500
                return (Photometry.sodium + SIMD3(0, (jitter - 0.5) * 0.06, 0), candela(lumens: hps, visibleFraction: 0.45) * classScale)
            }
            if pick < 0.03 {
                return (ColorMath.blackbody(kelvin: 4300), candela(lumens: major ? 20_000 : 9_000, visibleFraction: 0.45) * classScale)
            }
            let k = jurisdictionKelvin(p) + (jitter - 0.5) * 300
            // 4000 K street LEDs read slightly green next to incandescent.
            let tint: SIMD3<Float> = k > 3500 ? SIMD3(0.95, 1.0, 0.93) : SIMD3(1, 1, 1)
            return (ColorMath.blackbody(kelvin: k) * tint, candela(lumens: ledLumens, visibleFraction: ledFraction) * (0.9 + 0.2 * jitter))
        case .sodium:
            // ~95 % of City lights were HPS before 2009; mercury left on some side-street stretches.
            if stretch < 0.06 && !major {
                return (Photometry.mercury, candela(lumens: 7_000, visibleFraction: 0.6) * classScale)
            }
            if pick < 0.04 {
                return (ColorMath.blackbody(kelvin: 4000), candela(lumens: 20_000, visibleFraction: 0.45) * classScale)
            }
            let tint = Photometry.sodium + SIMD3(0, (jitter - 0.5) * 0.08, 0)
            let lm: Float = major ? 27_500 : (cls == .avenue ? 16_000 : 9_500)
            return (tint, candela(lumens: lm, visibleFraction: 0.45) * classScale * (0.9 + 0.2 * jitter))
        case .shulman1960:
            // 1964 national mix: ~60 % incandescent, ~39 % mercury; LA put mercury on its main streets first.
            // Open bowls send more light up (0.7), but residential electroliers still sit under trees.
            let mercuryShare: Float = major ? 0.75 : (cls == .avenue ? 0.5 : 0.2)
            let open = classScale * 0.7 / 0.45
            if pick < mercuryShare {
                return (Photometry.mercury, candela(lumens: major ? 21_000 : 7_000, visibleFraction: 0.45) * open * (0.8 + 0.4 * jitter))
            }
            return (ColorMath.blackbody(kelvin: 2500 + 300 * jitter), candela(lumens: major ? 10_000 : 4_000, visibleFraction: 0.45) * open)
        }
    }

    /// Street-light colour temperature by jurisdiction (LED era). [E] boundaries.
    static func jurisdictionKelvin(_ p: SIMD2<Float>) -> Float {
        // West Hollywood (Doheny to La Brea, Sunset to Beverly-ish) and Beverly Hills.
        if p.x > -1830 && p.x < 2000 && p.y < 2500 { return 3000 }
        if p.x > -4800 && p.x <= -1830 && p.y < 4500 { return 3000 }
        // Unincorporated LA County pockets: View Park / Ladera Heights, Marina del Rey, East LA.
        if simd_distance(p, SIMD2(1200, 11500)) < 1800 { return 2700 }
        if simd_distance(p, SIMD2(-7600, 14200)) < 1200 { return 2700 }
        if p.x > 14000 && p.x < 20000 && p.y > 3000 && p.y < 9000 { return 2700 }
        // Other cities (Santa Monica, Culver City, Inglewood, the South Bay, Long Beach): 3000 K.
        if p.x < -9000 || (p.x < -2500 && p.y > 9000 && p.y < 13000) || p.y > 20000 { return 3000 }
        return 4000
    }

    // Vehicles. A low beam's above-horizontal light (the part a viewer above the road sees when the car is
    // driving towards them) is limited to a few hundred cd per lamp; side-on a headlamp shows ~30–60 cd.
    // A pair of tail lamps is 2 × 5–20 cd from behind, more with the third brake light and wide LED
    // clusters; seen side-on, the wrap-around lenses still show ~6 cd.
    static func headlightPair(cosToViewer c: Float) -> Float { 40 + 450 * pow(max(0, c), 3) }
    static func tailPair(cosToViewer c: Float) -> Float { 6 + 34 * max(0, -c) }
    static let headlightLED = ColorMath.blackbody(kelvin: 5600)
    static let headlightHalogen = ColorMath.blackbody(kelvin: 3300)
    static let tailRed = SIMD3<Float>(1.0, 0.04, 0.02)

    // Signals (12-inch LED heads, 365 cd on axis; seen from above and off-axis, ~30–60 cd).
    static let signalRed = SIMD3<Float>(1.0, 0.05, 0.02)
    static let signalGreen = SIMD3<Float>(0.15, 1.0, 0.55)
    static let signalAmber = SIMD3<Float>(1.0, 0.55, 0.02)

    /// Shop signage colours: neon red, pink, blue, green, amber, warm and cool white.
    static let signColors: [SIMD3<Float>] = [
        SIMD3(1.0, 0.07, 0.04), SIMD3(1.0, 0.22, 0.55), SIMD3(0.18, 0.35, 1.0), SIMD3(0.2, 1.0, 0.4),
        SIMD3(1.0, 0.62, 0.08), ColorMath.blackbody(kelvin: 3000), ColorMath.blackbody(kelvin: 5500), SIMD3(0.6, 0.2, 1.0),
    ]

    // Storefront: a lit shop window (~6–10 m² at 50–150 nits) seen obliquely: 200–900 cd.
    // Billboard: 14 × 48 ft (62 m²) floodlit or digital at 150–300 nits, seen at ~45°: 5,000–12,000 cd.
    // Parking-lot pole: 400 W metal halide shoebox (36,000 lm, full cut-off), seen as its lit pavement: ~300 cd.
    // Car dealership pole: 1,000 W metal halide (110,000 lm, forward throw): ~1,400 cd.
    // Gas-station canopy: recessed LED canopy lights over bright concrete: ~450 cd per canopy light.
    // These stay below a boulevard lamp (~600 cd) so the arterials keep the top of the hierarchy.
    // Stadium light bank: 12 × 1,500 W metal halide (~1.9 Mlm) aimed at the field; glare towards the hills ~40,000 cd.
    // House window: ~1.5 m² at 10–30 nits behind curtains: 15–45 cd; porch light (800 lm bulb in a lantern): ~40 cd.
    // Obstruction lights: L-810 steady red 32.5 cd; L-864 flashing red 2,000 cd peak, ~400 cd time-averaged.
}

/// Masks for where city lights may go.
struct CityMask: @unchecked Sendable {
    let terrain: TerrainModel
    let network: RoadNetwork
    let era: LightingEra
    /// Inside this radius the hillside belongs to the near neighbourhood (TerrainBuilder).
    static let nearRadius: Float = 1500

    /// Inside a park, cemetery, golf course or similar dark area.
    func inVoid(_ p: SIMD2<Float>) -> Bool {
        for (_, c, r, a) in CityGeo.voids {
            let d = p - c
            if abs(d.x) > max(r.x, r.y) || abs(d.y) > max(r.x, r.y) { continue }
            let ca = cos(a), sa = sin(a)
            let l = SIMD2(d.x * ca - d.y * sa, d.x * sa + d.y * ca) / r
            if simd_length_squared(l) < 1 { return true }
        }
        if era == .shulman1960 && simd_distance(p, CityGeo.foxLot.center) < CityGeo.foxLot.radius { return true }
        return false
    }

    func industrialWeight(_ p: SIMD2<Float>) -> Float {
        var w: Float = 0
        for (c, r) in CityGeo.industrial {
            w = max(w, smoothBump(p, center: c, radius: r))
        }
        return w
    }

    /// Flat, dry, outside parks: where the grid of houses and streets is.
    func isFlats(_ p: SIMD2<Float>) -> Bool {
        terrain.hillMask(p.x, p.y) < 0.5 && terrain.coastDistance(p.x, p.y) > 25 && p.y < 55_000
    }

    /// Hillside that belongs to the city generator (beyond the near zone).
    func isFarHill(_ p: SIMD2<Float>) -> Bool {
        simd_length(p) > Self.nearRadius && terrain.hillMask(p.x, p.y) >= 0.5 && terrain.coastDistance(p.x, p.y) > 10 && p.y < 55_000
    }

    /// May a lamp of `road` stand at `p`?
    func allows(_ road: Road, at p: SIMD2<Float>) -> Bool {
        if let d = road.domain, network.domainIndex(at: p) != d { return false }
        if terrain.coastDistance(p.x, p.y) < 15 { return false }
        let hill = terrain.hillMask(p.x, p.y)
        if hill >= 0.5 {
            guard road.allowHills, simd_length(p) > Self.nearRadius else { return false }
        }
        if road.cls == .freeway { return true }
        if inVoid(p) { return road.cls == .boulevard && road.isNamed }
        return true
    }

    /// Share of residential lights (street lamps under trees, house windows) that the hills can see.
    /// Near the foot of the hills you look down between the trees; farther out the line of sight is
    /// only 1–3° above the ground and the canopy hides almost everything. Falls from `near` at 2 km
    /// to `far` at 12 km from the house.
    static func canopyVisibility(_ p: SIMD2<Float>, near: Float, far: Float) -> Float {
        near + (far - near) * smoothstep(2_000, 12_000, simd_length(p))
    }

    /// Distance-based thinning so far-away lights merge into fewer, brighter points
    /// (total flux is preserved). Returns the keep factor (1, 2, 4).
    static func lodFactor(_ p: SIMD2<Float>) -> Int {
        let d = simd_length(p)
        if d < 18_000 { return 1 }
        if d < 34_000 { return 2 }
        return 4
    }
}
