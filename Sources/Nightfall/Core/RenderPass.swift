import Metal

/// One stage of the frame. The renderer creates every pass once with
/// `init(context:)`, calls `resize` before the first frame and whenever the
/// render size, output size or settings change, then calls `execute` once per
/// frame in contract order.
///
/// A pass declares nothing up front: it reads and writes named textures in
/// `FrameResources`. It registers its own private textures and any cross-pass
/// resources it produces in `resize` (registration is idempotent).
///
/// The renderer pushes a debug group named after the pass and measures its GPU
/// time; encoders made with `frame.makeComputeEncoder()` and friends are
/// labelled with the pass name.
public protocol RenderPass: AnyObject {
    var name: String { get }
    var isEnabled: Bool { get set }
    func resize(context: RenderContext, resources: FrameResources) throws
    func execute(frame: FrameContext) throws
    /// Called instead of `execute` when `isEnabled` is false. Write the neutral
    /// value of every output other passes read. Default: does nothing.
    func writeNeutral(frame: FrameContext) throws
}

public extension RenderPass {
    func writeNeutral(frame: FrameContext) throws {}
}

// MARK: - Dispatch helpers

/// Copies a plain value into stride-sized scratch memory (Metal expects the
/// shader's sizeof, which includes trailing padding).
@inline(__always)
func withStrideBytes<T>(_ value: T, _ body: (UnsafeRawPointer, Int) -> Void) {
    let stride = MemoryLayout<T>.stride
    withUnsafeTemporaryAllocation(byteCount: stride, alignment: max(16, MemoryLayout<T>.alignment)) { buffer in
        buffer.initializeMemory(as: UInt8.self, repeating: 0)
        buffer.storeBytes(of: value, as: T.self)
        body(UnsafeRawPointer(buffer.baseAddress!), stride)
    }
}

public extension MTLComputeCommandEncoder {
    /// Dispatches exactly `width × height × depth` threads (Apple GPUs support
    /// non-uniform threadgroups). Threadgroup is 8×8 for 2D, 4×4×4 for 3D,
    /// 64 for 1D. Edge threadgroups are partial with `dispatchThreads`, so kernels
    /// must not rely on every thread index of a group existing.
    func dispatch(_ pipeline: MTLComputePipelineState, width: Int, height: Int = 1, depth: Int = 1) {
        setComputePipelineState(pipeline)
        let tg: MTLSize
        if depth > 1 {
            tg = MTLSize(width: 4, height: 4, depth: 4)
        } else if height > 1 {
            let w = min(8, pipeline.threadExecutionWidth)
            tg = MTLSize(width: w, height: max(1, min(8, pipeline.maxTotalThreadsPerThreadgroup / w)), depth: 1)
        } else {
            tg = MTLSize(width: min(64, pipeline.maxTotalThreadsPerThreadgroup), height: 1, depth: 1)
        }
        dispatchThreads(MTLSize(width: max(width, 1), height: max(height, 1), depth: max(depth, 1)), threadsPerThreadgroup: tg)
    }

    /// Copies a value into argument-table memory (`setBytes`, < 4 KB).
    func setValue<T>(_ value: T, index: Int) {
        withStrideBytes(value) { setBytes($0, length: $1, index: index) }
    }

    func setTextures(_ textures: [MTLTexture?], startingAt index: Int) {
        for (i, t) in textures.enumerated() { setTexture(t, index: index + i) }
    }
}

public extension MTLRenderCommandEncoder {
    func setVertexValue<T>(_ value: T, index: Int) {
        withStrideBytes(value) { setVertexBytes($0, length: $1, index: index) }
    }

    func setFragmentValue<T>(_ value: T, index: Int) {
        withStrideBytes(value) { setFragmentBytes($0, length: $1, index: index) }
    }

    func setFragmentTextures(_ textures: [MTLTexture?], startingAt index: Int) {
        for (i, t) in textures.enumerated() { setFragmentTexture(t, index: index + i) }
    }

    /// Draws the fullscreen triangle (vertex function `nf_fullscreen_vertex` from Fullscreen.h).
    func drawFullscreenTriangle() {
        drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }
}

/// A compute kernel: one function in one shader file, compiled once.
///
/// ```swift
/// let kernel = try ComputeKernel(context, file: "MyPass.metal", function: "my_kernel")
/// try kernel.dispatch(frame, width: w, height: h) { enc in
///     enc.setTexture(frame.texture(.sceneColor), index: 0)
/// }
/// ```
public final class ComputeKernel {
    public let pipeline: MTLComputePipelineState
    public let file: String
    public let function: String

    public init(_ context: RenderContext, file: String, function: String, constants: FunctionConstants = .init()) throws {
        self.file = file
        self.function = function
        pipeline = try context.shaders.computePipeline(file: file, function: function, constants: constants)
    }

    /// Encodes the kernel in its own compute encoder, with frame uniforms and
    /// scene resources bound (slots 0 and 1). `bind` sets everything else.
    public func dispatch(_ frame: FrameContext, width: Int, height: Int = 1, depth: Int = 1,
                         label: String? = nil, _ bind: (MTLComputeCommandEncoder) -> Void) throws {
        let encoder = try frame.makeComputeEncoder(label ?? function)
        frame.bindCommon(encoder)
        bind(encoder)
        encoder.dispatch(pipeline, width: width, height: height, depth: depth)
        encoder.endEncoding()
    }

    /// Encodes into an existing encoder (several dispatches in one encoder).
    public func encode(_ encoder: MTLComputeCommandEncoder, width: Int, height: Int = 1, depth: Int = 1) {
        encoder.dispatch(pipeline, width: width, height: height, depth: depth)
    }
}

/// A fullscreen-triangle draw with one fragment function. The vertex function
/// is `nf_fullscreen_vertex`; the `.metal` file must `#include "Fullscreen.h"`.
/// Pipelines are built per set of target formats and cached.
///
/// ```swift
/// let blit = try FullscreenPass(context, file: "MyPass.metal", fragment: "my_fragment",
///                               prewarm: [.rgba16Float])
/// try blit.draw(frame, to: [frame.texture(.sceneColor)]) { enc in
///     enc.setFragmentTexture(frame.texture(.giDiffuse), index: 0)
/// }
/// ```
public final class FullscreenPass {
    public let file: String
    public let fragment: String
    public let blending: [BlendMode]
    public let constants: FunctionConstants
    private let shaders: ShaderLibrary

    /// - Parameter prewarm: target formats to build the pipeline for now, so
    ///   compile errors surface at start-up.
    public init(_ context: RenderContext, file: String, fragment: String, blending: [BlendMode] = [],
                constants: FunctionConstants = .init(), prewarm: [MTLPixelFormat]? = nil) throws {
        self.file = file
        self.fragment = fragment
        self.blending = blending
        self.constants = constants
        shaders = context.shaders
        if let prewarm { _ = try pipeline(formats: prewarm) }
    }

    public func pipeline(formats: [MTLPixelFormat]) throws -> MTLRenderPipelineState {
        try shaders.renderPipeline(RenderPipelineDescription(
            file: file, vertex: "nf_fullscreen_vertex", fragment: fragment,
            colorFormats: formats, blending: blending, constants: constants, label: "\(file):\(fragment)"))
    }

    /// Draws into `targets` (colour attachments 0…n) in a new render encoder.
    /// Frame uniforms and scene resources are bound to the fragment stage.
    /// - Parameters:
    ///   - load: `.dontCare` when every pixel is overwritten, `.load` when blending.
    public func draw(_ frame: FrameContext, to targets: [MTLTexture], load: MTLLoadAction = .dontCare,
                     clearColor: MTLClearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0),
                     label: String? = nil, _ bind: (MTLRenderCommandEncoder) -> Void) throws {
        let pipeline = try self.pipeline(formats: targets.map(\.pixelFormat))
        let rp = MTLRenderPassDescriptor()
        for (i, t) in targets.enumerated() {
            rp.colorAttachments[i].texture = t
            rp.colorAttachments[i].loadAction = load
            rp.colorAttachments[i].storeAction = .store
            rp.colorAttachments[i].clearColor = clearColor
        }
        let encoder = try frame.makeRenderEncoder(rp, label ?? fragment)
        encoder.setRenderPipelineState(pipeline)
        frame.bindCommon(encoder)
        bind(encoder)
        encoder.drawFullscreenTriangle()
        encoder.endEncoding()
    }
}
