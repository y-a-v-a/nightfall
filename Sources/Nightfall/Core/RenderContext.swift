import Foundation
import Metal
import MetalFX

/// Errors thrown at start-up and by resource creation. Messages name the file,
/// function or resource involved.
public enum NightfallError: Error, CustomStringConvertible, LocalizedError {
    case noDevice
    case resourceCreationFailed(String)
    case shaderDirectoryNotFound(String)
    case shaderNotFound(String)
    case includeNotFound(name: String, includedFrom: String, line: Int)
    case includeCycle([String])
    case shaderCompilationFailed(file: String, log: String)
    case functionNotFound(name: String, file: String, available: [String])
    case pipelineCreationFailed(name: String, reason: String)
    case missingTexture(String)
    case missingBuffer(String)
    /// A frame resource was asked for in a way it cannot satisfy (a key used
    /// twice with different kinds, a mip level the texture does not have).
    case invalidResource(String)
    case unsupported(String)
    case invalidScene(String)
    case io(String)

    public var description: String {
        switch self {
        case .noDevice: return "No Metal device available"
        case .resourceCreationFailed(let what): return "Could not create Metal resource: \(what)"
        case .shaderDirectoryNotFound(let path): return "Shader directory not found: \(path)"
        case .shaderNotFound(let name): return "Shader file not found: \(name)"
        case .includeNotFound(let name, let from, let line): return "\(from):\(line): #include \"\(name)\" not found"
        case .includeCycle(let chain): return "#include cycle: \(chain.joined(separator: " -> "))"
        case .shaderCompilationFailed(let file, let log): return "Shader compilation failed for \(file):\n\(log)"
        case .functionNotFound(let name, let file, let available):
            return "Function '\(name)' not found in \(file). Available: \(available.sorted().joined(separator: ", "))"
        case .pipelineCreationFailed(let name, let reason): return "Pipeline '\(name)' could not be created: \(reason)"
        case .missingTexture(let key): return "Frame texture '\(key)' is not registered"
        case .missingBuffer(let key): return "Frame buffer '\(key)' is not registered"
        case .invalidResource(let what): return "Invalid frame resource request: \(what)"
        case .unsupported(let what): return "Unsupported: \(what)"
        case .invalidScene(let what): return "Invalid scene: \(what)"
        case .io(let what): return "I/O error: \(what)"
        }
    }

    public var errorDescription: String? { description }
}

/// What the device can do. Passes check these instead of querying the device.
public struct Capabilities: Sendable {
    public var deviceName: String
    /// Ray-tracing acceleration structures and intersectors in compute.
    public var supportsRayTracing: Bool
    /// MetalFX temporal upscaler (the PSSR role in the article).
    public var supportsMetalFXTemporal: Bool
    public var supportsMetalFXSpatial: Bool
    /// Metal 4 GPU family. Nightfall uses the classic command API; this is informational.
    public var supportsMetal4: Bool
    /// Timestamp counters at encoder boundaries (true on Apple GPUs).
    public var supportsStageBoundaryCounters: Bool
    public var supportsBCTextureCompression: Bool
    public var hasUnifiedMemory: Bool
    public var maxThreadsPerThreadgroup: Int
    public var recommendedMaxWorkingSetSize: UInt64
    /// Ray traversal in hardware: Apple9 family and later (A17 Pro, M3 and newer).
    /// Earlier Apple GPUs run the same intersector in software, several times slower.
    public var hasHardwareRayTracing: Bool = false
}

/// The device, queue and shader library shared by everything in one renderer.
public final class RenderContext {
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let shaders: ShaderLibrary
    public let capabilities: Capabilities
    /// Receives the renderer's log lines (the statistics `RenderDiagnostics`
    /// asks for). Nil, the default, drops them: the library never prints.
    /// Called on the thread that calls `Renderer.render` / `prepare`.
    public var log: ((String) -> Void)?

    /// - Parameters:
    ///   - device: defaults to the system default device.
    ///   - shaderDirectory: overrides where `.metal` / `.h` sources are read from
    ///     (live shader editing; `RenderDiagnostics.shaderDirectory`). Defaults
    ///     to the bundled `Shaders/`.
    public init(device: MTLDevice? = nil, shaderDirectory: URL? = nil) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else { throw NightfallError.noDevice }
        self.device = device
        // Timing splits a frame into one command buffer per pass, so allow plenty.
        guard let queue = device.makeCommandQueue(maxCommandBufferCount: 256) else {
            throw NightfallError.resourceCreationFailed("command queue")
        }
        queue.label = "Nightfall"
        commandQueue = queue
        shaders = try ShaderLibrary(device: device, directory: shaderDirectory)

        var metal4 = false
        if #available(macOS 26.0, *) { metal4 = device.supportsFamily(.metal4) }
        capabilities = Capabilities(
            deviceName: device.name,
            supportsRayTracing: device.supportsRaytracing,
            supportsMetalFXTemporal: MTLFXTemporalScalerDescriptor.supportsDevice(device),
            supportsMetalFXSpatial: MTLFXSpatialScalerDescriptor.supportsDevice(device),
            supportsMetal4: metal4,
            supportsStageBoundaryCounters: device.supportsCounterSampling(.atStageBoundary),
            supportsBCTextureCompression: device.supportsBCTextureCompression,
            hasUnifiedMemory: device.hasUnifiedMemory,
            maxThreadsPerThreadgroup: device.maxThreadsPerThreadgroup.width,
            recommendedMaxWorkingSetSize: device.recommendedMaxWorkingSetSize,
            hasHardwareRayTracing: device.supportsRaytracing && device.supportsFamily(.apple9)
        )
    }

    public func makeBuffer(length: Int, label: String, options: MTLResourceOptions = .storageModeShared) throws -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(length, 16), options: options) else {
            throw NightfallError.resourceCreationFailed("buffer '\(label)' (\(length) bytes)")
        }
        buffer.label = label
        return buffer
    }

    /// A buffer holding `array`. With `.storageModePrivate` the data goes
    /// through a shared staging buffer and a blit (this waits for the GPU).
    public func makeBuffer<T>(array: [T], label: String, options: MTLResourceOptions = .storageModeShared) throws -> MTLBuffer {
        let length = max(MemoryLayout<T>.stride * array.count, 16)
        let buffer = try makeBuffer(length: length, label: label, options: options)
        guard options.contains(.storageModePrivate) else {
            Self.copy(array, to: buffer.contents())
            return buffer
        }
        let staging = try makeBuffer(array: array, label: "\(label).staging")
        let cb = try makeCommandBuffer(label: "\(label).upload")
        guard let blit = cb.makeBlitCommandEncoder() else { throw NightfallError.resourceCreationFailed("blit encoder for \(label)") }
        blit.copy(from: staging, sourceOffset: 0, to: buffer, destinationOffset: 0, size: length)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw NightfallError.resourceCreationFailed("upload of '\(label)': \(error)") }
        return buffer
    }

    /// Copies the elements of `array` to `destination`. No closure: calling
    /// `Array.withUnsafeBytes` (typed throws) from a public generic function
    /// made callers in other modules see a garbage error in release builds
    /// (Swift 6.3).
    static func copy<T>(_ array: [T], to destination: UnsafeMutableRawPointer) {
        guard !array.isEmpty else { return }
        let typed = destination.bindMemory(to: T.self, capacity: array.count)
        _ = UnsafeMutableBufferPointer(start: typed, count: array.count).initialize(fromContentsOf: array)
    }

    public func makeTexture(_ descriptor: MTLTextureDescriptor, label: String) throws -> MTLTexture {
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw NightfallError.resourceCreationFailed("texture '\(label)' \(descriptor.width)x\(descriptor.height) \(descriptor.pixelFormat)")
        }
        texture.label = label
        return texture
    }

    public func makeCommandBuffer(label: String) throws -> MTLCommandBuffer {
        guard let cb = commandQueue.makeCommandBuffer() else {
            throw NightfallError.resourceCreationFailed("command buffer '\(label)'")
        }
        cb.label = label
        return cb
    }
}
