// TemporalResolve.metal — TemporalResolvePass. Presentation stage of the
// article (the PSSR role).
//
// STUB. Target: in-house TAA with variance clipping and velocity
// reprojection that also upscales render -> output size, or the MetalFX
// temporal upscaler when available (RenderSettings.upscaling.mode).
//
// Inputs:  sceneColor (render size), velocity, depth, sceneColorHistory (output size)
// Outputs: resolved (output size). `resolved` and `sceneColorHistory` are a
//          history pair swapped by the renderer at the end of each frame.
//
// The stub is a plain bilinear upscale of sceneColor (no accumulation, so
// the projection jitter is visible as a slight shimmer).

#include "Common.h"

kernel void temporal_resolve_stub(texture2d<float> sceneColor [[texture(0)]],
                                  texture2d<float, access::write> resolved [[texture(1)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= resolved.get_width() || gid.y >= resolved.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(resolved.get_width(), resolved.get_height());
    resolved.write(float4(sceneColor.sample(nf_linear_clamp, uv, level(0)).rgb, 1.0f), gid);
}
