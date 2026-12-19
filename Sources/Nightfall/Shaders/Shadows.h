// Shadows.h — sampling the shadow maps rendered by ShadowPass.
// Owner: ShadowPass. Read by DeferredLightingPass (which writes shadowMask),
// VolumetricFogPass, TransparentPass and WaterPass.
//
// ---------------------------------------------------------------------------
// HOW TO USE
// ---------------------------------------------------------------------------
//   Bind `frame.buffer(.lightingResources)` (LightingResources.h), then:
//
//     float noise = nf_shadow_noise(pixel, frame.frameIndex);     // per pixel, changes every frame
//     float3 moon = nf_moon_visibility(lighting, P, N, linearDepth, noise);
//     float3 vis  = nf_area_light_visibility(lighting, light, P, N, noise);
//
//   Both return an RGB transmittance in [0, 1]: opaque visibility times the
//   tint of coloured translucent casters (glass) between P and the light.
//   N is the surface normal used for the normal offset (pass the geometric
//   normal if you have it, the shading normal otherwise; for fog samples with
//   no surface pass float3(0)). linearDepth is -z_view of P.
//
//   Cheaper, for fog or other many-sample uses (one comparison tap, no PCSS,
//   still tinted): nf_moon_visibility_fast, nf_area_light_visibility_fast.
//
//   The original single-texture signatures still work:
//     nf_directional_shadow(cascades, data, P, N, linearDepth, noise)  (no tint)
//     nf_local_light_shadow(atlas, shadows, shadowIndex, P, N, noise)  (no tint; uses
//         only the entry at shadowIndex, i.e. the first face, so it is right
//         for narrow spot lights; prefer nf_area_light_visibility)
//
// ---------------------------------------------------------------------------
// What ShadowPass renders
// ---------------------------------------------------------------------------
// Moon: the directional light, i.e. the sun when it is up, else the moon
// (Environment.directionalLight; "moon" in the names below means this light).
// NFShadowData.cascadeCount cascades fitted to slices of the view
// frustum, each a bounding sphere of its slice so its size does not change
// as the camera turns, with the origin snapped to whole texels so edges do
// not shimmer as the camera moves. Reverse-Z orthographic.
//
// Local lights: tiles in the shadowAtlas, one per face. Entry
// localShadows[light.shadowIndex + face] describes face `face`. Faces look
// along the light's own axes (F = forward = emission, R = right, U = up):
//     face 0: +F   1: +R   2: -R   3: +U   4: -U   5: -F
//   spot lights with an outer cone <= 60 deg       1 face (+F, fov = cone)
//   one-sided rect/disk lights, wider spots         5 faces (no -F)
//   sphere, tube, two-sided rect/disk               6 faces (a cube)
// Faces are reverse-Z perspective with an infinite far plane (depth =
// near / linear depth) and a guard band of NF_SHADOW_FACE_GUARD texels, so
// filter taps near a face edge still read this face.
//
// Filtering (PCSS): a blocker search over a disc sized by the light (moon:
// its angular radius; local lights: the emitter's half-size, params.w), then
// a comparison filter whose radius grows with receiver-to-blocker distance:
// sharp where an object touches the ground, softer further away. Taps lie on
// a 16-point Vogel disc rotated per pixel by `noise`, so a temporal filter
// (TAA) averages the rotation into a smooth penumbra.
//
// Bias under reverse-Z: casters are rasterised with a negative slope-scaled
// depth bias; receivers are offset along N by a fraction of a texel (scaled
// by the angle to the light) and compared with a small constant bias plus a
// term that grows with the filter radius on surfaces tilted from the light.
//
// Coloured translucency (method: a second colour target): translucent
// casters (alphaMode blend with a transmission tint, i.e. glass) are drawn
// after the opaque depth into a half-resolution RGBA8 tint map with
// multiplicative blending (product of every layer's tint) plus a depth map of
// the translucent caster nearest the light. A receiver farther from the light
// than that depth takes the tint; nearer receivers are untinted.

#ifndef NF_SHADOWS_H
#define NF_SHADOWS_H

#include "Common.h"
#include "LightingResources.h"

#define NF_SHADOW_FACE_GUARD 8.0f          // texels of guard band around each local-light face
#define NF_SHADOW_SPOT_SINGLE_FACE_COS 0.5f   // cos(60 deg): narrower spots use one face
#define NF_SHADOW_CASCADE_BLEND 0.08f      // fraction of a cascade's width blended into the next
#define NF_SHADOW_MOON_SEARCH_METRES 20.0f // blockers up to this far above a receiver soften the moon's shadow

constexpr sampler nf_shadow_compare(filter::linear, address::clamp_to_edge, compare_func::greater_equal);
constexpr sampler nf_shadow_point(filter::nearest, address::clamp_to_edge);
constexpr sampler nf_shadow_linear(filter::linear, address::clamp_to_edge);

constant float2 nf_vogel16[16] = {
    float2(0.176777f, 0.000000f), float2(-0.225772f, 0.206826f), float2(0.034558f, -0.393771f), float2(0.284571f, 0.371173f),
    float2(-0.522223f, -0.092374f), float2(0.494695f, -0.314685f), float2(-0.165466f, 0.615525f), float2(-0.315561f, -0.607594f),
    float2(0.684642f, 0.250030f), float2(-0.712256f, 0.294009f), float2(0.343355f, -0.733729f), float2(0.253730f, 0.808932f),
    float2(-0.764746f, -0.443186f), float2(0.897134f, -0.197232f), float2(-0.547507f, 0.778772f), float2(-0.126487f, -0.976090f),
};

// The same spiral with 4 points (blocker search and filter; the pattern turns
// every frame and the temporal resolve averages it).
constant float2 nf_vogel4[4] = {
    float2(0.353553f, 0.000000f), float2(-0.451544f, 0.413649f), float2(0.069174f, -0.787539f), float2(0.569057f, 0.742403f),
};

// The same spiral with 8 points.
constant float2 nf_vogel8[8] = {
    float2(0.250000f, 0.000000f), float2(-0.319290f, 0.292500f), float2(0.048910f, -0.556900f), float2(0.402700f, 0.524700f),
    float2(-0.739500f, -0.130900f), float2(0.699700f, -0.445000f), float2(-0.234000f, 0.870500f), float2(-0.445400f, -0.859700f),
};

// Per-pixel rotation for the filter taps: interleaved gradient noise that
// moves every frame (good for TAA).
inline float nf_shadow_noise(uint2 pixel, uint frameIndex) {
    return nf_ign(float2(pixel), frameIndex);
}

inline float2x2 nf_shadow_rotation(float noise) {
    float a = noise * 6.2831853f;
    float s = sin(a), c = cos(a);
    return float2x2(float2(c, s), float2(-s, c));
}

// MARK: - Local light faces (shared convention with ShadowPass.swift)

inline uint nf_shadow_face_count(NFAreaLight light) {
    bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u;
    switch (light.shape) {
        case NFLightShapeSpot: return light.forward.w >= NF_SHADOW_SPOT_SINGLE_FACE_COS ? 1u : 5u;
        case NFLightShapeRect:
        case NFLightShapeDisk: return twoSided ? 6u : 5u;
        default: return 6u;
    }
}

// Face for a point at offset d from the light centre; NF_INVALID_INDEX when
// the light has no face there (behind a one-sided emitter).
inline uint nf_shadow_face(NFAreaLight light, float3 d) {
    uint count = nf_shadow_face_count(light);
    float3 q = float3(dot(d, light.forward.xyz), dot(d, light.right.xyz), dot(d, light.up.xyz));
    if (count == 1u) return q.x > 0.0f ? 0u : NF_INVALID_INDEX;
    float3 a = abs(q);
    if (a.x >= a.y && a.x >= a.z) return q.x > 0.0f ? 0u : (count == 6u ? 5u : NF_INVALID_INDEX);
    if (a.y >= a.z) return q.y > 0.0f ? 1u : 2u;
    return q.z > 0.0f ? 3u : 4u;
}

// MARK: - Moon cascades

struct NFCascadeProjection {
    float2 uv;
    float depth;        // reverse-Z orthographic, larger = nearer the moon
    float depthPerMetre;
    float uvPerMetre;   // along uv.x
    float uvAspect;     // uv per metre along uv.y over uvPerMetre: 1 for a square cascade,
                        // more when RenderSettings.Shadows.fitCascadeHeight made it taller than wide
};

inline NFCascadeProjection nf_cascade_project(constant NFShadowData& data, uint c, float3 P) {
    float4x4 m = data.cascadeViewProj[c];
    float4 clip = m * float4(P, 1.0f);
    NFCascadeProjection p;
    p.uv = float2(clip.x * 0.5f + 0.5f, 0.5f - clip.y * 0.5f);
    p.depth = clip.z;
    float3 row0 = float3(m[0].x, m[1].x, m[2].x);
    float3 row2 = float3(m[0].z, m[1].z, m[2].z);
    p.uvPerMetre = 0.5f * length(row0);
    p.depthPerMetre = length(row2);
    float3 row1 = float3(m[0].y, m[1].y, m[2].y);
    p.uvAspect = length(row1) / max(length(row0), 1e-20f);
    return p;
}

// PCSS for an orthographic map. Returns opaque visibility and the filter
// radius it used (uv), which the tint lookup reuses.
//
// Cost control: the blocker search is 4 gathers (16 texels). It returns
// early when no texel blocks (fully lit) or every texel blocks (fully
// shadowed: the whole search disc is behind a caster, so the filter disc,
// which is never larger, is too). Otherwise 4 filter taps; the temporal
// resolve averages the rotating pattern over frames.
//
// `flags` (NFShadowFlags): NFShadowFlagNarrowFilterWithoutBlockers runs the
// narrowest filter where the search finds nothing instead of returning lit
// (the search's slope bias hides casters lying close above a grazing
// receiver); NFShadowFlagFittedHeight stretches every tap offset along uv.y by
// p.uvAspect so the discs stay round in world space on a cascade that is
// taller than wide in uv.
template <typename DepthArray>
inline float nf_cascade_filter(DepthArray map, uint layer, NFCascadeProjection p, float tanLight, float NdotL,
                               float constantBiasMetres, bool pcss, float noise, thread float& radiusOut, uint flags = 0u) {
    float texel = 1.0f / float(map.get_width());
    float2x2 rot = nf_shadow_rotation(noise);
    if ((flags & NFShadowFlagFittedHeight) != 0u) {
        rot[0].y *= p.uvAspect;
        rot[1].y *= p.uvAspect;
    }
    float tanN = sqrt(max(1.0f - NdotL * NdotL, 0.0f)) / max(NdotL, 0.05f);   // receiver slope against the light
    float radiusUV = 1.0f * texel;
    if (pcss) {
        float searchUV = max(NF_SHADOW_MOON_SEARCH_METRES * tanLight * p.uvPerMetre, 2.0f * texel);
        float searchBias = (constantBiasMetres + searchUV / p.uvPerMetre * min(tanN, 4.0f)) * p.depthPerMetre;
        float blockerSum = 0.0f, blockerCount = 0.0f;
        for (uint i = 0; i < 4u; ++i) {
            float2 o = rot * nf_vogel4[i] * searchUV;
            float4 g = map.gather(nf_shadow_point, p.uv + o, layer);
            float4 isBlocker = select(float4(0.0f), float4(1.0f), g > p.depth + searchBias);
            blockerSum += dot(g, isBlocker);
            blockerCount += isBlocker.x + isBlocker.y + isBlocker.z + isBlocker.w;
        }
        if (blockerCount == 0.0f) {
            radiusOut = 1.0f * texel;
            // No blocker anywhere near: fully lit, or (narrow fallback) the narrowest filter decides.
            if ((flags & NFShadowFlagNarrowFilterWithoutBlockers) == 0u) return 1.0f;
        } else {
            float blocker = blockerSum / blockerCount;
            float distMetres = max(blocker - p.depth, 0.0f) / p.depthPerMetre;
            radiusUV = clamp(distMetres * tanLight * p.uvPerMetre, 1.0f * texel, searchUV);
            if (blockerCount == 16.0f) {
                radiusOut = radiusUV;
                return 0.0f;   // every texel around blocks: fully shadowed
            }
        }
    }
    radiusOut = radiusUV;
    float bias = (constantBiasMetres + radiusUV / p.uvPerMetre * min(tanN, 4.0f)) * p.depthPerMetre;
    float ref = p.depth + bias;
    float sum = 0.0f;
    // Narrow penumbra: 4 bilinear taps; wide: 4 gathers (16 texels).
    if (radiusUV <= 2.0f * texel) {
        for (uint i = 0; i < 4u; ++i) {
            float2 o = rot * nf_vogel4[i] * radiusUV;
            sum += map.sample_compare(nf_shadow_compare, p.uv + o, layer, ref, level(0));
        }
        return sum * 0.25f;
    }
    for (uint i = 0; i < 4u; ++i) {
        float2 o = rot * nf_vogel4[i] * radiusUV;
        float4 g = map.gather_compare(nf_shadow_compare, p.uv + o, layer, ref);
        sum += g.x + g.y + g.z + g.w;
    }
    return sum * (1.0f / 16.0f);
}

// Tint of translucent casters between P and the moon (4 taps over `radiusUV`).
inline float3 nf_cascade_tint(texture2d_array<float> tint, depth2d_array<float> tintDepth, uint layer,
                              NFCascadeProjection p, float radiusUV, float NdotL, float constantBiasMetres, float noise) {
    float2x2 rot = nf_shadow_rotation(noise);
    float tanN = sqrt(max(1.0f - NdotL * NdotL, 0.0f)) / max(NdotL, 0.05f);
    float r = max(radiusUV, 1.0f / float(tint.get_width()));
    float bias = (constantBiasMetres * 4.0f + r / p.uvPerMetre * min(tanN, 4.0f)) * p.depthPerMetre;
    float3 acc = 0.0f;
    for (uint i = 0; i < 4u; ++i) {
        float2 uv = p.uv + rot * nf_vogel16[i * 4u + 2u] * r;
        float td = tintDepth.sample(nf_shadow_point, uv, layer, level(0));
        bool behind = td > 0.0f && p.depth + bias < td;
        acc += behind ? tint.sample(nf_shadow_linear, uv, layer, level(0)).rgb : float3(1.0f);
    }
    return acc * 0.25f;
}

// The cascade to use for P and how much of the next one to blend in.
inline bool nf_select_cascade(constant NFShadowData& data, float3 P, thread uint& cascade, thread float& blend) {
    for (uint c = 0; c < data.cascadeCount; ++c) {
        NFCascadeProjection p = nf_cascade_project(data, c, P);
        float2 e2 = min(p.uv, 1.0f - p.uv);
        float edge = min(e2.x, e2.y);
        if (edge > 0.01f && p.depth > 0.0f && p.depth < 1.0f) {
            cascade = c;
            blend = (c + 1u < data.cascadeCount) ? saturate(1.0f - (edge - 0.01f) / NF_SHADOW_CASCADE_BLEND) : 0.0f;
            return true;
        }
    }
    return false;
}

// Direction towards the moon, from the cascade matrices (depth grows towards it).
inline float3 nf_shadow_moon_direction(constant NFShadowData& data) {
    float4x4 m = data.cascadeViewProj[0];
    return normalize(float3(m[0].z, m[1].z, m[2].z));
}

// What the moon lookup works out before filtering.
struct NFMoonLookup {
    uint cascade;
    float blend;          // weight of cascade + 1
    float fade;           // 1 beyond the shadow distance
    float NdotL;
    bool hasNormal;
    bool valid;           // false: fully lit (outside the cascades, or shadows off)
    bool backFacing;      // true: the surface faces away from the moon
};

inline NFMoonLookup nf_moon_lookup(constant NFShadowData& data, float3 P, float3 N, float linearDepth) {
    NFMoonLookup m;
    m.valid = false;
    m.backFacing = false;
    m.blend = 0.0f;
    m.cascade = 0u;
    m.fade = 1.0f;
    m.hasNormal = dot(N, N) > 0.5f;
    m.NdotL = 1.0f;
    if (data.params.w == 0.0f || data.cascadeCount == 0u) return m;
    float NdotL = dot(N, nf_shadow_moon_direction(data));
    if (m.hasNormal && NdotL <= 0.0f) { m.backFacing = true; return m; }
    m.NdotL = m.hasNormal ? NdotL : 1.0f;
    // Fade out over the last 10% of the shadow distance.
    float maxDist = data.cascadeSplits[min(data.cascadeCount, 4u) - 1u];
    m.fade = saturate((linearDepth - maxDist * 0.9f) / (maxDist * 0.1f));
    if (m.fade >= 1.0f) return m;
    // Select with the un-offset position so the choice does not depend on N.
    m.valid = nf_select_cascade(data, P, m.cascade, m.blend);
    return m;
}

inline float3 nf_moon_offset_position(constant NFShadowData& data, uint c, NFMoonLookup m, float3 P, float3 N) {
    if (!m.hasNormal) return P;
    float sinN = sqrt(saturate(1.0f - m.NdotL * m.NdotL));
    // params.z: normal bias in metres for cascade 0; coarser cascades scale it up.
    float scale = data.cascadeTexelWorldSize[c] / max(data.cascadeTexelWorldSize[0], 1e-6f);
    return P + N * (data.params.z * scale * (0.35f + sinN));
}

template <typename DepthArray>
inline float nf_moon_opaque_visibility(DepthArray cascades, constant NFShadowData& data, NFMoonLookup m, bool pcss,
                                       float3 P, float3 N, float noise, thread float& radiusOut) {
    float tanLight = tan(max(data.params.x, 1e-5f));
    // In the band where two cascades overlap, pick one per pixel at random
    // (weighted by the blend) instead of filtering both; the temporal
    // resolve turns that into the blend.
    uint c = m.cascade;
    if (m.blend > 0.0f && c + 1u < data.cascadeCount && fract(noise * 13.0f + 0.37f) < m.blend) c += 1u;
    NFCascadeProjection p = nf_cascade_project(data, c, nf_moon_offset_position(data, c, m, P, N));
    float bias = data.params.y + 0.5f * data.cascadeTexelWorldSize[c];
    float result = nf_cascade_filter(cascades, c, p, tanLight, m.NdotL, bias, pcss, noise, radiusOut, data.flags);
    return mix(result, 1.0f, m.fade);
}

// MARK: - Local lights

struct NFLocalProjection {
    float2 uv;          // in the atlas
    float2 tileMin;     // atlas uv of the tile's usable area
    float2 tileMax;
    float depth;        // device depth = near / z
    float z;            // linear depth along the face axis (m)
    float near;
    float uvPerMetreAtZ;   // atlas uv per metre, at the receiver's depth
    float texelUV;      // atlas texel size in uv
};

inline NFLocalProjection nf_local_project(NFLocalShadow s, float3 P, float atlasSize) {
    float4 clip = s.viewProj * float4(P, 1.0f);
    NFLocalProjection p;
    p.z = max(clip.w, 1e-4f);
    float2 uv01 = float2(clip.x / p.z * 0.5f + 0.5f, 0.5f - clip.y / p.z * 0.5f);
    p.uv = s.atlasRect.xy + uv01 * s.atlasRect.zw;
    p.texelUV = 1.0f / atlasSize;
    p.tileMin = s.atlasRect.xy + 0.5f * p.texelUV;
    p.tileMax = s.atlasRect.xy + s.atlasRect.zw - 0.5f * p.texelUV;
    p.near = s.params.x;
    p.depth = clip.z / p.z;
    float f = length(float3(s.viewProj[0].x, s.viewProj[1].x, s.viewProj[2].x));
    p.uvPerMetreAtZ = 0.5f * f / p.z * s.atlasRect.z;
    return p;
}

template <typename Depth>
inline float nf_local_filter(Depth atlas, NFLocalShadow s, NFLocalProjection p, float NdotL, bool pcss, float noise,
                             thread float& radiusOut) {
    float2x2 rot = nf_shadow_rotation(noise);
    float tanN = sqrt(max(1.0f - NdotL * NdotL, 0.0f)) / max(NdotL, 0.05f);
    float lightSize = s.params.w;                         // emitter half-size (m)
    float constantBias = s.params.y;                      // metres
    float radiusUV = 1.0f * p.texelUV;
    // Assume blockers are no nearer the light than a quarter of the receiver
    // distance. Then a blocker that can shade P lies within 3 * lightSize
    // metres (measured at P's depth) of P's own texel.
    float searchUV = pcss ? clamp(3.0f * lightSize * p.uvPerMetreAtZ, 0.0f, 0.12f * s.atlasRect.z) : 0.0f;
    // Small light for this receiver: the penumbra cannot be wider than a
    // couple of texels, so skip the search and filter narrowly.
    if (searchUV > 2.5f * p.texelUV) {
        float searchBias = constantBias + searchUV / p.uvPerMetreAtZ * min(tanN, 4.0f);
        float refDepth = p.near / max(p.z - searchBias, 1e-4f);
        float blockerZ = 0.0f, blockerCount = 0.0f;
        for (uint i = 0; i < 4u; ++i) {
            float2 uv = clamp(p.uv + rot * nf_vogel4[i] * searchUV, p.tileMin, p.tileMax);
            float4 g = atlas.gather(nf_shadow_point, uv);
            float4 isBlocker = select(float4(0.0f), float4(1.0f), g > refDepth);
            float4 zb = p.near / max(g, 1e-7f);
            blockerZ += dot(zb, isBlocker);
            blockerCount += isBlocker.x + isBlocker.y + isBlocker.z + isBlocker.w;
        }
        if (blockerCount == 0.0f) {
            radiusOut = 1.0f * p.texelUV;
            return 1.0f;   // fully lit
        }
        float zb = blockerZ / blockerCount;
        float penumbraMetres = lightSize * max(p.z - zb, 0.0f) / max(zb, 1e-3f);
        radiusUV = clamp(penumbraMetres * p.uvPerMetreAtZ, 1.0f * p.texelUV, searchUV);
        if (blockerCount == 16.0f) {
            radiusOut = radiusUV;
            return 0.0f;   // fully shadowed
        }
    }
    radiusOut = radiusUV;
    float biasMetres = constantBias + radiusUV / p.uvPerMetreAtZ * min(tanN, 4.0f);
    float ref = p.near / max(p.z - biasMetres, 1e-4f);
    float sum = 0.0f;
    // Narrow penumbra: 4 bilinear taps; wide: 4 gathers (16 texels).
    if (radiusUV <= 2.0f * p.texelUV) {
        for (uint i = 0; i < 4u; ++i) {
            float2 uv = clamp(p.uv + rot * nf_vogel4[i] * radiusUV, p.tileMin, p.tileMax);
            sum += atlas.sample_compare(nf_shadow_compare, uv, ref, level(0));
        }
        return sum * 0.25f;
    }
    for (uint i = 0; i < 4u; ++i) {
        float2 uv = clamp(p.uv + rot * nf_vogel4[i] * radiusUV, p.tileMin, p.tileMax);
        float4 g = atlas.gather_compare(nf_shadow_compare, uv, ref);
        sum += g.x + g.y + g.z + g.w;
    }
    return sum * (1.0f / 16.0f);
}

inline float3 nf_local_tint(texture2d<float> tint, depth2d<float> tintDepth, NFLocalShadow s, NFLocalProjection p,
                            float radiusUV, float NdotL, float noise) {
    float2x2 rot = nf_shadow_rotation(noise);
    float tanN = sqrt(max(1.0f - NdotL * NdotL, 0.0f)) / max(NdotL, 0.05f);
    float r = max(radiusUV, 2.0f * p.texelUV);
    float biasMetres = s.params.y * 4.0f + r / p.uvPerMetreAtZ * min(tanN, 4.0f);
    float ref = p.near / max(p.z - biasMetres, 1e-4f);
    float3 acc = 0.0f;
    for (uint i = 0; i < 4u; ++i) {
        float2 uv = clamp(p.uv + rot * nf_vogel16[i * 4u + 2u] * r, p.tileMin, p.tileMax);
        float td = tintDepth.sample(nf_shadow_point, uv, level(0));
        bool behind = td > 0.0f && ref < td;
        acc += behind ? tint.sample(nf_shadow_linear, uv, level(0)).rgb : float3(1.0f);
    }
    return acc * 0.25f;
}

// Normal offset for a face: params.z texels at the receiver depth, more on
// surfaces tilted away from the light.
inline float3 nf_local_offset_position(NFLocalShadow s, float3 P, float3 N, float NdotL, float atlasSize) {
    float4 clip = s.viewProj * float4(P, 1.0f);
    float z = max(clip.w, 1e-4f);
    float f = length(float3(s.viewProj[0].x, s.viewProj[1].x, s.viewProj[2].x));
    float tileTexels = s.atlasRect.z * atlasSize;
    float texelWorld = 2.0f * z / (f * tileTexels);
    float sinN = sqrt(saturate(1.0f - NdotL * NdotL));
    return P + N * (s.params.z * texelWorld * (0.35f + sinN));
}

// MARK: - Public API (NFLightingResources)

inline float3 nf_moon_visibility(constant NFLightingResources& R, float3 P, float3 N, float linearDepth, float noise) {
    if ((R.flags & NFLightingFlagShadows) == 0u) return float3(1.0f);
    constant NFShadowData& data = *R.shadowData;
    NFMoonLookup m = nf_moon_lookup(data, P, N, linearDepth);
    if (m.backFacing) return float3(0.0f);
    if (!m.valid) return float3(1.0f);
    float radius;
    float vis = nf_moon_opaque_visibility(R.shadowCascades, data, m, (R.flags & NFLightingFlagPCSS) != 0u, P, N, noise, radius);
    if (vis <= 0.0f || (R.flags & NFLightingFlagTranslucency) == 0u) return float3(vis);
    NFCascadeProjection p = nf_cascade_project(data, m.cascade, nf_moon_offset_position(data, m.cascade, m, P, N));
    float3 tint = nf_cascade_tint(R.cascadeTint, R.cascadeTintDepth, m.cascade, p, radius, m.NdotL,
                                  data.params.y + 0.5f * data.cascadeTexelWorldSize[m.cascade], noise);
    return vis * mix(tint, float3(1.0f), m.fade);
}

inline float3 nf_area_light_visibility(constant NFLightingResources& R, NFAreaLight light, float3 P, float3 N, float noise) {
    if (light.shadowIndex < 0 || (R.flags & NFLightingFlagShadows) == 0u) return float3(1.0f);
    float3 d = P - light.position.xyz;
    uint face = nf_shadow_face(light, d);
    if (face == NF_INVALID_INDEX) return float3(1.0f);
    NFLocalShadow s = R.localShadows[uint(light.shadowIndex) + face];
    if (s.atlasRect.z <= 0.0f) return float3(1.0f);   // tile not rendered yet
    float atlasSize = float(R.shadowAtlas.get_width());
    bool hasNormal = dot(N, N) > 0.5f;
    float NdotL = hasNormal ? saturate(dot(N, normalize(-d))) : 1.0f;
    float3 Po = hasNormal ? nf_local_offset_position(s, P, N, NdotL, atlasSize) : P;
    NFLocalProjection p = nf_local_project(s, Po, atlasSize);
    float radius;
    float vis = nf_local_filter(R.shadowAtlas, s, p, NdotL, (R.flags & NFLightingFlagPCSS) != 0u, noise, radius);
    if (vis <= 0.0f || (R.flags & NFLightingFlagTranslucency) == 0u) return float3(vis);
    return vis * nf_local_tint(R.atlasTint, R.atlasTintDepth, s, p, radius, NdotL, noise);
}

// MARK: - Split visibility (opaque part and glass tint apart)
//
// DeferredLightingPass computes the opaque part in its own small kernel and
// stores it, then multiplies in the tint while lighting. The two together
// give the same answer as nf_moon_visibility / nf_area_light_visibility.

// Moon, casters that block light only.
inline float nf_moon_opaque_visibility_at(constant NFLightingResources& R, float3 P, float3 N, float linearDepth, float noise) {
    if ((R.flags & NFLightingFlagShadows) == 0u) return 1.0f;
    constant NFShadowData& data = *R.shadowData;
    NFMoonLookup m = nf_moon_lookup(data, P, N, linearDepth);
    if (m.backFacing) return 0.0f;
    if (!m.valid) return 1.0f;
    float radius;
    return nf_moon_opaque_visibility(R.shadowCascades, data, m, (R.flags & NFLightingFlagPCSS) != 0u, P, N, noise, radius);
}

// Moon, the colour of glass in between (1 when the scene has no glass).
inline float3 nf_moon_tint(constant NFLightingResources& R, float3 P, float3 N, float linearDepth, float noise) {
    if ((R.flags & NFLightingFlagShadows) == 0u || (R.flags & NFLightingFlagTranslucency) == 0u) return float3(1.0f);
    constant NFShadowData& data = *R.shadowData;
    NFMoonLookup m = nf_moon_lookup(data, P, N, linearDepth);
    if (m.backFacing || !m.valid) return float3(1.0f);
    NFCascadeProjection p = nf_cascade_project(data, m.cascade, nf_moon_offset_position(data, m.cascade, m, P, N));
    float3 tint = nf_cascade_tint(R.cascadeTint, R.cascadeTintDepth, m.cascade, p, 2.0f / float(R.shadowCascades.get_width()),
                                  m.NdotL, data.params.y + 0.5f * data.cascadeTexelWorldSize[m.cascade], noise);
    return mix(tint, float3(1.0f), m.fade);
}

// Local light, casters that block light only.
inline float nf_area_light_opaque_visibility(constant NFLightingResources& R, NFAreaLight light, float3 P, float3 N, float noise) {
    if (light.shadowIndex < 0 || (R.flags & NFLightingFlagShadows) == 0u) return 1.0f;
    float3 d = P - light.position.xyz;
    uint face = nf_shadow_face(light, d);
    if (face == NF_INVALID_INDEX) return 1.0f;
    NFLocalShadow s = R.localShadows[uint(light.shadowIndex) + face];
    if (s.atlasRect.z <= 0.0f) return 1.0f;
    float atlasSize = float(R.shadowAtlas.get_width());
    bool hasNormal = dot(N, N) > 0.5f;
    float NdotL = hasNormal ? saturate(dot(N, normalize(-d))) : 1.0f;
    float3 Po = hasNormal ? nf_local_offset_position(s, P, N, NdotL, atlasSize) : P;
    NFLocalProjection p = nf_local_project(s, Po, atlasSize);
    float radius;
    return nf_local_filter(R.shadowAtlas, s, p, NdotL, (R.flags & NFLightingFlagPCSS) != 0u, noise, radius);
}

// Local light, the colour of glass in between.
inline float3 nf_area_light_tint(constant NFLightingResources& R, NFAreaLight light, float3 P, float3 N, float noise) {
    if (light.shadowIndex < 0 || (R.flags & NFLightingFlagShadows) == 0u || (R.flags & NFLightingFlagTranslucency) == 0u)
        return float3(1.0f);
    float3 d = P - light.position.xyz;
    uint face = nf_shadow_face(light, d);
    if (face == NF_INVALID_INDEX) return float3(1.0f);
    NFLocalShadow s = R.localShadows[uint(light.shadowIndex) + face];
    if (s.atlasRect.z <= 0.0f) return float3(1.0f);
    float atlasSize = float(R.shadowAtlas.get_width());
    bool hasNormal = dot(N, N) > 0.5f;
    float NdotL = hasNormal ? saturate(dot(N, normalize(-d))) : 1.0f;
    float3 Po = hasNormal ? nf_local_offset_position(s, P, N, NdotL, atlasSize) : P;
    NFLocalProjection p = nf_local_project(s, Po, atlasSize);
    return nf_local_tint(R.atlasTint, R.atlasTintDepth, s, p, 2.0f * p.texelUV, NdotL, noise);
}

// One bilinear comparison tap plus the tint (for fog and other many-sample uses).
inline float3 nf_moon_visibility_fast(constant NFLightingResources& R, float3 P) {
    if ((R.flags & NFLightingFlagShadows) == 0u) return float3(1.0f);
    constant NFShadowData& data = *R.shadowData;
    if (data.params.w == 0.0f || data.cascadeCount == 0u) return float3(1.0f);
    uint c;
    float blend;
    if (!nf_select_cascade(data, P, c, blend)) return float3(1.0f);
    NFCascadeProjection p = nf_cascade_project(data, c, P);
    float bias = (data.params.y + data.cascadeTexelWorldSize[c]) * p.depthPerMetre;
    float v = R.shadowCascades.sample_compare(nf_shadow_compare, p.uv, c, p.depth + bias, level(0));
    if ((R.flags & NFLightingFlagTranslucency) != 0u && v > 0.0f) {
        float td = R.cascadeTintDepth.sample(nf_shadow_point, p.uv, c, level(0));
        if (td > 0.0f && p.depth + 4.0f * bias < td) return v * R.cascadeTint.sample(nf_shadow_linear, p.uv, c, level(0)).rgb;
    }
    return float3(v);
}

inline float3 nf_area_light_visibility_fast(constant NFLightingResources& R, NFAreaLight light, float3 P) {
    if (light.shadowIndex < 0 || (R.flags & NFLightingFlagShadows) == 0u) return float3(1.0f);
    uint face = nf_shadow_face(light, P - light.position.xyz);
    if (face == NF_INVALID_INDEX) return float3(1.0f);
    NFLocalShadow s = R.localShadows[uint(light.shadowIndex) + face];
    if (s.atlasRect.z <= 0.0f) return float3(1.0f);
    NFLocalProjection p = nf_local_project(s, P, float(R.shadowAtlas.get_width()));
    float ref = p.near / max(p.z - s.params.y - 2.0f * p.texelUV / p.uvPerMetreAtZ, 1e-4f);
    float2 uv = clamp(p.uv, p.tileMin, p.tileMax);
    float v = R.shadowAtlas.sample_compare(nf_shadow_compare, uv, ref, level(0));
    if ((R.flags & NFLightingFlagTranslucency) != 0u && v > 0.0f) {
        float td = R.atlasTintDepth.sample(nf_shadow_point, uv, level(0));
        if (td > 0.0f && ref < td) return v * R.atlasTint.sample(nf_shadow_linear, uv, level(0)).rgb;
    }
    return float3(v);
}

// MARK: - Original signatures (no tint)

// Visibility [0, 1] of the moon at a world position. `noise` in [0, 1)
// rotates the PCSS kernel per pixel.
inline float nf_directional_shadow(depth2d_array<float> cascades, constant NFShadowData& data,
                                   float3 worldPosition, float3 normal, float linearDepth, float noise) {
    NFMoonLookup m = nf_moon_lookup(data, worldPosition, normal, linearDepth);
    if (m.backFacing) return 0.0f;
    if (!m.valid) return 1.0f;
    float radius;
    return nf_moon_opaque_visibility(cascades, data, m, true, worldPosition, normal, noise, radius);
}

// Visibility [0, 1] of a local light from its first shadow face only (right
// for spot lights with a cone of 60 degrees or less; prefer
// nf_area_light_visibility, which picks the right face for every shape).
inline float nf_local_light_shadow(depth2d<float> atlas, device const NFLocalShadow* shadows, int shadowIndex,
                                   float3 worldPosition, float3 normal, float noise) {
    if (shadowIndex < 0) return 1.0f;
    NFLocalShadow s = shadows[shadowIndex];
    if (s.atlasRect.z <= 0.0f) return 1.0f;
    float atlasSize = float(atlas.get_width());
    float4 clip = s.viewProj * float4(worldPosition, 1.0f);
    if (clip.w <= 0.0f || any(abs(clip.xy) > clip.w)) return 1.0f;
    bool hasNormal = dot(normal, normal) > 0.5f;
    float3 Po = hasNormal ? nf_local_offset_position(s, worldPosition, normal, 0.7f, atlasSize) : worldPosition;
    NFLocalProjection p = nf_local_project(s, Po, atlasSize);
    float radius;
    return nf_local_filter(atlas, s, p, 0.7f, true, noise, radius);
}

#endif // NF_SHADOWS_H
