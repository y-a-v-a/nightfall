// DeferredLighting.metal — DeferredLightingPass. Stage 2 of the article.
//
// Per opaque pixel: the directional light (the sun when it is up, else the
// moon: Environment.directionalLight; "moon" in the names below means this
// light), with its angular size and cascaded PCSS shadows, plus every area
// light listed in the pixel's
// cluster, each evaluated with linearly transformed cosines (AreaLights.h),
// unshadowed, then multiplied by its own visibility (Shadows.h), which may be
// tinted by coloured glass.
//
// Inputs:  depth, gbufferAlbedo/Normal/Material, scene area lights and
//          environment, lightingResources (LTC tables, light textures,
//          clusters, shadow maps)
// Outputs: directDiffuse (diffuse radiance, albedo applied), directSpecular,
//          shadowMask (r = directional light visibility; for tinted light, its luminance)
//
// Also here: a Monte Carlo reference that integrates the same lights by
// sampling their surfaces (for checking the LTC fits), and the kernels that
// prefilter rect-light emission textures.

#include "GBuffer.h"
#include "AreaLights.h"
#include "Shadows.h"
#include "Clusters.h"

// Profiling switches (NIGHTFALL_LIGHTING_TERMS, a bit mask; all on normally).
#define NF_TERM_MOON           1u    // moon light
#define NF_TERM_MOON_SHADOW    2u    // moon cascades
#define NF_TERM_LOCAL          4u    // the cluster's light list at all
#define NF_TERM_LOCAL_LTC      8u    // LTC evaluation (off: a constant, to time the rest)
#define NF_TERM_LOCAL_SHADOW  16u    // local shadow maps
#define NF_TERM_CONTACT       32u    // screen-space contact shadows

// Shadow visibility is worked out by `deferred_shadows` (small kernel, many
// threads in flight) and stored in an RGBA8 array: channel 0 of slice 0 is
// the moon, shadow slot s (see DeferredLightingPass) is channel s + 1.
// `deferred_lighting` (the heavy LTC kernel) only reads it. Splitting them
// keeps each kernel's register use low; one kernel doing both was the
// main cost. Shadowed lights beyond the slots (DeferredLightingPass gives
// slots to the most important ones) are sampled in `deferred_lighting`.
#define NF_SHADOW_SLOTS 15u
#define NF_SHADOW_SLICES 4u

struct DeferredLightingParams {
    uint shadows;            // 1: multiply light by its shadow visibility
    uint referenceSamples;   // Monte Carlo samples per light (reference kernel)
    uint terms;              // profiling switches, NF_TERM_* (all set normally)
    uint visScale;           // visibility texels are this many pixels wide (1 or 2)
    uint visSlices;          // slices of the visibility array in use
    float contactLength;     // contact shadow ray length (m); 0: off
    uint contactBudget;      // contact shadows per pixel (most important lights)
    uint slotCount;          // entries in the slot buffer; lights at or past it have no slot
    uint directionalContact; // 1: contact shadows for the directional light as well
    uint _pad0, _pad1, _pad2;
};

// Shadow slot of light `li` (-1: none).
inline int nf_shadow_slot(device const int* slots, constant DeferredLightingParams& params, uint li) {
    return li < params.slotCount ? slots[li] : -1;
}

// Breaks up the 6-bit mantissa steps of rg11b10Float in slow gradients:
// +-half a step of relative noise that averages out under TAA.
inline float3 nf_dither_r11g11b10(float3 c, float noise) {
    return c * (1.0f + (noise - 0.5f) * (1.0f / 48.0f));
}

// MARK: - Contact shadows

// A short march from P towards the light through the depth buffer, for the
// last few centimetres a shadow map cannot hold (its bias hides them). The
// result is how much of the light gets through: an occluder hit at distance t
// covers about `width / t` radians, against the light's `lightAngle`; a hit
// right at the contact blocks all of a small light but only part of a large
// one (the kitchen ceiling).
//
// Cheap on purpose: the ray is projected once (clip space is linear along
// it), 6 steps, and the receiver-plane test runs only on a candidate hit.
inline float nf_contact_shadow(depth2d<float, access::read> depth, constant NFFrameUniforms& frame, float3 P, float3 N,
                               float3 toLight, float rayLength, float lightAngle, float noise) {
    const uint steps = 6u;
    float3 start = P + N * 0.01f;
    float4 clip0 = frame.viewProj * float4(start, 1.0f);
    float4 clipD = frame.viewProj * float4(toLight, 0.0f);
    float2 size = frame.renderSize;
    for (uint i = 0; i < steps; ++i) {
        float t = (float(i) + noise) * (rayLength / float(steps));
        float4 clip = clip0 + clipD * t;
        if (clip.w <= 1e-3f) break;
        float2 uv = nf_ndc_to_uv(clip.xy / clip.w);
        if (any(uv <= 0.0f) || any(uv >= 1.0f)) break;
        uint2 px = uint2(uv * size);
        float sd = depth.read(px);
        float diff = clip.w - nf_linear_depth(sd, frame);   // > 0: something is in front of the ray
        float bias = 0.003f * clip.w + 0.005f;              // about a pixel's depth step, plus the start offset
        float thickness = 0.08f + 0.01f * clip.w;           // thicker than this: it is behind, not around, the ray
        if (diff > bias && diff < thickness) {
            // Only something standing above the receiver's own plane can
            // block: seen at a grazing angle, the receiver's own surface is
            // "in front of" the ray too. The tolerance grows along the ray
            // because N may come from a normal map.
            float3 S = nf_world_position(nf_pixel_uv(px, frame.invRenderSize), sd, frame);
            if (dot(S - P, N) < 0.02f + 0.002f * clip.w + 0.2f * t) continue;
            float occluderAngle = 0.05f / max(t + 0.01f, 1e-3f);
            return 1.0f - saturate(occluderAngle / max(lightAngle, 1e-3f));
        }
    }
    return 1.0f;
}

// MARK: - Shadow visibility

// Stores v in channel `channel` (0..15) of the four registers, with fixed
// register names so nothing spills to memory.
inline void nf_set_channel(thread float4& v0, thread float4& v1, thread float4& v2, thread float4& v3, uint channel, float v) {
    uint c = channel & 3u;
    switch (channel >> 2) {
        case 0u: v0[c] = v; break;
        case 1u: v1[c] = v; break;
        case 2u: v2[c] = v; break;
        default: v3[c] = v; break;
    }
}

inline float nf_get_channel(float4 v0, float4 v1, float4 v2, float4 v3, uint channel) {
    uint c = channel & 3u;
    switch (channel >> 2) {
        case 0u: return v0[c];
        case 1u: return v1[c];
        case 2u: return v2[c];
        default: return v3[c];
    }
}

kernel void deferred_shadows(depth2d<float, access::read> depth [[texture(0)]],
                             texture2d<float, access::read> gAlbedo [[texture(1)]],
                             texture2d<float, access::read> gNormal [[texture(2)]],
                             texture2d_array<float, access::write> outVis [[texture(3)]],
                             constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                             constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                             constant NFLightingResources& lighting [[buffer(NFBufferIndexPass)]],
                             constant DeferredLightingParams& params [[buffer(NFBufferIndexPass + 1)]],
                             device const int* slots [[buffer(NFBufferIndexPass + 2)]],
                             uint2 gid [[thread_position_in_grid]]) {
    if (any(float2(gid) >= nf_render_valid(1.0f / float(params.visScale), frame))) return;
    uint2 src = min(gid * params.visScale, uint2(frame.renderSize) - 1u);
    float d = depth.read(src);
    uint shadingModel = uint(gAlbedo.read(src).a * 255.0f + 0.5f);
    float4 v0 = 1.0f, v1 = 1.0f, v2 = 1.0f, v3 = 1.0f;
    if (d > 0.0f && shadingModel != NFShadingModelUnlitEmissive) {
        float2 uv = nf_pixel_uv(src, frame.invRenderSize);
        float3 P = nf_world_position(uv, d, frame);
        float linearDepth = nf_linear_depth(d, frame);
        float3 N = nf_oct_decode(gNormal.read(src).xy);
        float noise = nf_shadow_noise(gid, frame.frameIndex);
        uint terms = params.terms;
        if ((terms & NF_TERM_MOON) != 0u && (terms & NF_TERM_MOON_SHADOW) != 0u)
            v0.x = nf_moon_opaque_visibility_at(lighting, P, N, linearDepth, noise);

        // Local lights with a shadow slot. Remember the most important ones
        // that are still (partly) lit, for contact shadows.
        uint best0 = 0u, best1 = 0u;            // channel, 0 = none
        float imp0 = 0.0f, imp1 = 0.0f;
        float3 dir0 = 0.0f, dir1 = 0.0f;
        float len0 = 0.0f, len1 = 0.0f, ang0 = 0.0f, ang1 = 0.0f;
        NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_at_world(frame, P)];
        if ((terms & NF_TERM_LOCAL) == 0u || (terms & NF_TERM_LOCAL_SHADOW) == 0u) cluster.count = 0u;
        for (uint i = 0; i < cluster.count; ++i) {
            uint li = lighting.clusterIndices[cluster.offset + i];
            int slot = nf_shadow_slot(slots, params, li);
            if (slot < 0 || uint(slot) >= NF_SHADOW_SLOTS) continue;
            NFAreaLight light = scene.areaLights[li];
            // Cheap rejects: out of range, or the whole light below the horizon.
            float3 c = light.position.xyz - P;
            float dist = length(c);
            float bound = light.right.w + abs(light.up.w);
            if (dist - bound > light.position.w || dot(c, N) < -bound) continue;
            float v = nf_area_light_opaque_visibility(lighting, light, P, N, noise);
            uint channel = uint(slot) + 1u;
            nf_set_channel(v0, v1, v2, v3, channel, v);
            if (v <= 0.0f) continue;
            // Importance: brightness times apparent size.
            float3 lum = light.luminance.rgb;
            float imp = max3(lum.x, lum.y, lum.z) * bound * bound / max(dist * dist, 1e-4f);
            float3 dir = c / max(dist, 1e-4f);
            float len = min(params.contactLength, 0.5f * dist);
            float ang = bound / max(dist, 1e-4f);
            if (imp > imp0) {
                best1 = best0; imp1 = imp0; dir1 = dir0; len1 = len0; ang1 = ang0;
                best0 = channel; imp0 = imp; dir0 = dir; len0 = len; ang0 = ang;
            } else if (imp > imp1) {
                best1 = channel; imp1 = imp; dir1 = dir; len1 = len; ang1 = ang;
            }
        }
        if ((terms & NF_TERM_CONTACT) != 0u && params.contactLength > 0.0f && dot(N, N) > 0.5f) {
            float cn = fract(noise + 0.618034f);
            // The directional light (opt-in, DeferredLightingParams.directionalContact): under a
            // low sun the cascades' bias lifts the start of each shadow off its caster.
            if (params.directionalContact != 0u && v0.x > 0.0f) {
                constant NFSceneUniforms& su = *scene.uniforms;
                float3 L = su.directionalLight.xyz;
                if (su.directionalLight.w > 0.0f && dot(N, L) > 0.0f)
                    v0.x *= nf_contact_shadow(depth, frame, P, N, L, params.contactLength, max(su.directionalColor.w, 0.002f), cn);
            }
            if (best0 != 0u && params.contactBudget > 0u) {
                float cs = nf_contact_shadow(depth, frame, P, N, dir0, len0, ang0, cn);
                nf_set_channel(v0, v1, v2, v3, best0, nf_get_channel(v0, v1, v2, v3, best0) * cs);
            }
            if (best1 != 0u && params.contactBudget > 1u) {
                float cs = nf_contact_shadow(depth, frame, P, N, dir1, len1, ang1, cn);
                nf_set_channel(v0, v1, v2, v3, best1, nf_get_channel(v0, v1, v2, v3, best1) * cs);
            }
        }
    }
    outVis.write(v0, gid, 0u);
    if (params.visSlices > 1u) outVis.write(v1, gid, 1u);
    if (params.visSlices > 2u) outVis.write(v2, gid, 2u);
    if (params.visSlices > 3u) outVis.write(v3, gid, 3u);
}

// Visibility of one slice at full-resolution pixel `gid`: read directly, or
// from a half-resolution array with a depth-aware (bilateral) upsample.
inline float4 nf_read_visibility(texture2d_array<float, access::read> vis, depth2d<float, access::read> depth,
                                 constant NFFrameUniforms& frame, uint scale, uint2 gid, float linearDepth, uint slice,
                                 thread const float4& weights, thread const uint2* taps) {
    if (scale <= 1u) return vis.read(gid, slice);
    float4 sum = 0.0f;
    for (uint k = 0; k < 4u; ++k) sum += weights[k] * vis.read(taps[k], slice);
    return sum;
}

kernel void deferred_lighting(depth2d<float, access::read> depth [[texture(0)]],
                              texture2d<float, access::read> gAlbedo [[texture(1)]],
                              texture2d<float, access::read> gNormal [[texture(2)]],
                              texture2d<float, access::read> gMaterial [[texture(3)]],
                              texture2d<float, access::write> outDiffuse [[texture(4)]],
                              texture2d<float, access::write> outSpecular [[texture(5)]],
                              texture2d<float, access::write> outShadowMask [[texture(6)]],
                              texture2d_array<float, access::read> visibility [[texture(7)]],
                              constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                              constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                              constant NFLightingResources& lighting [[buffer(NFBufferIndexPass)]],
                              constant DeferredLightingParams& params [[buffer(NFBufferIndexPass + 1)]],
                              device const int* slots [[buffer(NFBufferIndexPass + 2)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float d = depth.read(gid);
    float4 a = gAlbedo.read(gid);
    uint shadingModel = uint(a.a * 255.0f + 0.5f);
    if (d <= 0.0f || shadingModel == NFShadingModelUnlitEmissive) {
        outDiffuse.write(float4(0.0f), gid);
        outSpecular.write(float4(0.0f), gid);
        outShadowMask.write(float4(1.0f), gid);
        return;
    }
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 P = nf_world_position(uv, d, frame);
    float linearDepth = nf_linear_depth(d, frame);
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float3 V = normalize(frame.cameraPosition.xyz - P);
    float4 m = gMaterial.read(gid);
    float roughness = m.r, metallic = m.g;
    float3 diffuseColor = a.rgb * (1.0f - metallic);
    float3 f0 = mix(float3(0.04f), a.rgb, metallic);
    // Shading normals can face away from the camera; keep the LTC frame sane.
    float NdotV = dot(N, V);
    float3 Ns = NdotV < 0.02f ? normalize(N + V * (0.02f - NdotV)) : N;
    float noise = nf_shadow_noise(gid, frame.frameIndex);
    bool shadows = params.shadows != 0u;
    bool tinted = shadows && (lighting.flags & NFLightingFlagTranslucency) != 0u;
    uint terms = params.terms;
    bool regolith = shadingModel == NFShadingModelRegolith;

    // Upsample weights (half-resolution visibility): the 4 visibility texels
    // around the pixel, bilinear times depth similarity.
    float4 weights = 0.25f;
    uint2 taps[4];
    uint scale = params.visScale;
    if (shadows && scale > 1u) {
        uint2 lim = uint2(nf_render_valid(1.0f / float(scale), frame)) - 1u;   // valid region of the visibility texture
        uint2 i0 = gid / scale;
        float2 f = (float2(gid) - float2(i0 * scale)) / float(scale);
        taps[0] = min(i0, lim); taps[1] = min(i0 + uint2(1, 0), lim);
        taps[2] = min(i0 + uint2(0, 1), lim); taps[3] = min(i0 + uint2(1, 1), lim);
        float4 bil = float4((1.0f - f.x) * (1.0f - f.y), f.x * (1.0f - f.y), (1.0f - f.x) * f.y, f.x * f.y);
        float tol = 0.02f * linearDepth + 0.02f;
        float sum = 0.0f;
        for (uint k = 0; k < 4u; ++k) {
            uint2 sp = min(taps[k] * scale, uint2(frame.renderSize) - 1u);
            float z = nf_linear_depth(depth.read(sp), frame);
            float w = bil[k] * exp2(-abs(z - linearDepth) / tol) + 1e-4f * bil[k];
            weights[k] = w;
            sum += w;
        }
        weights /= max(sum, 1e-8f);
    }
    float4 vis0 = shadows ? nf_read_visibility(visibility, depth, frame, scale, gid, linearDepth, 0u, weights, taps) : float4(1.0f);

    constant NFSceneUniforms& su = *scene.uniforms;
    float3 diffuse = 0.0f, specular = 0.0f;

    float3 moonVis = 1.0f;
    if ((terms & NF_TERM_MOON) != 0u) {
        NFLightSample moon = nf_eval_moon(su, Ns, V, diffuseColor, f0, roughness);
        if (regolith) {
            moon.diffuse *= nf_regolith_factor(Ns, su.directionalLight.xyz, V);
            moon.specular = 0.0f;
        }
        moonVis = float3(vis0.x);
        if (tinted && vis0.x > 0.0f) moonVis *= nf_moon_tint(lighting, P, N, linearDepth, noise);
        diffuse += moon.diffuse * moonVis;
        specular += moon.specular * moonVis;
    }
    outShadowMask.write(float4(nf_luminance(moonVis), 1.0f, 1.0f, 1.0f), gid);

    NFLTCSurface s = nf_ltc_surface(lighting, P, Ns, V, diffuseColor, f0, roughness);
    NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_at_world(frame, P)];
    if ((terms & NF_TERM_LOCAL) == 0u) cluster.count = 0u;
    float4 visSlice = vis0;
    uint loadedSlice = 0u;
    for (uint i = 0; i < cluster.count; ++i) {
        uint li = lighting.clusterIndices[cluster.offset + i];
        NFAreaLight light = scene.areaLights[li];
        NFLightSample ls;
        if ((terms & NF_TERM_LOCAL_LTC) != 0u) {
            ls = nf_eval_area_light_ltc(lighting, s, light);
        } else {
            ls.diffuse = float3(0.01f); ls.specular = 0.0f;
        }
        if (regolith) {
            // The regolith's lobe towards the light's centre (the LTC integral is Lambert's).
            ls.diffuse *= nf_regolith_factor(Ns, normalize(light.position.xyz - P), V);
            ls.specular = 0.0f;
        }
        float3 sum = ls.diffuse + ls.specular;
        if (max3(sum.x, sum.y, sum.z) <= 0.0f) continue;
        int slot = shadows ? nf_shadow_slot(slots, params, li) : -1;
        if (slot >= 0 && uint(slot) < NF_SHADOW_SLOTS) {
            uint channel = uint(slot) + 1u;
            uint slice = channel / 4u;
            if (slice != loadedSlice) {
                visSlice = nf_read_visibility(visibility, depth, frame, scale, gid, linearDepth, slice, weights, taps);
                loadedSlice = slice;
            }
            float v = visSlice[channel % 4u];
            if (v <= 0.0f) continue;
            float3 vis = float3(v);
            if (tinted) vis *= nf_area_light_tint(lighting, light, P, N, noise);
            diffuse += ls.diffuse * vis;
            specular += ls.specular * vis;
        } else if (shadows && light.shadowIndex >= 0 && (terms & NF_TERM_LOCAL_SHADOW) != 0u) {
            // A shadow map but no visibility slot (more shadowed lights in
            // the frame than slots): sample it here.
            float3 vis = nf_area_light_visibility(lighting, light, P, N, noise);
            diffuse += ls.diffuse * vis;
            specular += ls.specular * vis;
        } else {
            diffuse += ls.diffuse;
            specular += ls.specular;
        }
    }

    float dn = nf_ign(float2(gid) + 31.0f, frame.frameIndex + 11u);
    // rg11b10Float holds at most 65024: a mirror's sun glint (1e8 nits and more) would turn into
    // inf. Clamped with the colour kept (the glint's energy beyond it is lost, not its look).
    outDiffuse.write(float4(nf_dither_r11g11b10(nf_clamp_radiance(diffuse), dn), 0.0f), gid);
    outSpecular.write(float4(nf_dither_r11g11b10(nf_clamp_radiance(specular), 1.0f - dn), 0.0f), gid);
}

// MARK: - Monte Carlo reference

// Emission texture of a rect light at a point given by its (right, up)
// coordinates in [-1, 1]: the unfiltered scene texture, mapped exactly like
// nf_light_texture maps the prefiltered one.
inline float3 nf_reference_emission(constant NFSceneResources& scene, NFAreaLight light, float2 st) {
    if (light.shape != NFLightShapeRect || light.textureIndex < 0) return float3(1.0f);
    float2 tuv = float2(1.0f - (st.x * 0.5f + 0.5f), 1.0f - (st.y * 0.5f + 0.5f));
    return scene.textures[light.textureIndex].texture.sample(nf_linear_repeat, tuv, level(0)).rgb;
}

// Integrates one light by sampling points on its surface uniformly by area.
// Same BRDF as BRDF.h, same range window and spot cone as AreaLights.h, no
// shadows. Returns (diffuse, specular) through the out parameters.
inline void nf_reference_light(constant NFSceneResources& scene, NFAreaLight light, float3 P, float3 N, float3 V,
                               float3 diffuseColor, float3 f0, float roughness, uint samples, uint seed,
                               thread float3& diffuse, thread float3& specular, bool regolith = false) {
    diffuse = 0.0f;
    specular = 0.0f;
    float window = nf_range_window(nf_area_light_distance(light, P), light.position.w);
    if (window <= 0.0f) return;
    float cone = nf_spot_cone(light, P);
    if (cone <= 0.0f) return;
    float3 c = light.position.xyz, r = light.right.xyz, u = light.up.xyz, fwd = light.forward.xyz;
    bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u;
    // One-sided emitters light nothing behind them (as in the LTC path).
    if ((light.shape == NFLightShapeRect || light.shape == NFLightShapeDisk || light.shape == NFLightShapeSpot) &&
        dot(P - c, fwd) <= 0.0f && !(twoSided && light.shape != NFLightShapeSpot)) return;
    uint side = uint(sqrt(float(samples)));
    side = max(side, 1u);
    float2 jitter = float2(nf_random(seed), nf_random(seed ^ 0x9e3779b9u));
    float3 sumD = 0.0f, sumS = 0.0f;
    for (uint k = 0; k < side * side; ++k) {
        float2 xi = fract((float2(k % side, k / side) + jitter) / float(side));
        float3 X, n;
        float area;
        float2 st = float2(0.0f);
        switch (light.shape) {
            case NFLightShapeRect: {
                st = xi * 2.0f - 1.0f;
                X = c + r * (st.x * light.right.w) + u * (st.y * light.up.w);
                n = fwd;
                area = 4.0f * light.right.w * light.up.w;
                break;
            }
            case NFLightShapeDisk:
            case NFLightShapeSpot: {
                float rr = light.right.w * sqrt(xi.x), phi = 6.2831853f * xi.y;
                X = c + r * (rr * cos(phi)) + u * (rr * sin(phi));
                n = fwd;
                area = NF_PI * light.right.w * light.right.w;
                break;
            }
            case NFLightShapeTube: {
                float rt = light.up.w, hl = light.right.w;
                float sideArea = 4.0f * NF_PI * rt * hl, caps = 4.0f * NF_PI * rt * rt;
                area = sideArea + caps;
                float3 b = cross(fwd, r);
                if (xi.x * area < sideArea) {
                    float t = xi.x * area / sideArea;
                    float phi = 6.2831853f * xi.y;
                    n = fwd * cos(phi) + b * sin(phi);
                    X = c + r * ((t * 2.0f - 1.0f) * hl) + n * rt;
                } else {
                    float t = (xi.x * area - sideArea) / caps;   // [0, 1): pick a cap, then a point on its sphere
                    float zz = 1.0f - 2.0f * fract(t * 2.0f);
                    float phi = 6.2831853f * xi.y;
                    float sr = sqrt(saturate(1.0f - zz * zz));
                    n = r * zz + fwd * (sr * cos(phi)) + b * (sr * sin(phi));
                    float endSign = t < 0.5f ? -1.0f : 1.0f;
                    // Each cap is the hemisphere facing away from the cylinder.
                    if (dot(n, r) * endSign < 0.0f) n -= 2.0f * dot(n, r) * r;
                    X = c + r * (endSign * hl) + n * rt;
                }
                break;
            }
            default: {
                float zz = 1.0f - 2.0f * xi.x, phi = 6.2831853f * xi.y;
                float sr = sqrt(saturate(1.0f - zz * zz));
                n = float3(sr * cos(phi), sr * sin(phi), zz);
                X = c + n * light.right.w;
                area = 4.0f * NF_PI * light.right.w * light.right.w;
                break;
            }
        }
        float3 toX = X - P;
        float dist2 = max(dot(toX, toX), 1e-8f);
        float3 L = toX * rsqrt(dist2);
        float cosL = dot(-L, n);
        if (twoSided && (light.shape == NFLightShapeRect || light.shape == NFLightShapeDisk)) cosL = abs(cosL);
        float NdotL = dot(N, L);
        if (cosL <= 0.0f || NdotL <= 0.0f) continue;
        float3 Le = nf_reference_emission(scene, light, st);
        float g = cosL * NdotL / dist2 * area;    // geometry term / pdf (pdf = 1 / area)
        if (regolith) {
            sumD += Le * g * nf_regolith_factor(N, L, V);   // exact per sample (the fast path uses the centre)
            continue;
        }
        sumD += Le * g;
        sumS += Le * g * nf_specular_brdf(N, V, L, f0, roughness);
    }
    float scale = window * cone / float(side * side);
    float3 Lum = light.luminance.rgb * scale;
    diffuse = nf_diffuse_brdf(diffuseColor) * Lum * sumD;
    specular = Lum * sumS;
}

kernel void deferred_lighting_reference(depth2d<float, access::read> depth [[texture(0)]],
                                        texture2d<float, access::read> gAlbedo [[texture(1)]],
                                        texture2d<float, access::read> gNormal [[texture(2)]],
                                        texture2d<float, access::read> gMaterial [[texture(3)]],
                                        texture2d<float, access::write> outDiffuse [[texture(4)]],
                                        texture2d<float, access::write> outSpecular [[texture(5)]],
                                        texture2d<float, access::write> outShadowMask [[texture(6)]],
                                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                        constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                        constant NFLightingResources& lighting [[buffer(NFBufferIndexPass)]],
                                        constant DeferredLightingParams& params [[buffer(NFBufferIndexPass + 1)]],
                                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    outShadowMask.write(float4(1.0f), gid);
    float d = depth.read(gid);
    float4 a = gAlbedo.read(gid);
    uint shadingModel = uint(a.a * 255.0f + 0.5f);
    if (d <= 0.0f || shadingModel == NFShadingModelUnlitEmissive) {
        outDiffuse.write(float4(0.0f), gid);
        outSpecular.write(float4(0.0f), gid);
        return;
    }
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 P = nf_world_position(uv, d, frame);
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float3 V = normalize(frame.cameraPosition.xyz - P);
    float4 m = gMaterial.read(gid);
    float roughness = m.r, metallic = m.g;
    float3 diffuseColor = a.rgb * (1.0f - metallic);
    float3 f0 = mix(float3(0.04f), a.rgb, metallic);
    float NdotV = dot(N, V);
    float3 Ns = NdotV < 0.02f ? normalize(N + V * (0.02f - NdotV)) : N;

    constant NFSceneUniforms& su = *scene.uniforms;
    NFLightSample moon = nf_eval_moon(su, Ns, V, diffuseColor, f0, roughness);
    bool regolith = shadingModel == NFShadingModelRegolith;
    if (regolith) {
        moon.diffuse *= nf_regolith_factor(Ns, su.directionalLight.xyz, V);
        moon.specular = 0.0f;
    }
    float3 diffuse = moon.diffuse, specular = moon.specular;
    NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_at_world(frame, P)];
    for (uint i = 0; i < cluster.count; ++i) {
        uint li = lighting.clusterIndices[cluster.offset + i];
        float3 dd, ss;
        nf_reference_light(scene, scene.areaLights[li], P, Ns, V, diffuseColor, f0, roughness,
                           params.referenceSamples, nf_hash(uint3(gid, frame.frameIndex * 131u + li)), dd, ss, regolith);
        diffuse += dd;
        specular += ss;
    }
    outDiffuse.write(float4(diffuse, 0.0f), gid);
    outSpecular.write(float4(specular, 0.0f), gid);
}

// MARK: - Light texture prefiltering (Heitz et al. 2016, section 5.3)

// Level 0 of a layer: the source texture in the central 75%, its edge
// texels stretched over the border, so blurred levels fade to the edge
// colour rather than to black.
kernel void light_texture_prefilter_base(texture2d<float> source [[texture(0)]],
                                         texture2d<float, access::write> dst [[texture(1)]],
                                         uint2 gid [[thread_position_in_grid]]) {
    uint size = dst.get_width();
    if (gid.x >= size || gid.y >= dst.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float(size);
    float2 content = saturate((uv - NF_LIGHT_TEXTURE_BORDER) / (1.0f - 2.0f * NF_LIGHT_TEXTURE_BORDER));
    float srcLod = max(log2(float(source.get_width()) / (float(size) * (1.0f - 2.0f * NF_LIGHT_TEXTURE_BORDER))), 0.0f);
    float4 c = source.sample(nf_linear_clamp, content, level(srcLod));
    dst.write(float4(c.rgb, 1.0f), gid);
}

// Next level: 6 x 6 binomial (Gaussian-like) filter of the previous one.
kernel void light_texture_prefilter_down(texture2d<float, access::read> src [[texture(0)]],
                                         texture2d<float, access::write> dst [[texture(1)]],
                                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) return;
    const float w[6] = { 1.0f, 5.0f, 10.0f, 10.0f, 5.0f, 1.0f };
    int2 size = int2(src.get_width(), src.get_height());
    float3 sum = 0.0f;
    for (int j = 0; j < 6; ++j) {
        for (int i = 0; i < 6; ++i) {
            int2 p = clamp(int2(gid) * 2 + int2(i - 2, j - 2), int2(0), size - 1);
            sum += src.read(uint2(p)).rgb * (w[i] * w[j]);
        }
    }
    dst.write(float4(sum / 1024.0f, 1.0f), gid);
}

// MARK: - Test kernels (LightingTests)

struct LTCTestCase {
    float4 position;      // xyz shading point, w roughness
    float4 normal;        // xyz
    float4 view;          // xyz unit direction towards the viewer
    NFAreaLight light;
};

// For each case: x = LTC diffuse, y = reference diffuse, z = LTC specular,
// w = reference specular (luminance, white surface: diffuse colour 1, f0 1).
kernel void lighting_test_ltc_vs_reference(device const LTCTestCase* cases [[buffer(0)]],
                                           device float4* results [[buffer(4)]],
                                           constant NFLightingResources& lighting [[buffer(2)]],
                                           constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                           constant uint& count [[buffer(3)]],
                                           uint id [[thread_position_in_grid]]) {
    if (id >= count) return;
    LTCTestCase t = cases[id];
    float3 P = t.position.xyz, N = normalize(t.normal.xyz), V = normalize(t.view.xyz);
    float roughness = t.position.w;
    NFLTCSurface s = nf_ltc_surface(lighting, P, N, V, float3(1.0f), float3(1.0f), roughness);
    NFLightSample ls = nf_eval_area_light_ltc(lighting, s, t.light);
    float3 dd = 0.0f, ss = 0.0f;
    for (uint k = 0; k < 16u; ++k) {
        float3 d1, s1;
        nf_reference_light(scene, t.light, P, N, V, float3(1.0f), float3(1.0f), roughness, 4096u, nf_hash(id * 977u + k), d1, s1);
        dd += d1;
        ss += s1;
    }
    results[id] = float4(nf_luminance(ls.diffuse), nf_luminance(dd) / 16.0f, nf_luminance(ls.specular), nf_luminance(ss) / 16.0f);
}
