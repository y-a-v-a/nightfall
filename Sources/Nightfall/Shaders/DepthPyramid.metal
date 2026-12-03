// DepthPyramid.metal — DepthPyramidPass: linear view depth and a min (Hi-Z)
// pyramid for screen-space traces (GI, reflections, water).
// Mip 0 = -z_view in metres, sky = NF_SKY_LINEAR_DEPTH. Each further mip holds
// the minimum (nearest) of the texels it covers, including the extra row or
// column when the parent size is odd, so it is conservative.

#include "Common.h"

kernel void depth_pyramid_linearize(depth2d<float, access::read> depth [[texture(0)]],
                                    texture2d<float, access::write> outDepth [[texture(1)]],
                                    constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outDepth.get_width() || gid.y >= outDepth.get_height()) return;
    float d = depth.read(gid);
    outDepth.write(float4(nf_linear_depth(d, frame), 0, 0, 0), gid);
}

kernel void depth_pyramid_downsample(texture2d<float, access::read> src [[texture(0)]],
                                     texture2d<float, access::write> dst [[texture(1)]],
                                     uint2 gid [[thread_position_in_grid]]) {
    uint2 dstSize = uint2(dst.get_width(), dst.get_height());
    if (gid.x >= dstSize.x || gid.y >= dstSize.y) return;
    uint2 srcSize = uint2(src.get_width(), src.get_height());
    uint2 base = gid * 2u;
    uint countX = ((srcSize.x & 1u) != 0u && gid.x == dstSize.x - 1u) ? 3u : 2u;
    uint countY = ((srcSize.y & 1u) != 0u && gid.y == dstSize.y - 1u) ? 3u : 2u;
    float m = INFINITY;
    for (uint y = 0; y < countY; ++y) {
        for (uint x = 0; x < countX; ++x) {
            uint2 p = min(base + uint2(x, y), srcSize - 1u);
            m = min(m, src.read(p).r);
        }
    }
    dst.write(float4(m, 0, 0, 0), gid);
}
