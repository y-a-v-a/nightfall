// GBuffer.h — reading the G-buffer. Owner: foundation (GBufferPass writes it).
//
// Layout (see ResourceKeys.swift):
//   gbufferAlbedo   rgba8Unorm_srgb  rgb base colour, a = shading model / 255
//   gbufferNormal   rg16Snorm        octahedral world normal
//   gbufferMaterial rgba8Unorm       roughness, metallic, AO, flags / 255
//   gbufferEmissive rg11b10Float     emitted luminance (nits)
//   velocity        rg16Float        uv motion, current - previous

#ifndef NF_GBUFFER_H
#define NF_GBUFFER_H

#include "Common.h"

struct NFGBufferSample {
    float3 albedo;
    float3 normal;       // world, unit
    float roughness;     // perceptual
    float metallic;
    float occlusion;
    float3 emissive;     // nits
    uint shadingModel;   // NFShadingModel
    uint flags;          // NFGBufferFlags
    float depth;         // device depth (reverse-Z, 0 = sky)
};

struct NFGBufferTextures {
    texture2d<float> albedo;
    texture2d<float> normal;
    texture2d<float> material;
    texture2d<float> emissive;
    depth2d<float> depth;
};

inline NFGBufferSample nf_load_gbuffer(NFGBufferTextures g, uint2 pixel) {
    NFGBufferSample s;
    float4 a = g.albedo.read(pixel);
    float4 m = g.material.read(pixel);
    s.albedo = a.rgb;
    s.shadingModel = uint(a.a * 255.0f + 0.5f);
    s.normal = nf_oct_decode(g.normal.read(pixel).xy);
    s.roughness = m.r;
    s.metallic = m.g;
    s.occlusion = m.b;
    s.flags = uint(m.a * 255.0f + 0.5f);
    s.emissive = g.emissive.read(pixel).rgb;
    s.depth = g.depth.read(pixel);
    return s;
}

// Base reflectance (F0) and diffuse colour for metal/roughness.
inline float3 nf_f0(NFGBufferSample s) { return mix(float3(0.04f), s.albedo, s.metallic); }
inline float3 nf_diffuse_color(NFGBufferSample s) { return s.albedo * (1.0f - s.metallic); }

#endif // NF_GBUFFER_H
