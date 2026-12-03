// Lens.metal — LensPass. Presentation stage.
//
// STUB. Target: anamorphic streaks, ghosts and veiling glare from bright
// light sources (thresholded bloomPyramid mips), into lensFlare.
//
// Inputs:  bloomPyramid, postColor
// Outputs: lensFlare (output/2, added by OutputPass)
//
// The stub writes zero.

#include "Common.h"

kernel void lens_clear_stub(texture2d<float, access::write> lensFlare [[texture(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= lensFlare.get_width() || gid.y >= lensFlare.get_height()) return;
    lensFlare.write(float4(0.0f), gid);
}
