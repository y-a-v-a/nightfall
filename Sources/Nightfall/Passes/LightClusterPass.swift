import Metal
import simd

/// Stage 2 of the article: clustered light lists.
///
/// The view frustum is cut into 16 × 9 screen tiles × 24 depth slices
/// (slice 0 up to 1 m, then exponential to 2 km; see Clusters.h). On the GPU,
/// one thread per light moves it into view space and finds the tiles and
/// slices it can reach; then one SIMD group per cluster tests 32 lights at a
/// time against the cluster's box with a shape-aware test (rect, disk, tube,
/// sphere, spot cone, one-sided half-space, range), compacts the hits in index
/// order and appends them to one shared index list with an atomic add. A
/// cluster holds at most `NF_MAX_LIGHTS_PER_CLUSTER` lights; past that it keeps
/// the brightest ones at its centre.
///
/// Inputs:  scene area lights, frame matrices.
/// Outputs: lightClusterGrid (NFClusterEntry per cluster), lightClusterIndices.
///          Debug view `clusters`: light count heat map into `debug`.
/// When disabled: every cluster lists the first 128 lights (correct for
/// scenes with fewer lights, just slow).
public final class LightClusterPass: RenderPass {
    public let name = "LightCluster"
    public var isEnabled = true

    /// Bytes per prepared light (`NFClusterLight` in LightCluster.metal).
    static let clusterLightStride = 112
    static let candidatesKey: BufferKey = "lightCluster.candidates"
    static let counterKey: BufferKey = "lightCluster.counter"

    private let prepare: ComputeKernel
    private let assign: ComputeKernel
    private let all: ComputeKernel
    private let debug: ComputeKernel
    private var lightBuffer: MTLBuffer?
    private let context: RenderContext

    public init(context: RenderContext) throws {
        self.context = context
        prepare = try ComputeKernel(context, file: "LightCluster.metal", function: "light_cluster_prepare")
        assign = try ComputeKernel(context, file: "LightCluster.metal", function: "light_cluster_assign")
        all = try ComputeKernel(context, file: "LightCluster.metal", function: "light_cluster_all")
        debug = try ComputeKernel(context, file: "LightCluster.metal", function: "light_cluster_debug")
        // light_cluster_assign runs one cluster per SIMD group and strides
        // its lanes by 32 (simd_prefix_exclusive_sum, simd_sum and the list
        // writes assume all 32 lanes), with 4 clusters per threadgroup.
        try Self.checkAssignPipeline(threadExecutionWidth: assign.pipeline.threadExecutionWidth,
                                     maxThreads: assign.pipeline.maxTotalThreadsPerThreadgroup)
    }

    static let simdWidth = 32
    static let clustersPerGroup = 4

    /// Throws when the GPU cannot run `light_cluster_assign` as written.
    static func checkAssignPipeline(threadExecutionWidth: Int, maxThreads: Int) throws {
        guard threadExecutionWidth == simdWidth else {
            throw NightfallError.unsupported("LightClusterPass needs a SIMD group width of \(simdWidth), the GPU has \(threadExecutionWidth)")
        }
        guard maxThreads >= simdWidth * clustersPerGroup else {
            throw NightfallError.unsupported("LightClusterPass needs \(simdWidth * clustersPerGroup) threads per threadgroup, the pipeline allows \(maxThreads)")
        }
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.lightClusterGrid, BufferSpec(length: NFConstants.clusterCount * MemoryLayout<NFClusterEntry>.stride, storage: .private))
        try resources.register(.lightClusterIndices, BufferSpec(length: NFConstants.clusterCount * NFConstants.maxLightsPerCluster * 4, storage: .private))
        try resources.register(Self.candidatesKey, BufferSpec(length: NFConstants.clusterCount * 4, storage: .private))
        try resources.register(Self.counterKey, BufferSpec(length: 16, storage: .private))
    }

    private struct Params {
        var lightCount: UInt32
        var pad0: UInt32 = 0, pad1: UInt32 = 0, pad2: UInt32 = 0
    }

    public func execute(frame: FrameContext) throws {
        let lightCount = frame.scene.areaLightCount
        let needed = max(1, lightCount) * Self.clusterLightStride
        if lightBuffer == nil || lightBuffer!.length < needed {
            lightBuffer = try context.makeBuffer(length: max(needed * 2, 64 * Self.clusterLightStride), label: "LightCluster.lights",
                                                 options: .storageModePrivate)
        }
        guard let lights = lightBuffer else { return }
        let params = Params(lightCount: UInt32(lightCount))
        let grid = frame.buffer(.lightClusterGrid)
        let indices = frame.buffer(.lightClusterIndices)
        let candidates = frame.buffer(Self.candidatesKey)
        let counter = frame.buffer(Self.counterKey)

        let blit = try frame.makeBlitEncoder("reset")
        blit.fill(buffer: counter, range: 0..<counter.length, value: 0)
        blit.endEncoding()

        let enc = try frame.makeComputeEncoder("build")
        frame.bindCommon(enc)
        enc.setBuffer(lights, offset: 0, index: NFBufferIndex.pass)
        enc.setValue(params, index: NFBufferIndex.pass + 1)
        if lightCount > 0 {
            prepare.encode(enc, width: lightCount)
            enc.memoryBarrier(scope: .buffers)
        }
        enc.setBuffer(grid, offset: 0, index: NFBufferIndex.pass + 2)
        enc.setBuffer(indices, offset: 0, index: NFBufferIndex.pass + 3)
        enc.setBuffer(counter, offset: 0, index: NFBufferIndex.pass + 4)
        enc.setBuffer(candidates, offset: 0, index: NFBufferIndex.pass + 5)
        enc.setComputePipelineState(assign.pipeline)
        let clustersPerGroup = Self.clustersPerGroup   // NF_CLUSTERS_PER_GROUP
        enc.dispatchThreadgroups(MTLSize(width: (NFConstants.clusterCount + clustersPerGroup - 1) / clustersPerGroup, height: 1, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: Self.simdWidth * clustersPerGroup, height: 1, depth: 1))
        enc.endEncoding()

        if frame.debugView == .clusters { try drawDebug(frame) }
    }

    public func writeNeutral(frame: FrameContext) throws {
        let params = Params(lightCount: UInt32(frame.scene.areaLightCount))
        try all.dispatch(frame, width: NFConstants.clusterCount, label: "all") { enc in
            enc.setBuffer(frame.buffer(.lightClusterGrid), offset: 0, index: NFBufferIndex.pass)
            enc.setBuffer(frame.buffer(.lightClusterIndices), offset: 0, index: NFBufferIndex.pass + 1)
            enc.setBuffer(frame.buffer(Self.candidatesKey), offset: 0, index: NFBufferIndex.pass + 2)
            enc.setValue(params, index: NFBufferIndex.pass + 3)
        }
        if frame.debugView == .clusters { try drawDebug(frame) }
    }

    private func drawDebug(_ frame: FrameContext) throws {
        let target = frame.texture(.debug)
        try debug.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y, label: "debug") { enc in
            enc.setTexture(frame.texture(.depth), index: 0)
            enc.setTexture(target, index: 1)
            enc.setTexture(frame.texture(.gbufferNormal), index: 2)
            enc.setBuffer(frame.buffer(.lightClusterGrid), offset: 0, index: NFBufferIndex.pass)
            enc.setBuffer(frame.buffer(Self.candidatesKey), offset: 0, index: NFBufferIndex.pass + 1)
        }
    }
}

/// CPU mirror of the cluster layout in Clusters.h (for tests and tools).
public enum ClusterGrid {
    /// End of the special first slice (m), `NF_CLUSTER_SLICE0_END`.
    public static let slice0End: Float = 1.0
    /// Lights are culled against the last slice as if it ended here (m).
    public static let lastSliceFar: Float = 8000

    public static func slice(linearDepth d: Float) -> Int {
        if d < slice0End { return 0 }
        let s = log2(d / slice0End) * Float(NFConstants.clusterZ - 1) / log2(NFConstants.clusterFar / slice0End)
        return min(1 + Int(max(s, 0)), NFConstants.clusterZ - 1)
    }

    public static func sliceRange(_ slice: Int) -> ClosedRange<Float> {
        if slice == 0 { return NFConstants.clusterNear...slice0End }
        let r = NFConstants.clusterFar / slice0End
        let k = 1 / Float(NFConstants.clusterZ - 1)
        return (slice0End * pow(r, Float(slice - 1) * k))...(slice0End * pow(r, Float(slice) * k))
    }

    public static func index(x: Int, y: Int, z: Int) -> Int {
        (z * NFConstants.clusterY + y) * NFConstants.clusterX + x
    }

    /// Cluster containing a view-space point (clamped to the frustum).
    public static func cluster(viewPoint v: SIMD3<Float>, tanHalfFovY: Float, aspect: Float) -> Int {
        let depth = -v.z
        let d = max(depth, 1e-4)
        let ndc = SIMD2(v.x / (d * tanHalfFovY * aspect), v.y / (d * tanHalfFovY))
        let uv = SIMD2((ndc.x * 0.5 + 0.5), (0.5 - ndc.y * 0.5))
        let x = min(Int(simd_clamp(uv.x, 0, 1) * Float(NFConstants.clusterX)), NFConstants.clusterX - 1)
        let y = min(Int(simd_clamp(uv.y, 0, 1) * Float(NFConstants.clusterY)), NFConstants.clusterY - 1)
        return index(x: x, y: y, z: slice(linearDepth: depth))
    }

    /// True when `light` can reach world point `p`: within range of the
    /// emitting shape, on the lit side of one-sided emitters, inside a spot's
    /// cone. The exact version of what the GPU culls conservatively.
    public static func lightReaches(_ light: AreaLight, point p: SIMD3<Float>) -> Bool {
        let m = light.transform
        let c = m.translation
        let x = simd_normalize(m.columns.0.xyz), y = simd_normalize(m.columns.1.xyz)
        let fwd = -simd_normalize(m.columns.2.xyz)
        let sx = simd_length(m.columns.0.xyz), sy = simd_length(m.columns.1.xyz)
        let d = p - c
        let q = SIMD3(simd_dot(d, x), simd_dot(d, y), simd_dot(d, fwd))
        let dist: Float
        var oneSided = !light.twoSided
        switch light.shape {
        case .rect(let w, let h):
            let cl = SIMD2(simd_clamp(q.x, -0.5 * w * sx, 0.5 * w * sx), simd_clamp(q.y, -0.5 * h * sy, 0.5 * h * sy))
            dist = simd_length(SIMD3(q.x - cl.x, q.y - cl.y, q.z))
        case .disk(let r), .spot(let r, _, _):
            let rr = max(simd_length(SIMD2(q.x, q.y)) - r * sx, 0)
            dist = (rr * rr + q.z * q.z).squareRoot()
            if case .spot = light.shape { oneSided = true }
        case .tube(let l, let r):
            let t = simd_clamp(q.x, -0.5 * l * sx, 0.5 * l * sx)
            dist = max(simd_length(d - t * x) - r, 0)
            oneSided = false
        case .sphere(let r):
            dist = max(simd_length(d) - r * sx, 0)
            oneSided = false
        }
        if dist > light.range { return false }
        if oneSided, q.z <= 0 { return false }
        if case .spot(_, _, let outer) = light.shape {
            if simd_dot(simd_normalize(d), fwd) <= cos(outer) { return false }
        }
        return true
    }
}
