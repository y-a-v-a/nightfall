// RTSampling.h — random numbers and direction sampling for the ray-tracing
// passes. Owner: DiffuseGIPass / ReflectionPass (ray tracing group).
//
// Blue noise: a 64x64 rg8Unorm void-and-cluster texture (BlueNoise.swift),
// offset per pixel stream and animated per frame with the R2 sequence, so the
// samples are blue noise across the screen and low-discrepancy over time.

#ifndef NF_RT_SAMPLING_H
#define NF_RT_SAMPLING_H

#include "Common.h"

// R2 sequence constants (Roberts 2018): 1/phi2, 1/phi2^2.
#define RT_R2_A 0.7548776662466927f
#define RT_R2_B 0.5698402909980532f
// The same in 0.32 fixed point (round(a * 2^32)). The frame's R2 point is
// computed in integers: frame * a wraps modulo 1 exactly, where float(frame) * a
// in float32 kept no fractional bits once frame * a passed 2^24 / 2^23.
#define RT_R2_A_FIXED 3242174889u
#define RT_R2_B_FIXED 2447445414u

// The frame's point of the R2 sequence, in [0, 1)^2, exact for every frame.
inline float2 rt_r2(uint frame) {
    uint2 x = uint2(frame * RT_R2_A_FIXED, frame * RT_R2_B_FIXED);
    return float2(x >> 8u) * (1.0f / 16777216.0f);
}

// Two blue-noise numbers in [0, 1) for `pixel` at `frame`. `stream` decorrelates
// independent users (GI rays, reflection rays, light selection, ...).
inline float2 rt_blue_noise(texture2d<float> blueNoise, uint2 pixel, uint frame, uint stream) {
    uint2 size = uint2(blueNoise.get_width(), blueNoise.get_height());
    // Each stream reads the texture at its own fixed offset.
    uint2 offset = uint2(nf_hash(stream * 7919u + 1u), nf_hash(stream * 104729u + 3u));
    uint2 p = (pixel + offset) % size;
    float2 bn = blueNoise.read(p).rg + (0.5f / 256.0f);
    // Animate: add the frame's R2 point (wraps around the unit square).
    return fract(bn + rt_r2(frame));
}

// Plain white-noise pair, for cases where blue noise is not needed.
inline float2 rt_white_noise(uint2 pixel, uint frame, uint stream) {
    uint h = nf_hash(uint3(pixel.x, pixel.y, frame * 16u + stream));
    return float2(float(h & 0xFFFFu), float(h >> 16)) * (1.0f / 65536.0f);
}

// Cosine-weighted direction around n (pdf = cos / pi).
inline float3 rt_cosine_direction(float2 u, float3 n) {
    float3 t, b;
    nf_basis(n, t, b);
    float r = sqrt(u.x);
    float phi = 2.0f * NF_PI * u.y;
    return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(max(0.0f, 1.0f - u.x)));
}

// Uniform direction on the sphere.
inline float3 rt_sphere_direction(float2 u) {
    float z = 1.0f - 2.0f * u.x;
    float r = sqrt(max(0.0f, 1.0f - z * z));
    float phi = 2.0f * NF_PI * u.y;
    return float3(r * cos(phi), r * sin(phi), z);
}

// GGX visible-normal sampling (Dupuy & Benyoub 2023, spherical caps).
// `v` is the view direction (towards the eye) and `n` the normal, both unit.
// Returns the sampled microfacet normal in world space.
inline float3 rt_sample_ggx_vndf(float3 v, float3 n, float alpha, float2 u) {
    float3 t, b;
    nf_basis(n, t, b);
    float3 vl = float3(dot(v, t), dot(v, b), dot(v, n));
    // Stretch the view vector to the hemisphere configuration.
    float3 vh = normalize(float3(alpha * vl.x, alpha * vl.y, vl.z));
    // Sample a spherical cap.
    float phi = 2.0f * NF_PI * u.x;
    float z = (1.0f - u.y) * (1.0f + vh.z) - vh.z;
    float sinTheta = sqrt(clamp(1.0f - z * z, 0.0f, 1.0f));
    float3 c = float3(sinTheta * cos(phi), sinTheta * sin(phi), z);
    float3 h = c + vh;
    // Unstretch.
    float3 hl = normalize(float3(alpha * h.x, alpha * h.y, max(h.z, 0.0f)));
    return normalize(t * hl.x + b * hl.y + n * hl.z);
}

// Smith G1 for GGX (used to weight VNDF samples: weight = G2 / G1(v) ~ G1(l)).
inline float rt_smith_g1(float NdotX, float alpha) {
    float a2 = alpha * alpha;
    float c = max(NdotX, 1e-4f);
    return 2.0f * c / (c + sqrt(a2 + (1.0f - a2) * c * c));
}

// Half-precision safe luminance clamp: scales colour so luminance <= maxLum, then so no channel
// is above NF_RADIANCE_MAX. The second step matters once maxLum follows a daylight exposure
// (RenderPass.fireflyClamp: 78 000 nits at EV100 15) and for saturated colours, whose one bright
// channel is far above their luminance: either would be written to rgba16Float as +inf.
inline float3 rt_clamp_luminance(float3 c, float maxLum) {
    float l = nf_luminance(c);
    c = l > maxLum ? c * (maxLum / l) : c;
    float m = max(max(c.x, c.y), c.z);
    return m > NF_RADIANCE_MAX ? c * (NF_RADIANCE_MAX / m) : c;
}

// Finite, non-negative colour (removes NaN / Inf from numerical accidents).
// Checks the exponent bits directly: fast math may fold isfinite() to true.
inline float3 rt_sanitize(float3 c) {
    uint3 bits = as_type<uint3>(c);
    bool3 finite = (bits & 0x7f800000u) != 0x7f800000u;
    return select(float3(0.0f), max(c, 0.0f), finite);
}

inline float4 rt_sanitize4(float4 c) {
    uint4 bits = as_type<uint4>(c);
    bool4 finite = (bits & 0x7f800000u) != 0x7f800000u;
    return select(float4(0.0f), max(c, 0.0f), finite);
}

#endif // NF_RT_SAMPLING_H
