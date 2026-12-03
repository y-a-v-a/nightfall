// Water.metal — WaterPass. Stage 7 of the article.
//
// STUB. Target: pool and ocean surfaces (scene waterSurfaces) with wave
// normals (FFT or Gerstner from NFWaterSurface.waves), Fresnel, refraction of
// the lit scene with depth-based absorption, SSR + ray-traced reflection,
// caustics; fogged with Fog.h.
//
// Inputs:  waterSurfaces, sceneColor, depth, linearDepthPyramid, scene BVH,
//          skyViewLUT, fogVolume
// Outputs: sceneColor (water pixels), depth (optional, for transparents)
//
// The stub draws nothing, so water surfaces are invisible.

#include "Common.h"

kernel void water_reserved(texture2d<float, access::read_write> sceneColor [[texture(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
}
