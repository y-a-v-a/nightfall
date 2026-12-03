// Fullscreen.h — the fullscreen-triangle vertex function used by FullscreenPass.
// Owner: foundation. Include it in any .metal file that has fullscreen draws.

#ifndef NF_FULLSCREEN_H
#define NF_FULLSCREEN_H

#include "Common.h"

struct NFFullscreenVaryings {
    float4 position [[position]];
    float2 uv;   // 0..1, y down (texture space)
};

// Three vertices covering the viewport; uv (0,0) is the top-left pixel corner.
vertex NFFullscreenVaryings nf_fullscreen_vertex(uint vid [[vertex_id]]) {
    float2 uv = float2((vid << 1) & 2, vid & 2);
    NFFullscreenVaryings out;
    out.position = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

#endif // NF_FULLSCREEN_H
