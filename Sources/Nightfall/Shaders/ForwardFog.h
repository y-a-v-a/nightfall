// ForwardFog.h — the forward group's single entry point to fog (Fog.h, owned by
// VolumetricFogPass). Owner: forward group (Water, Transparent).
//
// Water and glass run after VolumetricFogPass, so they fog each layer with the
// fog pass's own results (near froxels and far raymarch, Fog.h), the same
// numbers the opaque scene behind them was fogged with:
//
//   fw_fog_sample(fogVolume, farScatter, farTransmittance, uv, linearDepth, su)
//       in-scattered radiance and transmittance (both rgb, FWFog) from the camera
//       to a point at `linearDepth` along pixel `uv`; fw_apply_fog applies them.
//   fw_height_fog_transmittance(a, b, su)
//       transmittance of the Environment's exponential height fog between two
//       world points (NFSceneUniforms.fogParams). A cheap stand-in for short
//       reflection rays, where the fog textures do not apply.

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

// Fog between a point and the camera: in-scattered radiance (nits) and transmittance per channel
// (the far part is chromatic: it includes the air's aerial perspective, as in the opaque composite).
struct FWFog {
    float3 scatter;
    float3 transmittance;
};

inline float3 fw_apply_fog(float3 color, FWFog fog) {
    return color * fog.transmittance + fog.scatter;
}

// Fog between the camera and a point at `linearDepth` (−z_view, m) seen through pixel `uv`:
// near froxels and far raymarch, the same terms fog_composite applies to the opaque scene.
// `farValid`: valid region of the far textures, nf_render_valid(0.5f, frame).
inline FWFog fw_fog_sample(texture3d<float> fogVolume, texture2d<float> farScatter, texture2d<float> farTransmittance,
                           float2 uv, float2 farValid, float linearDepth, constant NFSceneUniforms& su) {
    float range = su.fogAlbedo.w;
    float4 near = nf_sample_fog(fogVolume, uv, linearDepth, range);
    float3 farT;
    float4 far = nf_sample_fog_far(farScatter, farTransmittance, uv, farValid, linearDepth, range, farT);
    FWFog o;
    o.scatter = near.rgb + near.a * far.rgb;
    o.transmittance = near.a * farT;
    return o;
}

#endif // NF_FORWARD_FOG_H
