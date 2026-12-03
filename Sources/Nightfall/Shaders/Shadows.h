// Shadows.h — sampling the shadow maps rendered by ShadowPass.
// Owner: ShadowPass. Read by DeferredLightingPass (which writes shadowMask),
// VolumetricFogPass and TransparentPass.
//
// Resources (FrameResources):
//   shadowCascades  depth32Float 2D array, reverse-Z orthographic, one layer per cascade
//   shadowAtlas     depth32Float, local-light shadows (rects in NFLocalShadow.atlasRect)
//   shadowData      NFShadowData (per frame)
//   localShadows    NFLocalShadow[] indexed by NFAreaLight.shadowIndex (per frame)
//
// PLACEHOLDER: both functions return 1 (fully lit) until ShadowPass is
// implemented. Keep the signatures stable or update every caller.

#ifndef NF_SHADOWS_H
#define NF_SHADOWS_H

#include "Common.h"

// Visibility [0, 1] of the moon (directional light) at a world position.
// `noise` in [0, 1) rotates PCSS / PCF kernels per pixel.
inline float nf_directional_shadow(depth2d_array<float> cascades, constant NFShadowData& data,
                                   float3 worldPosition, float3 normal, float linearDepth, float noise) {
    if (data.params.w == 0.0f || data.cascadeCount == 0u) return 1.0f;
    return 1.0f;
}

// Visibility [0, 1] of a local area light at a world position.
inline float nf_local_light_shadow(depth2d<float> atlas, device const NFLocalShadow* shadows, int shadowIndex,
                                   float3 worldPosition, float3 normal, float noise) {
    if (shadowIndex < 0) return 1.0f;
    return 1.0f;
}

#endif // NF_SHADOWS_H
