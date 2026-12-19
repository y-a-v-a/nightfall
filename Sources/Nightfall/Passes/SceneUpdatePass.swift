import Metal
import simd

/// Stage 1 of the article: culling, LOD choice, instance upload, TLAS refit.
///
/// Inputs:  the CPU `Scene`, this frame's camera matrices.
/// Outputs: SceneGPU per-frame buffers (instances with previous transforms,
///          area lights, scene uniforms, the `NFSceneResources` argument
///          buffer), a refitted TLAS, and `frame.visibility` (opaque draws front
///          to back, transparent draws back to front).
///
/// Culling is per instance against the un-jittered camera frustum, on the CPU.
/// Must run first: every other pass reads what it uploads. When disabled it
/// still uploads, but draws everything (no culling).
public final class SceneUpdatePass: RenderPass {
    public let name = "SceneUpdate"
    public var isEnabled = true

    public init(context: RenderContext) throws {
        // Reserved GPU-culling kernel; built so the shader stays valid.
        _ = try context.shaders.computePipeline(file: "SceneUpdate.metal", function: "scene_update_reserved")
    }

    public func resize(context: RenderContext, resources: FrameResources) throws {}

    public func execute(frame: FrameContext) throws {
        try run(frame: frame, cull: true)
    }

    public func writeNeutral(frame: FrameContext) throws {
        try run(frame: frame, cull: false)
    }

    private func run(frame: FrameContext, cull: Bool) throws {
        let gpu = frame.scene
        try gpu.update(scene: frame.sceneModel, slot: frame.frameSlot, time: frame.uniforms.time,
                       fogRange: frame.settings.volumetrics.froxelRange, cameraPosition: frame.uniforms.cameraPosition.xyz,
                       exactSkyAboveScene: frame.settings.gi.exactSkyAboveScene, commandBuffer: frame.commandBuffer)
        let frustum = cull ? Frustum(viewProjection: frame.uniforms.viewProjNoJitter) : .everything
        let result = gpu.cull(scene: frame.sceneModel, frustum: frustum, viewMatrix: frame.uniforms.view,
                              projectionScaleY: frame.uniforms.proj.columns.1.y)
        let vis = frame.visibility
        vis.frustum = frustum
        vis.opaque = result.opaque
        vis.transparent = result.transparent
        vis.visibleInstanceCount = result.visibleInstances
        vis.culledInstanceCount = gpu.totalInstanceCount - result.visibleInstances
        let dl = frame.settings.distantLights
        if dl.enabled && dl.mirrors && frame.settings.transparents.enabled && !vis.transparent.isEmpty
            && frame.scene.distantLightCount > 0 {
            vis.planarMirrors = PlanarMirrors.select(frame.sceneModel.resolvedPlanarMirrors, camera: frame.camera.position,
                                                     viewProjection: frame.uniforms.viewProjNoJitter,
                                                     maxCount: dl.maxMirrorPlanes)
        }
    }
}
