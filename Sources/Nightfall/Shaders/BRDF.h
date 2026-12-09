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

// MARK: - Regolith (NFShadingModelRegolith)
//
// Dusty, porous, airless soil (the lunar maria): the light goes back where it came from. With
// mu0 = N.L, mu = N.V and g the phase angle (cos g = L.V):
//
//   f_r = baseColor / pi * s(mu0, mu, g) / A(mu0)
//   s   = P(g) * [2 L(g) / (mu0 + mu) + 1 - L(g)] * (1 + B(g))
//
//   lunar-Lambert blend   L(g) = 1 - 0.019 g + 2.42e-4 g^2 - 1.46e-6 g^3, g in degrees, clamped
//                         to [0, 1] (McEwen 1996, the Moon's photometric function from Clementine).
//                         L = 1 is Lommel-Seeliger (a flat full moon), L = 0 Lambert.
//   backscatter           P(g) = (1 - xi^2) / (1 + xi^2 - 2 xi cos g)^1.5, xi = 0.25: a
//                         Henyey-Greenstein lobe in phase angle (Hapke's single-particle phase
//                         function, lunar fits b = 0.2-0.3; Hapke 2012, Helfenstein & Veverka 1987).
//   opposition surge      B(g) = B0 / (1 + tan(g/2) / h), B0 = 1, h = 0.06 (Hapke's shadow-hiding
//                         term; lunar fits h = 0.05-0.07, Helfenstein & Veverka 1987, Hapke 2012).
//   normalisation         A(mu0) = (1/pi) integral of s mu over the hemisphere, as a fit within
//                         0.6 % (nf_regolith_albedo_norm), raised 0.6 % so it is never below:
//                         the directional-hemispherical reflectance is baseColor (−1.2 %, +0 %)
//                         at every incidence, so baseColor <= 1 never reflects more than arrives,
//                         and the albedo is the same number as a Lambert surface's.
//
// No specular lobe: the grains are rough at every scale above the wavelength, and what little
// glints is part of the measured photometric function above.
#define NF_REGOLITH_XI 0.25f
#define NF_REGOLITH_B0 1.0f
#define NF_REGOLITH_H 0.06f
// Coherent backscatter: a narrow second peak (half width about 1.4 degrees) on top of shadow hiding.
#define NF_REGOLITH_C0 0.35f
#define NF_REGOLITH_HC 0.012f

// A(mu0) above.
inline float nf_regolith_albedo_norm(float mu0) {
    float m = max(mu0, 1e-4f);
    return 1.018f * (2.270701274548623f + 1.2289915749269054f * m - 0.40852054264109416f * m * m
                     - 1.5965754683285716f * m * log(1.0f + 1.0f / m));
}

// s(mu0, mu, g) / A(mu0): the factor that turns a Lambert term (baseColor / pi * E * mu0) into the
// regolith's. 0 when the light or the viewer is below the surface. `L` and `V` point away from it.
inline float nf_regolith_factor(float3 N, float3 L, float3 V) {
    float mu0 = dot(N, L), mu = dot(N, V);
    if (mu0 <= 0.0f) return 0.0f;
    mu = max(mu, 0.0f);
    float cg = clamp(dot(L, V), -1.0f, 1.0f);
    float g = acos(cg) * (180.0f / NF_PI);
    float lunar = saturate(1.0f + g * (-0.019f + g * (2.42e-4f - g * 1.46e-6f)));
    const float xi = NF_REGOLITH_XI;
    float hgBase = max(1.0f + xi * xi - 2.0f * xi * cg, 1e-4f);
    float phase = (1.0f - xi * xi) / (hgBase * sqrt(hgBase));
    // tan(g/2) = sqrt((1 - cos g) / (1 + cos g)); g = 180 degrees is the light behind the
    // surface's own horizon (and gives B = 0).
    float tanHalf = sqrt(max(1.0f - cg, 0.0f) / max(1.0f + cg, 1e-6f));
    float surge = NF_REGOLITH_B0 / (1.0f + tanHalf / NF_REGOLITH_H);
    float narrow = NF_REGOLITH_C0 / (1.0f + tanHalf / NF_REGOLITH_HC);
    float s = phase * (2.0f * lunar / max(mu0 + mu, 1e-4f) + (1.0f - lunar)) * (1.0f + surge) * (1.0f + narrow);
    return s / nf_regolith_albedo_norm(mu0);
}

// The BRDF itself (1/sr), for references and tests.
inline float3 nf_regolith_brdf(float3 baseColor, float3 N, float3 L, float3 V) {
    return baseColor * NF_INV_PI * nf_regolith_factor(N, L, V);
}

#endif // NF_BRDF_H
