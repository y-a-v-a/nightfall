// ScreenTrace.h — Hi-Z screen-space ray marching against linearDepthPyramid.
// Owner: ray tracing group (DiffuseGIPass / ReflectionPass). Water and glass
// may use it too.
//
// The depth buffer is treated as a height field with a finite thickness. The
// trace walks the min pyramid (coarse cells first, refining when the ray may
// touch the surface). It stops at the first of:
//   - a hit: the ray enters the surface from the front, or is behind it by
//     less than the thickness;
//   - "unknown": the ray went behind the surface by more than the thickness
//     (it may be passing behind an object, or through it; the screen cannot
//     say). The caller should continue in the BVH from `distance`;
//   - "miss": the ray left the screen or reached `maxDistance` while staying in
//     front of the depth buffer. Everything up to `distance` is free space,
//     so the BVH can continue from there.
// Use rt_screen_hit_valid to reject back-facing hits.

#ifndef NF_SCREEN_TRACE_H
#define NF_SCREEN_TRACE_H

#include "Common.h"

#define RT_SCREEN_HIT 0u
#define RT_SCREEN_MISS 1u
#define RT_SCREEN_UNKNOWN 2u

struct RTScreenTraceResult {
    uint status;        // RT_SCREEN_*
    float2 uv;          // hit position (status hit)
    float distance;     // world distance along the ray: the hit, or the last point known to be free
};

struct RTScreenTraceParams {
    float maxDistance;      // world metres
    uint maxIterations;
    float thicknessBias;    // thickness = bias + scale * linear depth (metres)
    float thicknessScale;
    float minHitDistance;   // hits closer than this (self-intersection risk) report "unknown"
};

// Traces from `origin` along unit `dir`. `hiz` is linearDepthPyramid (all mips).
inline RTScreenTraceResult rt_screen_trace(texture2d<float> hiz, constant NFFrameUniforms& frame,
                                           float3 origin, float3 dir, RTScreenTraceParams p) {
    RTScreenTraceResult r;
    r.status = RT_SCREEN_UNKNOWN;
    r.uv = float2(0.0f);
    r.distance = 0.0f;

    float3 v0 = (frame.view * float4(origin, 1.0f)).xyz;
    float3 vd = (frame.view * float4(dir, 0.0f)).xyz;
    float near = frame.nearPlane;
    if (-v0.z < near) return r;
    float tmax = p.maxDistance;
    // Clip against the near plane (the ray may turn towards the camera).
    if (vd.z > 1e-6f) tmax = min(tmax, (-near * 1.01f - v0.z) / vd.z);
    if (tmax <= 0.0f) return r;
    float3 v1 = v0 + vd * tmax;

    float4 c0 = frame.proj * float4(v0, 1.0f);
    float4 c1 = frame.proj * float4(v1, 1.0f);
    float k0 = 1.0f / c0.w, k1 = 1.0f / c1.w;          // 1 / linear depth
    float2 size = frame.renderSize;
    float2 s0 = nf_ndc_to_uv(c0.xy * k0) * size;       // pixels
    float2 s1 = nf_ndc_to_uv(c1.xy * k1) * size;
    float2 ds = s1 - s0;
    float maxD = max(abs(ds.x), abs(ds.y));
    if (maxD < 1.0f) return r;                          // degenerate on screen: let the BVH decide

    // Clip the segment to the viewport.
    float tEnd = 1.0f;
    {
        float2 inv = 1.0f / select(ds, float2(1e-12f), abs(ds) < 1e-12f);
        float2 tLo = (float2(0.0f) - s0) * inv;
        float2 tHi = (size - s0) * inv;
        float2 tOut = max(tLo, tHi);
        tEnd = min(tEnd, min(tOut.x, tOut.y));
    }
    float tEps = 0.02f / maxD;
    float t = 1.5f / maxD;                              // skip the start pixel
    float tSafe = 0.0f;
    int maxLevel = min(int(hiz.get_num_mip_levels()) - 1, 7);
    int level = 0;

    for (uint i = 0; i < p.maxIterations; ++i) {
        if (t >= tEnd) {
            r.status = RT_SCREEN_MISS;
            float tw = tEnd * k1 / mix(k0, k1, tEnd);
            r.distance = tw * tmax;
            return r;
        }
        float2 s = s0 + ds * t;
        float cellSize = float(1 << level);
        int2 levelSize = nf_mip_valid(frame.renderSize, uint(level));   // valid region of this level
        int2 cell = clamp(int2(floor(s / cellSize)), int2(0), levelSize - 1);
        float zmin = hiz.read(uint2(cell), uint(level)).r;

        float2 cellLo = float2(cell) * cellSize;
        // The last cell of a level also covers the odd rows and columns folded
        // in below it (DepthPyramid.metal): it reaches the edge of the valid
        // region, not cellLo + cellSize. Using the nominal size there gave
        // tExit = t in that strip and the ray crept on by tEps per iteration.
        float2 cellHi = select(cellLo + cellSize, size, cell == levelSize - 1);
        float2 bound = select(cellLo, cellHi, ds > 0.0f);
        float2 tb = (bound - s0) / select(ds, float2(1e-12f), abs(ds) < 1e-12f);
        tb = select(tb, float2(INFINITY), abs(ds) < 1e-12f);
        float tExit = min(min(tb.x, tb.y), tEnd);
        tExit = max(tExit, t);
        float dEntry = 1.0f / mix(k0, k1, t);
        float dExit = 1.0f / mix(k0, k1, tExit);
        float dFar = max(dEntry, dExit);

        if (dFar < zmin) {
            // The ray stays in front of everything in this cell: skip it.
            t = tExit + tEps;
            tSafe = t;
            level = min(level + 1, maxLevel);
            continue;
        }
        if (level > 0) { level -= 1; continue; }

        // Finest level: the ray reaches the surface in this texel.
        float thickness = p.thicknessBias + p.thicknessScale * zmin;
        float tHit;
        if (dEntry >= zmin) {
            if (dEntry - zmin > thickness) {
                // Behind the surface by more than its assumed thickness.
                r.status = RT_SCREEN_UNKNOWN;
                r.distance = tSafe * k1 / mix(k0, k1, tSafe) * tmax;
                return r;
            }
            tHit = t;
        } else {
            // Crosses the surface inside this texel (front to back).
            float kz = 1.0f / zmin;
            tHit = clamp((kz - k0) / (k1 - k0), t, tExit);
        }
        float tw = tHit * k1 / mix(k0, k1, tHit) * tmax;
        float safe = tSafe * k1 / mix(k0, k1, tSafe) * tmax;
        if (tw < p.minHitDistance) {
            r.status = RT_SCREEN_UNKNOWN;
            r.distance = safe;
            return r;
        }
        r.status = RT_SCREEN_HIT;
        r.uv = (s0 + ds * tHit) / size;
        r.distance = tw;
        return r;
    }
    r.status = RT_SCREEN_UNKNOWN;
    r.distance = tSafe * k1 / mix(k0, k1, tSafe) * tmax;
    return r;
}

// A screen hit is usable when it is on screen and the surface there faces the
// ray (a ray cannot hit the back of an opaque surface from free space).
// `hitNormal` is the G-buffer normal at the hit.
inline bool rt_screen_hit_valid(float2 uv, float3 hitNormal, float3 dir) {
    if (any(uv <= 0.0f) || any(uv >= 1.0f)) return false;
    return dot(hitNormal, dir) < 0.05f;
}

#endif // NF_SCREEN_TRACE_H
