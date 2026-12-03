// Reflection.metal — ReflectionPass. Stage 4 of the article.
//
// STUB. Target: GGX-importance-sampled reflection rays, SSR against Hi-Z
// first, then the BVH (RayTracing.h), sky (Sky.h) or captured cube as
// fallback, own temporal + spatial denoiser; planar mirrors for surfaces with
// NFGBufferFlagPlanarMirror.
//
// Inputs:  depth, gbufferNormal, gbufferMaterial, linearDepthPyramid, velocity,
//          sceneColorHistory, scene BVH, skyViewLUT
// Outputs: reflections (rgb = incoming specular radiance, a = confidence)
//
// The stub writes zero radiance with zero confidence, so LightingComposite
// falls back to the GI term.

#include "Common.h"

kernel void reflection_stub(texture2d<float, access::write> outReflections [[texture(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outReflections.get_width() || gid.y >= outReflections.get_height()) return;
    outReflections.write(float4(0.0f), gid);
}
