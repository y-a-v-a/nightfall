// AtmosphereNoise.metal — tileable noise textures for clouds and fog,
// generated once at start-up (no downloaded assets). Owner: atmosphere group.
//
//   noise_base   128^3 rgba8: r = Perlin-Worley, g/b/a = Worley fBm at 4, 8, 16 cells
//   noise_detail  32^3 rgba8: r/g/b = Worley fBm at 2, 4, 8 cells, a = Perlin fBm
//   noise_weather 256^2 rgba8: r = coverage variation, g = cloud type variation,
//                 b = Worley (holes), a = Perlin fBm
// Every texture tiles in all axes, so it can be sampled with address::repeat.

#include "Common.h"

inline float3 nz_hash3(int3 p, int period) {
    p = ((p % period) + period) % period;
    uint h = nf_hash(uint3(p));
    uint h2 = nf_hash(h ^ 0x68E31DA4u);
    uint h3 = nf_hash(h2 ^ 0xB5297A4Du);
    return float3(float(h & 0xFFFFu), float(h2 & 0xFFFFu), float(h3 & 0xFFFFu)) / 65535.0f;
}

// Tileable gradient (Perlin) noise in [-1, 1], period in lattice cells.
inline float nz_perlin(float3 p, int period) {
    int3 i = int3(floor(p));
    float3 f = p - floor(p);
    float3 u = f * f * f * (f * (f * 6.0f - 15.0f) + 10.0f);
    float n[8];
    for (int k = 0; k < 8; ++k) {
        int3 o = int3(k & 1, (k >> 1) & 1, (k >> 2) & 1);
        float3 g = normalize(nz_hash3(i + o, period) * 2.0f - 1.0f + 1e-5f);
        n[k] = dot(g, f - float3(o));
    }
    float x00 = mix(n[0], n[1], u.x), x10 = mix(n[2], n[3], u.x);
    float x01 = mix(n[4], n[5], u.x), x11 = mix(n[6], n[7], u.x);
    return mix(mix(x00, x10, u.y), mix(x01, x11, u.y), u.z) * 1.6f;
}

inline float nz_perlin_fbm(float3 p, int period, int octaves) {
    float sum = 0.0f, amp = 0.5f, norm = 0.0f;
    for (int o = 0; o < octaves; ++o) {
        sum += nz_perlin(p, period) * amp;
        norm += amp;
        amp *= 0.5f;
        p *= 2.0f;
        period *= 2;
    }
    return sum / norm;
}

// Tileable inverted Worley noise (1 - distance to the nearest feature point).
inline float nz_worley(float3 p, int period) {
    int3 i = int3(floor(p));
    float3 f = p - floor(p);
    float d = 1e9f;
    for (int z = -1; z <= 1; ++z)
        for (int y = -1; y <= 1; ++y)
            for (int x = -1; x <= 1; ++x) {
                int3 o = int3(x, y, z);
                float3 fp = float3(o) + nz_hash3(i + o, period);
                float3 v = fp - f;
                d = min(d, dot(v, v));
            }
    return 1.0f - saturate(sqrt(d));
}

inline float nz_worley_fbm(float3 p, int period) {
    return nz_worley(p, period) * 0.625f + nz_worley(p * 2.0f, period * 2) * 0.25f + nz_worley(p * 4.0f, period * 4) * 0.125f;
}

inline float nz_remap(float v, float l0, float h0, float l1, float h1) {
    return l1 + (v - l0) * (h1 - l1) / (h0 - l0);
}

kernel void noise_base(texture3d<float, access::write> out [[texture(0)]],
                       uint3 gid [[thread_position_in_grid]]) {
    uint n = out.get_width();
    if (any(gid >= uint3(n))) return;
    float3 p = (float3(gid) + 0.5f) / float(n);
    float perlin = nz_perlin_fbm(p * 4.0f, 4, 4) * 0.5f + 0.5f;
    float w4 = nz_worley_fbm(p * 4.0f, 4);
    float w8 = nz_worley_fbm(p * 8.0f, 8);
    float w16 = nz_worley_fbm(p * 16.0f, 16);
    // Perlin-Worley: Perlin dilated by the Worley fBm (Schneider 2015).
    float pw = saturate(nz_remap(perlin, w4 - 1.0f, 1.0f, 0.0f, 1.0f));
    out.write(float4(pw, w4, w8, w16), gid);
}

kernel void noise_detail(texture3d<float, access::write> out [[texture(0)]],
                         uint3 gid [[thread_position_in_grid]]) {
    uint n = out.get_width();
    if (any(gid >= uint3(n))) return;
    float3 p = (float3(gid) + 0.5f) / float(n);
    float a = nz_worley_fbm(p * 2.0f, 2);
    float b = nz_worley_fbm(p * 4.0f, 4);
    float c = nz_worley_fbm(p * 8.0f, 8);
    float d = nz_perlin_fbm(p * 4.0f, 4, 3) * 0.5f + 0.5f;
    out.write(float4(a, b, c, d), gid);
}

kernel void noise_weather(texture2d<float, access::write> out [[texture(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    uint n = out.get_width();
    if (any(gid >= uint2(n))) return;
    float2 q = (float2(gid) + 0.5f) / float(n);
    float3 p = float3(q, 0.37f);
    float coverage = nz_perlin_fbm(float3(p.xy * 4.0f, 0.5f), 4, 5) * 0.5f + 0.5f;
    float type = nz_perlin_fbm(float3(p.xy * 2.0f + 7.3f, 1.5f), 2, 3) * 0.5f + 0.5f;
    float holes = nz_worley(float3(p.xy * 8.0f, 0.25f), 8);
    float fbm = nz_perlin_fbm(float3(p.xy * 8.0f, 2.5f), 8, 4) * 0.5f + 0.5f;
    out.write(float4(saturate(coverage), saturate(type), holes, saturate(fbm)), gid);
}
