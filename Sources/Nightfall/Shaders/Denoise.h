// Denoise.h — shared pieces of the GI and reflection denoisers: the guide
// texture, history reprojection with disocclusion tests, edge-stopping weights.
// Owner: ray tracing group.
//
// Guide texture (rgba16Float, one texel per trace pixel):
//   x = linear view depth (m, RT_GUIDE_SKY for sky), yz = octahedral normal,
//   w = pass specific (reflections: roughness; GI: 1 on moving objects).
// Half precision keeps the denoisers' memory traffic down; its ~0.05 %
// relative depth precision is far below the depth tolerances used.

#ifndef NF_DENOISE_H
#define NF_DENOISE_H

#include "Common.h"

#define RT_GUIDE_SKY 65000.0f

inline bool rt_guide_is_sky(float4 g) { return g.x >= 60000.0f; }
inline float4 rt_make_guide(float linearDepth, float3 N, float w) {
    return float4(min(linearDepth, RT_GUIDE_SKY), nf_oct_encode(N), w);
}
inline float3 rt_guide_normal(float4 g) { return nf_oct_decode(g.yz); }

// The render pixel a trace pixel stands for this frame.
inline uint2 rt_trace_pixel(uint2 gid, uint2 scale, uint2 offset, float2 renderSize) {
    return min(gid * scale + offset, uint2(renderSize) - 1u);
}

// World position of a guide texel (uv of its render pixel, linear depth).
inline float3 rt_guide_position(float2 uv, float linearDepth, constant NFFrameUniforms& frame) {
    return nf_world_position(uv, frame.nearPlane / max(linearDepth, 1e-4f), frame);
}

// View-space position of a render-pixel uv at a linear depth (no matrix: the
// projection is symmetric apart from the sub-pixel jitter, which is ignored).
inline float3 rt_view_position(float2 uv, float linearDepth, constant NFFrameUniforms& frame) {
    float2 ndc = nf_uv_to_ndc(uv);
    return float3(ndc.x * frame.tanHalfFovY * frame.aspect, ndc.y * frame.tanHalfFovY, -1.0f) * linearDepth;
}

// Angle covered by one render pixel at the image centre (radians).
inline float rt_pixel_angle(constant NFFrameUniforms& frame) {
    return 2.0f * frame.tanHalfFovY * frame.invRenderSize.y;
}

// Pixel centres sit on this frame's jittered grid, motion vectors are
// un-jittered and histories sit on last frame's jittered grid. Subtract this
// from `uv - motion` to land on last frame's grid (zero without jitter).
inline float2 rt_jitter_uv_delta(constant NFFrameUniforms& frame) {
    float2 d = frame.jitter - frame.prevJitter;   // NDC
    return float2(d.x * 0.5f, -d.y * 0.5f);
}

// Last frame's trace grid: one trace pixel per `scale` block of last frame's
// render size (it differs from this frame's after a dynamic-resolution step).
inline uint2 rt_prev_trace_size(uint2 scale, constant NFFrameUniforms& frame) {
    return uint2(ceil(frame.prevRenderSize / float2(scale) - 1e-3f));
}

// Result of looking up last frame's history for one pixel: four bilinear taps,
// each kept only if its stored surface matches (depth and normal).
struct RTReprojection {
    int2 taps[4];
    float4 weights;     // normalised when valid
    bool valid;
};

// `prevUV`: where the surface was last frame. `expectedDepth`: its linear depth
// in last frame's view. `renderSize`, `traceSize`, `scale`, `prevOffset`: the
// previous frame's render size and trace grid (frame.prevRenderSize,
// rt_prev_trace_size).
inline RTReprojection rt_reproject(texture2d<float> prevGuide, float2 prevUV, float2 renderSize, uint2 traceSize,
                                   uint2 scale, uint2 prevOffset, float expectedDepth, float depthTolerance,
                                   float3 N, float normalCos) {
    RTReprojection r;
    r.valid = false;
    r.weights = 0.0f;
    if (any(prevUV < 0.0f) || any(prevUV > 1.0f)) {
        for (int i = 0; i < 4; ++i) r.taps[i] = int2(0);
        return r;
    }
    float2 pos = (prevUV * renderSize - float2(prevOffset) - 0.5f) / float2(scale);
    float2 b = floor(pos);
    float2 f = pos - b;
    float sum = 0.0f;
    for (int i = 0; i < 4; ++i) {
        int2 o = int2(i & 1, i >> 1);
        int2 t = int2(b) + o;
        r.taps[i] = clamp(t, int2(0), int2(traceSize) - 1);
        if (any(t < 0) || any(t >= int2(traceSize))) continue;
        float4 g = prevGuide.read(uint2(t));
        if (rt_guide_is_sky(g)) continue;
        if (abs(g.x - expectedDepth) > depthTolerance) continue;
        if (dot(rt_guide_normal(g), N) < normalCos) continue;
        float w = (o.x ? f.x : 1.0f - f.x) * (o.y ? f.y : 1.0f - f.y);
        r.weights[i] = w;
        sum += w;
    }
    if (sum > 0.02f) {
        r.weights /= sum;
        r.valid = true;
    }
    return r;
}

// Depth tolerance for history and spatial tests: grows at grazing angles,
// where depth changes quickly from pixel to pixel.
inline float rt_depth_tolerance(float linearDepth, float NdotV, float pixelAngle, float pixels, float relative) {
    return linearDepth * (relative + pixels * pixelAngle / max(abs(NdotV), 0.12f));
}

// Edge-stopping weight from the distance of a neighbour to the centre's tangent plane.
inline float rt_plane_weight(float3 Pc, float3 Nc, float3 Pq, float scale) {
    float d = abs(dot(Nc, Pq - Pc));
    return exp(-d / max(scale, 1e-5f));
}

inline float rt_normal_weight(float3 a, float3 b, float power) {
    return pow(saturate(dot(a, b)), power);
}

// YCoCg, for colour clamping.
inline float3 rt_rgb_to_ycocg(float3 c) {
    return float3(0.25f * c.r + 0.5f * c.g + 0.25f * c.b, 0.5f * c.r - 0.5f * c.b, -0.25f * c.r + 0.5f * c.g - 0.25f * c.b);
}

inline float3 rt_ycocg_to_rgb(float3 c) {
    return float3(c.x + c.y - c.z, c.x + c.z, c.x - c.y - c.z);
}

#endif // NF_DENOISE_H
