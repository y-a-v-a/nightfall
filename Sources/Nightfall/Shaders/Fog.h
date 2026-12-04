// Fog.h — applying the volumetric fog. Owner: VolumetricFogPass. Read by
// WaterPass and TransparentPass, which fog each layer at its own depth.
//
// The fog has two parts:
//
//  * Near: fogVolume, rgba16Float 3D (160 x 88 x 64 by default) covering the
//    view frustum out to `range` metres (NFSceneUniforms.fogAlbedo.w, 160 by
//    default). Texel (x, y, z) holds in-scattered radiance (rgb, nits) and
//    transmittance (a), integrated from the camera to the far side of slice z.
//    Slices are exponential in linear depth: slice boundary w in [0, 1] sits at
//    depth NF_FOG_SLICE_A * ((1 + range / NF_FOG_SLICE_A)^w - 1), so slice 0 is
//    about 14 cm deep and the last about 10 m. Cleared to (0, 0, 0, 1).
//
//  * Far: fogFarScatter and fogFarTransmittance, rgba16Float at half render
//    resolution, the half-res raymarch from `range` to the opaque surface (or
//    to Environment.fog.maxDistance for sky pixels). Scatter rgb = in-scattered
//    radiance (nits), scatter a = linear depth where the segment ends
//    (negated for sky pixels);
//    transmittance rgb = transmittance of the segment (chromatic: includes the
//    air's aerial perspective for geometry), a = grey.
//
// Usage for a transparent layer at linear depth z seen through pixel uv:
//
//   color = nf_apply_fog(color, uv, z, fogVolume, fogFarScatter, fogFarTransmittance,
//                        scene.uniforms->fogAlbedo.w);
//
// with textures from the frame keys .fogVolume, .fogFarScatter and
// .fogFarTransmittance. Blend the layer's coverage after fogging. Cost: one 3D
// and two 2D bilinear fetches.
//
// Single source of truth for extinction along a view ray. Everything that
// dims light on its way to the camera uses what this pass computed, so a
// light is dimmed exactly once and by the same amount as the surface behind it:
//   on screen   nf_fog_transmittance(): the fog textures above (near froxels
//               times the far raymarch, which includes the air's aerial
//               perspective for geometry). DistantLightsPass runs after this
//               pass and dims every city light with it.
//   off screen  atmo_view_transmittance() in Atmosphere.h: the same medium
//               (height fog, marine layer, air) integrated in closed form, for
//               the distant-light panorama used by reflections.

#ifndef NF_FOG_H
#define NF_FOG_H

#include "Common.h"

// Depth (m) that shapes the exponential slice distribution.
#define NF_FOG_SLICE_A 2.0f

// Linear depth (m) -> slice boundary coordinate w in [0, 1].
inline float nf_fog_slice_coord(float linearDepth, float range) {
    return saturate(log(1.0f + max(linearDepth, 0.0f) / NF_FOG_SLICE_A) / log(1.0f + range / NF_FOG_SLICE_A));
}

// Slice boundary coordinate w in [0, 1] -> linear depth (m).
inline float nf_fog_slice_depth(float w, float range) {
    return NF_FOG_SLICE_A * (pow(1.0f + range / NF_FOG_SLICE_A, w) - 1.0f);
}

constexpr sampler nf_fog_sampler(filter::linear, address::clamp_to_edge);

// Near fog only: in-scattering (rgb) and transmittance (a) between the camera
// and a point at `linearDepth` (clamped to `range`) through pixel uv.
inline float4 nf_sample_fog(texture3d<float> fogVolume, float2 uv, float linearDepth, float range) {
    float w = nf_fog_slice_coord(min(linearDepth, range), range);
    float slices = float(fogVolume.get_depth());
    // Texel z stores the integral up to boundary z + 1, so shift by one slice.
    float4 f = fogVolume.sample(nf_fog_sampler, float3(uv, w - 0.5f / slices), level(0));
    // Inside the first slice, fade towards "no fog" at the camera.
    return mix(float4(0.0f, 0.0f, 0.0f, 1.0f), f, saturate(w * slices));
}

inline float3 nf_apply_fog(float3 color, float4 fog) {
    return color * fog.a + fog.rgb;
}

// Far fog only, from `range` to `linearDepth`, from the half-resolution far
// textures (bilinear). `farValid`: their valid region this frame,
// nf_render_valid(0.5f, frame) (render-size textures, Common.h). Returns scatter (rgb) and grey transmittance (a);
// `transmittance` receives the chromatic transmittance. Assumes uniform
// extinction along the segment to scale the stored full segment.
inline float4 nf_sample_fog_far(texture2d<float> farScatter, texture2d<float> farTransmittance, float2 uv, float2 farValid,
                                float linearDepth, float range, thread float3& transmittance) {
    transmittance = float3(1.0f);
    if (linearDepth <= range) return float4(0.0f, 0.0f, 0.0f, 1.0f);
    float2 tuv = nf_region_uv(uv, farValid, farScatter);
    float4 s = farScatter.sample(nf_fog_sampler, tuv, level(0));
    float4 t = farTransmittance.sample(nf_fog_sampler, tuv, level(0));
    float end = max(abs(s.a), range + 1.0f);
    float f = saturate((linearDepth - range) / (end - range));
    float3 T = clamp(t.rgb, float3(1e-4f), float3(1.0f));
    float3 Tf = pow(T, float3(f));
    float g = max(1.0f - t.a, 1e-4f);
    float scale = 1.0f - t.a > 1e-3f ? (1.0f - pow(max(t.a, 1e-4f), f)) / g : f;
    transmittance = Tf;
    return float4(s.rgb * scale, dot(Tf, float3(0.2126f, 0.7152f, 0.0722f)));
}

// Transmittance (rgb) of the whole fog, near froxels times far raymarch,
// between the camera and a point at `linearDepth` seen through pixel `uv`:
// the factor the fog composite multiplied the surface at that depth by.
inline float3 nf_fog_transmittance(float2 uv, float linearDepth, texture3d<float> fogVolume,
                                   texture2d<float> fogFarScatter, texture2d<float> fogFarTransmittance, float2 farValid, float range) {
    float nearT = nf_sample_fog(fogVolume, uv, linearDepth, range).a;
    float3 farT;
    nf_sample_fog_far(fogFarScatter, fogFarTransmittance, uv, farValid, linearDepth, range, farT);
    return nearT * farT;
}

// The whole fog (near froxels and far raymarch) for a surface of radiance
// `color` at linear depth `linearDepth` seen through pixel `uv` (0..1).
// `range` = NFSceneUniforms.fogAlbedo.w.
inline float3 nf_apply_fog(float3 color, float2 uv, float linearDepth,
                           texture3d<float> fogVolume, texture2d<float> fogFarScatter,
                           texture2d<float> fogFarTransmittance, float2 farValid, float range) {
    float4 nearFog = nf_sample_fog(fogVolume, uv, linearDepth, range);
    float3 farT;
    float4 farFog = nf_sample_fog_far(fogFarScatter, fogFarTransmittance, uv, farValid, linearDepth, range, farT);
    return nearFog.rgb + nearFog.a * (farFog.rgb + farT * color);
}

#endif // NF_FOG_H
