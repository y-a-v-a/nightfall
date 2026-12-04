// IrradianceCache.h — looking up the world-space irradiance cache.
// Owner: ray tracing group. Written by IrradianceCache.metal (DiffuseGIPass),
// read at ray hits for second and further bounces (GI, reflections) and as the
// fallback for very rough reflections.
//
// Layout: RT_CACHE_CASCADES cascades of RT_CACHE_RES^3 probes centred on the
// camera, spacing tripling per cascade. Each probe holds L1 SH radiance and
// an 8x8 octahedral map of the mean and mean-squared ray distance. A lookup
// blends the 8 surrounding probes with trilinear, back-face and Chebyshev
// visibility weights (as in DDGI), which keeps light from leaking through walls.

#ifndef NF_IRRADIANCE_CACHE_H
#define NF_IRRADIANCE_CACHE_H

#include "Common.h"
#include "RTTypes.h"

#define RT_SH_Y0 0.282094792f
#define RT_SH_Y1 0.488602512f

// SH basis (Y00, Y1x, Y1y, Y1z) for a unit direction.
inline float4 rt_sh_basis(float3 d) { return float4(RT_SH_Y0, RT_SH_Y1 * d.x, RT_SH_Y1 * d.y, RT_SH_Y1 * d.z); }

// L1 SH of a strong, small source rings: reconstructed light goes negative on
// the side facing away from it (and shows as black). Shortening the linear
// band to at most `ratio` x the constant band keeps the result >= 0.
inline float3 rt_sh_limit(float4 sh, float ratio) {
    float len = length(sh.yzw);
    float maxLen = ratio * max(sh.x, 0.0f);
    return len > maxLen ? sh.yzw * (maxLen / max(len, 1e-8f)) : sh.yzw;
}

// Irradiance (lux) from L1 radiance SH, for a surface with normal n
// (convolution with the clamped cosine: A0 = pi, A1 = 2pi/3). Never negative:
// the linear band is limited to (pi Y0) / (2pi/3 Y1) = 0.866 of the constant one.
inline float rt_sh_irradiance(float4 sh, float3 n) {
    float3 l1 = rt_sh_limit(sh, 0.866f);
    return max(0.0f, NF_PI * RT_SH_Y0 * sh.x + (2.0f * NF_PI / 3.0f) * RT_SH_Y1 * dot(l1, n));
}

// Radiance (nits) arriving from direction d (pointing away from the probe),
// with the linear band windowed (0.75) and limited so it stays >= 0.
inline float rt_sh_radiance(float4 sh, float3 d) {
    float3 l1 = rt_sh_limit(sh, RT_SH_Y0 / (0.75f * RT_SH_Y1));
    return max(0.0f, RT_SH_Y0 * sh.x + 0.75f * RT_SH_Y1 * dot(l1, d));
}

// Mean and mean-squared distance seen by a probe towards `dir` (bilinear in its octahedral map).
inline float2 rt_cache_distance(device const half2* vis, uint probeIndex, float3 dir) {
    float2 t = (nf_oct_encode(dir) * 0.5f + 0.5f) * float(RT_CACHE_VIS_RES) - 0.5f;
    t = clamp(t, 0.0f, float(RT_CACHE_VIS_RES - 1));
    int2 a = int2(floor(t));
    int2 b = min(a + 1, RT_CACHE_VIS_RES - 1);
    float2 f = t - float2(a);
    device const half2* m = vis + probeIndex * RT_CACHE_VIS_TEXELS;
    float2 v00 = float2(m[a.y * RT_CACHE_VIS_RES + a.x]), v10 = float2(m[a.y * RT_CACHE_VIS_RES + b.x]);
    float2 v01 = float2(m[b.y * RT_CACHE_VIS_RES + a.x]), v11 = float2(m[b.y * RT_CACHE_VIS_RES + b.x]);
    return mix(mix(v00, v10, f.x), mix(v01, v11, f.x), f.y);
}

inline int3 rt_cache_slot(int3 coord) { return ((coord % RT_CACHE_RES) + RT_CACHE_RES) % RT_CACHE_RES; }

inline uint rt_cache_index(uint cascade, int3 coord) {
    int3 s = rt_cache_slot(coord);
    return cascade * RT_CACHE_PROBES_PER_CASCADE + uint((s.z * RT_CACHE_RES + s.y) * RT_CACHE_RES + s.x);
}

// Accumulated, weighted SH of the probes around a point (one cascade).
struct RTCacheGather {
    float4 r, g, b;
    float weight;
};

// Gathers cascade `c` at P. Returns false when P is outside the cascade window.
inline bool rt_cache_gather(device const RTCacheProbe* probes, device const half2* vis, constant RTCacheParams& cp, uint c,
                            float3 P, float3 N, float3 V, thread RTCacheGather& out, thread float& edge) {
    float s = cp.spacing[c];
    float3 Pb = P + (N * cp.tuning.y + V * cp.tuning.z) * s;
    float3 g = Pb / s;
    float3 baseF = floor(g);
    int3 base = int3(baseF);
    int3 lo = cp.base[c].xyz;
    int3 rel = base - lo;
    if (any(rel < 0) || any(rel > RT_CACHE_RES - 2)) return false;
    // Distance to the window border, in probes (for blending into the next cascade).
    float3 gr = g - float3(lo);
    float3 d = min(gr, float3(RT_CACHE_RES - 1) - gr);
    edge = min(d.x, min(d.y, d.z));
    float3 f = g - baseF;
    out.r = 0.0f; out.g = 0.0f; out.b = 0.0f; out.weight = 0.0f;
    for (uint i = 0; i < 8u; ++i) {
        int3 o = int3(i & 1u, (i >> 1) & 1u, (i >> 2) & 1u);
        int3 coord = base + o;
        uint index = rt_cache_index(c, coord);
        RTCacheProbe p = probes[index];
        if ((p.coord.w & 0x0F) != RT_PROBE_VALID || any(p.coord.xyz != coord)) continue;
        float3 probePos = float3(coord) * s;
        float3 tri = select(1.0f - f, f, o != 0);
        // Visibility part of the weight (back face, distance map); the
        // trilinear part is applied after the crush below.
        float3 toProbe = normalize(probePos - P);
        float wb = (dot(toProbe, N) + 1.0f) * 0.5f;
        float w = wb * wb + 0.02f;
        // Chebyshev visibility from the probe's distance map: is the point
        // farther from the probe than what the probe sees in that direction?
        float3 fromProbe = Pb - probePos;
        float r = length(fromProbe);
        float3 dir = fromProbe / max(r, 1e-4f);
        float2 m = rt_cache_distance(vis, index, dir);
        float mean = m.x;
        if (r > mean) {
            float var = max(abs(m.y - mean * mean), 1e-3f * s * s);
            float dd = r - mean;
            float cheb = var / (var + dd * dd);
            w *= cheb * cheb * cheb;
        }
        // Crush tiny visibility weights (DDGI) so leaking probes vanish. Only
        // the visibility part: crushing the trilinear part too made the lookup
        // nearly nearest-probe, which showed as 0.5 m blocks on every wall and
        // in rough reflections.
        const float crush = 0.2f;
        if (w < crush) w *= (w * w) / (crush * crush);
        w *= tri.x * tri.y * tri.z;
        out.r += p.shR * w; out.g += p.shG * w; out.b += p.shB * w;
        out.weight += w;
    }
    return out.weight > 1e-5f;
}

// Blended SH at P from the finest cascade that holds it, fading into the next
// cascade near the window border. Returns false when no probe is usable.
inline bool rt_cache_lookup(device const RTCacheProbe* probes, device const half2* vis, constant RTCacheParams& cp,
                            float3 P, float3 N, float3 V, thread float4& r, thread float4& g, thread float4& b) {
    if (cp.info.x == 0u) return false;
    for (uint c = 0; c < RT_CACHE_CASCADES; ++c) {
        RTCacheGather a;
        float edge;
        if (!rt_cache_gather(probes, vis, cp, c, P, N, V, a, edge)) continue;
        float inv = 1.0f / a.weight;
        r = a.r * inv; g = a.g * inv; b = a.b * inv;
        float blend = saturate((edge - 1.0f) / 2.0f);
        if (blend < 1.0f && c + 1 < RT_CACHE_CASCADES) {
            RTCacheGather n;
            float edge2;
            if (rt_cache_gather(probes, vis, cp, c + 1, P, N, V, n, edge2)) {
                float inv2 = 1.0f / n.weight;
                r = mix(n.r * inv2, r, blend); g = mix(n.g * inv2, g, blend); b = mix(n.b * inv2, b, blend);
            }
        }
        return true;
    }
    return false;
}

// Irradiance (lux) arriving at a surface point P with normal N. V points from
// P towards the viewer or ray origin (used for the surface bias).
inline bool rt_cache_irradiance(device const RTCacheProbe* probes, device const half2* vis, constant RTCacheParams& cp,
                                float3 P, float3 N, float3 V, thread float3& E) {
    float4 r, g, b;
    if (!rt_cache_lookup(probes, vis, cp, P, N, V, r, g, b)) return false;
    E = float3(rt_sh_irradiance(r, N), rt_sh_irradiance(g, N), rt_sh_irradiance(b, N));
    return true;
}

// Radiance (nits) arriving at P from direction D (D points away from P).
inline bool rt_cache_radiance(device const RTCacheProbe* probes, device const half2* vis, constant RTCacheParams& cp,
                              float3 P, float3 N, float3 V, float3 D, thread float3& L) {
    float4 r, g, b;
    if (!rt_cache_lookup(probes, vis, cp, P, N, V, r, g, b)) return false;
    L = float3(rt_sh_radiance(r, D), rt_sh_radiance(g, D), rt_sh_radiance(b, D));
    return true;
}

#endif // NF_IRRADIANCE_CACHE_H
