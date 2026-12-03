// DistantLights.metal — DistantLightsPass. Not in the article: modelled on
// GTA V's distant light LODs, needed for a city at night.
//
// STUB. Target: millions of city lights (scene distantLights, culled per
// tile with distantLightTiles) drawn as energy-conserving HDR point sprites
// with atmospheric extinction and twinkle, depth-tested against `depth`.
//
// Inputs:  distantLights, distantLightTiles, depth, environment
// Outputs: sceneColor (additive)
//
// The stub draws nothing.

#include "Common.h"

kernel void distant_lights_reserved(texture2d<float, access::read_write> sceneColor [[texture(0)]],
                                    uint2 gid [[thread_position_in_grid]]) {
}
