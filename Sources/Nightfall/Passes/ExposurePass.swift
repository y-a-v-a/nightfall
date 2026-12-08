import Metal
import simd

/// Presentation stage: exposure.
///
/// Manual (default, `settings.post.autoExposure == false`): the physical
/// camera's EV100 (aperture, shutter, ISO, camera compensation) minus
/// `post.exposureCompensation`. Reproducible, so headless stills use it.
///
/// Auto: a centre-weighted log-luminance histogram of `resolved` (compute,
/// 128 bins over 0.0001…4M nits), averaged between `meteringLowPercentile`
/// and `meteringHighPercentile`, converted to EV100 with K = 12.5, clamped to
/// `minEV100…maxEV100`, compensated, and adapted over time at
/// `adaptationSpeedUp` (scene got brighter) / `adaptationSpeed` (darker)
/// stops per second. Snaps on history invalidation.
///
/// Inputs:  resolved, camera EV100.
/// Outputs: `exposure` buffer (NFExposure). TemporalResolvePass reads it the
///          next frame (perceptual weighting, MetalFX exposure).
public final class ExposurePass: RenderPass {
    public let name = "Exposure"
    public var isEnabled = true

    struct Params {
        var minLog2: Float
        var log2Range: Float
        var lowPercentile: Float
        var highPercentile: Float
        var minEV: Float
        var maxEV: Float
        var compensation: Float
        var speedUp: Float
        var speedDown: Float
        var reset: Float
        var centreWeight: Float
        var autoMode: Float
    }

    private let clear: ComputeKernel
    private let histogram: ComputeKernel
    private let adapt: ComputeKernel
    private let histogramBuffer: MTLBuffer
    private let stateBuffer: MTLBuffer

    public init(context: RenderContext) throws {
        clear = try ComputeKernel(context, file: "Exposure.metal", function: "exposure_clear")
        histogram = try ComputeKernel(context, file: "Exposure.metal", function: "exposure_histogram")
        adapt = try ComputeKernel(context, file: "Exposure.metal", function: "exposure_adapt")
        histogramBuffer = try context.makeBuffer(length: 128 * 4, label: "exposure.histogram", options: .storageModePrivate)
        stateBuffer = try context.makeBuffer(length: 16, label: "exposure.state", options: .storageModeShared)
        memset(stateBuffer.contents(), 0, 16)
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    private func params(_ frame: FrameContext, auto: Bool) -> Params {
        let p = frame.settings.post
        return Params(minLog2: -13, log2Range: 35, lowPercentile: simd_clamp(p.meteringLowPercentile, 0, 0.99),
                      highPercentile: simd_clamp(max(p.meteringHighPercentile, p.meteringLowPercentile + 0.01), 0.01, 1),
                      minEV: p.minEV100, maxEV: max(p.maxEV100, p.minEV100), compensation: p.exposureCompensation,
                      speedUp: max(p.adaptationSpeedUp, 0.01), speedDown: max(p.adaptationSpeed, 0.01),
                      reset: frame.historyInvalid ? 1 : 0, centreWeight: simd_clamp(p.meteringCentreWeight, 0, 1),
                      autoMode: auto ? 1 : 0)
    }

    public func execute(frame: FrameContext) throws {
        let auto = frame.settings.post.autoExposure
        let p = params(frame, auto: auto)
        if auto {
            let src = frame.texture(.resolved)
            try clear.dispatch(frame, width: 128) { enc in enc.setBuffer(histogramBuffer, offset: 0, index: NFBufferIndex.pass) }
            let enc = try frame.makeComputeEncoder("exposure_histogram")
            frame.bindCommon(enc)
            Self.encodeHistogram(enc, pipeline: histogram.pipeline, source: src, histogram: histogramBuffer, params: p)
            enc.endEncoding()
        }
        try encodeAdapt(frame, p)
    }

    /// Threadgroup of the histogram kernel (EXPOSURE_GROUP in Exposure.metal).
    static let histogramGroup = 8

    /// Dispatches whole 8×8 threadgroups over the 2×2 blocks of `source`, never partial ones: the
    /// kernel clears and flushes its 128 threadgroup bins with a fixed set of 64 threads, which must
    /// all exist. (With the non-uniform dispatch every other kernel uses, edge groups are smaller;
    /// on Apple GPUs the reported group size follows, and a GPU test found no bins dropped, but the
    /// kernel no longer depends on it.) Threads past the image take part in the flush only.
    static func encodeHistogram(_ enc: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, source: MTLTexture,
                                histogram: MTLBuffer, params: Params) {
        enc.setComputePipelineState(pipeline)
        enc.setTexture(source, index: 0)
        enc.setBuffer(histogram, offset: 0, index: NFBufferIndex.pass)
        enc.setValue(params, index: NFBufferIndex.pass + 1)
        let g = histogramGroup
        let blocks = MTLSize(width: (source.width + 1) / 2, height: (source.height + 1) / 2, depth: 1)
        enc.dispatchThreadgroups(MTLSize(width: (blocks.width + g - 1) / g, height: (blocks.height + g - 1) / g, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: g, height: g, depth: 1))
    }

    private func encodeAdapt(_ frame: FrameContext, _ p: Params) throws {
        try adapt.dispatch(frame, width: 1) { enc in
            enc.setBuffer(histogramBuffer, offset: 0, index: NFBufferIndex.pass)
            enc.setValue(p, index: NFBufferIndex.pass + 1)
            enc.setBuffer(stateBuffer, offset: 0, index: NFBufferIndex.pass + 2)
            enc.setBuffer(frame.buffer(.exposure), offset: 0, index: NFBufferIndex.pass + 3)
        }
    }

    /// Disabled: manual camera exposure.
    public func writeNeutral(frame: FrameContext) throws {
        try encodeAdapt(frame, params(frame, auto: false))
    }
}
