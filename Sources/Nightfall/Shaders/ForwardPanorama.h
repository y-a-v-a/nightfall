// ForwardPanorama.h — layout of `distantLightsPanorama`, the city lights seen
// from the camera in every direction. Owner: forward group (DistantLightsPass
// writes it; WaterPass and TransparentPass read it for reflections that leave
// the screen). Anyone else may read it the same way.
//
// Equirectangular, 2048 x 1024, rgba16Float, radiance in nits (haze applied):
//   u = azimuth / 2pi + 0.5, azimuth = atan2(x, -z): -Z (the city in the demo)
//       is the centre column, the seam is behind it at +Z;
//   v = polar angle / pi: v = 0 straight up, v = 1 straight down.

#ifndef NF_FORWARD_PANORAMA_H
#define NF_FORWARD_PANORAMA_H

#include "Common.h"

inline float2 fw_panorama_uv(float3 dir) {
    float u = atan2(dir.x, -dir.z) * (0.5f / NF_PI) + 0.5f;
    float v = acos(clamp(dir.y, -1.0f, 1.0f)) * (1.0f / NF_PI);
    return float2(u, v);
}

// Solid angle (sr) of a texel in row position `py` (texels, 0 at the top).
inline float fw_panorama_texel_solid_angle(float py, float2 size) {
    float theta = clamp(py / size.y, 0.0f, 1.0f) * NF_PI;
    return (2.0f * NF_PI / size.x) * (NF_PI / size.y) * max(sin(theta), 1e-3f);
}

constexpr sampler fw_panorama_sampler(filter::linear, address::repeat, t_address::clamp_to_edge);

// Distance stored by ForwardReflections for a sample whose ray missed (or was not traced).
// Hits store their real distance, at most a few hundred metres.
#define FW_MISS_DISTANCE 1.0e4f

// Fraction of a front-surface reflection lookup that came from rays that missed, from its
// (bilinearly blended) stored distance. The panorama is added per pixel in that proportion.
inline float fw_front_miss_fraction(float storedDistance) {
    return saturate(storedDistance / FW_MISS_DISTANCE);
}

// Radiance of the distant city lights arriving from direction `dir` (unit, world space).
// A texel covers about 0.18 degrees, several screen pixels in a sharp reflection, and
// most texels hold a single light. Plain bilinear filtering turns each light into a
// visible square, so this uses a cubic B-spline (4 bilinear taps): soft round dots.
inline float3 fw_distant_light_panorama(texture2d<float> panorama, float3 dir) {
    float2 size = float2(panorama.get_width(), panorama.get_height());
    float2 t = fw_panorama_uv(dir) * size - 0.5f;
    float2 base = floor(t), f = t - base;
    float2 f2 = f * f, f3 = f2 * f;
    float2 w0 = (1.0f - 3.0f * f + 3.0f * f2 - f3) / 6.0f;
    float2 w1 = (4.0f - 6.0f * f2 + 3.0f * f3) / 6.0f;
    float2 w2 = (1.0f + 3.0f * f + 3.0f * f2 - 3.0f * f3) / 6.0f;
    float2 w3 = f3 / 6.0f;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 c0 = (base - 0.5f + w1 / g0) / size;      // texel centres sit at +0.5
    float2 c1 = (base + 1.5f + w3 / g1) / size;
    float3 a = panorama.sample(fw_panorama_sampler, float2(c0.x, c0.y), level(0)).rgb;
    float3 b = panorama.sample(fw_panorama_sampler, float2(c1.x, c0.y), level(0)).rgb;
    float3 c = panorama.sample(fw_panorama_sampler, float2(c0.x, c1.y), level(0)).rgb;
    float3 d = panorama.sample(fw_panorama_sampler, float2(c1.x, c1.y), level(0)).rgb;
    return g0.y * (g0.x * a + g1.x * b) + g1.y * (g0.x * c + g1.x * d);
}

#endif // NF_FORWARD_PANORAMA_H
