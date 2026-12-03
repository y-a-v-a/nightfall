// Transparent.metal — TransparentPass. Stage 7 of the article.
//
// STUB. Target: forward-shaded glass (Visibility.transparent, back to front)
// with clustered area lights (Clusters.h, AreaLights.h), reflection probe and
// reuse of ray-traced reflections, tinted transmission; each layer fogged at
// its own depth (Fog.h).
//
// Inputs:  Visibility.transparent draws, sceneColor, depth, light clusters,
//          shadow maps, fogVolume, skyViewLUT
// Outputs: sceneColor (blended)
//
// The stub draws nothing, so glass is invisible.

#include "Common.h"

kernel void transparent_reserved(texture2d<float, access::read_write> sceneColor [[texture(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
}
