// FogLights.h — adapter between VolumetricFogPass and the headers owned by
// other passes: Clusters.h (LightClusterPass), Shadows.h (ShadowPass) and
// AreaLights.h (DeferredLightingPass). Owner: VolumetricFogPass.
//
// Every call the fog makes into those headers goes through the five
// functions below, so when their owners change signatures or behaviour only
// this file needs to follow. What the fog expects from them:
//
//   fog_cluster_lights      the cluster (Clusters.h nf_cluster_for) containing a
//                           point at screen uv and linear view depth, and its
//                           offset/count into lightClusterIndices. The fog
//                           grid reaches 160 m and clusters reach 2 km, so
//                           every froxel has a cluster.
//   fog_moon_visibility     Shadows.h nf_directional_shadow at a point in the
//                           air. The fog passes the light direction as the
//                           "normal" (no normal bias in a medium). Returns 1
//                           while the shadow data says shadows are disabled.
//   fog_local_visibility    Shadows.h nf_local_light_shadow for lights with a
//                           shadowIndex >= 0. While ShadowPass is a stub (no
//                           light has a shadow index) and
//                           settings.volumetrics.rayTracedShadowFallback is on,
//                           lights that ask for shadows (NFLightFlagShadowCached
//                           or ...Dynamic) get a ray-traced visibility instead,
//                           so light shafts can be judged before the merge.
//   fog_light_intensity     AreaLights.h nf_area_light_intensity: luminous
//                           intensity (cd) of a light towards a direction.
//   fog_light_range_window  AreaLights.h nf_range_window.

#ifndef NF_FOG_LIGHTS_H
#define NF_FOG_LIGHTS_H

#include "Clusters.h"
#include "Shadows.h"
#include "AreaLights.h"
#include "RayTracing.h"

// Offset (x) and count (y) of the lights listed for the cluster at uv / depth.
inline uint2 fog_cluster_lights(device const NFClusterEntry* grid, float2 uv, float linearDepth) {
    NFClusterEntry e = grid[nf_cluster_for(saturate(uv), linearDepth)];
    return uint2(e.offset, min(e.count, uint(NF_MAX_LIGHTS_PER_CLUSTER)));
}

inline float fog_moon_visibility(depth2d_array<float> cascades, constant NFShadowData& data,
                                 float3 worldPosition, float3 toLight, float linearDepth, float noise) {
    if (data.params.w == 0.0f || data.cascadeCount == 0u) return 1.0f;
    return nf_directional_shadow(cascades, data, worldPosition, toLight, linearDepth, noise);
}

inline float fog_local_visibility(NFAreaLight light, depth2d<float> atlas, device const NFLocalShadow* shadows,
                                  constant NFSceneResources& scene, float3 worldPosition, float3 toLight,
                                  float distance, float noise, bool rayTracedFallback) {
    if (light.shadowIndex >= 0) {
        return nf_local_light_shadow(atlas, shadows, light.shadowIndex, worldPosition, toLight, noise);
    }
    bool wantsShadow = (light.flags & (NFLightFlagShadowCached | NFLightFlagShadowDynamic)) != 0u;
    if (rayTracedFallback && wantsShadow && nf_scene_has_ray_tracing(scene)) {
        float size = max(light.right.w, light.up.w);
        float tMax = distance - size * 1.5f - 0.02f;
        if (tMax <= 0.02f) return 1.0f;
        return nf_trace_occluded(scene, worldPosition, toLight, 0.02f, tMax) ? 0.0f : 1.0f;
    }
    return 1.0f;
}

// Luminous intensity (cd) of the light towards `lightToPoint` (unit, from the
// light to the point). Point-light approximation. (Kept here because
// AreaLights.h no longer provides nf_area_light_intensity.)
inline float3 fog_light_intensity(NFAreaLight light, float3 lightToPoint) {
    float3 lum = light.luminance.rgb;
    float cosE = dot(lightToPoint, light.forward.xyz);
    if ((light.flags & NFLightFlagTwoSided) != 0u) cosE = abs(cosE);
    switch (light.shape) {
        case NFLightShapeRect: return lum * (4.0f * light.right.w * light.up.w) * saturate(cosE);
        case NFLightShapeDisk: return lum * (NF_PI * light.right.w * light.right.w) * saturate(cosE);
        case NFLightShapeTube: {
            float r = light.up.w;
            return lum * (2.0f * r * 2.0f * light.right.w + NF_PI * r * r);
        }
        case NFLightShapeSphere: return lum * (NF_PI * light.right.w * light.right.w);
        case NFLightShapeSpot: {
            float r = light.right.w;
            float cone = smoothstep(light.forward.w, light.luminance.w, cosE);
            return lum * (NF_PI * r * r) * saturate(cosE) * cone;
        }
        default: return float3(0.0f);
    }
}

inline float fog_light_range_window(float distance, float range) {
    return nf_range_window(distance, range);
}

#endif // NF_FOG_LIGHTS_H
