// Sky.h — sky radiance lookups. Owner: SkyPass. Read by ReflectionPass (miss
// fallback), DiffuseGIPass (miss), WaterPass and TransparentPass.
//
// skyViewLUT is rgba16Float 192 x 108: u = azimuth / 2pi (0 at -Z, turning
// towards +X), v = elevation mapped non-linearly (more texels near the
// horizon): v = 0.5 - 0.5 * sign(e) * sqrt(|e| / (pi/2)), so the top row is
// the zenith and the bottom row the nadir. Values are radiance in nits.
// The moon disc and stars are not in the LUT; SkyPass draws them.

#ifndef NF_SKY_H
#define NF_SKY_H

#include "Common.h"

inline float2 nf_sky_view_uv(float3 dir) {
    float azimuth = atan2(dir.x, -dir.z);               // 0 at -Z
    float u = fract(azimuth / (2.0f * NF_PI) + 1.0f);
    float e = asin(clamp(dir.y, -1.0f, 1.0f));
    float v = 0.5f - 0.5f * sign(e) * sqrt(abs(e) / (0.5f * NF_PI));
    return float2(u, v);
}

inline float3 nf_sky_view_dir(float2 uv) {
    float azimuth = uv.x * 2.0f * NF_PI;
    float s = (0.5f - uv.y) * 2.0f;                     // signed sqrt of elevation fraction
    float e = sign(s) * s * s * 0.5f * NF_PI;
    float c = cos(e);
    return float3(sin(azimuth) * c, sin(e), -cos(azimuth) * c);
}

constexpr sampler nf_sky_sampler(filter::linear, address::repeat, t_address::clamp_to_edge);

inline float3 nf_sample_sky(texture2d<float> skyViewLUT, float3 dir) {
    return skyViewLUT.sample(nf_sky_sampler, nf_sky_view_uv(dir), level(0)).rgb;
}

#endif // NF_SKY_H
