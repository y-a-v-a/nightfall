// Shadow.metal — ShadowPass. Stage 2 of the article.
//
// STUB. Target: moon cascades (4 x 2048, reverse-Z orthographic, stable
// texel snapping) into `shadowCascades`, and a cached local-light atlas
// (4096^2, static fixtures cached, N dynamic updates per frame) into
// `shadowAtlas`, described by `shadowData` / `localShadows` (ShaderTypes.h).
// Sampling (PCSS) lives in Shadows.h.
//
// Inputs:  scene geometry (SceneGPU), area lights with shadow modes, moon direction
// Outputs: shadowCascades, shadowAtlas, shadowData, localShadows
//
// The stub writes shadowData with params.w = 0 (disabled) and renders nothing.
// This depth-only vertex function is a starting point; it is compiled into a
// pipeline by the stub so it stays valid, but not drawn.

#include "Common.h"

struct ShadowDepthParams {
    float4x4 viewProj;
};

vertex float4 shadow_depth_vertex(uint vid [[vertex_id]],
                                  constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                  constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                  constant ShadowDepthParams& params [[buffer(NFBufferIndexPass + 1)]]) {
    NFVertex v = scene.vertices[vid];
    NFInstance inst = scene.instances[draw.instanceIndex];
    return params.viewProj * (inst.modelMatrix * float4(v.position, 1.0f));
}
