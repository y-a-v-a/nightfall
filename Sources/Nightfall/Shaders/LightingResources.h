// LightingResources.h — one argument buffer with everything needed to light a
// surface the way DeferredLightingPass does: LTC tables, prefiltered light
// textures, the cluster lists and the shadow maps.
// Owner: DeferredLightingPass (filled every frame, also when disabled).
//
// Swift: bind `frame.buffer(.lightingResources)` at any buffer slot and read it
// in Metal as `constant NFLightingResources& lighting [[buffer(N)]]`. Every
// resource it points to is kept resident by the producer, so consumers do not
// call useResource. Then use AreaLights.h, Shadows.h and Clusters.h.
//
// The Swift mirror is `LightingResourcesGPU` in DeferredLightingPass.swift
// (128 bytes; LightingTests checks the layout against the Metal compiler).

#ifndef NF_LIGHTING_RESOURCES_H
#define NF_LIGHTING_RESOURCES_H

#include "Common.h"

// NFLightingResources.flags
enum NFLightingFlags {
    NFLightingFlagShadows        = 1u << 0,   // shadow maps are valid (ShadowPass ran)
    NFLightingFlagPCSS           = 1u << 1,   // variable-penumbra filtering (else fixed-size PCF)
    NFLightingFlagTranslucency   = 1u << 2,   // coloured translucent-caster maps are valid
};

#ifdef __METAL_VERSION__
struct NFLightingResources {
    // 64 x 64 RGBA32Float LTC fits (see Passes/LTCTables.swift).
    texture2d<float> ltcMatrix;                 // inverse matrix terms (m00, m02, m20, m22), m11 = 1
    texture2d<float> ltcAmplitude;              // x norm, y Fresnel weight, w clipped-sphere scale
    // Prefiltered emission textures of rect lights: one layer per distinct
    // NFAreaLight.textureIndex; the texture fills the central 75% of a layer.
    texture2d_array<float> lightTextures;
    device const int* lightTextureLayers;       // scene texture index -> layer, -1 = not prefiltered
    // Light clusters (Clusters.h).
    device const NFClusterEntry* clusterGrid;
    device const uint* clusterIndices;
    // Moon cascades (reverse-Z orthographic) and their translucent-caster maps
    // (half resolution): tint = product of the transmission tints of every
    // translucent caster in the texel, tintDepth = depth of the translucent
    // caster nearest the light (reverse-Z, 0 = none).
    depth2d_array<float> shadowCascades;
    texture2d_array<float> cascadeTint;
    depth2d_array<float> cascadeTintDepth;
    // Local-light atlas (reverse-Z perspective, infinite far plane) and its
    // translucent-caster maps (half resolution, same uv layout).
    depth2d<float> shadowAtlas;
    texture2d<float> atlasTint;
    depth2d<float> atlasTintDepth;
    constant NFShadowData* shadowData;
    device const NFLocalShadow* localShadows;   // indexed by NFAreaLight.shadowIndex (+ face)
    uint lightTextureLayerCount;                // entries in lightTextureLayers
    uint flags;                                  // NFLightingFlags
    uint _pad0;
    uint _pad1;
};
#endif

#endif // NF_LIGHTING_RESOURCES_H
