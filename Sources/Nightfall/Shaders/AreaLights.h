// AreaLights.h — evaluating one area light at a surface point.
// Owner: DeferredLightingPass. Also used by TransparentPass and (for
// in-scattering) VolumetricFogPass, so all of them light surfaces the same way.
//
// PLACEHOLDER: every shape is treated as a point light at its centre whose
// intensity equals luminance x projected area. To be replaced by linearly
// transformed cosines (rect, disk, tube, sphere) with emission textures.
// Keep the signature, or update every caller.

#ifndef NF_AREA_LIGHTS_H
#define NF_AREA_LIGHTS_H

#include "BRDF.h"

// Smooth window so a light fades to zero at its range.
inline float nf_range_window(float distance, float range) {
    float x = distance / max(range, 1e-3f);
    float x2 = x * x;
    float w = saturate(1.0f - x2 * x2);
    return w * w;
}

// Luminous intensity (cd) of the light towards direction `toSurface` (unit,
// from the light to the surface). Point-light approximation.
inline float3 nf_area_light_intensity(NFAreaLight light, float3 toSurface) {
    float3 lum = light.luminance.rgb;
    float cosE = dot(toSurface, light.forward.xyz);
    if ((light.flags & NFLightFlagTwoSided) != 0u) cosE = abs(cosE);
    switch (light.shape) {
        case NFLightShapeRect: {
            float area = 4.0f * light.right.w * light.up.w;
            return lum * area * saturate(cosE);
        }
        case NFLightShapeDisk: {
            float area = NF_PI * light.right.w * light.right.w;
            return lum * area * saturate(cosE);
        }
        case NFLightShapeTube: {
            float r = light.up.w;
            float projected = 2.0f * r * 2.0f * light.right.w + NF_PI * r * r;
            return lum * projected;
        }
        case NFLightShapeSphere: {
            float r = light.right.w;
            return lum * NF_PI * r * r;
        }
        case NFLightShapeSpot: {
            float r = light.right.w;
            float cone = smoothstep(light.forward.w, light.luminance.w, cosE);
            return lum * NF_PI * r * r * saturate(cosE) * cone;
        }
        default:
            return float3(0.0f);
    }
}

// Adds the light's diffuse and specular outgoing radiance towards `V`.
inline void nf_eval_area_light(NFAreaLight light, float3 P, float3 N, float3 V,
                               float3 diffuseColor, float3 f0, float roughness,
                               thread float3& diffuse, thread float3& specular) {
    float3 toLight = light.position.xyz - P;
    float d2 = dot(toLight, toLight);
    float d = sqrt(d2);
    float window = nf_range_window(d, light.position.w);
    if (window <= 0.0f) return;
    float3 L = toLight / max(d, 1e-4f);
    float NdotL = saturate(dot(N, L));
    if (NdotL <= 0.0f) return;
    // Do not let the point approximation blow up inside the emitter's size.
    float size = max(light.right.w, light.up.w);
    float3 E = nf_area_light_intensity(light, -L) * NdotL * window / max(d2, size * size + 1e-4f);
    diffuse += nf_diffuse_brdf(diffuseColor) * E;
    specular += nf_specular_brdf(N, V, L, f0, roughness) * E;
}

#endif // NF_AREA_LIGHTS_H
