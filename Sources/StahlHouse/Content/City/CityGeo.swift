import Foundation
import simd

/// Geography of Los Angeles for the city generator, in world metres
/// (X east, Z south, relative to the house origin; see `Site`).
///
/// Sources: docs/reference/stahl-house-and-la.md (boulevard Z offsets, avenue X
/// offsets, landmark table, freeway notes). Where the reference gives no number,
/// positions come from approximate latitude/longitude converted with `CityGeo.xz`
/// (local flat-earth scale: 92.19 km per degree of longitude and 110.94 km per
/// degree of latitude at 34.1° N, which reproduces the reference's landmark
/// table to within ~30 m). Those are marked [E] and are good to ~100–300 m.
enum CityGeo {
    /// World XZ of a latitude/longitude.
    static func xz(lat: Double, lon: Double) -> SIMD2<Float> {
        SIMD2(Float((lon + 118.37017) * 92_190), Float((34.10054 - lat) * 110_940))
    }

    // MARK: Roads

    enum Era: Sendable { case any, modern }   // modern = did not exist in 1960

    struct NamedRoad: Sendable {
        var name: String
        var cls: RoadClass
        var points: [SIMD2<Float>]
        /// 0 = residential frontage, 1 = brightest commercial strip.
        var commercial: Float
        var era: Era = .any
    }

    /// Curving or diagonal named roads, as polylines.
    static let curvedRoads: [NamedRoad] = [
        // Sunset Blvd: along the foot of the hills from the Pacific Coast Highway to Downtown.
        // Crosses the house's meridian at Z = 441 (reference); Sunset Tower (−180, 605) stands on its north side.
        NamedRoad(name: "Sunset Blvd", cls: .boulevard, points: [
            SIMD2(-16960, 7050), SIMD2(-15500, 5900), SIMD2(-13800, 5000), SIMD2(-12000, 4500), SIMD2(-10000, 3900),
            SIMD2(-8600, 3500), SIMD2(-7600, 3150), SIMD2(-6000, 2650), SIMD2(-4500, 2200), SIMD2(-3500, 1950),
            SIMD2(-2600, 1550), SIMD2(-1804, 1150), SIMD2(-1400, 960), SIMD2(-1000, 830), SIMD2(-600, 720),
            SIMD2(-330, 655), SIMD2(-150, 560), SIMD2(0, 441), SIMD2(150, 395), SIMD2(400, 322), SIMD2(806, 274),
            SIMD2(2409, 265), SIMD2(3980, 265), SIMD2(5623, 280), SIMD2(7240, 315), SIMD2(8200, 900),
            SIMD2(9100, 2100), SIMD2(10000, 3200), SIMD2(11000, 3900), SIMD2(11800, 4300),
        ], commercial: 0.75),
        // Wilshire Blvd: Santa Monica → Westwood → Beverly Hills → Z = 4059 below the house (reference) →
        // Miracle Mile → Koreatown (5640, 4311) → MacArthur Park → Downtown (Wilshire Grand 10123, 5593).
        NamedRoad(name: "Wilshire Blvd", cls: .boulevard, points: [
            SIMD2(-12430, 8740), SIMD2(-10400, 7350), SIMD2(-8510, 6200), SIMD2(-7900, 5500), SIMD2(-6840, 4600),
            SIMD2(-5650, 4100), SIMD2(-4500, 3800), SIMD2(-3600, 3700), SIMD2(-2800, 3665), SIMD2(-2000, 3720),
            SIMD2(-1250, 3850), SIMD2(-600, 3985), SIMD2(0, 4059), SIMD2(800, 4068), SIMD2(1600, 4078),
            SIMD2(2409, 4090), SIMD2(3240, 4120), SIMD2(4500, 4200), SIMD2(5640, 4311), SIMD2(7240, 4420),
            SIMD2(8000, 4600), SIMD2(8650, 4900), SIMD2(9500, 5300), SIMD2(10123, 5593), SIMD2(10500, 5800),
        ], commercial: 0.8),
        // Santa Monica Blvd: Z = 1091 through West Hollywood (reference), turning south-west (heading ~229°)
        // at Doheny into Beverly Hills, past Century City and Westwood to the ocean.
        NamedRoad(name: "Santa Monica Blvd", cls: .boulevard, points: [
            SIMD2(-11660, 9320), SIMD2(-9500, 7600), SIMD2(-7700, 5900), SIMD2(-6690, 4850), SIMD2(-5300, 4300),
            SIMD2(-4310, 4000), SIMD2(-3500, 3300), SIMD2(-2700, 2200), SIMD2(-1804, 1091), SIMD2(-1000, 1091),
            SIMD2(4000, 1091), SIMD2(9000, 1091), SIMD2(9600, 1500),
        ], commercial: 0.7),
        // San Vicente Blvd: the diagonal (NW → SE) past the Beverly Center, crossing Wilshire at the house meridian.
        NamedRoad(name: "San Vicente Blvd", cls: .avenue, points: [
            SIMD2(-930, 1091), SIMD2(-860, 1871), SIMD2(-780, 2716), SIMD2(-560, 3300), SIMD2(0, 4140),
            SIMD2(900, 5000), SIMD2(1600, 5700), SIMD2(2300, 6764),
        ], commercial: 0.35),
        // La Cienega Blvd: tilted ~3°, bending south-west into the Baldwin Hills gap south of the I-10.
        NamedRoad(name: "La Cienega Blvd", cls: .boulevard, points: [
            SIMD2(-560, 650), SIMD2(-588, 2850), SIMD2(-650, 7231), SIMD2(-900, 8000), SIMD2(-1700, 9300),
            SIMD2(-1500, 11300), SIMD2(-700, 13500), SIMD2(-350, 17000), SIMD2(-300, 21000),
        ], commercial: 0.5),
        NamedRoad(name: "Hollywood Blvd", cls: .boulevard, points: [
            SIMD2(600, -110), SIMD2(1800, -115), SIMD2(4000, -117), SIMD2(6200, -100), SIMD2(6900, 300),
        ], commercial: 0.9),
        NamedRoad(name: "Fountain Ave", cls: .avenue, points: [
            SIMD2(-900, 700), SIMD2(0, 689), SIMD2(4000, 600), SIMD2(8000, 580),
        ], commercial: 0.1),
        NamedRoad(name: "Beverly Blvd", cls: .boulevard, points: [
            SIMD2(-2900, 2716), SIMD2(7000, 2716), SIMD2(8500, 3100), SIMD2(9600, 3900), SIMD2(10200, 4500),
        ], commercial: 0.55),
        NamedRoad(name: "W 3rd St", cls: .avenue, points: [
            SIMD2(-2700, 3092), SIMD2(8000, 3092), SIMD2(9000, 3500), SIMD2(9800, 4300),
        ], commercial: 0.4),
        NamedRoad(name: "Melrose Ave", cls: .boulevard, points: [SIMD2(-1500, 1871), SIMD2(7900, 1871)], commercial: 0.7),
        NamedRoad(name: "Franklin Ave", cls: .avenue, points: [SIMD2(2000, -495), SIMD2(6500, -495)], commercial: 0.2),
        NamedRoad(name: "Olympic Blvd", cls: .boulevard, points: [
            SIMD2(-12000, 9900), SIMD2(-9000, 7800), SIMD2(-5800, 4621), SIMD2(9500, 4621), SIMD2(11500, 6600),
        ], commercial: 0.45),
        NamedRoad(name: "Pico Blvd", cls: .boulevard, points: [
            SIMD2(-11800, 10400), SIMD2(-8800, 8400), SIMD2(-5800, 5368), SIMD2(9500, 5368), SIMD2(11000, 6800),
        ], commercial: 0.45),
        NamedRoad(name: "Venice Blvd", cls: .boulevard, points: [
            SIMD2(-10100, 12700), SIMD2(-7600, 9300), SIMD2(-5800, 6764), SIMD2(9200, 6764), SIMD2(10200, 6900),
        ], commercial: 0.4),
    ]

    /// Straight north–south arterials: (name, X, Z from, Z to, class, commercial). X values for the
    /// first group are the reference's (measured at Z ≈ 2.85 km); the rest are [E] from longitude.
    static let northSouth: [(String, Float, Float, Float, RoadClass, Float)] = [
        ("Beverly Dr", -2820, 1900, 5500, .avenue, 0.4),
        ("Doheny Dr", -1804, 1150, 3800, .avenue, 0.15),
        ("Robertson Blvd", -1253, 900, 8000, .avenue, 0.45),
        ("Kings Rd", -181, 560, 2716, .residential, 0),
        ("N Sweetzer Ave", 15, 441, 3092, .residential, 0),
        ("Crescent Heights Blvd", 399, 322, 7231, .avenue, 0.3),
        ("Laurel Ave", 499, 322, 3092, .residential, 0),
        ("Fairfax Ave", 806, 274, 9200, .boulevard, 0.55),
        ("Gardner St", 1562, 265, 3092, .residential, 0),
        ("La Brea Ave", 2409, 265, 26000, .boulevard, 0.6),
        ("Highland Ave", 2905, -495, 4090, .boulevard, 0.5),
        ("Crenshaw Blvd", 3240, 4120, 34000, .boulevard, 0.5),
        ("Cahuenga Blvd", 3500, -495, 1091, .avenue, 0.5),
        ("Vine St", 3980, -495, 4100, .avenue, 0.55),
        ("Arlington Ave", 4400, 4300, 12000, .avenue, 0.2),
        ("Gower St", 4600, -495, 1871, .avenue, 0.25),
        ("Van Ness Ave", 5050, 600, 9000, .avenue, 0.25),
        ("Western Ave", 5623, -500, 36000, .boulevard, 0.65),
        ("Normandie Ave", 6400, -300, 28000, .avenue, 0.4),
        ("Vermont Ave", 7240, -1300, 34000, .boulevard, 0.6),
        ("Hoover St", 7950, 300, 9000, .avenue, 0.3),
        ("Figueroa St", 8040, 6600, 34000, .boulevard, 0.45),
        ("Broadway", 8550, 7000, 20000, .avenue, 0.45),
        ("Main St", 8960, 7000, 25000, .avenue, 0.35),
        ("Central Ave", 10500, 6900, 22000, .avenue, 0.35),
        ("Alameda St", 11000, 7000, 36000, .avenue, 0.15),
        ("Overland Ave", -4900, 5000, 9500, .avenue, 0.2),
        ("Aviation Blvd", -700, 16000, 25000, .avenue, 0.2),
        ("Inglewood Ave", 850, 15500, 28000, .avenue, 0.3),
        ("Hawthorne Blvd", 1600, 15500, 34000, .boulevard, 0.6),
    ]

    /// Straight east–west arterials: (name, Z, X from, X to, class, commercial). [E] from latitude.
    static let eastWest: [(String, Float, Float, Float, RoadClass, Float)] = [
        ("Washington Blvd", 6200, -5800, 11500, .avenue, 0.3),
        ("Adams Blvd", 7530, -1500, 11500, .avenue, 0.3),
        ("Jefferson Blvd", 8400, -5800, 11500, .avenue, 0.3),
        ("Exposition Blvd", 9100, 0, 9000, .avenue, 0.15),
        ("Martin Luther King Jr Blvd", 9900, 1500, 11500, .boulevard, 0.35),
        ("Vernon Ave", 10750, 2500, 20000, .avenue, 0.3),
        ("Slauson Ave", 12400, -2500, 26000, .boulevard, 0.4),
        ("Florence Ave", 14000, 0, 26000, .boulevard, 0.4),
        ("Manchester Ave", 15600, -6500, 26000, .boulevard, 0.45),
        ("Century Blvd", 17300, -2000, 26000, .boulevard, 0.5),
        ("Imperial Hwy", 18800, -6000, 30000, .boulevard, 0.35),
        ("El Segundo Blvd", 20500, -5000, 26000, .avenue, 0.3),
        ("Rosecrans Ave", 22000, -4200, 30000, .boulevard, 0.4),
        ("Redondo Beach Blvd", 23300, -2500, 26000, .avenue, 0.3),
        ("Artesia Blvd", 25200, -3300, 30000, .boulevard, 0.4),
        ("190th St", 26900, -2400, 26000, .avenue, 0.3),
        ("Del Amo Blvd", 28200, -1800, 30000, .avenue, 0.35),
        ("Torrance Blvd", 29500, -2300, 26000, .boulevard, 0.4),
        ("Sepulveda Blvd (Torrance)", 31100, -2600, 26000, .avenue, 0.35),
        ("Pacific Coast Hwy", 34500, -2800, 30000, .boulevard, 0.45),
    ]

    // MARK: Freeways

    struct Freeway: Sendable {
        var name: String
        var points: [SIMD2<Float>]
        var lanesPerDirection: Int
        /// Did not exist in 1960 (I-10 opened 1961–66, I-405 1961–64, I-105 1993, SR-91 later).
        var modern: Bool
    }

    static let freeways: [Freeway] = [
        // I-10 Santa Monica Fwy: a straight band at Z ≈ 7.2 km (reference), I-405 junction 214°/9.7 km,
        // I-110 junction 127.5°/11.7 km, then east past the East LA interchange.
        Freeway(name: "I-10", points: [
            SIMD2(-11800, 9900), SIMD2(-9500, 9500), SIMD2(-7500, 8700), SIMD2(-5424, 8042), SIMD2(-3500, 7500),
            SIMD2(-1500, 7262), SIMD2(0, 7231), SIMD2(4000, 7200), SIMD2(7000, 7060), SIMD2(9282, 7123),
            SIMD2(11500, 6600), SIMD2(13000, 5800), SIMD2(17000, 5600), SIMD2(24000, 5300), SIMD2(36000, 4800),
        ], lanesPerDirection: 5, modern: true),
        // I-405 San Diego Fwy: Sepulveda Pass 253°/9.5 km, I-10 junction, past LAX's east side, the South Bay, Long Beach.
        Freeway(name: "I-405", points: [
            SIMD2(-9600, -1500), SIMD2(-9085, 2778), SIMD2(-8200, 4500), SIMD2(-7000, 6500), SIMD2(-5424, 8042),
            SIMD2(-4300, 10500), SIMD2(-2900, 12500), SIMD2(-1300, 14800), SIMD2(0, 17200), SIMD2(1500, 21000),
            SIMD2(2800, 24500), SIMD2(5000, 28000), SIMD2(8500, 31000), SIMD2(13000, 33500), SIMD2(18000, 34500),
            SIMD2(26000, 35800),
        ], lanesPerDirection: 5, modern: true),
        // US-101 Hollywood Fwy (1954): Cahuenga Pass, Hollywood ~91°/3.8 km, Downtown four-level 110.6°/12.1 km.
        Freeway(name: "US-101", points: [
            SIMD2(3600, -1800), SIMD2(3700, -400), SIMD2(3900, 100), SIMD2(4600, 700), SIMD2(6000, 1300),
            SIMD2(7500, 2000), SIMD2(9000, 2900), SIMD2(10200, 3600), SIMD2(11326, 4258), SIMD2(12500, 5000),
            SIMD2(13500, 5600),
        ], lanesPerDirection: 4, modern: false),
        // I-110 Harbor Fwy south from Downtown to San Pedro.
        Freeway(name: "I-110", points: [
            SIMD2(10400, 4500), SIMD2(9800, 5600), SIMD2(9282, 7123), SIMD2(8800, 10000), SIMD2(8600, 15000),
            SIMD2(8400, 20000), SIMD2(8250, 28000), SIMD2(8800, 34000), SIMD2(9300, 38300),
        ], lanesPerDirection: 4, modern: false),
        // I-105 Glenn Anderson Fwy just south of LAX.
        Freeway(name: "I-105", points: [
            SIMD2(-2400, 19150), SIMD2(2000, 19150), SIMD2(10000, 19100), SIMD2(20000, 19300), SIMD2(30000, 19600),
        ], lanesPerDirection: 4, modern: true),
        // I-5 Golden State / Santa Ana Fwy east of Downtown.
        Freeway(name: "I-5", points: [
            SIMD2(15500, -6000), SIMD2(14200, -1000), SIMD2(13600, 3000), SIMD2(13500, 5600), SIMD2(16500, 9000),
            SIMD2(21000, 12500), SIMD2(27000, 17000), SIMD2(36000, 23000),
        ], lanesPerDirection: 4, modern: false),
        // I-710 Long Beach Fwy.
        Freeway(name: "I-710", points: [
            SIMD2(16500, 5600), SIMD2(17000, 12000), SIMD2(16600, 20000), SIMD2(16200, 28000), SIMD2(16500, 37500),
        ], lanesPerDirection: 3, modern: false),
        // SR-91 Artesia Fwy.
        Freeway(name: "SR-91", points: [
            SIMD2(1200, 25300), SIMD2(10000, 25200), SIMD2(20000, 25100), SIMD2(32000, 25500),
        ], lanesPerDirection: 4, modern: true),
        // SR-60 Pomona Fwy.
        Freeway(name: "SR-60", points: [
            SIMD2(13000, 5800), SIMD2(18000, 7000), SIMD2(25000, 8300), SIMD2(36000, 9500),
        ], lanesPerDirection: 4, modern: false),
        // SR-90 Marina Fwy.
        Freeway(name: "SR-90", points: [SIMD2(-6600, 14200), SIMD2(-4800, 13300), SIMD2(-3600, 12900)], lanesPerDirection: 3, modern: true),
    ]

    // MARK: Dark areas

    /// Parks, cemeteries, golf courses, wetlands, the airfield: no houses, no grid streets.
    /// (centre, radii, rotation in radians) — ellipses. [E] from latitude/longitude.
    static let voids: [(String, SIMD2<Float>, SIMD2<Float>, Float)] = [
        ("Los Angeles Country Club", SIMD2(-4600, 3500), SIMD2(900, 520), 0.2),
        ("Hillcrest CC / Rancho Park", SIMD2(-3700, 5800), SIMD2(720, 600), 0.4),
        ("Wilshire Country Club", SIMD2(3900, 3050), SIMD2(480, 280), 0),
        ("Hancock Park (La Brea Tar Pits)", SIMD2(1300, 4170), SIMD2(330, 120), 0),
        ("Pan Pacific Park", SIMD2(900, 2620), SIMD2(200, 140), 0),
        ("Hollywood Forever Cemetery", SIMD2(4650, 1150), SIMD2(330, 230), 0),
        ("Los Angeles National Cemetery", SIMD2(-7700, 4500), SIMD2(620, 420), 0),
        ("West LA VA campus", SIMD2(-8400, 4100), SIMD2(700, 520), 0),
        ("Holy Cross Cemetery", SIMD2(-1800, 12300), SIMD2(450, 330), 0),
        ("Inglewood Park Cemetery", SIMD2(2700, 14900), SIMD2(700, 480), 0),
        ("Exposition Park", SIMD2(7600, 9700), SIMD2(480, 380), 0),
        ("Ballona Wetlands", SIMD2(-6200, 15700), SIMD2(1400, 600), -0.2),
        ("LAX airfield", SIMD2(-3500, 17450), SIMD2(2800, 1150), -0.122),
        ("MacArthur Park", SIMD2(8650, 4950), SIMD2(260, 190), 0.6),
        ("Echo Park Lake", SIMD2(9800, 3450), SIMD2(200, 220), 0),
        ("Ken Malloy Harbor Park", SIMD2(8500, 35100), SIMD2(700, 600), 0),
        ("Dominguez Hills", SIMD2(10800, 27200), SIMD2(800, 600), 0),
        ("Kenneth Hahn / oil field", SIMD2(-1300, 9300), SIMD2(1700, 1000), -0.6),
        ("Rail yards (Commerce)", SIMD2(16500, 9800), SIMD2(1500, 500), 0.3),
        ("Santa Fe Springs oil", SIMD2(31000, 16000), SIMD2(1500, 1200), 0),
        ("Hollywood Park / SoFi site", SIMD2(2875, 16100), SIMD2(550, 650), 0),
    ]

    /// The 20th Century Fox back lot, which in 1960 was where Century City now stands.
    static let foxLot = (center: SIMD2<Float>(-4000, 4850), radius: Float(800))

    /// Industrial districts (Vernon, Commerce, Carson, Wilmington, El Segundo): few houses, sodium yard lights.
    static let industrial: [(SIMD2<Float>, SIMD2<Float>)] = [
        (SIMD2(13500, 9500), SIMD2(3000, 2200)),
        (SIMD2(12000, 31500), SIMD2(3000, 2200)),
        (SIMD2(-3500, 21000), SIMD2(1800, 1300)),
        (SIMD2(15000, 35500), SIMD2(2500, 1500)),
        (SIMD2(4000, 27800), SIMD2(1600, 1100)),
    ]

    // MARK: Commercial hot spots

    /// Districts that make nearby roads brighter and more colourful: (centre, radius, brightness, colourful).
    static let hotSpots: [(String, SIMD2<Float>, Float, Float, Float)] = [
        ("Sunset Strip", SIMD2(-700, 760), 900, 1.0, 0.8),
        ("Hollywood & Highland / Vine", SIMD2(3600, -60), 1100, 1.0, 0.9),
        ("Koreatown", SIMD2(6400, 4400), 1500, 0.9, 1.0),
        ("Downtown", SIMD2(10900, 5700), 1900, 1.0, 0.5),
        ("Miracle Mile", SIMD2(1600, 4080), 900, 0.6, 0.3),
        ("Beverly Hills (Rodeo)", SIMD2(-2900, 3400), 700, 0.7, 0.2),
        ("Century City", SIMD2(-4000, 4850), 700, 0.7, 0.2),
        ("Westwood Village", SIMD2(-7200, 3900), 600, 0.6, 0.4),
        ("Santa Monica 3rd St", SIMD2(-11400, 9300), 700, 0.6, 0.4),
        ("LA Live", SIMD2(10250, 6080), 450, 1.0, 1.0),
        ("Inglewood / Century Blvd", SIMD2(1200, 17300), 1600, 0.6, 0.4),
        ("Long Beach downtown", SIMD2(17000, 38300), 1200, 0.7, 0.4),
        ("West Hollywood (SM Blvd)", SIMD2(-300, 1091), 900, 0.7, 0.7),
        ("Melrose", SIMD2(1200, 1871), 900, 0.6, 0.5),
    ]

    // MARK: Towers

    struct Tower: Sendable {
        var name: String
        var position: SIMD2<Float>
        /// Roof / architectural top height (m) above ground, excluding spires.
        var height: Float
        var footprint: SIMD2<Float>
        /// Rotation about Y (radians).
        var yaw: Float
        var modern: Bool
        var shape: Shape = .box
        /// Crown lighting colour (linear) and luminance (nits); zero = none.
        var crown: SIMD3<Float> = .zero
        var crownNits: Float = 0
        /// Spire height above the roof (m).
        var spire: Float = 0
        enum Shape: Sendable { case box, setback, cylinder, triangle, stepped }
    }

    static let downtownYaw: Float = -37.5 * .pi / 180   // the Downtown street grid is rotated 37.5° clockwise

    /// The main towers (reference landmark table for the headline buildings; the rest [E] from lat/long
    /// and the "List of tallest buildings in Los Angeles" heights as remembered).
    static let towers: [Tower] = {
        let d = downtownYaw
        let white = SIMD3<Float>(1, 1, 1)
        var t: [Tower] = [
            Tower(name: "Wilshire Grand Center", position: SIMD2(10123, 5593), height: 284, footprint: SIMD2(62, 42), yaw: d,
                  modern: true, shape: .setback, crown: SIMD3(0.55, 0.75, 1.0), crownNits: 450, spire: 51),
            Tower(name: "U.S. Bank Tower", position: SIMD2(10673, 5492), height: 310, footprint: SIMD2(52, 52), yaw: d,
                  modern: true, shape: .stepped, crown: SIMD3(1.0, 0.95, 0.85), crownNits: 600),
            Tower(name: "Aon Center", position: SIMD2(10480, 5620), height: 262, footprint: SIMD2(56, 38), yaw: d,
                  modern: true, shape: .box, crown: SIMD3(1, 0.12, 0.08), crownNits: 250),
            Tower(name: "Two California Plaza", position: SIMD2(10850, 5180), height: 229, footprint: SIMD2(48, 40), yaw: d,
                  modern: true, shape: .setback, crown: white, crownNits: 200),
            Tower(name: "Gas Company Tower", position: SIMD2(10600, 5620), height: 229, footprint: SIMD2(50, 40), yaw: d,
                  modern: true, shape: .setback, crown: SIMD3(0.2, 0.45, 1.0), crownNits: 350),
            Tower(name: "Bank of America Plaza", position: SIMD2(10620, 5120), height: 224, footprint: SIMD2(50, 50), yaw: d,
                  modern: true, shape: .box, crown: SIMD3(1, 0.1, 0.1), crownNits: 200),
            Tower(name: "777 Tower", position: SIMD2(10070, 5760), height: 221, footprint: SIMD2(48, 40), yaw: d,
                  modern: true, shape: .setback, crown: white, crownNits: 150),
            Tower(name: "Wells Fargo Center North", position: SIMD2(10800, 5340), height: 220, footprint: SIMD2(46, 46), yaw: d,
                  modern: true, shape: .stepped, crown: SIMD3(1, 0.2, 0.1), crownNits: 200),
            Tower(name: "Figueroa at Wilshire", position: SIMD2(10200, 5640), height: 218, footprint: SIMD2(46, 40), yaw: d,
                  modern: true, shape: .setback, crown: SIMD3(0.4, 0.85, 1.0), crownNits: 300),
            Tower(name: "City National Plaza N", position: SIMD2(10350, 5480), height: 213, footprint: SIMD2(40, 40), yaw: d,
                  modern: true, shape: .box, crown: white, crownNits: 120),
            Tower(name: "City National Plaza S", position: SIMD2(10430, 5400), height: 213, footprint: SIMD2(40, 40), yaw: d,
                  modern: true, shape: .box, crown: white, crownNits: 120),
            Tower(name: "FourFortyFour South Flower", position: SIMD2(10530, 5330), height: 190, footprint: SIMD2(44, 36), yaw: d,
                  modern: true, shape: .box),
            Tower(name: "One California Plaza", position: SIMD2(10950, 5080), height: 176, footprint: SIMD2(44, 38), yaw: d,
                  modern: true, shape: .box),
            Tower(name: "Ernst & Young Plaza", position: SIMD2(10100, 5900), height: 163, footprint: SIMD2(44, 36), yaw: d,
                  modern: true, shape: .setback, crown: SIMD3(1, 0.85, 0.2), crownNits: 150),
            Tower(name: "1100 Wilshire", position: SIMD2(9700, 5600), height: 167, footprint: SIMD2(40, 30), yaw: d, modern: true),
            Tower(name: "Metropolis Tower 1", position: SIMD2(9670, 6450), height: 177, footprint: SIMD2(36, 30), yaw: d,
                  modern: true, crown: SIMD3(0.3, 0.6, 1.0), crownNits: 200),
            Tower(name: "Metropolis Tower 2", position: SIMD2(9890, 6380), height: 150, footprint: SIMD2(34, 28), yaw: d, modern: true),
            Tower(name: "JW Marriott / Ritz-Carlton LA Live", position: SIMD2(9520, 6620), height: 202, footprint: SIMD2(60, 34), yaw: d,
                  modern: true, crown: SIMD3(0.6, 0.3, 1.0), crownNits: 250),
            Tower(name: "Oceanwide Plaza (unfinished)", position: SIMD2(9450, 6740), height: 160, footprint: SIMD2(50, 36), yaw: d, modern: true),
            Tower(name: "Circa", position: SIMD2(9380, 6680), height: 115, footprint: SIMD2(34, 28), yaw: d, modern: true),
            Tower(name: "Eighth & Grand", position: SIMD2(10350, 6250), height: 110, footprint: SIMD2(40, 30), yaw: d, modern: true),
            Tower(name: "Hope + Flower", position: SIMD2(10030, 6520), height: 120, footprint: SIMD2(36, 30), yaw: d, modern: true),
            Tower(name: "Los Angeles City Hall", position: SIMD2(11733, 5199), height: 138, footprint: SIMD2(46, 46), yaw: d,
                  modern: false, shape: .stepped, crown: SIMD3(1.0, 0.95, 0.85), crownNits: 60),
            // Century City (the Fox back lot in 1960).
            Tower(name: "Century Plaza Tower W", position: SIMD2(-4010, 4630), height: 174, footprint: SIMD2(62, 54), yaw: -0.45,
                  modern: true, shape: .triangle),
            Tower(name: "Century Plaza Tower E", position: SIMD2(-3918, 4698), height: 174, footprint: SIMD2(62, 54), yaw: -0.45 + .pi,
                  modern: true, shape: .triangle),
            Tower(name: "Fox Plaza", position: SIMD2(-3975, 5034), height: 150, footprint: SIMD2(46, 40), yaw: -0.45,
                  modern: true, shape: .setback),
            Tower(name: "Century City Center", position: SIMD2(-4150, 4800), height: 172, footprint: SIMD2(48, 36), yaw: -0.45, modern: true),
            Tower(name: "Park Elm", position: SIMD2(-3820, 4500), height: 170, footprint: SIMD2(34, 30), yaw: -0.45, modern: true),
            Tower(name: "Constellation Place", position: SIMD2(-4220, 4560), height: 150, footprint: SIMD2(44, 36), yaw: -0.45, modern: true),
            Tower(name: "1999 Avenue of the Stars", position: SIMD2(-4060, 4420), height: 121, footprint: SIMD2(40, 34), yaw: -0.45, modern: true),
            Tower(name: "1901 Avenue of the Stars", position: SIMD2(-3960, 4350), height: 121, footprint: SIMD2(40, 34), yaw: -0.45, modern: true),
            Tower(name: "Watt Plaza N", position: SIMD2(-4280, 4720), height: 92, footprint: SIMD2(34, 30), yaw: -0.45, modern: true),
            Tower(name: "Watt Plaza S", position: SIMD2(-4250, 4880), height: 92, footprint: SIMD2(34, 30), yaw: -0.45, modern: true),
            // West Hollywood landmarks.
            Tower(name: "Sunset Tower Hotel", position: SIMD2(-180, 605), height: 59, footprint: SIMD2(26, 18), yaw: 0,
                  modern: false, shape: .stepped, crown: SIMD3(1.0, 0.85, 0.6), crownNits: 40),
            Tower(name: "9000 Sunset", position: SIMD2(-1650, 1080), height: 52, footprint: SIMD2(40, 22), yaw: 0.35, modern: true),
            Tower(name: "Sunset Plaza tower", position: SIMD2(-1160, 900), height: 46, footprint: SIMD2(30, 20), yaw: 0.35, modern: false),
            Tower(name: "Andaz / Hyatt", position: SIMD2(-830, 790), height: 44, footprint: SIMD2(34, 18), yaw: 0.25, modern: false),
            Tower(name: "Mondrian", position: SIMD2(-520, 735), height: 40, footprint: SIMD2(40, 18), yaw: 0.2, modern: false),
            Tower(name: "8000 Sunset", position: SIMD2(560, 340), height: 30, footprint: SIMD2(50, 30), yaw: 0.1, modern: true),
            Tower(name: "Pacific Design Center (green)", position: SIMD2(-1060, 2060), height: 52, footprint: SIMD2(46, 46), yaw: 0,
                  modern: true, crown: SIMD3(0.2, 1.0, 0.35), crownNits: 30),
            Tower(name: "Pacific Design Center (red)", position: SIMD2(-990, 2120), height: 50, footprint: SIMD2(52, 40), yaw: 0,
                  modern: true, crown: SIMD3(1.0, 0.15, 0.1), crownNits: 30),
            Tower(name: "Cedars-Sinai North", position: SIMD2(-1040, 2760), height: 55, footprint: SIMD2(110, 40), yaw: 0, modern: false),
            Tower(name: "Cedars-Sinai South", position: SIMD2(-980, 2880), height: 48, footprint: SIMD2(90, 40), yaw: 0, modern: true),
            Tower(name: "Cedars-Sinai Medical Office Towers", position: SIMD2(-870, 2800), height: 50, footprint: SIMD2(40, 40), yaw: 0, modern: true),
            // Miracle Mile / Wilshire corridor east.
            Tower(name: "5900 Wilshire", position: SIMD2(1100, 4030), height: 130, footprint: SIMD2(40, 30), yaw: 0, modern: true),
            Tower(name: "Wilshire Courtyard", position: SIMD2(1500, 4030), height: 45, footprint: SIMD2(120, 40), yaw: 0, modern: true),
            Tower(name: "Museum Square", position: SIMD2(1250, 4110), height: 50, footprint: SIMD2(60, 40), yaw: 0, modern: false),
            Tower(name: "Equitable Life Building", position: SIMD2(6650, 4380), height: 138, footprint: SIMD2(46, 34), yaw: 0, modern: true),
            Tower(name: "Wilshire Park Place", position: SIMD2(6100, 4350), height: 95, footprint: SIMD2(40, 30), yaw: 0, modern: true),
            Tower(name: "Central Plaza", position: SIMD2(7000, 4410), height: 114, footprint: SIMD2(40, 32), yaw: 0, modern: true),
            Tower(name: "Wilshire Colonnade", position: SIMD2(5300, 4290), height: 80, footprint: SIMD2(60, 36), yaw: 0, modern: true),
            Tower(name: "Pellissier (Wiltern)", position: SIMD2(5640, 4330), height: 50, footprint: SIMD2(40, 30), yaw: 0, modern: false,
                  crown: SIMD3(0.4, 1.0, 0.8), crownNits: 40),
            Tower(name: "3600 Wilshire", position: SIMD2(6900, 4400), height: 105, footprint: SIMD2(40, 30), yaw: 0, modern: true),
            Tower(name: "Bullocks Wilshire", position: SIMD2(7700, 4560), height: 74, footprint: SIMD2(40, 30), yaw: 0, modern: false,
                  shape: .stepped, crown: SIMD3(0.4, 1.0, 0.6), crownNits: 35),
            // Hollywood.
            Tower(name: "Capitol Records", position: SIMD2(4039, -285), height: 46, footprint: SIMD2(30, 30), yaw: 0, modern: false,
                  shape: .cylinder, spire: 28),
            Tower(name: "Sunset Vine Tower", position: SIMD2(3990, 230), height: 72, footprint: SIMD2(36, 30), yaw: 0, modern: false),
            Tower(name: "Columbia Square", position: SIMD2(4300, 250), height: 85, footprint: SIMD2(40, 30), yaw: 0, modern: true),
            Tower(name: "Kimpton Everly", position: SIMD2(4150, -320), height: 70, footprint: SIMD2(34, 28), yaw: 0, modern: true),
            Tower(name: "Hollywood Roosevelt / H&H", position: SIMD2(2950, -120), height: 50, footprint: SIMD2(60, 34), yaw: 0, modern: false),
            Tower(name: "Taft Building", position: SIMD2(3980, -110), height: 46, footprint: SIMD2(30, 30), yaw: 0, modern: false),
            Tower(name: "Sunset Gower tower", position: SIMD2(4650, 240), height: 60, footprint: SIMD2(40, 30), yaw: 0, modern: true),
            Tower(name: "Hollywood Palladium tower", position: SIMD2(4420, 300), height: 95, footprint: SIMD2(34, 30), yaw: 0, modern: true),
            // Beverly Hills.
            Tower(name: "Beverly Hilton", position: SIMD2(-3700, 3650), height: 42, footprint: SIMD2(90, 22), yaw: 0.3, modern: false),
            Tower(name: "Waldorf Astoria BH", position: SIMD2(-3800, 3600), height: 50, footprint: SIMD2(30, 30), yaw: 0.3, modern: true),
            Tower(name: "Wilshire Blvd BH offices", position: SIMD2(-2400, 3700), height: 45, footprint: SIMD2(50, 30), yaw: 0, modern: false),
            // Marina del Rey.
            Tower(name: "Marina City Towers", position: SIMD2(-7600, 14300), height: 50, footprint: SIMD2(30, 30), yaw: 0.5, modern: true,
                  shape: .cylinder),
            // Long Beach downtown.
            Tower(name: "Landmark Square (Long Beach)", position: SIMD2(17200, 38200), height: 125, footprint: SIMD2(40, 34), yaw: 0, modern: true),
            Tower(name: "One World Trade Center (Long Beach)", position: SIMD2(16700, 38250), height: 120, footprint: SIMD2(40, 34), yaw: 0, modern: true),
            Tower(name: "Shoreline Square", position: SIMD2(17500, 38300), height: 100, footprint: SIMD2(40, 34), yaw: 0, modern: true),
        ]
        // Westwood's Wilshire corridor: a line of condo towers along Wilshire (reference 235.5°/8.15 km, ~100–120 m).
        let a = SIMD2<Float>(-7700, 5100), b = SIMD2<Float>(-5700, 4150)
        for i in 0..<16 {
            let f = Float(i) / 15
            let p = a + (b - a) * f
            let side: Float = i % 2 == 0 ? 1 : -1
            let n = simd_normalize(SIMD2(-(b - a).y, (b - a).x)) * side * 55
            let h: Float = 70 + Float((i * 37) % 50)
            t.append(Tower(name: "Wilshire corridor condo \(i)", position: p + n, height: h, footprint: SIMD2(34, 24),
                           yaw: 0.45, modern: true))
        }
        // Westwood (UCLA area) office towers.
        t.append(Tower(name: "10880 Wilshire", position: SIMD2(-7350, 4950), height: 120, footprint: SIMD2(44, 34), yaw: 0.45, modern: true))
        t.append(Tower(name: "Oppenheimer Tower", position: SIMD2(-7250, 4870), height: 100, footprint: SIMD2(40, 30), yaw: 0.45, modern: true))
        return t
    }()

    // MARK: Far features

    static let lax = (center: SIMD2<Float>(-3537, 17576), heading: Float(83))
    /// LAX runway centrelines, offset north (−) / south (+) of the airport centre, and lengths (m). [E]
    static let laxRunways: [(offset: Float, length: Float, east: Float)] = [
        (-790, 2720, -1200), (-470, 3135, -1100), (520, 3380, -900), (855, 3380, -1000),
    ]

    static let dodgerStadium = SIMD2<Float>(12000, 2950)
    static let coliseum = SIMD2<Float>(7600, 9700)
    static let sofiStadium = SIMD2<Float>(2875, 16331)
    static let santaMonicaPier = SIMD2<Float>(-11650, 10260)
    static let vincentThomasBridge = (a: SIMD2<Float>(8400, 38700), b: SIMD2<Float>(9850, 39200))
    static let pointVicente = SIMD2<Float>(-3748, 39811)
    static let griffithObservatory = SIMD2<Float>(6441, -1962)
    static let gettyCenter = SIMD2<Float>(-9581, 2502)
    static let mountLee = SIMD2<Float>(4472, -3725)
    static let mountWilson = SIMD2<Float>(28795, -13694)
    static let sanPedroHill = SIMD2<Float>(3142, 39366)

    /// Port terminals (rectangles: centre, half size) lit by high masts.
    static let portTerminals: [(SIMD2<Float>, SIMD2<Float>)] = [
        (SIMD2(9300, 40400), SIMD2(700, 400)),     // Port of LA, Terminal Island west
        (SIMD2(11200, 41200), SIMD2(1100, 500)),   // Pier 400
        (SIMD2(10600, 39700), SIMD2(600, 350)),
        (SIMD2(13300, 39900), SIMD2(800, 450)),    // Long Beach Pier T / J
        (SIMD2(14800, 40500), SIMD2(700, 450)),
        (SIMD2(12800, 38700), SIMD2(600, 300)),
        (SIMD2(8600, 37800), SIMD2(500, 300)),     // Wilmington / San Pedro
    ]

    /// Refineries: (name, centre, half size).
    static let refineries: [(String, SIMD2<Float>, SIMD2<Float>)] = [
        ("Chevron El Segundo", SIMD2(-3700, 21100), SIMD2(1200, 750)),
        ("Marathon Carson", SIMD2(12000, 31000), SIMD2(1000, 700)),
        ("Phillips 66 Wilmington", SIMD2(11000, 33200), SIMD2(800, 550)),
        ("Torrance refinery", SIMD2(3700, 27800), SIMD2(1000, 700)),
        ("Valero Wilmington", SIMD2(9800, 33800), SIMD2(600, 400)),
    ]

    /// THUMS oil islands off Long Beach (decorated, lit towers).
    static let oilIslands: [SIMD2<Float>] = [SIMD2(17800, 40700), SIMD2(19300, 41000), SIMD2(20600, 41100), SIMD2(22000, 41300)]

    /// Ships at anchor in San Pedro Bay.
    static let anchoredShips: [SIMD2<Float>] = [
        SIMD2(13800, 44500), SIMD2(15600, 45200), SIMD2(17800, 44800), SIMD2(19900, 45600), SIMD2(22100, 44900),
        SIMD2(11900, 45800), SIMD2(16800, 46600),
    ]
}
