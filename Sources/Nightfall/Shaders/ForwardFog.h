// ForwardFog.h — the forward group's single entry point to fog (Fog.h, owned by
// VolumetricFogPass). Owner: forward group (DistantLights, Water, Transparent).
//
// Every fog lookup of these passes goes through the two functions below, so
// when VolumetricFogPass lands only this file needs to follow it:
//
//   fw_fog_sample(fogVolume, uv, linearDepth, su)
//       in-scattered radiance (rgb) and transmittance (a) from the camera to a
//       point at `linearDepth` along pixel `uv`. Uses the froxel volume
//       (Fog.h) inside its range and the analytic height fog beyond it.
//   fw_height_fog_transmittance(a, b, su)
//       transmittance of the Environment's exponential height fog between two
//       world points (density, falloff and base height from
//       NFSceneUniforms.fogParams). Used for distant lights tens of km away.

#ifndef NF_FORWARD_FOG_H
#define NF_FORWARD_FOG_H

#include "Fog.h"

// Optical depth of exponential height fog, sigma(h) = density * exp(-falloff * (h - base)),
// along the straight segment a -> b.
inline float fw_height_fog_optical_depth(float3 a, float3 b, constant NFSceneUniforms& su) {
    float density = su.fogParams.x, falloff = max(su.fogParams.y, 1e-6f), base = su.fogParams.z;
    float len = length(b - a);
    float k = falloff * (b.y - a.y);
    float f = abs(k) > 1e-3f ? (1.0f - exp(-k)) / k : 1.0f - 0.5f * k;
    float startDensity = density * exp(clamp(-falloff * (a.y - base), -80.0f, 30.0f));
    return startDensity * len * max(f, 0.0f);
}

inline float fw_height_fog_transmittance(float3 a, float3 b, constant NFSceneUniforms& su) {
    return exp(-fw_height_fog_optical_depth(a, b, su));
}

// Fog between the camera and a point at `linearDepth` (−z_view, m) seen through pixel `uv`.
// Inside the froxel range this is the fog volume; beyond it the analytic height fog
// (grey, in-scattering from the ambient term). rgb = in-scatter (nits), a = transmittance.
inline float4 fw_fog_sample(texture3d<float> fogVolume, float2 uv, float linearDepth, float3 worldPos,
                            float3 cameraPos, constant NFSceneUniforms& su) {
    float range = su.fogAlbedo.w;
    float4 near = nf_sample_fog(fogVolume, uv, min(linearDepth, range), range);
    if (linearDepth <= range) return near;
    // Beyond the froxels: extend with height fog from the range boundary to the point.
    float3 dir = normalize(worldPos - cameraPos);
    float3 boundary = cameraPos + dir * (range * length(worldPos - cameraPos) / max(linearDepth, 1e-3f));
    float t = fw_height_fog_transmittance(boundary, worldPos, su);
    float3 inscatter = su.ambient.rgb * su.fogAlbedo.rgb * (1.0f - t);
    return float4(near.rgb + near.a * inscatter, near.a * t);
}

#endif // NF_FORWARD_FOG_H
