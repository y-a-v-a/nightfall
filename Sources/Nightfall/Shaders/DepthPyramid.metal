// DepthPyramid.metal — DepthPyramidPass: linear view depth and a min (Hi-Z)
// pyramid for screen-space traces (GI, reflections, water).
// Only the valid region is built: mip 0 covers renderSize, level k covers
// max(1, renderSize >> k) (nf_mip_valid in Common.h).
// Mip 0 = -z_view in metres, sky = NF_SKY_LINEAR_DEPTH. Each further mip holds
// the minimum (nearest) of the texels it covers, including the extra row or
// column when the parent size is odd, so it is conservative.

#include "Common.h"

kernel void depth_pyramid_linearize(depth2d<float, access::read> depth [[texture(0)]],
                                    texture2d<float, access::write> outDepth [[texture(1)]],
                                    constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float d = depth.read(gid);
    outDepth.write(float4(nf_linear_depth(d, frame), 0, 0, 0), gid);
}

// `sizes`: valid region of the source level (xy) and of the destination (zw).
kernel void depth_pyramid_downsample(texture2d<float, access::read> src [[texture(0)]],
                                     texture2d<float, access::write> dst [[texture(1)]],
                                     constant uint4& sizes [[buffer(NFBufferIndexPass)]],
                                     uint2 gid [[thread_position_in_grid]]) {
    uint2 dstSize = sizes.zw;
    if (gid.x >= dstSize.x || gid.y >= dstSize.y) return;
    uint2 srcSize = sizes.xy;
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

// Colour mip chain of a render-size texture, for blurred lookups (frosted
// glass): each level is the 2×2 box average of the level above, over the
// valid region only (`sizes` as above). Replaces generateMipmaps, which would
// average the unused part of the texture into the valid edge.
kernel void region_downsample_color(texture2d<float, access::read> src [[texture(0)]],
                                    texture2d<float, access::write> dst [[texture(1)]],
                                    constant uint4& sizes [[buffer(NFBufferIndexPass)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= sizes.z || gid.y >= sizes.w) return;
    uint2 lim = sizes.xy - 1u;
    uint2 b = gid * 2u;
    float4 c = src.read(min(b, lim)) + src.read(min(b + uint2(1, 0), lim))
             + src.read(min(b + uint2(0, 1), lim)) + src.read(min(b + uint2(1, 1), lim));
    dst.write(c * 0.25f, gid);
}
