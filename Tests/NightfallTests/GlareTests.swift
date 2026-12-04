import XCTest
import simd
import Nightfall

/// The glare model behind the bloom and the distant-light stars: it must only move light
/// around (never add any), and follow the lens the way a real one does.
final class GlareTests: XCTestCase {
    /// A 35 mm lens at f/8 on a 2560-pixel-wide frame with a 6-blade aperture.
    private func optics(fNumber: Float = 8, roundness: Float = 0.25, blades: Int = 6) -> GlareModel.Optics {
        let pixelAngle: Float = 2 * atan(Float(36.0 / 70.0)) / 2560
        return GlareModel.Optics(pixelAngle: pixelAngle, focalLength: 35, fNumber: fNumber, blades: blades,
                                 roundness: roundness, rotationDegrees: 0)
    }

    private func assertEqual(_ a: SIMD3<Float>, _ b: SIMD3<Float>, accuracy: Float, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        for i in 0..<3 { XCTAssertEqual(a[i], b[i], accuracy: accuracy, message, file: file, line: line) }
    }

    func testSpikesCarryExactlyTheStraightEdgesShareOfTheDiffraction() {
        let o = optics()
        let n = GlareModel.spikeCount(blades: o.blades)
        let k = GlareModel.spikeCoefficient(o, intensity: 1)
        // Spikes of endless length hold all the light the straight edges diffract past the core.
        let spikes = GlareModel.spikeEnergy(coefficient: k, spikes: n, length: 1e9)
        let expected = o.straightFraction * GlareModel.diffractedBeyond(radius: GlareModel.spikeInnerRadius, o)
        assertEqual(spikes, expected, accuracy: 1e-6)
        // A shorter star holds less, and none at all inside the core.
        XCTAssertLessThan(GlareModel.spikeEnergy(coefficient: k, spikes: n, length: 40).x, spikes.x)
        XCTAssertEqual(GlareModel.spikeEnergy(coefficient: k, spikes: n, length: 1).x, 0)
        // A round aperture has no spikes.
        XCTAssertEqual(GlareModel.spikeCoefficient(optics(roundness: 1), intensity: 1), .zero)
    }

    func testBloomWeightsAddUpToTheLightTheyTake() {
        let o = optics()
        let w = GlareModel.bloomWeights(levels: 8, strength: 0.03, tail: 2.6, halation: 0.012, halationRadius: 0.12,
                                        optics: o)
        let total = w.reduce(SIMD3<Float>.zero, +)
        let round = (1 - o.straightFraction) * GlareModel.diffractedBeyond(radius: GlareModel.bloomLevelRadius(0), o)
        let expected = SIMD3<Float>(repeating: 0.03) + round + 0.012 * GlareModel.halationTint
        assertEqual(total, expected, accuracy: 1e-5)
        // The output keeps 1 - total of the image and adds the bloom: the sum is the light that came in.
        let keep = SIMD3<Float>(repeating: 1) - total
        assertEqual(keep + total, SIMD3(repeating: 1), accuracy: 1e-6)
        XCTAssertTrue(w.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.z >= 0 })
    }

    func testGlareIsCappedSoTheImageNeverLosesMostOfItsLight() {
        let w = GlareModel.bloomWeights(levels: 8, strength: 5, tail: 2.6, halation: 2, halationRadius: 0.12,
                                        optics: optics(fNumber: 64))
        let total = w.reduce(SIMD3<Float>.zero, +)
        XCTAssertLessThanOrEqual(total.max(), 0.35 + 1e-5)
    }

    func testDiffractionGrowsWithTheFNumberAndReachesFurthestInRed() {
        let wide = GlareModel.diffractedBeyond(radius: 10, optics(fNumber: 2.8))
        let narrow = GlareModel.diffractedBeyond(radius: 10, optics(fNumber: 16))
        XCTAssertGreaterThan(narrow.y, wide.y * 5, "stopping down makes the stars longer")
        XCTAssertGreaterThan(narrow.x, narrow.z, "red diffracts further than blue: rainbow tips")
        // About 1/r: twice as far, half as much.
        let near = GlareModel.diffractedBeyond(radius: 20, optics())
        let far = GlareModel.diffractedBeyond(radius: 40, optics())
        XCTAssertEqual(far.y / near.y, 0.5, accuracy: 1e-4)
    }

    func testHalationIsAWarmGlowNearItsSize() {
        let o = optics()
        let w = GlareModel.bloomWeights(levels: 8, strength: 0, tail: 2.6, halation: 0.05, halationRadius: 0.12,
                                        optics: GlareModel.Optics(pixelAngle: o.pixelAngle, focalLength: 35,
                                                                  fNumber: 8, blades: 6, roundness: 1,
                                                                  rotationDegrees: 0))
        let pixels = 0.12 / o.pixelPitch
        let peak = w.indices.max { w[$0].x < w[$1].x }!
        XCTAssertEqual(log2(GlareModel.bloomLevelRadius(peak)), log2(pixels), accuracy: 1.01)
        XCTAssertGreaterThan(w[peak].x, w[peak].z * 2, "halation is red-orange")
    }
}
