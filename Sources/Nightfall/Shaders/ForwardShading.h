// ForwardShading.h — shading helpers shared by WaterPass and TransparentPass.
// Owner: forward group.
//
// Lighting goes through DeferredLightingPass's `lightingResources` argument
// buffer (LightingResources.h), bound by the pass as
// `constant NFLightingResources& lighting`, so water and glass are lit by the
// same lights, LTC integrals and shadow maps as the opaque scene:
//
//   fw_eval_local_lights   clustered area lights at a point: LTC diffuse and
//                          specular (AreaLights.h nf_ltc_surface +
//                          nf_eval_area_light_ltc), times shadow-map visibility
//                          (Shadows.h nf_area_light_visibility, tinted by glass).
//   fw_moon_visibility     moon cascades (Shadows.h nf_moon_visibility).
//   fw_moon_specular       moon glint with the moon's real angular size
//                          (AreaLights.h nf_eval_moon), shadowed.
//   fw_area_light_intensity  luminous intensity (cd) of a light towards a
//                          direction, for in-water scattering of pool lamps.
//
// Reflections are looked up in this order: screen-space march over the opaque
// scene (fw_ssr), then a ray into the BVH with cheap lighting at the hit
// (fw_trace_reflection), then sky + distant-city panorama (fw_sky_radiance).

#ifndef NF_FORWARD_SHADING_H
#define NF_FORWARD_SHADING_H

#include "Common.h"
#include "BRDF.h"
#include "Sky.h"
#include "AreaLights.h"
#include "Shadows.h"
#include "Clusters.h"
#include "RayTracing.h"
#include "ForwardFog.h"
#include "ForwardPanorama.h"

// MARK: - Geometry helpers

inline float3 fw_camera_forward(constant NFFrameUniforms& frame) {
    return -normalize(frame.invView[2].xyz);
}

// World position of the point at `uv` whose linear view depth is `linearDepth`.
inline float3 fw_world_from_linear(float2 uv, float linearDepth, constant NFFrameUniforms& frame) {
    float4 nearPoint = frame.invViewProjNoJitter * float4(nf_uv_to_ndc(uv), 1.0f, 1.0f);
    float3 dir = normalize(nearPoint.xyz / nearPoint.w - frame.cameraPosition.xyz);
    return frame.cameraPosition.xyz + dir * (linearDepth / max(dot(dir, fw_camera_forward(frame)), 1e-4f));
}

// Screen uv and linear depth of a world point (un-jittered). w <= 0 when behind the camera.
inline float3 fw_project(float3 P, constant NFFrameUniforms& frame) {
    float4 c = frame.viewProjNoJitter * float4(P, 1.0f);
    return float3(nf_ndc_to_uv(c.xy / c.w), c.w);
}

// Motion of a world point that is static in the world: current uv - previous uv.
inline float2 fw_static_velocity(float3 P, constant NFFrameUniforms& frame) {
    float4 c = frame.viewProjNoJitter * float4(P, 1.0f);
    float4 p = frame.prevViewProjNoJitter * float4(P, 1.0f);
    return nf_ndc_to_uv(c.xy / c.w) - nf_ndc_to_uv(p.xy / p.w);
}

// Velocity for a surface that shows a reflection. A mirror shows a virtual image
// that lies `hitDistance` behind the surface along the view ray, and that image is
// what the eye tracks. Blend towards its motion as reflection dominates.
inline float2 fw_reflection_velocity(float3 P, float3 V, float hitDistance, float reflectance, float2 surfaceVelocity,
                                     constant NFFrameUniforms& frame) {
    float3 virtualPoint = P - V * min(hitDistance, 1.0e4f);
    float w = smoothstep(0.25f, 0.7f, reflectance);
    return mix(surfaceVelocity, fw_static_velocity(virtualPoint, frame), w);
}

// Unpolarised Fresnel reflectance of a dielectric interface. `eta` = n_incident / n_transmitted.
// Returns 1 for total internal reflection.
inline float fw_fresnel_dielectric(float cosI, float eta) {
    cosI = saturate(cosI);
    float sin2T = eta * eta * (1.0f - cosI * cosI);
    if (sin2T >= 1.0f) return 1.0f;
    float cosT = sqrt(1.0f - sin2T);
    float rs = (eta * cosI - cosT) / (eta * cosI + cosT);
    float rp = (cosI - eta * cosT) / (cosI + eta * cosT);
    return 0.5f * (rs * rs + rp * rp);
}

// MARK: - Sky

// Radiance arriving from direction `dir` when nothing is hit: sky + distant city lights.
inline float3 fw_sky_radiance(texture2d<float> skyViewLUT, texture2d<float> panorama, float3 dir) {
    return nf_sample_sky(skyViewLUT, dir) + fw_distant_light_panorama(panorama, dir);
}

// MARK: - Lights (adapters)

// Clustered area lights at P, shadowed. `uv` and `linearDepth` locate the cluster;
// `noise` rotates the shadow filter per pixel (Shadows.h nf_shadow_noise).
// Adds outgoing radiance towards V: diffuse has `diffuseColor` applied, specular has Fresnel.
inline void fw_eval_local_lights(constant NFSceneResources& scene, constant NFLightingResources& lighting,
                                 float2 uv, float linearDepth, float3 P, float3 N, float3 V,
                                 float3 diffuseColor, float3 f0, float roughness, float noise,
                                 thread float3& diffuse, thread float3& specular) {
    NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_for(saturate(uv), linearDepth)];
    uint count = min(cluster.count, uint(NF_MAX_LIGHTS_PER_CLUSTER));
    if (count == 0u) return;
    NFLTCSurface s = nf_ltc_surface(lighting, P, N, V, diffuseColor, f0, roughness);
    uint lightCount = scene.uniforms->areaLightCount;
    for (uint i = 0; i < count; ++i) {
        uint li = lighting.clusterIndices[cluster.offset + i];
        if (li >= lightCount) continue;
        NFAreaLight light = scene.areaLights[li];
        NFLightSample ls = nf_eval_area_light_ltc(lighting, s, light);
        if (all(ls.diffuse + ls.specular <= 0.0f)) continue;
        float3 vis = nf_area_light_visibility(lighting, light, P, N, noise);
        diffuse += ls.diffuse * vis;
        specular += ls.specular * vis;
    }
}

// Moon visibility at P (cascaded shadow maps, tinted by glass). RGB in [0, 1].
inline float3 fw_moon_visibility(constant NFLightingResources& lighting, float3 P, float3 N, float linearDepth, float noise) {
    return nf_moon_visibility(lighting, P, N, linearDepth, noise);
}

// Moon specular at P with the moon's angular size, shadowed.
inline float3 fw_moon_specular(constant NFSceneResources& scene, constant NFLightingResources& lighting,
                               float3 P, float3 N, float3 V, float3 f0, float roughness, float linearDepth, float noise) {
    NFLightSample m = nf_eval_moon(*scene.uniforms, N, V, float3(0.0f), f0, max(roughness, 0.02f));
    if (all(m.specular <= 0.0f)) return 0.0f;
    return m.specular * fw_moon_visibility(lighting, P, N, linearDepth, noise);
}

// Luminous intensity (cd) of an area light towards unit direction `dir` (from the
// light): luminance times the emitter's projected area that way, with the spot cone.
inline float3 fw_area_light_intensity(NFAreaLight light, float3 dir) {
    float cosE = dot(dir, light.forward.xyz);
    bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u;
    float facing = twoSided ? abs(cosE) : saturate(cosE);
    float area;
    switch (light.shape) {
        case NFLightShapeRect: area = 4.0f * light.right.w * light.up.w * facing; break;
        case NFLightShapeDisk: area = NF_PI * light.right.w * light.right.w * facing; break;
        case NFLightShapeSpot: area = NF_PI * light.right.w * light.right.w * facing * nf_spot_cone(light, light.position.xyz + dir); break;
        case NFLightShapeTube: {
            float r = light.up.w;
            area = 4.0f * r * light.right.w * length(cross(dir, light.right.xyz)) + NF_PI * r * r;
            break;
        }
        default: area = NF_PI * light.right.w * light.right.w; break;
    }
    return light.luminance.rgb * area;
}

// MARK: - Reflections

struct FWReflectionInputs {
    texture2d<float> sceneColor;     // lit opaque scene (a copy taken before the pass draws)
    texture2d<float> linearDepth;    // linearDepthPyramid (opaque only), mip 0 used
    texture2d<float> skyViewLUT;
    texture2d<float> panorama;       // distantLightsPanorama
};

struct FWReflection {
    float3 radiance;
    float distance;                  // to the hit (1e4 for the sky)
};

// Screen-space reflection: march the ray in screen space (perspective-correct depth)
// against the opaque linear depth, refine by bisection. Returns confidence in [0, 1]
// (0 = no hit), the radiance (sceneColor at `lod`) and the hit distance.
inline float fw_ssr(FWReflectionInputs in, float3 P, float3 R, uint steps, float lod, float jitter,
                    constant NFFrameUniforms& frame, thread float3& radiance, thread float& hitDistance) {
    if (steps == 0u) return 0.0f;
    float maxDistance = 80.0f;
    // Keep the end point in front of the near plane.
    float3 fwd = fw_camera_forward(frame);
    float startDepth = dot(P - frame.cameraPosition.xyz, fwd);
    float rate = dot(R, fwd);
    if (rate < 0.0f) maxDistance = min(maxDistance, (startDepth - frame.cameraPosition.w * 2.0f) / -rate);
    if (maxDistance <= 0.05f) return 0.0f;
    float3 a = fw_project(P, frame);
    float3 b = fw_project(P + R * maxDistance, frame);
    if (a.z <= 0.0f || b.z <= 0.0f) return 0.0f;
    // Clip the screen segment to the viewport.
    float2 d = b.xy - a.xy;
    float tEnd = 1.0f;
    if (d.x > 0.0f) tEnd = min(tEnd, (1.0f - a.x) / d.x); else if (d.x < 0.0f) tEnd = min(tEnd, -a.x / d.x);
    if (d.y > 0.0f) tEnd = min(tEnd, (1.0f - a.y) / d.y); else if (d.y < 0.0f) tEnd = min(tEnd, -a.y / d.y);
    float invA = 1.0f / a.z, invB = 1.0f / b.z;
    float2 size = float2(in.linearDepth.get_width(), in.linearDepth.get_height());
    // At least one pixel per step.
    float pixels = length(d * tEnd * size);
    uint n = min(steps, uint(max(pixels, 1.0f)));
    float dt = tEnd / float(n);
    float tPrev = 0.0f;
    for (uint i = 1; i <= n; ++i) {
        // Steps are offset by a per-pixel jitter so banding turns into noise the temporal resolve removes.
        float t = min((float(i) - 1.0f + jitter) * dt, tEnd);
        float2 uv = a.xy + d * t;
        float rayDepth = 1.0f / mix(invA, invB, t);
        float sceneDepth = in.linearDepth.sample(nf_point_clamp, uv, level(0)).r;
        float thickness = max(0.15f, 0.03f * rayDepth) + abs(1.0f / mix(invA, invB, t + dt) - rayDepth);
        if (rayDepth > sceneDepth && rayDepth - sceneDepth < thickness && sceneDepth < NF_SKY_LINEAR_DEPTH * 0.5f) {
            // Bisection between the previous step and this one.
            float lo = tPrev, hi = t;
            for (uint k = 0; k < 5; ++k) {
                float m = 0.5f * (lo + hi);
                float2 uvm = a.xy + d * m;
                float rd = 1.0f / mix(invA, invB, m);
                float sd = in.linearDepth.sample(nf_point_clamp, uvm, level(0)).r;
                if (rd > sd) hi = m; else lo = m;
            }
            float2 hitUV = a.xy + d * hi;
            float hitDepth = 1.0f / mix(invA, invB, hi);
            radiance = in.sceneColor.sample(nf_linear_clamp, hitUV, level(lod)).rgb;
            hitDistance = length(fw_world_from_linear(hitUV, hitDepth, frame) - P);
            // Fade at the screen border and for rays heading back towards the camera
            // (their hits are seen from behind, which the screen does not hold).
            float2 edge = smoothstep(0.0f, 0.06f, hitUV) * smoothstep(0.0f, 0.06f, 1.0f - hitUV);
            return edge.x * edge.y * smoothstep(-0.6f, -0.2f, rate);
        }
        tPrev = t;
    }
    return 0.0f;
}

// Cheap lighting at a ray hit: emission, ambient, unshadowed moon, and the first
// area lights in range (diffuse only). Good enough for what a reflection shows.
inline float3 fw_shade_hit_cheap(constant NFSceneResources& scene, NFShadedHit h) {
    constant NFSceneUniforms& su = *scene.uniforms;
    float3 diffuseColor = h.surface.albedo * (1.0f - h.surface.metallic);
    float3 N = h.normal, P = h.geometry.position;
    float3 c = h.surface.emissive + diffuseColor * su.ambient.rgb * h.surface.occlusion;
    float NdotL = saturate(dot(N, su.moonDirection.xyz));
    c += diffuseColor * NF_INV_PI * su.moonColor.rgb * su.moonDirection.w * NdotL;
    float3 diffuse = 0.0f, specular = 0.0f;
    uint count = min(su.areaLightCount, 32u);
    for (uint i = 0; i < count; ++i) {
        nf_eval_area_light(scene.areaLights[i], P, N, N, diffuseColor, float3(0.0f), 1.0f, diffuse, specular);
    }
    return c + diffuse;
}

// Ray into the BVH. On a miss, the sky + panorama. Haze along the ray is applied.
inline FWReflection fw_trace_reflection(constant NFSceneResources& scene, FWReflectionInputs in, float3 P, float3 R,
                                        bool rayTrace) {
    FWReflection r;
    r.distance = 1.0e4f;
    if (rayTrace && nf_scene_has_ray_tracing(scene)) {
        // Beyond a few hundred metres the panorama and sky stand in (cheaper, and they hold the city).
        NFRayHit hit = nf_trace_closest(scene, P, R, 0.005f, 400.0f);
        if (hit.hit) {
            NFShadedHit h = nf_shade_hit(scene, hit, R, 2.0f);
            float3 c = fw_shade_hit_cheap(scene, h);
            float t = fw_height_fog_transmittance(P, h.geometry.position, *scene.uniforms);
            constant NFSceneUniforms& su = *scene.uniforms;
            r.radiance = c * t + (1.0f - t) * su.ambient.rgb * su.fogAlbedo.rgb;
            r.distance = hit.distance;
            return r;
        }
    }
    r.radiance = fw_sky_radiance(in.skyViewLUT, in.panorama, R);
    return r;
}

// Screen-space march steps for a pixel that reflects `reflectance` of the light. Where little
// is reflected (looking steeply down at water or glass) a coarse march is enough, and the
// full step count is kept for grazing views where the reflection is most of the picture.
inline uint fw_reflection_steps(float maxSteps, float reflectance) {
    if (maxSteps <= 0.0f) return 0u;
    return uint(max(maxSteps * saturate(reflectance * 8.0f), min(maxSteps, 8.0f)));
}

// Full chain: SSR, then BVH, then sky.
inline FWReflection fw_reflection(constant NFSceneResources& scene, FWReflectionInputs in, float3 P, float3 R,
                                  uint steps, float lod, bool rayTrace, float jitter, constant NFFrameUniforms& frame) {
    float3 ssr = 0.0f;
    float ssrDistance = 0.0f;
    float confidence = fw_ssr(in, P, R, steps, lod, jitter, frame, ssr, ssrDistance);
    if (confidence >= 0.999f) {
        FWReflection r;
        r.radiance = ssr;
        r.distance = ssrDistance;
        return r;
    }
    FWReflection fallback = fw_trace_reflection(scene, in, P, R, rayTrace);
    if (confidence > 0.0f) {
        fallback.radiance = mix(fallback.radiance, ssr, confidence);
        fallback.distance = mix(fallback.distance, ssrDistance, confidence);
    }
    return fallback;
}

#endif // NF_FORWARD_SHADING_H
