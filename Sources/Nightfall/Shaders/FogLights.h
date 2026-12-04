// FogLights.h — adapter between VolumetricFogPass and the headers owned by
// other passes: Clusters.h (LightClusterPass), Shadows.h (ShadowPass) and
// AreaLights.h (DeferredLightingPass). Owner: VolumetricFogPass.
//
// Every call the fog makes into those headers goes through the functions
// below, so when their owners change signatures or behaviour only this file
// needs to follow. The fog binds `frame.buffer(.lightingResources)` as
// `constant NFLightingResources&` (LightingResources.h), the same argument
// buffer forward passes use, so cluster lists and shadow maps always match
// what DeferredLightingPass lit the surfaces with.
//
//   fog_cluster_lights      offset (x) and count (y) into lighting.clusterIndices
//                           of the cluster (Clusters.h nf_cluster_for) holding a
//                           point at screen uv and linear view depth. The fog
//                           grid ends well inside the cluster range, so every
//                           froxel has a cluster.
//   fog_moon_visibility     Shadows.h nf_moon_visibility_fast: one comparison tap
//                           in the moon cascades, tinted by coloured glass. RGB.
//   fog_local_visibility    Shadows.h nf_area_light_visibility_fast for lights
//                           with a shadow map (shadowIndex >= 0). Lights that ask
//                           for shadows but have no map can, when
//                           settings.volumetrics.rayTracedShadowFallback is on,
//                           get one occlusion ray instead (slow: off by default
//                           now that ShadowPass renders real maps).
//   fog_light_illuminance   AreaLights.h nf_area_light_illuminance: light arriving
//                           at a point in the air (lux x colour), with the range
//                           window and spot cone, and the direction to the light.

#ifndef NF_FOG_LIGHTS_H
#define NF_FOG_LIGHTS_H

#include "Clusters.h"
#include "Shadows.h"
#include "AreaLights.h"
#include "RayTracing.h"

inline uint2 fog_cluster_lights(constant NFLightingResources& lighting, float2 uv, float linearDepth) {
    NFClusterEntry e = lighting.clusterGrid[nf_cluster_for(saturate(uv), linearDepth)];
    return uint2(e.offset, min(e.count, uint(NF_MAX_LIGHTS_PER_CLUSTER)));
}

inline float3 fog_moon_visibility(constant NFLightingResources& lighting, float3 worldPosition) {
    return nf_moon_visibility_fast(lighting, worldPosition);
}

inline float3 fog_local_visibility(constant NFLightingResources& lighting, NFAreaLight light,
                                   constant NFSceneResources& scene, float3 worldPosition, float3 toLight,
                                   float distance, bool rayTracedFallback) {
    if (light.shadowIndex >= 0) {
        return nf_area_light_visibility_fast(lighting, light, worldPosition);
    }
    bool wantsShadow = (light.flags & (NFLightFlagShadowCached | NFLightFlagShadowDynamic)) != 0u;
    if (rayTracedFallback && wantsShadow && nf_scene_has_ray_tracing(scene)) {
        float size = max(light.right.w, light.up.w);
        float tMax = distance - size * 1.5f - 0.02f;
        if (tMax <= 0.02f) return float3(1.0f);
        return nf_trace_occluded(scene, worldPosition, toLight, 0.02f, tMax) ? float3(0.0f) : float3(1.0f);
    }
    return float3(1.0f);
}

inline float3 fog_light_illuminance(NFAreaLight light, float3 worldPosition, thread float3& toLight) {
    return nf_area_light_illuminance(light, worldPosition, toLight);
}

#endif // NF_FOG_LIGHTS_H
