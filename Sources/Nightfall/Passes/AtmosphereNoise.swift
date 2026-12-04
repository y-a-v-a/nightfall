import Foundation
import Metal

/// Tileable noise textures for clouds and fog, generated on the GPU once per
/// device at start-up (about 10 ms) and shared by CloudPass and
/// VolumetricFogPass. Layout in `Shaders/AtmosphereNoise.metal`.
final class AtmosphereNoise: @unchecked Sendable {
    /// 128³ rgba8: Perlin-Worley and Worley fBm (cloud shapes, fog density). Full mips.
    let base: MTLTexture
    /// 32³ rgba8: Worley fBm (cloud edge erosion).
    let detail: MTLTexture
    /// 256² rgba8: coverage and type variation over the sky.
    let weather: MTLTexture

    private static let lock = NSLock()
    private static var cache: [ObjectIdentifier: AtmosphereNoise] = [:]

    static func shared(_ context: RenderContext) throws -> AtmosphereNoise {
        lock.lock()
        defer { lock.unlock() }
        let key = ObjectIdentifier(context.device)
        if let noise = cache[key] { return noise }
        let noise = try AtmosphereNoise(context: context)
        cache[key] = noise
        return noise
    }

    private init(context: RenderContext) throws {
        func texture3D(_ size: Int, mips: Bool, label: String) throws -> MTLTexture {
            let d = MTLTextureDescriptor()
            d.textureType = .type3D
            d.pixelFormat = .rgba8Unorm
            d.width = size; d.height = size; d.depth = size
            d.mipmapLevelCount = mips ? Int(log2(Double(size))) + 1 : 1
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            return try context.makeTexture(d, label: label)
        }
        base = try texture3D(128, mips: true, label: "atmosphere.noiseBase")
        detail = try texture3D(32, mips: true, label: "atmosphere.noiseDetail")
        let wd = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 256, height: 256, mipmapped: true)
        wd.usage = [.shaderRead, .shaderWrite]
        wd.storageMode = .private
        weather = try context.makeTexture(wd, label: "atmosphere.noiseWeather")

        let file = "AtmosphereNoise.metal"
        let basePSO = try context.shaders.computePipeline(file: file, function: "noise_base")
        let detailPSO = try context.shaders.computePipeline(file: file, function: "noise_detail")
        let weatherPSO = try context.shaders.computePipeline(file: file, function: "noise_weather")
        let cb = try context.makeCommandBuffer(label: "Atmosphere noise")
        guard let enc = cb.makeComputeCommandEncoder() else { throw NightfallError.resourceCreationFailed("noise encoder") }
        enc.setTexture(base, index: 0)
        enc.dispatch(basePSO, width: 128, height: 128, depth: 128)
        enc.setTexture(detail, index: 0)
        enc.dispatch(detailPSO, width: 32, height: 32, depth: 32)
        enc.setTexture(weather, index: 0)
        enc.dispatch(weatherPSO, width: 256, height: 256)
        enc.endEncoding()
        guard let blit = cb.makeBlitCommandEncoder() else { throw NightfallError.resourceCreationFailed("noise blit") }
        blit.generateMipmaps(for: base)
        blit.generateMipmaps(for: detail)
        blit.generateMipmaps(for: weather)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw NightfallError.resourceCreationFailed("atmosphere noise: \(error)") }
    }
}
