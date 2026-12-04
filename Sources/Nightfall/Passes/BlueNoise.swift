import Foundation
import Metal

/// Tileable blue-noise texture for the ray-tracing passes (GI, reflections),
/// generated once at start-up with the void-and-cluster method (Ulichney 1993).
///
/// `rg8Unorm`, `size`², two independent channels. Shaders animate it per frame
/// with an R2 (golden-ratio) offset, so samples are blue noise in space and
/// low-discrepancy in time. See `rt_blue_noise` in RTSampling.h.
enum BlueNoise {
    /// Rank map (values 0 ..< size²) of one void-and-cluster pattern.
    static func rankMap(size n: Int, seed: UInt64) -> [Int] {
        let count = n * n
        let sigma: Float = 1.9
        // Gaussian kernel, wrapped (toroidal), radius 6.
        let radius = 6
        var kernel = [Float](repeating: 0, count: (2 * radius + 1) * (2 * radius + 1))
        for dy in -radius...radius {
            for dx in -radius...radius {
                kernel[(dy + radius) * (2 * radius + 1) + dx + radius] = exp(-Float(dx * dx + dy * dy) / (2 * sigma * sigma))
            }
        }
        var energy = [Float](repeating: 0, count: count)
        var on = [Bool](repeating: false, count: count)
        func splat(_ i: Int, _ sign: Float) {
            let x = i % n, y = i / n
            for dy in -radius...radius {
                let yy = ((y + dy) % n + n) % n
                for dx in -radius...radius {
                    let xx = ((x + dx) % n + n) % n
                    energy[yy * n + xx] += sign * kernel[(dy + radius) * (2 * radius + 1) + dx + radius]
                }
            }
        }
        func tightestCluster() -> Int {
            var best = -1; var bestE = -Float.infinity
            for i in 0..<count where on[i] && energy[i] > bestE { bestE = energy[i]; best = i }
            return best
        }
        func largestVoid() -> Int {
            var best = -1; var bestE = Float.infinity
            for i in 0..<count where !on[i] && energy[i] < bestE { bestE = energy[i]; best = i }
            return best
        }

        // Initial binary pattern: ~10% random points, relaxed until stable.
        var rng = seed | 1
        func next() -> UInt64 { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return rng }
        let initial = max(1, count / 10)
        var placed = 0
        while placed < initial {
            let i = Int(next() % UInt64(count))
            if !on[i] { on[i] = true; splat(i, 1); placed += 1 }
        }
        for _ in 0..<count {
            let c = tightestCluster()
            on[c] = false; splat(c, -1)
            let v = largestVoid()
            if v == c { on[c] = true; splat(c, 1); break }
            on[v] = true; splat(v, 1)
        }

        var rank = [Int](repeating: 0, count: count)
        // Phase 1: remove points from the initial pattern, ranking downwards.
        let saved = on, savedEnergy = energy
        var r = initial - 1
        while r >= 0 {
            let c = tightestCluster()
            on[c] = false; splat(c, -1)
            rank[c] = r
            r -= 1
        }
        // Phase 2 and 3: add points into the largest voids, ranking upwards.
        on = saved; energy = savedEnergy
        r = initial
        while r < count {
            let v = largestVoid()
            on[v] = true; splat(v, 1)
            rank[v] = r
            r += 1
        }
        return rank
    }

    /// Makes the `rg8Unorm` texture (two independent patterns).
    static func makeTexture(context: RenderContext, size: Int = 64) throws -> MTLTexture {
        let a = rankMap(size: size, seed: 0x9E37_79B9_7F4A_7C15)
        let b = rankMap(size: size, seed: 0xD1B5_4A32_D192_ED03)
        let count = size * size
        var pixels = [UInt8](repeating: 0, count: count * 2)
        for i in 0..<count {
            pixels[2 * i] = UInt8(min(255, a[i] * 256 / count))
            pixels[2 * i + 1] = UInt8(min(255, b[i] * 256 / count))
        }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: size, height: size, mipmapped: false)
        d.usage = [.shaderRead]
        d.storageMode = .shared
        guard let texture = context.device.makeTexture(descriptor: d) else {
            throw NightfallError.resourceCreationFailed("blue noise texture")
        }
        texture.label = "BlueNoise"
        pixels.withUnsafeBytes { raw in
            texture.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0,
                            withBytes: raw.baseAddress!, bytesPerRow: size * 2)
        }
        return texture
    }

    /// One shared copy per device (both ray-tracing passes use it).
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [ObjectIdentifier: MTLTexture] = [:]

    static func shared(context: RenderContext) throws -> MTLTexture {
        lock.lock(); defer { lock.unlock() }
        let key = ObjectIdentifier(context.device)
        if let t = cache[key] { return t }
        let t = try makeTexture(context: context)
        cache[key] = t
        return t
    }
}
