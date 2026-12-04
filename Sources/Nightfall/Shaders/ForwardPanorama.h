// ForwardPanorama.h — layout of `distantLightsPanorama`, the city lights seen
// from the camera in every direction. Owner: forward group (DistantLightsPass
// writes it; WaterPass and TransparentPass read it for reflections that leave
// the screen). Anyone else may read it the same way.
//
// Equirectangular, 1024 x 512, rgba16Float, radiance in nits (haze applied):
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

// Radiance of the distant city lights arriving from direction `dir` (unit, world space).
inline float3 fw_distant_light_panorama(texture2d<float> panorama, float3 dir) {
    return panorama.sample(fw_panorama_sampler, fw_panorama_uv(dir), level(0)).rgb;
}

#endif // NF_FORWARD_PANORAMA_H
