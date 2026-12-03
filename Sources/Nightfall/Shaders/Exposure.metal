// Exposure.metal — ExposurePass. Presentation stage.
//
// STUB. Target: luminance histogram of `resolved`, average with outlier
// rejection, smooth adaptation over time (settings.post.autoExposure,
// adaptationSpeed) around the camera's EV100.
//
// Inputs:  resolved, camera EV100 (FrameUniforms)
// Outputs: exposure buffer (NFExposure), read by OutputPass
//
// The stub writes the manual camera exposure from FrameUniforms.

#include "Common.h"

kernel void exposure_manual(device NFExposure& outExposure [[buffer(NFBufferIndexPass)]],
                            constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                            uint gid [[thread_position_in_grid]]) {
    if (gid != 0) return;
    NFExposure e;
    e.exposure = frame.exposure;
    e.ev100 = frame.ev100;
    e.averageLuminance = 0.0f;
    e._pad = 0.0f;
    outExposure = e;
}
