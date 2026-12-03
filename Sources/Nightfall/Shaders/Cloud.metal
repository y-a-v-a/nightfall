// Cloud.metal — CloudPass. Stage 5 of the article.
//
// STUB. Target: procedural volumetric clouds raymarched at quarter
// resolution, temporally reprojected, lit by the moon and by the city from
// below (cityEmissionMap), composited over sky pixels of sceneColor.
//
// Inputs:  environment (clouds, wind, moon), depth, skyViewLUT, skyTransmittanceLUT
// Outputs: sceneColor at sky pixels (blended)
//
// The stub draws nothing (no clouds is the neutral result).

#include "Common.h"

kernel void cloud_reserved(texture2d<float, access::read_write> sceneColor [[texture(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
}
