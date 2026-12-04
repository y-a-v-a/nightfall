import Foundation
import simd

/// Dimensions of the Stahl House in the reference frame (metres; origin = NW
/// corner of the living wing's column grid; X east, Y up from the finished
/// floor, Z south). Every number comes from docs/reference/stahl-house-and-la.md
/// section 2 unless marked [E: house fork].
enum HouseLayout {
    /// One 20-ft structural bay.
    static let bay: Float = 6.096

    // MARK: Grid (2.4)
    static let xLines: [Float] = [-18.288, -12.192, -6.096, 0, 6.096]
    static let zLines: [Float] = [0, 6.096, 12.192, 18.288, 21.336]

    // MARK: Heights (2.3)
    /// Glass head = underside of the beams.
    static let glassHead: Float = 2.44
    /// 12-inch beam (W12×16 equivalent): 305 mm deep, 101 mm flange.
    static let beamDepth: Float = 0.305
    static let beamFlange: Float = 0.101
    static let beamFlangeT: Float = 0.0067
    static let beamWebT: Float = 0.0056
    /// Top of the beams = underside of the deck ribs (the ceiling you see).
    static var ceiling: Float { glassHead + beamDepth }          // 2.745
    /// Five-inch T-steel deck.
    static let deckDepth: Float = 0.127
    static var deckTop: Float { ceiling + deckDepth }            // 2.872
    /// Top of the roof (51 mm insulation + ~25 mm roofing).
    static let roofTop: Float = 2.95
    /// Deck rib pitch and the width of a rib's flat bottom (2.2).
    static let ribPitch: Float = 0.30
    static let ribBottom: Float = 0.05

    /// 4-inch H column (W4×13 equivalent): 106 mm deep, 103 mm flange.
    static let columnDepth: Float = 0.106
    static let columnFlange: Float = 0.103
    static let columnFlangeT: Float = 0.0088
    static let columnWebT: Float = 0.0071

    // MARK: Plan (2.4)
    /// Bedroom-wing roof (also covers the carport and the entry walk). The reference's west edge
    /// (−18.29, [E]) is exactly the carport column line, which would leave half the column and the
    /// beam sticking out past the fascia; moved out 0.11 m so the fascia covers them [E: house fork].
    static let roofBedMin = SIMD2<Float>(-18.40, 0)
    static let roofBedMax = SIMD2<Float>(6.71, 8.45)
    /// Living-wing roof.
    static let roofLivMin = SIMD2<Float>(-2.44, 0)
    static let roofLivMax = SIMD2<Float>(6.71, 23.47)

    /// The north edge of the roof: the street wall's outer face (no overhang to the street).
    static let streetWallOuter: Float = -0.08
    static let wallThickness: Float = 0.16

    /// NE core (master bath, dressing, service porch, guest bath): solid walls.
    static let coreSouth: Float = 5.0

    /// Kitchen block and its hanging luminous ceiling (2.4, 2.7).
    static let kitchenMin = SIMD2<Float>(1.37, 6.0)
    static let kitchenMax = SIMD2<Float>(5.21, 12.0)
    static let luminousCeilingY: Float = 2.30

    /// Freestanding fireplace footprint and its planter (2.4, 2.7).
    static let fireplaceMin = SIMD2<Float>(2.32, 15.12)
    static let fireplaceMax = SIMD2<Float>(4.54, 16.12)
    static let firePlanterMaxX: Float = 5.6
    /// Raised stone fire-box top and the underside of the hanging hood.
    static let hearthTop: Float = 0.45
    static let hoodBottom: Float = 1.5

    /// The cantilevered last half bay of the living room rides on 30-in (0.76 m) concrete beams.
    static let cantileverStartZ: Float = 18.288
    static let cantileverBeamDepth: Float = 0.76

    // MARK: Pool and terraces (2.6)
    struct Rect {
        var min: SIMD2<Float>
        var max: SIMD2<Float>
        init(_ x0: Float, _ z0: Float, _ x1: Float, _ z1: Float) {
            min = SIMD2(x0, z0)
            max = SIMD2(x1, z1)
        }
        func contains(_ p: SIMD2<Float>) -> Bool {
            p.x > min.x && p.x < max.x && p.y > min.y && p.y < max.y
        }
        func expanded(_ d: Float) -> Rect { Rect(min.x - d, min.y - d, max.x + d, max.y + d) }
        var center: SIMD2<Float> { (min + max) * 0.5 }
        var size: SIMD2<Float> { max - min }
    }

    static let poolNorth = Rect(-13.2, 8.6, -1.55, 12.17)
    static let poolWest = Rect(-13.2, 12.17, -6.10, 15.9)
    static let inlet1 = Rect(-12.4, 6.4, -9.05, 8.6)
    static let inlet2 = Rect(-3.3, 6.4, -1.4, 8.6)
    static var waterRects: [Rect] { [poolNorth, poolWest, inlet1, inlet2] }
    /// Concrete footbridges of the entry walk over the two inlets (top at Y = 0).
    static let bridgeZ0: Float = 6.9
    static let bridgeZ1: Float = 7.8
    static let bridgeThickness: Float = 0.2

    /// The terraces overhang the pool: a 0.1 m lip, 0.1 m thick (2.6).
    static let lip: Float = 0.10
    static let lipThickness: Float = 0.10
    /// Water surface and the depth range (2 ft → 9 ft).
    static let waterLevel: Float = -0.15
    static let shallowDepth: Float = 0.61
    static let deepDepth: Float = 2.74
    /// Deepest point: the west block, under the diving board [E: house fork].
    static let deepPoint = SIMD2<Float>(-9.7, 14.2)

    /// The pad held flat by the terrain (matches `TerrainModel.padMin/padMax`).
    static let padMin = SIMD2<Float>(-20.0, -3.0)
    static let padMax = SIMD2<Float>(7.2, 18.6)
    static let slabBottom: Float = -0.40
    static let retainingBottom: Float = -1.5

    /// Interior floor areas (glass/wall lines).
    static let bedroomInterior = Rect(-12.192, 0, 6.096, 6.096)
    static let livingInterior = Rect(0, 6.096, 6.096, 21.336)
    static let carport = Rect(-18.288, 0, -12.192, 6.096)

    /// Planting pockets in the terrace [E: house fork].
    static let planters: [Rect] = [
        Rect(-19.7, 15.2, -16.4, 18.1),
        Rect(-19.7, 9.4, -18.5, 13.8),
    ]

    // MARK: Lights (2.9)
    static let globeRadius: Float = 0.25
    static let globeCentreY: Float = 2.1
    static let globeZ: [Float] = [13.0, 17.0, 19.5]
    static let globeX: Float = 3.0

    /// Depth of the pool floor below the water at a plan point (smooth bowl from
    /// 0.61 m at the shallow east end to 2.74 m at the deep point).
    static func poolDepth(_ p: SIMD2<Float>) -> Float {
        let d = simd_distance(p, deepPoint)
        let t = smoothstep(7.0, 1.6, d)
        var depth = shallowDepth + (deepDepth - shallowDepth) * t
        // Inlets are shallow channels.
        if p.y < poolNorth.min.y { depth = min(depth, 0.75) }
        return depth
    }
}
