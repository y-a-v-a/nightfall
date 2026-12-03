import Metal

/// Stage 2 of the article: clustered light lists.
///
/// STUB — conservative: every cluster lists every area light (up to
/// NF_MAX_LIGHTS_PER_CLUSTER). Correct for consumers, just slow.
///
/// Target: 16×9×24 view-space clusters (slicing in Clusters.h), light lists
/// built in compute by testing each area light's bounds against each
/// cluster's frustum.
///
/// Inputs:  scene area lights, frame matrices.
/// Outputs: lightClusterGrid (NFClusterEntry per cluster), lightClusterIndices.
///          Debug view `clusters`: light count heat map into `debug`.
public final class LightClusterPass: RenderPass {
    public let name = "LightCluster"
    public var isEnabled = true

    private let build: ComputeKernel
    private let debug: ComputeKernel

    public init(context: RenderContext) throws {
        build = try ComputeKernel(context, file: "LightCluster.metal", function: "light_cluster_stub")
        debug = try ComputeKernel(context, file: "LightCluster.metal", function: "light_cluster_debug")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {
        try resources.register(.lightClusterGrid, BufferSpec(length: NFConstants.clusterCount * MemoryLayout<NFClusterEntry>.stride, storage: .private))
        try resources.register(.lightClusterIndices, BufferSpec(length: NFConstants.clusterCount * NFConstants.maxLightsPerCluster * 4, storage: .private))
    }

    public func execute(frame: FrameContext) throws {
        let grid = frame.buffer(.lightClusterGrid)
        try build.dispatch(frame, width: NFConstants.clusterCount) { enc in
            enc.setBuffer(grid, offset: 0, index: NFBufferIndex.pass)
            enc.setBuffer(frame.buffer(.lightClusterIndices), offset: 0, index: NFBufferIndex.pass + 1)
        }
        if frame.debugView == .clusters {
            let target = frame.texture(.debug)
            try debug.dispatch(frame, width: target.width, height: target.height, label: "debug") { enc in
                enc.setTexture(frame.texture(.depth), index: 0)
                enc.setTexture(target, index: 1)
                enc.setBuffer(grid, offset: 0, index: NFBufferIndex.pass)
            }
        }
    }

    public func writeNeutral(frame: FrameContext) throws {
        try execute(frame: frame)
    }
}
