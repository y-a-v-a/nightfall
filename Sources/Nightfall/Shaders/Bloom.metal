// Bloom.metal — BloomPass. Presentation stage.
//
// STUB. Target: energy-preserving bloom: 13-tap downsample chain from
// postColor into bloomPyramid mips, tent-filter upsample back to mip 0.
//
// Inputs:  postColor
// Outputs: bloomPyramid (mip 0 is added by OutputPass x bloomStrength)
//
// The stub writes zero into mip 0.

#include "Common.h"

kernel void bloom_clear_stub(texture2d<float, access::write> mip0 [[texture(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= mip0.get_width() || gid.y >= mip0.get_height()) return;
    mip0.write(float4(0.0f), gid);
}
