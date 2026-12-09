import DemoKit
import Foundation
import Nightfall
import simd

/// Debug images for the terrain and hillside (written only when STAHL_DEBUG_DIR is set).
enum TerrainDebug {
    /// Plan view of the 3.2 km square around the house: shaded relief, hill streets (white),
    /// lights (yellow), the house pad (red) and the Shulman frame's edges (cyan).
    static func writePlan(terrain: TerrainModel, roads: [HillRoad], lights: [DistantLight], to path: String) {
        let size = 1024
        let half: Float = 1600
        let scale = Float(size) / (2 * half)
        var px = [UInt8](repeating: 255, count: size * size * 4)
        func put(_ x: Float, _ z: Float, _ c: SIMD3<Float>) {
            let i = Int((x + half) * scale), j = Int((z + half) * scale)
            guard i >= 0, j >= 0, i < size, j < size else { return }
            let k = (j * size + i) * 4
            px[k] = UInt8(c.x * 255); px[k + 1] = UInt8(c.y * 255); px[k + 2] = UInt8(c.z * 255)
        }
        px.withUnsafeMutableBufferPointer { buf in
            let base = buf.baseAddress!
            DispatchQueue.concurrentPerform(iterations: size) { j in
                for i in 0..<size {
                    let x = Float(i) / scale - half, z = Float(j) / scale - half
                    let h = terrain.height(x, z)
                    let n = terrain.normal(x, z, step: 3)
                    let shade = simd_clamp(simd_dot(n, simd_normalize(SIMD3(-0.5, 0.7, -0.4))), 0, 1)
                    let band: Float = Int(h / 20) % 2 == 0 ? 1 : 0.92
                    let hill = terrain.hillMask(x, z)
                    let c = (SIMD3<Float>(0.35, 0.35, 0.38) * (1 - hill) + SIMD3(0.25, 0.32, 0.2) * hill) * (0.4 + 0.8 * shade) * band
                    let k = (j * size + i) * 4
                    base[k] = UInt8(min(1, c.x) * 255); base[k + 1] = UInt8(min(1, c.y) * 255); base[k + 2] = UInt8(min(1, c.z) * 255)
                }
            }
        }
        for r in roads {
            for (a, b) in zip(r.points, r.points.dropFirst()) {
                let n = Int(simd_distance(a, b) * scale * 2) + 1
                for t in 0...n {
                    let p = a + (b - a) * (Float(t) / Float(n))
                    put(p.x, p.z, r.busy ? SIMD3(1, 0.5, 0.2) : SIMD3(0.9, 0.9, 0.9))
                }
            }
        }
        for l in lights { put(l.position.x, l.position.z, SIMD3(1, 0.85, 0.2)) }
        // Shulman frame: bearings 142° and 208° from the camera.
        for bearing: Float in [142, 175, 208] {
            for d in stride(from: Float(0), to: 1600, by: 2) {
                let p = Site.xz(bearing: bearing, distance: d) + SIMD2(-0.3, 9.6)
                put(p.x, p.y, bearing == 175 ? SIMD3(0.2, 0.6, 0.7) : SIMD3(0.2, 0.9, 1))
            }
        }
        for x in stride(from: TerrainModel.padMin.x, to: TerrainModel.padMax.x, by: 1) {
            for z in stride(from: TerrainModel.padMin.y, to: TerrainModel.padMax.y, by: 1) { put(x, z, SIMD3(1, 0.1, 0.1)) }
        }
        TextureGen.writeRGBA(px, width: size, height: size, to: path)
    }
}
