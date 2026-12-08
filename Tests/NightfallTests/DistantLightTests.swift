import XCTest
import simd
@testable import Nightfall

/// Energy maths, thinning and tile culling of DistantLightsPass (CPU mirrors of DistantLights.metal),
/// plus the tile ordering in SceneGPU, and the skin kernel.
final class DistantLightTests: XCTestCase {

    // MARK: Energy

    func testIlluminanceIsInverseSquare() {
        XCTAssertEqual(DistantLightMath.illuminance(intensity: 1000, distance: 10), 10, accuracy: 1e-5)
        XCTAssertEqual(DistantLightMath.illuminance(intensity: 1000, distance: 20), 2.5, accuracy: 1e-5)
        XCTAssertEqual(DistantLightMath.illuminance(intensity: 1000, distance: 10, transmittance: 0.5), 5, accuracy: 1e-5)
    }

    /// Summing the solid angle of every pixel must give the frustum's solid angle at any resolution.
    /// This is what makes the pass's total light independent of resolution.
    func testPixelSolidAnglesSumToFrustumAtAnyResolution() {
        let tanHalf: Float = 0.4, aspect: Float = 16.0 / 9.0
        // Exact solid angle of a rectangular pyramid with half-tangents a, b: 4 asin(ab / sqrt((1+a²)(1+b²))).
        let a = Double(tanHalf * aspect), b = Double(tanHalf)
        let exact = 4 * asin(a * b / ((1 + a * a) * (1 + b * b)).squareRoot())
        for height in [90, 180, 360] {
            let width = Int(Float(height) * aspect)
            var sum = 0.0
            for y in 0..<height {
                for x in 0..<width {
                    let uv = SIMD2((Float(x) + 0.5) / Float(width), (Float(y) + 0.5) / Float(height))
                    let ndc = SIMD2(uv.x * 2 - 1, 1 - uv.y * 2)
                    sum += Double(DistantLightMath.pixelSolidAngle(ndc: ndc, tanHalfFovY: tanHalf, aspect: aspect,
                                                                   renderHeight: Float(height)))
                }
            }
            XCTAssertEqual(sum, exact, accuracy: exact * 0.002, "height \(height)")
        }
    }

    /// The point-sprite footprint (view and panorama: the Gaussian integrated over each pixel) must deposit
    /// the same total weight wherever the light falls within a pixel and for any footprint size at or above
    /// the minimum, including the default minimum (`minFootprintPixels` 1.05: sigma 0.446, which the
    /// panorama always uses). A Gaussian sampled at pixel centres summed to 0.916 to 1.086 at that sigma.
    func testFootprintWeightsSumToOne() {
        let defaultSigma = RenderSettings.DistantLights().minFootprintPixels / DistantLightMath.fwhmPerSigma
        XCTAssertEqual(defaultSigma, 0.446, accuracy: 0.001)
        let minimumSigma = 1.5 / DistantLightMath.fwhmPerSigma
        for sigma in [defaultSigma, minimumSigma, 1, 2.5, 6] {
            for centre in [SIMD2<Float>(10.5, 10.5), SIMD2(10.0, 10.0), SIMD2(10.13, 10.77), SIMD2(10.9, 10.02),
                           SIMD2(10.0, 10.5), SIMD2(10.25, 10.25)] {
                let total = DistantLightMath.footprintWeights(centre: centre, sigma: sigma).reduce(0) { $0 + $1.weight }
                // Only the Gaussian beyond 3 sigma is lost: at most 1 - 0.9973^2.
                XCTAssertEqual(total, 0.9973, accuracy: 0.003, "sigma \(sigma) centre \(centre)")
            }
        }
    }

    /// The smallest footprint is round: equal spread along x, y and the diagonal.
    func testMinimumFootprintIsRound() {
        let sigma = 1.5 / DistantLightMath.fwhmPerSigma
        let w = DistantLightMath.footprintWeights(centre: SIMD2(20.37, 20.81), sigma: sigma)
        var mx: Float = 0, my: Float = 0, total: Float = 0
        for (p, weight) in w { mx += (Float(p.x) + 0.5) * weight; my += (Float(p.y) + 0.5) * weight; total += weight }
        mx /= total; my /= total
        var vx: Float = 0, vy: Float = 0
        for (p, weight) in w {
            vx += pow(Float(p.x) + 0.5 - mx, 2) * weight
            vy += pow(Float(p.y) + 0.5 - my, 2) * weight
        }
        XCTAssertEqual(vx / total, vy / total, accuracy: 0.08, "same spread in x and y")
        XCTAssertEqual(mx, 20.37, accuracy: 0.05, "centred on the light")
        XCTAssertEqual(my, 20.81, accuracy: 0.05)
    }

    // MARK: Thinning

    /// Thinning keeps a real number k of a tile's n lights: floor(k) at full boost n/k and one
    /// fading with frac(k). The drawn weights must add up to exactly n for every k.
    func testThinningPreservesEnergyExactly() {
        for count in [1, 2, 7, 64, 1000] {
            for keep in stride(from: Float(1), through: Float(count), by: max(Float(count) / 37, 0.31)) {
                var sum: Float = 0
                for i in 0..<count { sum += DistantLightMath.drawnWeight(index: i, count: count, keep: keep) }
                XCTAssertEqual(sum, Float(count), accuracy: Float(count) * 1e-5, "n \(count) k \(keep)")
            }
        }
    }

    func testThinningIsOffNearbyAndLimitsLightsPerPixelFarAway() {
        let lo = SIMD3<Float>(0, 0, -250), hi = SIMD3<Float>(250, 10, 0)
        let camera = SIMD3<Float>(125, 300, 1000)
        let pixel: Float = 1e-6
        let near = DistantLightMath.tileKeep(count: 500, boundsMin: lo, boundsMax: hi, camera: camera, distance: 1000,
                                             unitSolidAngle: pixel, maxPerUnit: 2, startDistance: 1500, fullDistance: 2400)
        XCTAssertEqual(near, 500, "no thinning before the start distance")
        let far = DistantLightMath.tileKeep(count: 500, boundsMin: lo, boundsMax: hi, camera: camera, distance: 30_000,
                                            unitSolidAngle: pixel, maxPerUnit: 2, startDistance: 1500, fullDistance: 2400)
        XCTAssertLessThan(far, 500)
        XCTAssertGreaterThanOrEqual(far, 1, "a tile always keeps at least one light")
        // At most 2 lights per pixel of the tile's projected area.
        let extent = hi - lo
        let sinElevation = min(max(abs(camera.y - 5) / 30_000, 0.02), 1)
        let area = extent.x * extent.z * sinElevation + extent.y * max(extent.x, extent.z)
        let pixels = area / (30_000 * 30_000) / pixel
        XCTAssertLessThanOrEqual(far, 2 * pixels + 1e-3)
    }

    /// Lights within a tile are stored in a stratified order, so drawing any prefix thins the tile evenly.
    func testStratifiedOrderIsAPermutationWithEvenPrefixes() {
        for count in [1, 3, 10, 100, 777] {
            let order = SceneGPU.stratifiedOrder(count: count)
            XCTAssertEqual(order.sorted(), Array(0..<count), "permutation of 0..<\(count)")
        }
        // The first half of a stratified 256 contains every other index (one from each pair).
        let order = SceneGPU.stratifiedOrder(count: 256)
        let firstHalf = Set(order.prefix(128).map { $0 / 2 })
        XCTAssertEqual(firstHalf.count, 128)
    }

    func testMortonCodeInterleavesBits() {
        XCTAssertEqual(SceneGPU.mortonCode(0, 0), 0)
        XCTAssertEqual(SceneGPU.mortonCode(1, 0), 1)
        XCTAssertEqual(SceneGPU.mortonCode(0, 1), 2)
        XCTAssertEqual(SceneGPU.mortonCode(3, 3), 15)
        XCTAssertEqual(SceneGPU.mortonCode(0xFFFF, 0xFFFF), 0xFFFF_FFFF)
    }

    /// Tiling keeps every light exactly once, and the stratified order is spatially even: the
    /// first quarter of a tile's lights covers all four quadrants of the tile.
    func testTilingKeepsEveryLightAndSpreadsPrefixes() {
        var lights: [DistantLight] = []
        for i in 0..<40 { for j in 0..<40 {
            lights.append(DistantLight(position: SIMD3(Float(i) * 6 + 1, 0, Float(j) * 6 + 1), color: SIMD3(1, 1, 1),
                                       intensity: Float(i * 40 + j + 1)))
        } }
        let (gpuLights, tiles) = SceneGPU.tileDistantLights(lights, tileSize: 250)
        XCTAssertEqual(gpuLights.count, lights.count)
        XCTAssertEqual(tiles.reduce(0) { $0 + Int($1.lightCount) }, lights.count)
        guard let tile = tiles.max(by: { $0.lightCount < $1.lightCount }) else { return XCTFail("no tiles") }
        let first = Int(tile.firstLight), n = Int(tile.lightCount)
        let centre = (SIMD2(tile.boundsMin.x, tile.boundsMin.z) + SIMD2(tile.boundsMax.x, tile.boundsMax.z)) * 0.5
        var quadrants = Set<Int>()
        for k in 0..<max(n / 4, 4) {
            let p = gpuLights[first + k].positionSize
            quadrants.insert((p.x < centre.x ? 0 : 1) + (p.z < centre.y ? 0 : 2))
        }
        XCTAssertEqual(quadrants.count, 4, "the first quarter of the tile already covers every quadrant")
    }

    // MARK: Tile culling

    func testTileCulling() {
        let camera = Camera.lookingAt(eye: SIMD3(0, 10, 0), target: SIMD3(0, 0, -1000))
        let frustum = Frustum(viewProjection: camera.projectionMatrix(aspect: 16.0 / 9.0) * camera.viewMatrix)
        let eye = SIMD3<Float>(0, 10, 0)
        func visible(_ c: SIMD3<Float>, _ r: Float = 125) -> Bool {
            DistantLightMath.tileVisible(boundsMin: c - SIMD3(r, 5, r), boundsMax: c + SIMD3(r, 5, r), frustum: frustum,
                                         camera: eye, nearFadeStart: 120, maxDistance: 80_000)
        }
        XCTAssertTrue(visible(SIMD3(0, 0, -3000)), "ahead")
        XCTAssertFalse(visible(SIMD3(0, 0, 3000)), "behind the camera")
        XCTAssertFalse(visible(SIMD3(30_000, 0, -1000)), "far off to the side")
        XCTAssertFalse(visible(SIMD3(0, 0, -100_000)), "beyond the maximum distance")
        XCTAssertFalse(visible(SIMD3(0, 10, -20), 5), "entirely inside the near fade")
        XCTAssertTrue(visible(SIMD3(0, 0, -80), 125), "straddles the near fade: some lights fade in")
    }

    // MARK: Skin

    func testSkinKernelIsNormalisedAndRedReachesFurthest() {
        let k = SkinPass.profileKernel(samples: 11)
        XCTAssertEqual(k.count, 11)
        XCTAssertEqual(k[0].w, 0, "centre tap first")
        let sum = k.reduce(SIMD3<Float>(repeating: 0)) { $0 + SIMD3($1.x, $1.y, $1.z) }
        XCTAssertEqual(sum.x, 1, accuracy: 1e-4); XCTAssertEqual(sum.y, 1, accuracy: 1e-4); XCTAssertEqual(sum.z, 1, accuracy: 1e-4)
        func spread(_ c: Int) -> Float { k.reduce(0) { $0 + $1[c] * abs($1.w) } }
        XCTAssertGreaterThan(spread(0), spread(1), "red scatters further than green")
        XCTAssertGreaterThan(spread(1), spread(2) * 0.9, "green at least about as far as blue")
    }
}
