// HitLighting.h — tracing secondary rays and lighting what they hit, cheaply.
// Owner: ray tracing group (DiffuseGIPass, ReflectionPass). Meant to be reused
// by WaterPass and TransparentPass to trace a reflection ray and light its hit.
//
// What a hit returns (outgoing radiance towards the ray origin):
//   emission                       (emissive geometry, clamped; see below)
// + diffuse albedo / pi * ( one direct-light sample with one shadow ray: the
//                           moon, the sun and the area lights (via RIS) compete
//                           in a single importance-weighted selection
//                         + further bounces from the irradiance cache )
// [+ a cheap specular term from the cache, for reflection rays]
//
// Area lights and double counting:
//   Area lights are not geometry, so rays never hit them. DeferredLightingPass
//   accounts for them at the primary surface (diffuse and specular), and here
//   they are sampled explicitly at every ray hit (next-event estimation). So
//   a GI ray never adds an area light's emission, and the direct pass is never
//   counted twice. Emissive *geometry* (lamp globes, luminous ceilings, lit
//   windows, the city) is not lit by the direct pass, so rays return its
//   emission. One exception keeps a lamp from counting twice: emissive geometry
//   inside an area light's emitter volume (the visible bulb of a fixture that
//   also has an AreaLight) is treated as part of that light and returns no
//   emission (rt_emission_counts).
//
// Glass (alpha mode blend) is skipped by rays: it multiplies the throughput by
// its transmission tint, up to RT_MAX_GLASS_LAYERS layers.

#ifndef NF_HIT_LIGHTING_H
#define NF_HIT_LIGHTING_H

#include "RayTracing.h"
#include "BRDF.h"
#include "Sky.h"
#include "IrradianceCache.h"
#include "RTSampling.h"
#include "Shadows.h"

#define RT_MAX_GLASS_LAYERS 3
#define RT_RIS_CANDIDATES 8u
#define RT_EMITTER_CHECK_LIMIT 64u

// Everything a hit needs besides the scene. Fill it in a kernel from bound resources.
struct RTLightingContext {
    device const RTCacheProbe* probes;
    device const half2* cacheVisibility;
    constant RTCacheParams* cacheParams;
    texture2d<float> skyLUT;
    bool hasCache;
    bool hasSkyLUT;
    bool hasGlass;          // closest-hit rays see glass panes (slower: one trace per pane)
    float emissiveClamp;    // emitted luminance a ray may return (nits)
    // Shadow maps (DeferredLightingPass's argument buffer). When they cover a
    // hit, light visibility comes from them instead of a shadow ray.
    constant NFLightingResources* lighting;
    bool hasShadowMaps;
};

// MARK: - Sky

// Sky radiance along `dir`: skyViewLUT through Sky.h when SkyPass has
// registered it, otherwise a local gradient from the environment's sky glow.
// The planet's disc (Environment.planet) is added where the ray points at it (Sky.h); the sun is
// not: the directional light already accounts for it at every surface.
inline float3 rt_sky_radiance(constant NFSceneResources& scene, RTLightingContext ctx, float3 dir) {
    constant NFSceneUniforms& su = *scene.uniforms;
    float3 planet = nf_sky_planet_disc(su, dir);
    if (ctx.hasSkyLUT) return nf_sample_sky(ctx.skyLUT, dir) + planet;
    float e = max(dir.y, 0.0f);
    float3 glow = su.skyGlow.rgb * pow(1.0f - e, max(su.skyGlow.w, 1.0f));
    return (dir.y >= 0.0f ? glow + su.ambient.rgb : su.skyGlow.rgb * 0.3f) + planet;
}

// MARK: - Tracing through glass

inline bool rt_hit_is_glass(constant NFSceneResources& scene, NFRayHit h, thread float3& tint) {
    NFInstance inst = scene.instances[h.instanceIndex];
    uint mi = scene.instanceMaterials[inst.materialOffset + h.geometryIndex];
    NFMaterial m = scene.materials[mi];
    if (m.alphaMode != NFAlphaModeBlend) return false;
    // Transmission tint times amount, minus two Fresnel reflections at normal incidence.
    tint = mix(float3(1.0f - m.baseColor.a), m.transmission.rgb, m.transmission.a) * 0.92f;
    return true;
}

// Closest hit, ignoring glass entirely: glass geometry is non-opaque in the
// acceleration structure and culled here, so this is one traversal no matter
// how many panes the ray crosses (their tint is not applied). Alpha-tested
// cutouts are hit where their alpha passes (a second, short query over the
// cutout instances only, when the scene has any; RayTracing.h). Pass
// NF_RT_MASK_ALL | NF_RT_MASK_SHADOW_RAY for a shadow query.
inline NFRayHit rt_trace_opaque(constant NFSceneResources& scene, float3 origin, float3 dir, float tMin, float tMax,
                                uint mask = NF_RT_MASK_ALL) {
    NFRayHit r;
    r.hit = false;
    r.distance = tMax;
    r.instanceIndex = 0; r.geometryIndex = 0; r.primitiveIndex = 0;
    r.barycentrics = float2(0.0f);
    r.frontFacing = true;
    if (!nf_scene_has_ray_tracing(scene)) return r;
    ray ry(origin, dir, tMin, tMax);
    intersector<triangle_data, instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.set_opacity_cull_mode(opacity_cull_mode::non_opaque);
    auto result = isect.intersect(ry, scene.accelerationStructure, nf_rt_fast_mask(mask));
    if (result.type == intersection_type::triangle) {
        r.hit = true;
        r.distance = result.distance;
        r.instanceIndex = result.instance_id;
        r.geometryIndex = result.geometry_id;
        r.primitiveIndex = result.primitive_id;
        r.barycentrics = result.triangle_barycentric_coord;
        r.frontFacing = result.triangle_front_facing;
    }
    if (nf_rt_trace_cutouts(scene, mask)) nf_trace_cutouts_closest(scene, origin, dir, tMin, r.distance, false, r, mask);
    return r;
}

// Closest opaque hit; glass in front multiplies `transmittance`. Re-traces
// once per pane (the first RT_MAX_GLASS_LAYERS + 1 panes are tinted): use
// only where glass matters (mirror-like reflections). Past that many panes one
// last trace that skips glass entirely finds the opaque surface behind them
// (further panes are not tinted); the ray is never reported as a miss while
// opaque geometry lies behind the glass.
inline NFRayHit rt_trace_scene(constant NFSceneResources& scene, float3 origin, float3 dir, float tMin, float tMax,
                               thread float3& transmittance, uint mask = NF_RT_MASK_ALL) {
    transmittance = 1.0f;
    float t0 = tMin;
    NFRayHit h;
    for (int i = 0; i <= RT_MAX_GLASS_LAYERS; ++i) {
        h = nf_trace_closest(scene, origin, dir, t0, tMax, mask);
        float3 tint;
        if (!h.hit || !rt_hit_is_glass(scene, h, tint)) return h;
        transmittance *= tint;
        t0 = h.distance + 1e-3f;
    }
    return rt_trace_opaque(scene, origin, dir, t0, tMax, mask);
}

// Any-hit shadow query with the smallest intersector: no triangle data (the
// hit position and barycentrics are not needed), opaque, triangles only.
// Glass is culled (non-opaque): light passes through windows untinted.
// Alpha-tested cutouts block where their alpha passes (second query, as above).
// Instances that cast no shadow do not block.
inline bool rt_occluded(constant NFSceneResources& scene, float3 origin, float3 dir, float tMax) {
    if (!nf_scene_has_ray_tracing(scene)) return false;
    const uint mask = NF_RT_MASK_ALL | NF_RT_MASK_SHADOW_RAY;
    ray ry(origin, dir, 0.0f, tMax);
    intersector<instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.set_opacity_cull_mode(opacity_cull_mode::non_opaque);
    isect.accept_any_intersection(true);
    if (isect.intersect(ry, scene.accelerationStructure, nf_rt_fast_mask(mask)).type != intersection_type::none) return true;
    return nf_rt_trace_cutouts(scene, mask) && nf_trace_cutouts_occluded(scene, origin, dir, 0.0f, tMax, false, mask);
}

// Transmittance along a segment (0 when an opaque surface blocks it).
// Without glass in the scene this is a single any-hit query. A shadow query:
// instances that cast no shadow neither block nor tint.
inline float3 rt_visibility(constant NFSceneResources& scene, bool hasGlass, float3 origin, float3 dir, float tMax) {
    if (!hasGlass) return rt_occluded(scene, origin, dir, tMax) ? float3(0.0f) : float3(1.0f);
    float3 transmittance;
    NFRayHit h = rt_trace_scene(scene, origin, dir, 0.0f, tMax, transmittance, NF_RT_MASK_ALL | NF_RT_MASK_SHADOW_RAY);
    return h.hit ? float3(0.0f) : transmittance;
}

// MARK: - Lights

inline float rt_light_window(float distance, float range) {
    float x = distance / max(range, 1e-3f);
    float x2 = x * x;
    float w = saturate(1.0f - x2 * x2);
    return w * w;
}

inline float rt_light_extent(NFAreaLight l) {
    return l.shape == NFLightShapeTube ? l.right.w + l.up.w : max(l.right.w, l.up.w);
}

// Emission factor of the light's surface towards a direction leaving it (`out`, unit).
inline float rt_light_emission_cos(NFAreaLight l, float3 out) {
    if (l.shape == NFLightShapeSphere || l.shape == NFLightShapeTube) return 1.0f;
    float c = dot(out, l.forward.xyz);
    if ((l.flags & NFLightFlagTwoSided) != 0u) c = abs(c);
    c = saturate(c);
    if (l.shape == NFLightShapeSpot) c *= smoothstep(l.forward.w, l.luminance.w, dot(out, l.forward.xyz));
    return c;
}

// Projected emitting area (m^2) seen along `out` (the cosine is applied separately for flat shapes).
inline float rt_light_area(NFAreaLight l, float3 out) {
    switch (l.shape) {
        case NFLightShapeRect: return 4.0f * l.right.w * l.up.w;
        case NFLightShapeTube: {
            float s = sqrt(saturate(1.0f - dot(out, l.right.xyz) * dot(out, l.right.xyz)));
            return 2.0f * l.up.w * 2.0f * l.right.w * s + NF_PI * l.up.w * l.up.w;
        }
        default: return NF_PI * l.right.w * l.right.w;   // disk, spot, sphere (projected disc)
    }
}

// Cheap unshadowed importance of a light for a receiver (luminance of irradiance, point approximation).
inline float rt_light_target(NFAreaLight l, float3 P, float3 N) {
    float3 toL = l.position.xyz - P;
    float d2 = max(dot(toL, toL), 1e-6f);
    float d = sqrt(d2);
    float window = rt_light_window(d, l.position.w);
    if (window <= 0.0f) return 0.0f;
    float3 L = toL / d;
    float ext = rt_light_extent(l);
    float cosR = saturate((dot(N, L) * d + ext) / (d + ext));   // lights straddling the horizon still count
    float cosE = l.shape == NFLightShapeSphere || l.shape == NFLightShapeTube ? 1.0f
               : saturate((rt_light_emission_cos(l, -L) * d + ext) / (d + ext));
    float I = nf_luminance(l.luminance.rgb) * rt_light_area(l, -L) * cosE;
    return I * cosR * window / max(d2, ext * ext);
}

// A point on the light's surface for a receiver at P.
inline float3 rt_light_sample_point(NFAreaLight l, float3 P, float2 u) {
    float3 c = l.position.xyz;
    switch (l.shape) {
        case NFLightShapeRect:
            return c + l.right.xyz * (l.right.w * (2.0f * u.x - 1.0f)) + l.up.xyz * (l.up.w * (2.0f * u.y - 1.0f));
        case NFLightShapeTube:
            return c + l.right.xyz * (l.right.w * (2.0f * u.x - 1.0f));
        case NFLightShapeSphere: {
            // A point on the disc facing the receiver.
            float3 w = normalize(P - c);
            float3 t, b;
            nf_basis(w, t, b);
            float r = l.right.w * sqrt(u.x), phi = 2.0f * NF_PI * u.y;
            return c + w * l.right.w * 0.5f + (t * cos(phi) + b * sin(phi)) * r;
        }
        default: {   // disk, spot
            float r = l.right.w * sqrt(u.x), phi = 2.0f * NF_PI * u.y;
            return c + (l.right.xyz * cos(phi) + l.up.xyz * sin(phi)) * r;
        }
    }
}

// Chooses one area light by resampled importance sampling (RIS) over up to
// RT_RIS_CANDIDATES candidates and samples a point on it. Returns the
// unshadowed irradiance divided by the selection probability (so the caller
// multiplies it by visibility only), plus the direction and distance to trace.
inline float3 rt_sample_area_light(constant NFSceneResources& scene, float3 P, float3 N, float2 u, uint seed,
                                   thread float3& L, thread float& dist, thread uint& lightIndex) {
    constant NFSceneUniforms& su = *scene.uniforms;
    uint count = su.areaLightCount;
    dist = 0.0f;
    if (count == 0u) return float3(0.0f);
    uint M = min(count, RT_RIS_CANDIDATES);
    float wSum = 0.0f;
    float wSel = 0.0f;
    uint sel = 0u;
    float pick = u.x;
    for (uint i = 0; i < M; ++i) {
        uint idx = count <= RT_RIS_CANDIDATES ? i : min(uint(nf_random(seed + i * 747796405u) * float(count)), count - 1u);
        float w = rt_light_target(scene.areaLights[idx], P, N);
        wSum += w;
        // Streaming reservoir: keep candidate i with probability w / wSum.
        if (w > 0.0f && pick * wSum < w) { sel = idx; wSel = w; pick = pick * wSum / w; }
        else if (w > 0.0f) { pick = (pick * wSum - w) / (wSum - w); }
        pick = saturate(pick);
    }
    if (wSel <= 0.0f) return float3(0.0f);
    // RIS weight: (sum of w / M) / target, with w = target / sourcePdf.
    float risWeight = wSum / wSel;
    if (count > RT_RIS_CANDIDATES) risWeight *= float(count) / float(M);

    lightIndex = sel;
    NFAreaLight l = scene.areaLights[sel];
    float2 u2 = float2(fract(u.y + 0.5f * nf_random(seed ^ 0x68bc21ebu)), nf_random(seed ^ 0x2c1b3c6du));
    float3 X = rt_light_sample_point(l, P, u2);
    float3 toX = X - P;
    float d2 = max(dot(toX, toX), 1e-8f);
    float d = sqrt(d2);
    L = toX / d;
    float cosR = dot(N, L);
    if (cosR <= 0.0f) return float3(0.0f);
    float cosE = rt_light_emission_cos(l, -L);
    float window = rt_light_window(length(l.position.xyz - P), l.position.w);
    float3 Le = l.luminance.rgb;
    if (l.textureIndex >= 0 && l.shape == NFLightShapeRect) {
        float3 local = X - l.position.xyz;
        float2 luv = float2(dot(local, l.right.xyz) / l.right.w, -dot(local, l.up.xyz) / l.up.w) * 0.5f + 0.5f;
        Le *= nf_sample_scene_texture_level(scene, l.textureIndex, luv, 3.0f, float4(1.0f)).rgb;
    }
    float3 E = Le * (cosE * rt_light_area(l, -L) * cosR * window / d2);
    // A receiver can never get more than pi * L from an emitter (fully covered hemisphere).
    E = min(E, Le * (NF_PI * cosR));
    dist = d * 0.999f;
    return E * risWeight;
}

// Irradiance from the directional light (sun or moon, su.directionalLight) at
// P, with its own shadow ray.
inline float3 rt_directional_irradiance(constant NFSceneResources& scene, bool hasGlass, float3 P, float3 N) {
    constant NFSceneUniforms& su = *scene.uniforms;
    float3 E = 0.0f;
    float3 Ld = su.directionalLight.xyz;
    float c = dot(N, Ld);
    if (c > 0.0f && su.directionalLight.w > 0.0f) {
        E += su.directionalColor.rgb * su.directionalLight.w * c * rt_visibility(scene, hasGlass, P, Ld, 1.0e4f);
    }
    return E;
}

// One light sample for a receiver: the directional light (sun or moon) and
// the area lights compete in one selection (the area lights through the RIS
// above), so a hit needs a single shadow ray. Returns unshadowed irradiance
// divided by the selection probability; trace L for `dist` and multiply by
// visibility. `source`: which light was chosen (RT_LIGHT_DIRECTIONAL or an
// area light index).
#define RT_LIGHT_NONE (-1)
#define RT_LIGHT_DIRECTIONAL (-2)
inline float3 rt_sample_direct(constant NFSceneResources& scene, float3 P, float3 N, float2 u, uint seed,
                               thread float3& L, thread float& dist, thread int& source) {
    source = RT_LIGHT_NONE;
    constant NFSceneUniforms& su = *scene.uniforms;
    float3 Ed = 0.0f;
    float cd = dot(N, su.directionalLight.xyz);
    if (cd > 0.0f && su.directionalLight.w > 0.0f) Ed = su.directionalColor.rgb * su.directionalLight.w * cd;
    float td = nf_luminance(Ed);

    float3 La;
    float da;
    uint ai = 0u;
    float3 Ea = rt_sample_area_light(scene, P, N, u, seed, La, da, ai);   // already divided by its RIS pdf
    float ta = nf_luminance(Ea);
    float total = td + ta;
    if (total <= 0.0f) { dist = 0.0f; return float3(0.0f); }
    float x = nf_random(seed ^ 0x3c6ef372u) * total;
    if (x < td) { L = su.directionalLight.xyz; dist = 1.0e4f; source = RT_LIGHT_DIRECTIONAL; return Ed * (total / td); }
    L = La; dist = da; source = int(ai);
    return Ea * (total / ta);
}

// True when a shadow map covers this light at P (then rt_map_visibility is
// valid and no shadow ray is needed). Shadowed area lights cover every point
// they can light; the directional light only inside its cascades.
inline bool rt_map_covers(constant NFSceneResources& scene, RTLightingContext ctx, int source, float3 P) {
    if (!ctx.hasShadowMaps || source == RT_LIGHT_NONE) return false;
    constant NFLightingResources& R = *ctx.lighting;
    if ((R.flags & NFLightingFlagShadows) == 0u) return false;
    if (source == RT_LIGHT_DIRECTIONAL) {
        constant NFShadowData& data = *R.shadowData;
        uint c; float blend;
        return data.params.w != 0.0f && data.cascadeCount > 0u && nf_select_cascade(data, P, c, blend);
    }
    return scene.areaLights[source].shadowIndex >= 0;
}

inline float3 rt_map_visibility(constant NFSceneResources& scene, RTLightingContext ctx, int source, float3 P) {
    if (source == RT_LIGHT_DIRECTIONAL) return nf_moon_visibility_fast(*ctx.lighting, P);
    return nf_area_light_visibility_fast(*ctx.lighting, scene.areaLights[source], P);
}

// False when P lies inside an area light's emitter volume: that emissive
// geometry is the light's visible bulb, already accounted for by the light.
inline bool rt_emission_counts(constant NFSceneResources& scene, float3 P) {
    uint count = min(scene.uniforms->areaLightCount, RT_EMITTER_CHECK_LIMIT);
    for (uint i = 0; i < count; ++i) {
        NFAreaLight l = scene.areaLights[i];
        float ext = rt_light_extent(l);
        float3 d = P - l.position.xyz;
        if (dot(d, d) < (ext * 1.5f + 0.05f) * (ext * 1.5f + 0.05f)) return false;
    }
    return true;
}

// True when the ray from P along dir can only reach the sky: P is above the highest point of
// any geometry (NFSceneUniforms.sceneExtent) and the ray does not go down.
inline bool rt_beyond_scene_top(constant NFSceneResources& scene, float3 P, float3 dir) {
    float4 e = scene.uniforms->sceneExtent;
    return e.y > 0.0f && dir.y >= 0.0f && P.y > e.x;
}

// MARK: - Lighting a hit

// The simplified material rays see: Lambert, with a metal's colour folded in
// at a quarter strength (metals reflect, they do not scatter diffusely, but a
// little of their glossy light reaches GI). Used by real-time and reference.
inline float3 rt_simplified_diffuse(float3 albedo, float metallic) {
    float3 f0 = mix(float3(0.04f), albedo, metallic);
    return albedo * (1.0f - metallic) + f0 * metallic * 0.25f;
}

// Shadow-ray Russian roulette: samples at least this fraction of the local
// bounce light are always traced; dimmer ones with probability >= the minimum.
#define RT_SHADOW_RR_RATIO 0.5f
#define RT_SHADOW_RR_MIN 0.15f

#define RT_SHADE_SPECULAR (1u << 0)   // add a cheap specular term (reflection rays)
#define RT_SHADE_NO_EMISSION (1u << 1)

struct RTHitResult {
    float3 radiance;        // outgoing radiance towards the ray origin (nits)
    float3 position;
    float3 normal;          // shading normal facing the ray
    float3 geometricNormal; // facing the ray
    bool backFace;          // the ray hit the back of single-sided geometry
};

// Lights a BVH hit. `u` are two random numbers for light sampling, `seed` a hash.
inline RTHitResult rt_shade_hit(constant NFSceneResources& scene, RTLightingContext ctx, NFRayHit h,
                                float3 origin, float3 dir, float2 u, uint seed, uint flags) {
    RTHitResult r;
    float lod = clamp(log2(1.0f + h.distance * 0.5f), 0.0f, 6.0f);
    NFShadedHit s = nf_shade_hit(scene, h, dir, lod);
    float3 P = s.geometry.position;
    float3 Ng = s.geometry.geometricNormal;
    NFMaterial m = scene.materials[s.geometry.materialIndex];
    bool doubleSided = (m.flags & NFMaterialFlagDoubleSided) != 0u;
    r.backFace = !doubleSided && dot(Ng, dir) > 0.0f;
    if (dot(Ng, dir) > 0.0f) Ng = -Ng;
    float3 N = s.normal;
    if (dot(N, Ng) < 0.0f) N = Ng;     // keep the shading normal on the visible side
    r.position = P;
    r.normal = N;
    r.geometricNormal = Ng;

    float3 Le = s.surface.emissive;
    if ((flags & RT_SHADE_NO_EMISSION) != 0u || r.backFace) Le = 0.0f;
    if (any(Le > 0.0f)) {
        Le = rt_emission_counts(scene, P) ? rt_clamp_luminance(Le, ctx.emissiveClamp) : float3(0.0f);
    }
    if (s.surface.shadingModel == NFShadingModelUnlitEmissive || r.backFace) {
        r.radiance = Le;
        return r;
    }

    float3 V = -dir;
    float3 Pb = P + Ng * (2e-3f + h.distance * 2e-4f);
    float3 albedo = s.surface.albedo;
    float metallic = s.surface.metallic;
    float3 f0 = mix(float3(0.04f), albedo, metallic);
    float3 diffuseColor = rt_simplified_diffuse(albedo, metallic);

    float3 Ec;
    bool cached = ctx.hasCache && rt_cache_irradiance(ctx.probes, ctx.cacheVisibility, *ctx.cacheParams, P, N, V, Ec);
    if (!cached) Ec = scene.uniforms->ambient.rgb * NF_PI;
    float3 Ll;
    float ld;
    int source;
    float3 E = rt_sample_direct(scene, Pb, N, u, seed, Ll, ld, source);
    if (any(E > 0.0f) && rt_map_covers(scene, ctx, source, Pb)) {
        // A shadow map lookup instead of a second traversal (tinted by glass casters).
        // The directional light's lookup moves towards the light by Shadows.rayHitBias (see there).
        float3 Pm = source == RT_LIGHT_DIRECTIONAL ? Pb + Ll * ctx.lighting->shadowData->rayHitBias : Pb;
        E *= rt_map_visibility(scene, ctx, source, Pm);
    } else if (any(E > 0.0f)) {
        // Shadow rays always skip glass (one any-hit query; panes are not tinted).
        // A shadow ray is a second traversal. When the light sample is dim next
        // to the bounce light already here, trace it only with probability p and
        // divide by p (Russian roulette: same average, a little more noise).
        float p = saturate(nf_luminance(E) / max(RT_SHADOW_RR_RATIO * nf_luminance(Ec), 1e-6f));
        p = max(p, RT_SHADOW_RR_MIN);
        if (nf_random(seed ^ 0x9e3779b9u) < p) {
            E *= rt_visibility(scene, false, Pb, Ll, ld) / p;
        } else {
            E = 0.0f;
        }
    }
    // Regolith (BRDF.h): the direct sample through its lobe towards the sampled light; the
    // cached bounce light as Lambert (its hemispherical-directional reflectance is its albedo
    // within 4 %), and no specular.
    bool regolith = s.surface.shadingModel == NFShadingModelRegolith;
    if (regolith && any(E > 0.0f)) E *= nf_regolith_factor(N, Ll, V);
    E += Ec;
    float3 radiance = Le + diffuseColor * NF_INV_PI * E * s.surface.occlusion;

    if ((flags & RT_SHADE_SPECULAR) != 0u && !regolith) {
        float NdotV = saturate(dot(N, V));
        float3 R = reflect(dir, N);
        float3 Ls;
        bool ok = ctx.hasCache && rt_cache_radiance(ctx.probes, ctx.cacheVisibility, *ctx.cacheParams, P, N, V, R, Ls);
        if (!ok) Ls = scene.uniforms->ambient.rgb;
        radiance += nf_env_brdf_approx(f0, s.surface.roughness, NdotV) * Ls * (1.0f - 0.25f * metallic);
    }
    r.radiance = rt_sanitize(radiance);
    return r;
}

// Traces a ray from `origin` (already offset off the surface) and returns the
// radiance arriving along it: a lit hit, or the sky on a miss. `hitDistance`
// is the hit distance (or tMax on a miss). Convenience for other passes.
inline float3 rt_trace_radiance(constant NFSceneResources& scene, RTLightingContext ctx, float3 origin, float3 dir,
                                float tMin, float tMax, float2 u, uint seed, uint flags, thread float& hitDistance) {
    float3 T;
    NFRayHit h = rt_trace_scene(scene, origin, dir, tMin, tMax, T);
    hitDistance = h.distance;
    if (!h.hit) return rt_sky_radiance(scene, ctx, dir) * T;
    RTHitResult r = rt_shade_hit(scene, ctx, h, origin, dir, u, seed, flags);
    return r.radiance * T;
}

#endif // NF_HIT_LIGHTING_H
