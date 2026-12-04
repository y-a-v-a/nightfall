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
//   fw_eval_specular_lights  specular only, skipping lights that cannot make a
//                          visible highlight on a smooth surface (water, glass).
//
// Reflections: ForwardReflectionsPass traces them once per frame, at half
// resolution, for the front-most water or glass surface. Shaders check
// fw_is_front and read them with fw_front_reflection; surfaces behind use sky +
// distant-city panorama (fw_sky_radiance).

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

struct FWReflection {
    float3 radiance;
    float distance;                  // to the hit (1e4 for the sky)
};

// MARK: - Front-most surface (ForwardReflections)

// Linear view depth of a fragment. In Metal the fragment's [[position]].w holds
// 1/w, not w, so invert it.
inline float fw_view_depth(float4 fragPosition) { return 1.0f / max(fragPosition.w, 1e-8f); }

// True when this fragment is the front-most water/glass surface at its pixel, the one
// ForwardReflections traced. The pre-pass draws the same triangles with the same vertex
// function, so the depths nearly match. Rasterising in another pipeline is not
// bit-exact, so allow 0.1% (1 cm at 10 m; surfaces behind are much further away).
inline bool fw_is_front(depth2d<float, access::read> frontDepth, float4 fragPosition) {
    float d = frontDepth.read(uint2(fragPosition.xy));
    return abs(d - fragPosition.z) <= fragPosition.z * 1e-3f;
}

// The traced reflection at this pixel. It was traced at reduced resolution (one ray
// per block of pixels), so upsample it: bilinear weights, lowered for samples at a
// different depth (another surface). If every neighbour disagrees in depth (a steep
// slope at a grazing angle), use plain bilinear rather than nothing. w < 0 means no
// traced sample at all.
// Valid region of the reduced-resolution reflection textures (`fw.reflAccum`,
// `fw.reflGuide`: render size / block, block 2 or 4, known from their allocated size).
inline float2 fw_reflection_valid(texture2d<float> accum, constant NFFrameUniforms& frame) {
    float block = round(frame.renderCapacity.x / float(accum.get_width()));
    return nf_render_valid(1.0f / max(block, 1.0f), frame);
}

// `valid`: the valid region of `accum`/`guide` this frame (fw_reflection_valid).
inline float4 fw_front_reflection(texture2d<float> accum, texture2d<float> guide, float2 pixel, float linearDepth,
                                  float2 invRenderSize, float2 valid) {
    float2 size = valid;
    float2 t = pixel * invRenderSize * size - 0.5f;
    float2 base = floor(t), f = t - base;
    float4 sum = 0.0f, plain = 0.0f;
    float wsum = 0.0f, psum = 0.0f;
    for (uint i = 0; i < 4; ++i) {
        float2 o = float2(i & 1u, i >> 1u);
        uint2 q = uint2(clamp(base + o, float2(0.0f), size - 1.0f));
        float g = guide.read(q).r;
        if (g <= 0.0f) continue;                       // no water or glass traced there
        float4 v = accum.read(q);
        float b = (o.x > 0.0f ? f.x : 1.0f - f.x) * (o.y > 0.0f ? f.y : 1.0f - f.y) + 1e-4f;
        float w = b * exp(-abs(g - linearDepth) / (0.05f * linearDepth + 0.02f));
        sum += v * w; wsum += w;
        plain += v * b; psum += b;
    }
    if (wsum > 1e-3f) return sum / wsum;
    return psum > 0.0f ? plain / psum : float4(0.0f, 0.0f, 0.0f, -1.0f);
}

// Specular from the clustered lights, skipping lights that cannot put a visible highlight
// on this smooth surface: the mirror direction must point within a few lobe widths of the
// light. Glass and water are smooth, so most lights fail this cheap test and never reach
// the LTC integral or the shadow lookup.
//
// `mirrorPixelAngle` > 0 says the surface is a flat mirror (a glass pane) seen with pixels
// that wide (rad). A flat mirror keeps angles, so a globe light in it is an exact round disc:
// Fresnel times the globe's own brightness, with an edge one pixel wide. The LTC integral
// would draw it as the 16-sided polygon it uses for the outline, which shows on a mirror.
// Pass 0 for rippled water, whose normal changes from pixel to pixel.
inline float3 fw_eval_specular_lights(constant NFSceneResources& scene, constant NFLightingResources& lighting,
                                      float2 uv, float linearDepth, float3 P, float3 N, float3 V,
                                      float3 f0, float roughness, float noise, float mirrorPixelAngle) {
    NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_for(saturate(uv), linearDepth)];
    uint count = min(cluster.count, uint(NF_MAX_LIGHTS_PER_CLUSTER));
    float3 specular = 0.0f;
    if (count == 0u) return specular;
    float3 R = reflect(-V, N);
    float alpha = roughness * roughness;
    uint lightCount = scene.uniforms->areaLightCount;
    bool built = false;
    NFLTCSurface s;
    for (uint i = 0; i < count; ++i) {
        uint li = lighting.clusterIndices[cluster.offset + i];
        if (li >= lightCount) continue;
        NFAreaLight light = scene.areaLights[li];
        float3 toLight = light.position.xyz - P;
        float d = length(toLight);
        float extent = max(light.right.w, light.up.w) + (light.shape == NFLightShapeTube ? light.right.w : 0.0f);
        float angularRadius = atan(extent / max(d, 1e-3f));
        float lobe = min(angularRadius + 3.0f * alpha + 0.03f, 1.5f);
        float cosToLight = dot(R, toLight / max(d, 1e-4f));
        if (cosToLight < cos(lobe)) continue;
        if (mirrorPixelAngle > 0.0f && light.shape == NFLightShapeSphere && 4.0f * alpha < angularRadius) {
            NFLightOutline shape;
            if (!nf_area_light_shape(light, P, shape)) continue;
            float sphereRadius = asin(min(light.right.w / max(d, 1e-3f), 1.0f));
            float edge = max(mirrorPixelAngle, 2.0f * alpha);
            float cover = saturate((sphereRadius - acos(min(cosToLight, 1.0f))) / edge + 0.5f);
            if (cover <= 0.0f) continue;
            float c = 1.0f - saturate(dot(N, V));
            float3 F = f0 + (1.0f - f0) * (c * c * c * c * c);
            specular += F * light.luminance.rgb * (shape.attenuation * cover)
                      * nf_area_light_visibility(lighting, light, P, N, noise);
            continue;
        }
        if (!built) { s = nf_ltc_surface(lighting, P, N, V, float3(0.0f), f0, roughness); built = true; }
        NFLightSample ls = nf_eval_area_light_ltc(lighting, s, light);
        if (all(ls.specular <= 0.0f)) continue;
        specular += ls.specular * nf_area_light_visibility(lighting, light, P, N, noise);
    }
    return specular;
}

#endif // NF_FORWARD_SHADING_H
