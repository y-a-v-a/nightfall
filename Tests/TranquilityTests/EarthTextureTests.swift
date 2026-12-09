import DemoKit
import Foundation
import Metal
import Nightfall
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
        XCTAssertGreaterThan(cloudy / oceanArea, 0.45)
        XCTAssertLessThan(cloudy / oceanArea, 0.70)
        print("Cloud-covered nonpolar ocean fraction: \(cloudy / oceanArea)")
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
