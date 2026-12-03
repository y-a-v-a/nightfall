// Fog.h — applying the froxel fog volume. Owner: VolumetricFogPass. Read by
// WaterPass and TransparentPass, which fog each layer at its own depth.
//
// fogVolume is rgba16Float 3D (160 x 88 x 64 by default): texel (x, y, z)
// holds in-scattered radiance (rgb, nits) and transmittance (a) integrated from
// the camera to the far side of slice z. Slices are distributed
// quadratically in linear depth up to NFSceneUniforms.fogAlbedo.w metres.
// Cleared to (0, 0, 0, 1): no fog.

#ifndef NF_FOG_H
#define NF_FOG_H

#include "Common.h"

inline float nf_fog_slice_coord(float linearDepth, float range) {
    return sqrt(saturate(linearDepth / range));
}

inline float nf_fog_slice_depth(float w, float range) {
    return w * w * range;
}

constexpr sampler nf_fog_sampler(filter::linear, address::clamp_to_edge);

// In-scattering (rgb) and transmittance (a) between the camera and a point.
inline float4 nf_sample_fog(texture3d<float> fogVolume, float2 uv, float linearDepth, float range) {
    float w = nf_fog_slice_coord(linearDepth, range);
    return fogVolume.sample(nf_fog_sampler, float3(uv, w));
}

inline float3 nf_apply_fog(float3 color, float4 fog) {
    return color * fog.a + fog.rgb;
}

#endif // NF_FOG_H
