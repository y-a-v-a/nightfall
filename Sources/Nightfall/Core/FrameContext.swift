import Foundation
import Metal
import simd

/// A range of a buffer, from the per-frame allocator or elsewhere.
public struct BufferSlice {
    public let buffer: MTLBuffer
    public let offset: Int
    public let length: Int

    public init(buffer: MTLBuffer, offset: Int = 0, length: Int? = nil) {
        self.buffer = buffer
        self.offset = offset
        self.length = length ?? (buffer.length - offset)
    }

    public var contents: UnsafeMutableRawPointer { buffer.contents() + offset }
    public var gpuAddress: UInt64 { buffer.gpuAddress + UInt64(offset) }
}

/// Bump allocator for small per-frame data (uniform blocks, light lists built on
/// the CPU). One arena per frame in flight; memory stays valid until the GPU has
/// finished the frame. Shared storage.
public final class FrameAllocator {
    private let device: MTLDevice
    private var arenas: [[MTLBuffer]]
    private var slot = 0
    private var arenaIndex = 0
    private var cursor = 0
    public let arenaSize: Int

    init(device: MTLDevice, arenaSize: Int = 4 << 20) throws {
        self.device = device
        self.arenaSize = arenaSize
        arenas = []
        for i in 0..<NFConstants.framesInFlight {
            guard let b = device.makeBuffer(length: arenaSize, options: .storageModeShared) else {
                throw NightfallError.resourceCreationFailed("frame allocator arena")
            }
            b.label = "FrameAllocator[\(i)]"
            arenas.append([b])
        }
    }

    func begin(slot: Int) {
        self.slot = slot
        arenaIndex = 0
        cursor = 0
    }

    /// Uninitialised bytes, aligned (256 covers every Metal buffer-offset rule).
    /// The slice always lies inside its buffer. Throws if the allocator has to
    /// grow and Metal cannot make the buffer.
    public func allocate(length: Int, alignment: Int = 256) throws -> BufferSlice {
        let length = max(length, 16)
        let alignment = max(alignment, 1)
        var index = arenaIndex
        var offset = (cursor + alignment - 1) / alignment * alignment
        if offset + length > arenas[slot][index].length {
            index += 1
            offset = 0
            // An arena made by an earlier frame in this slot may be smaller than
            // this request: replace it. The frame that last used this slot has
            // finished on the GPU, so nothing still reads it.
            if index >= arenas[slot].count || arenas[slot][index].length < length {
                let size = max(arenaSize, length)
                guard let b = device.makeBuffer(length: size, options: .storageModeShared) else {
                    throw NightfallError.resourceCreationFailed("FrameAllocator arena of \(size) bytes")
                }
                b.label = "FrameAllocator[\(slot)].\(index)"
                if index < arenas[slot].count { arenas[slot][index] = b } else { arenas[slot].append(b) }
            }
        }
        arenaIndex = index
        cursor = offset + length
        return BufferSlice(buffer: arenas[slot][index], offset: offset, length: length)
    }

    public func allocate<T>(_ value: T) throws -> BufferSlice {
        let slice = try allocate(length: MemoryLayout<T>.stride)
        slice.contents.storeBytes(of: value, as: T.self)
        return slice
    }

    public func allocate<T>(array: [T]) throws -> BufferSlice {
        let slice = try allocate(length: MemoryLayout<T>.stride * max(array.count, 1))
        RenderContext.copy(array, to: slice.contents)
        return slice
    }
}

/// One thing to rasterise: a submesh of an instance with its resolved material.
public struct DrawItem: Sendable {
    public var instanceIndex: UInt32
    /// Global submesh index (into `SceneGPU.submeshes`).
    public var submeshIndex: UInt32
    public var materialIndex: UInt32
    public var alphaMode: AlphaMode
    public var shadingModel: ShadingModel
    public var doubleSided: Bool
    /// The instance transform has a negative determinant (flip winding).
    public var mirrored: Bool
    public var isDynamic: Bool
    /// View-space depth of the instance bounds centre (m), for sorting.
    public var viewDepth: Float

    public var drawData: NFDrawData {
        NFDrawData(instanceIndex: instanceIndex, submeshIndex: submeshIndex, materialIndex: materialIndex,
                   flags: isDynamic ? 2 : 0)
    }
}

/// Result of SceneUpdatePass culling, for this frame's camera.
public final class Visibility {
    /// Opaque and alpha-tested draws, front to back.
    public var opaque: [DrawItem] = []
    /// Alpha-blended draws (glass), back to front.
    public var transparent: [DrawItem] = []
    /// Camera frustum (un-jittered).
    public var frustum = Frustum(viewProjection: matrix_identity_float4x4)
    public var visibleInstanceCount = 0
    public var culledInstanceCount = 0
    /// Mirror planes chosen for this frame (flat glass covering most of the screen), for the mirrored
    /// city lights. Empty when `settings.distantLights.mirrors` is off.
    public var planarMirrors: [PlanarMirrors.Selection] = []

    public init() {}
}

/// Everything a pass needs for one frame. Created by the renderer per frame.
public final class FrameContext {
    public let context: RenderContext
    /// The command buffer for the current pass. With per-pass timing on, each
    /// pass gets its own; do not keep it beyond `execute`.
    public internal(set) var commandBuffer: MTLCommandBuffer
    public let resources: FrameResources
    /// Uploaded scene (geometry, materials, lights, acceleration structure).
    public let scene: SceneGPU
    /// The CPU-side scene being rendered.
    public let sceneModel: Scene
    public let camera: Camera
    public let settings: RenderSettings
    /// Developer switches (`Renderer.diagnostics`).
    public let diagnostics: RenderDiagnostics
    /// CPU copy of this frame's uniforms.
    public let uniforms: NFFrameUniforms
    /// GPU copy of `uniforms`; bound at `NFBufferIndexFrame` by `bindCommon`.
    public let uniformsSlice: BufferSlice
    public let allocator: FrameAllocator
    public let visibility: Visibility
    public let debugView: DebugView
    /// Frames rendered since the renderer was created.
    public let frameIndex: Int
    /// Frame-in-flight slot (0 ..< NF_FRAMES_IN_FLIGHT).
    public let frameSlot: Int
    /// History textures hold garbage this frame (first frame, resize, camera cut).
    public let historyInvalid: Bool
    /// Name of the pass being executed (used for encoder labels).
    public internal(set) var passName: String = ""
    /// Resources that later passes read only through an argument buffer.
    private(set) var indirectTextures: [MTLTexture] = []
    private(set) var indirectBuffers: [MTLBuffer] = []
    /// Set when `RenderDiagnostics.encoderTiming` is on.
    var profiler: EncoderProfiler?

    init(context: RenderContext, commandBuffer: MTLCommandBuffer, resources: FrameResources, scene: SceneGPU,
         sceneModel: Scene, camera: Camera, settings: RenderSettings, diagnostics: RenderDiagnostics, uniforms: NFFrameUniforms,
         uniformsSlice: BufferSlice, allocator: FrameAllocator, visibility: Visibility, debugView: DebugView,
         frameIndex: Int, frameSlot: Int, historyInvalid: Bool) {
        self.context = context
        self.commandBuffer = commandBuffer
        self.resources = resources
        self.scene = scene
        self.sceneModel = sceneModel
        self.camera = camera
        self.settings = settings
        self.diagnostics = diagnostics
        self.uniforms = uniforms
        self.uniformsSlice = uniformsSlice
        self.allocator = allocator
        self.visibility = visibility
        self.debugView = debugView
        self.frameIndex = frameIndex
        self.frameSlot = frameSlot
        self.historyInvalid = historyInvalid
    }

    public var device: MTLDevice { context.device }
    /// This frame's render size: the valid region of render-size textures.
    public var renderSize: SIMD2<Int> { resources.renderSize }
    /// Allocated size of render-size textures (docs/ARCHITECTURE.md).
    public var renderCapacity: SIMD2<Int> { resources.renderCapacity }
    public var outputSize: SIMD2<Int> { resources.outputSize }

    /// The valid region of a registered texture this frame (dispatch over this,
    /// not over the texture's width and height).
    public func validSize(_ key: TextureKey) -> SIMD2<Int> { resources.validSize(key) }

    /// Shortcut for `resources.texture(key)`.
    public func texture(_ key: TextureKey) -> MTLTexture { resources.texture(key) }
    /// Shortcut for `resources.buffer(key)`.
    public func buffer(_ key: BufferKey) -> MTLBuffer { resources.buffer(key) }

    // MARK: Encoders

    public func makeComputeEncoder(_ label: String? = nil) throws -> MTLComputeCommandEncoder {
        let name = label.map { "\(passName).\($0)" } ?? passName
        let made: MTLComputeCommandEncoder?
        if let profiler {
            let d = MTLComputePassDescriptor()
            profiler.attach(d, name: name)
            made = commandBuffer.makeComputeCommandEncoder(descriptor: d)
        } else {
            made = commandBuffer.makeComputeCommandEncoder()
        }
        guard let encoder = made else {
            throw NightfallError.resourceCreationFailed("compute encoder for \(passName)")
        }
        encoder.label = label.map { "\(passName).\($0)" } ?? passName
        return encoder
    }

    /// A render encoder. When the attachments are render-size textures, the
    /// render area, viewport and scissor are limited to their valid region,
    /// so loads, clears, stores and draws never touch the unused part (and
    /// the tiles there cost nothing).
    public func makeRenderEncoder(_ descriptor: MTLRenderPassDescriptor, _ label: String? = nil) throws -> MTLRenderCommandEncoder {
        profiler?.attach(descriptor, name: label.map { "\(passName).\($0)" } ?? passName)
        let attachment = descriptor.colorAttachments[0].texture ?? descriptor.depthAttachment.texture
        var area: SIMD2<Int>?
        if let t = attachment, let valid = resources.validRenderRegion(of: t) {
            let level = descriptor.colorAttachments[0].texture != nil ? descriptor.colorAttachments[0].level : descriptor.depthAttachment.level
            let full = SIMD2(max(1, t.width >> level), max(1, t.height >> level))
            let v = SIMD2(min(full.x, max(1, valid.x >> level)), min(full.y, max(1, valid.y >> level)))
            if v != full {
                descriptor.renderTargetWidth = v.x
                descriptor.renderTargetHeight = v.y
                area = v
            }
        }
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
            throw NightfallError.resourceCreationFailed("render encoder for \(passName)")
        }
        encoder.label = label.map { "\(passName).\($0)" } ?? passName
        if let area {
            encoder.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(area.x), height: Double(area.y), znear: 0, zfar: 1))
            encoder.setScissorRect(MTLScissorRect(x: 0, y: 0, width: area.x, height: area.y))
        }
        return encoder
    }

    public func makeBlitEncoder(_ label: String? = nil) throws -> MTLBlitCommandEncoder {
        let made: MTLBlitCommandEncoder?
        if let profiler {
            let d = MTLBlitPassDescriptor()
            profiler.attach(d, name: label.map { "\(passName).\($0)" } ?? passName)
            made = commandBuffer.makeBlitCommandEncoder(descriptor: d)
        } else {
            made = commandBuffer.makeBlitCommandEncoder()
        }
        guard let encoder = made else {
            throw NightfallError.resourceCreationFailed("blit encoder for \(passName)")
        }
        encoder.label = label.map { "\(passName).\($0)" } ?? passName
        return encoder
    }

    public func makeAccelerationStructureEncoder(_ label: String? = nil) throws -> MTLAccelerationStructureCommandEncoder {
        let made: MTLAccelerationStructureCommandEncoder?
        if let profiler {
            let d = MTLAccelerationStructurePassDescriptor()
            profiler.attach(d, name: label.map { "\(passName).\($0)" } ?? passName)
            made = commandBuffer.makeAccelerationStructureCommandEncoder(descriptor: d)
        } else {
            made = commandBuffer.makeAccelerationStructureCommandEncoder()
        }
        guard let encoder = made else {
            throw NightfallError.resourceCreationFailed("acceleration structure encoder for \(passName)")
        }
        encoder.label = label.map { "\(passName).\($0)" } ?? passName
        return encoder
    }

    // MARK: Common bindings

    /// Declares resources that the rest of the frame reads only through an
    /// argument buffer (DeferredLightingPass does this for the
    /// `lightingResources` table: cluster lists, shadow maps, LTC tables).
    /// From then on `bindCommon` marks them as read on every encoder, so Metal
    /// orders those reads after the passes that wrote them, and orders the
    /// next writes after the reads. Residency alone does neither. Call it
    /// after the last pass that writes them.
    public func useIndirectResources(textures: [MTLTexture], buffers: [MTLBuffer]) {
        indirectTextures = textures
        indirectBuffers = buffers
    }

    /// Binds frame uniforms at `NFBufferIndexFrame` and the scene argument
    /// buffer at `NFBufferIndexScene`, and marks the acceleration structure as
    /// read so this encoder waits for the frame's TLAS refit.
    public func bindCommon(_ encoder: MTLComputeCommandEncoder) {
        encoder.setBuffer(uniformsSlice.buffer, offset: uniformsSlice.offset, index: NFBufferIndex.frame)
        let scene = self.scene.resourcesSlice
        encoder.setBuffer(scene.buffer, offset: scene.offset, index: NFBufferIndex.scene)
        self.scene.useAccelerationStructure(encoder)
        if !indirectTextures.isEmpty { encoder.useResources(indirectTextures, usage: .read) }
        if !indirectBuffers.isEmpty { encoder.useResources(indirectBuffers, usage: .read) }
    }

    /// Binds frame uniforms and scene resources to both vertex and fragment stages.
    public func bindCommon(_ encoder: MTLRenderCommandEncoder) {
        let scene = self.scene.resourcesSlice
        encoder.setVertexBuffer(uniformsSlice.buffer, offset: uniformsSlice.offset, index: NFBufferIndex.frame)
        encoder.setVertexBuffer(scene.buffer, offset: scene.offset, index: NFBufferIndex.scene)
        encoder.setFragmentBuffer(uniformsSlice.buffer, offset: uniformsSlice.offset, index: NFBufferIndex.frame)
        encoder.setFragmentBuffer(scene.buffer, offset: scene.offset, index: NFBufferIndex.scene)
        self.scene.useAccelerationStructure(encoder)
        if !indirectTextures.isEmpty { encoder.useResources(indirectTextures, usage: .read, stages: [.vertex, .fragment]) }
        if !indirectBuffers.isEmpty { encoder.useResources(indirectBuffers, usage: .read, stages: [.vertex, .fragment]) }
    }
}
