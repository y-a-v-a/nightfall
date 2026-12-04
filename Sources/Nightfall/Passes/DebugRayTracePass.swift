import Metal

/// Debug only (not in the contract pass list). Runs when the debug view is
/// `rayTracedAlbedo` or `rayTracedNormal`: traces one primary ray per pixel
/// through the scene TLAS, fetches the hit's vertex attributes and material
/// with RayTracing.h, and writes albedo or normal into `debug`. Lines up pixel
/// for pixel with the rasterised `albedo` / `normal` views when the
/// acceleration structure and attribute lookup are correct.
public final class DebugRayTracePass: RenderPass {
    public let name = "DebugRayTrace"
    public var isEnabled = true

    private let kernel: ComputeKernel?

    public init(context: RenderContext) throws {
        kernel = context.capabilities.supportsRayTracing
            ? try ComputeKernel(context, file: "DebugRayTrace.metal", function: "debug_raytrace_primary") : nil
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        guard frame.debugView == .rayTracedAlbedo || frame.debugView == .rayTracedNormal,
              let kernel, frame.scene.hasRayTracing else { return }
        let target = frame.texture(.debug)
        let mode: UInt32 = frame.debugView == .rayTracedAlbedo ? 0 : 1
        try kernel.dispatch(frame, width: frame.renderSize.x, height: frame.renderSize.y) { enc in
            enc.setTexture(target, index: 0)
            enc.setValue(mode, index: NFBufferIndex.pass)
        }
    }
}
