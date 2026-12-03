// BRDF.h — the one BRDF every pass uses (GGX / Smith / Schlick, Lambert).
// Owner: foundation. Lighting, GI hit shading, reflections, water and
// transparents should all call these so materials look the same everywhere.

#ifndef NF_BRDF_H
#define NF_BRDF_H

#include "Common.h"

// Perceptual roughness -> GGX alpha, clamped to avoid singular highlights.
inline float nf_alpha(float perceptualRoughness) {
    float r = max(perceptualRoughness, 0.045f);
    return r * r;
}

inline float nf_d_ggx(float NdotH, float alpha) {
    float a2 = alpha * alpha;
    float d = (NdotH * a2 - NdotH) * NdotH + 1.0f;
    return a2 / (NF_PI * d * d);
}

// Height-correlated Smith visibility V = G / (4 NdotL NdotV).
inline float nf_v_smith_ggx(float NdotV, float NdotL, float alpha) {
    float a2 = alpha * alpha;
    float gv = NdotL * sqrt(NdotV * NdotV * (1.0f - a2) + a2);
    float gl = NdotV * sqrt(NdotL * NdotL * (1.0f - a2) + a2);
    return 0.5f / max(gv + gl, 1e-5f);
}

inline float3 nf_f_schlick(float3 f0, float VdotH) {
    float f = pow(1.0f - VdotH, 5.0f);
    return f0 + (1.0f - f0) * f;
}

// Specular BRDF value (without NdotL).
inline float3 nf_specular_brdf(float3 n, float3 v, float3 l, float3 f0, float roughness) {
    float3 h = normalize(v + l);
    float NdotV = max(dot(n, v), 1e-4f);
    float NdotL = saturate(dot(n, l));
    float NdotH = saturate(dot(n, h));
    float VdotH = saturate(dot(v, h));
    float alpha = nf_alpha(roughness);
    return nf_d_ggx(NdotH, alpha) * nf_v_smith_ggx(NdotV, NdotL, alpha) * nf_f_schlick(f0, VdotH);
}

inline float3 nf_diffuse_brdf(float3 diffuseColor) { return diffuseColor * NF_INV_PI; }

// Pre-integrated specular for environment / reflection light (Karis' analytic fit).
inline float3 nf_env_brdf_approx(float3 f0, float roughness, float NdotV) {
    const float4 c0 = float4(-1.0f, -0.0275f, -0.572f, 0.022f);
    const float4 c1 = float4(1.0f, 0.0425f, 1.04f, -0.04f);
    float4 r = roughness * c0 + c1;
    float a004 = min(r.x * r.x, exp2(-9.28f * NdotV)) * r.x + r.y;
    float2 ab = float2(-1.04f, 1.04f) * a004 + r.zw;
    return f0 * ab.x + ab.y;
}

#endif // NF_BRDF_H
