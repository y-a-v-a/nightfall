// DepthOfField.metal — DepthOfFieldPass. Presentation stage.
//
// STUB. Target: physically parameterised circle of confusion from the
// camera (focal length, aperture, focus distance, sensor size;
// Camera.circleOfConfusion), gather-based bokeh at half resolution,
// near/far separation.
//
// Inputs:  resolved, linearDepthPyramid (render size), camera
// Outputs: postColor
//
// The stub copies resolved into postColor.

#include "Common.h"

kernel void depth_of_field_passthrough(texture2d<float, access::read> resolved [[texture(0)]],
                                       texture2d<float, access::write> postColor [[texture(1)]],
                                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= postColor.get_width() || gid.y >= postColor.get_height()) return;
    postColor.write(resolved.read(gid), gid);
}
