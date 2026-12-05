// Transparent.metal — TransparentPass. Stage 7 of the article.
//
// Forward-shaded glass (alpha-blend materials), drawn back to front over the
// lit, fogged scene. Each pane is treated as a thin slab of glass.
//
// Blending uses two outputs per pixel (dual-source blending):
//   result = added + transmittance * behind
// `added` is the light the pane sends to the eye itself: reflection, lamp
// highlights, emission and, for frosted glass, the blurred scene behind it.
// `transmittance` is the per-channel fraction of the scene behind that gets
// through. So tinted glass really filters colour instead of fading to grey.
//
// Thin slab: a single surface reflects R (exact Fresnel). Light bounces back
// and forth inside the slab, so in total it reflects R + T^2 R / (1 - R^2) and
// lets through T^2 / (1 - R^2), with T = 1 - R. The tint is given for light
// going straight through and is raised to 1 / cos(refraction angle) for
// slanted paths.
//
// Each pane is one draw (both faces of a double-sided pane are the same slab).
// Every layer gets the cheap shading: Fresnel, tint, frosting, fog, and a sky +
// distant-city reflection. Only the front-most pane at each pixel gets the traced
// reflection (ForwardReflections, half resolution, read through
// fw_front_reflection) and lamp highlights (fw_eval_specular_lights, which skips
// lights that cannot make a visible highlight). Traced reflections leave out light
// bulbs, so each lamp shows up once: as its analytic highlight.
//
// Fog is applied per pane at the pane's own depth.
//
// Motion: glass writes no depth. A second, cheap draw blends the pane's own
// velocity into the velocity buffer, weighted by how much of the pixel is
// "about the pane" (reflection, frosting) rather than the scene behind it.
// Reflections move like their virtual image behind the mirror.

#include "ForwardShading.h"
#include "SceneAccess.h"

// Keep in sync with TransparentPass.swift (TransparentParams).
struct TransparentParams {
    float4 settings;   // x = 1 when fw.mirrorRaw holds this frame's mirror mask (PlanarMirrors.h),
                       // y = roughest glass that counts as a mirror, zw unused
    float4 misc;       // x frame index, y largest copy mip, z pixel angle (rad), w 1 when ForwardReflections ran
};

struct GlassVaryings {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float4 tangent;
    float2 uv;
    float4 color;
    float3 prevWorld;
};

vertex GlassVaryings transparent_vertex(uint vid [[vertex_id]],
                                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                        constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                        constant NFDrawData& draw [[buffer(NFBufferIndexPass)]]) {
    NFVertex v = scene.vertices[vid];
    NFInstance inst = scene.instances[draw.instanceIndex];
    float4 world = inst.modelMatrix * float4(v.position, 1.0f);
    float3x3 nm = float3x3(inst.normalMatrix[0].xyz, inst.normalMatrix[1].xyz, inst.normalMatrix[2].xyz);
    float3x3 m3 = float3x3(inst.modelMatrix[0].xyz, inst.modelMatrix[1].xyz, inst.modelMatrix[2].xyz);
    GlassVaryings o;
    o.position = frame.viewProj * world;
    o.world = world.xyz;
    o.prevWorld = (inst.prevModelMatrix * float4(v.position, 1.0f)).xyz;
    o.normal = nm * v.normal;
    o.tangent = float4(m3 * v.tangent.xyz, v.tangent.w * nf_handedness(m3));   // a mirrored instance flips the bitangent
    o.uv = v.uv0;
    o.color = nf_unpack_rgba8(v.color);
    return o;
}

// Thin-slab optics of a pane seen at NdotV: total reflectance and per-channel transmittance.
struct GlassSlab {
    float R;                     // one surface
    float Rtotal;                // both surfaces with inter-reflections
    float3 transmittance;
    float n;
};

inline GlassSlab tr_slab(NFMaterial m, float NdotV) {
    GlassSlab g;
    g.n = m.ior > 1.0f ? m.ior : 1.5f;
    g.R = fw_fresnel_dielectric(NdotV, 1.0f / g.n);
    float T = 1.0f - g.R;
    g.Rtotal = g.R + T * T * g.R / max(1.0f - g.R * g.R, 1e-4f);
    float Ttotal = T * T / max(1.0f - g.R * g.R, 1e-4f);
    float cosT = sqrt(max(1.0f - (1.0f - NdotV * NdotV) / (g.n * g.n), 1e-4f));
    g.transmittance = Ttotal * pow(max(m.transmission.rgb, float3(1e-4f)), 1.0f / cosT) * m.transmission.a;
    return g;
}

// Shading normal of the pane, facing the eye.
inline float3 tr_normal(GlassVaryings in, bool frontFacing, NFSurface s, float3 V) {
    float3 N = normalize(in.normal);
    if (!frontFacing) N = -N;
    N = nf_apply_normal_map(N, in.tangent, s.tangentNormal);
    if (dot(N, V) < 0.0f) N = reflect(N, V);
    return N;
}

struct GlassOut {
    float4 added [[color(0), index(0)]];
    float4 transmittance [[color(0), index(1)]];
};

// One draw per pane (a thin slab), back to front, dual-source blended:
// result = added + transmittance * behind.
// Every layer: Fresnel, tint, frosting, fog at its own depth, sky + panorama reflection.
// Front-most layer only: the traced reflection (ForwardReflections) and lamp highlights.
fragment GlassOut transparent_fragment(GlassVaryings in [[stage_in]],
                                       bool frontFacing [[front_facing]],
                                       constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                       constant TransparentParams& p [[buffer(NFBufferIndexPass + 1)]],
                                       constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 2)]],
                                       texture2d<float> sceneCopy [[texture(0)]],
                                       texture2d<float> skyViewLUT [[texture(1)]],
                                       texture2d<float> panorama [[texture(2)]],
                                       texture3d<float> fogVolume [[texture(3)]],
                                       texture2d<float> fogFarScatter [[texture(4)]],
                                       texture2d<float> fogFarTransmittance [[texture(5)]],
                                       depth2d<float, access::read> frontDepth [[texture(6)]],
                                       texture2d<float> reflAccum [[texture(7)]],
                                       texture2d<float> reflGuide [[texture(8)]],
                                       texture2d<float> mirrorRaw [[texture(9)]],
                                       constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                       constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    constant NFSceneUniforms& su = *scene.uniforms;
    NFMaterial m = scene.materials[draw.materialIndex];
    NFSurface s = nf_eval_material(scene, m, in.uv, in.color, 0.0f);
    float3 cam = frame.cameraPosition.xyz;
    float3 P = in.world;
    float3 V = normalize(cam - P);
    float3 N = tr_normal(in, frontFacing, s, V);
    float NdotV = max(dot(N, V), 1e-3f);
    float2 uv = in.position.xy * frame.invRenderSize;
    float paneDepth = fw_view_depth(in.position);
    float roughness = max(s.roughness, 0.02f);
    GlassSlab g = tr_slab(m, NdotV);
    float3 transmittance = g.transmittance;
    float3 Rdir = reflect(-V, N);

    bool front = p.misc.w > 0.0f && fw_is_front(frontDepth, in.position);
    float3 reflected = 0.0f;
    if (front) {
        // The traced reflection holds hits and sky; the city lights are added here, at this
        // pixel's own mirror direction and rebuilt as sharp points (ForwardPanorama.h), because a
        // flat pane is a mirror: clean glass shows faint, sharp reflections of the lights only.
        float4 t = fw_front_reflection(reflAccum, reflGuide, in.position.xy, paneDepth, frame.invRenderSize, fw_reflection_valid(reflAccum, frame));
        // A pane in one of this frame's mirror planes: DistantLightsPass draws each city light here as an
        // exact mirrored point (weighted by the same reflectance and miss fraction), so leave them out.
        bool mirrored = p.settings.x > 0.0f && mirrorRaw.read(uint2(in.position.xy)).g > 0.5f;
        float3 lights = mirrored ? float3(0.0f) : fw_distant_light_mirror(panorama, Rdir, fw_pixel_angle(frame));
        reflected = t.w >= 0.0f ? t.rgb + lights * fw_front_miss_fraction(t.w)
                                : nf_sample_sky(skyViewLUT, Rdir) + lights;
    } else if (p.settings.x > 0.0f && roughness <= p.settings.y) {
        // A smooth pane behind the front one (seen through it). Its mirror image of the city is second
        // order: it is seen through another pane, and it mostly looks back into the lit room, which the
        // panorama cannot see blocking it (it drew the city there as soft blobs). The mirrored lights
        // stand for the front pane only, so leave the city out here and keep the sky.
        reflected = nf_sample_sky(skyViewLUT, Rdir);
    } else {
        reflected = fw_sky_radiance(skyViewLUT, panorama, Rdir);
    }
    float3 color = g.Rtotal * reflected;

    // Lamp highlights: front layer only, and only lights that can make a visible one.
    // Light bulbs are left out of traced reflections, so each light is counted once.
    float3 f0 = float3((g.n - 1.0f) * (g.n - 1.0f) / ((g.n + 1.0f) * (g.n + 1.0f)));
    if (front) {
        float noise = nf_shadow_noise(uint2(in.position.xy), frame.frameIndex);
        float3 spec = fw_eval_specular_lights(scene, lighting, uv, paneDepth, P, N, V, f0, roughness, noise,
                                              fw_pixel_angle(frame));
        spec += fw_moon_specular(scene, lighting, P, N, V, f0, roughness, paneDepth, noise);
        color += spec * (g.Rtotal / max(g.R, 1e-4f));      // the back face reflects the lamp too
    }
    // Non-clear glass (painted, opal): a little ambient diffuse, plus any emission.
    float opaquePart = 1.0f - m.transmission.a;
    color += s.emissive + s.albedo * opaquePart * su.ambient.rgb;

    // Frosted glass: the scene behind, blurred by the roughness, bent by refraction.
    // The scene copy is already fogged (in front of the pane too), so this part is
    // kept apart and not fogged again below.
    float frost = smoothstep(0.04f, 0.3f, roughness);
    float3 clearTransmittance = transmittance;      // through the pane, frosted or not
    float3 frosted = 0.0f;
    if (frost > 0.0f) {
        float3 Tdir = refract(-V, N, 1.0f / g.n);
        float3 behind = fw_project(P + Tdir * 0.3f, frame);
        float blurLod = clamp(log2(max(1.0f, roughness * 0.25f * frame.renderSize.y)), 0.0f, p.misc.y);
        frosted = transmittance * frost * sceneCopy.sample(nf_linear_clamp, nf_region_uv_lod(behind.xy, frame.renderSize, sceneCopy, blurLod),
                                                           level(blurLod)).rgb;
        transmittance *= 1.0f - frost;
    }

    // Fog for this pane: what the pane adds itself is fogged at its own depth.
    // The light that comes through it (the blend's transmittance x the scene
    // behind, and the frosted part) already holds the fog in front of the pane,
    // which the pane's transmittance dims as well: give that fog back for all
    // the light through the pane, per channel, so coloured glass does not tint
    // the fog in front of it. With F the fog in front (T, S) and t the pane's
    // transmittance: T * own + t * (scene - S) + S = T * own + t * scene + S * (1 - t).
    FWFog fog = fw_fog_sample(fogVolume, fogFarScatter, fogFarTransmittance, uv, nf_render_valid(0.5f, frame), paneDepth, su);
    color = color * fog.transmittance + frosted + fog.scatter * (1.0f - saturate(clearTransmittance));

    GlassOut o;
    o.added = float4(min(color, float3(60000.0f)), 0.0f);
    o.transmittance = float4(saturate(transmittance), 1.0f);
    return o;
}

// Front-surface pre-pass (ForwardReflections): normal, roughness and total reflectance
// of the pane at this pixel.
fragment float4 transparent_front_fragment(GlassVaryings in [[stage_in]],
                                           bool frontFacing [[front_facing]],
                                           constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                           constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                           constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFMaterial m = scene.materials[draw.materialIndex];
    NFSurface s = nf_eval_material(scene, m, in.uv, in.color, 0.0f);
    float3 V = normalize(frame.cameraPosition.xyz - in.world);
    float3 N = tr_normal(in, frontFacing, s, V);
    GlassSlab g = tr_slab(m, max(dot(N, V), 1e-3f));
    return float4(nf_oct_encode(N), max(s.roughness, 0.02f), max(g.Rtotal, 1e-3f));
}

// Velocity: blended with alpha = how much the pixel shows the pane rather than the
// scene behind it. Uses only cheap terms (Fresnel, frost), not the full shading.
fragment float4 transparent_velocity_fragment(GlassVaryings in [[stage_in]],
                                              bool frontFacing [[front_facing]],
                                              constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                              constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                              constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFMaterial m = scene.materials[draw.materialIndex];
    float3 V = normalize(frame.cameraPosition.xyz - in.world);
    float3 N = normalize(in.normal);
    if (dot(N, V) < 0.0f) N = -N;
    float n = m.ior > 1.0f ? m.ior : 1.5f;
    float R = fw_fresnel_dielectric(dot(N, V), 1.0f / n);
    float Rtotal = R + (1.0f - R) * (1.0f - R) * R / max(1.0f - R * R, 1e-4f);
    float frost = smoothstep(0.04f, 0.3f, max(m.roughness, 0.02f));
    float opaque = 1.0f - m.transmission.a;
    // The pane surface itself (frosted or painted) moves with the pane...
    float4 c = frame.viewProjNoJitter * float4(in.world, 1.0f);
    float4 pr = frame.prevViewProjNoJitter * float4(in.prevWorld, 1.0f);
    float2 surface = nf_ndc_to_uv(c.xy / c.w) - nf_ndc_to_uv(pr.xy / pr.w);
    // ...a clear reflection moves like its virtual image (assumed 10 m behind the pane).
    float2 mirrored = fw_static_velocity(in.world - V * 10.0f, frame);
    float surfaceWeight = max(frost, opaque);
    float reflectWeight = smoothstep(0.25f, 0.7f, Rtotal) * (1.0f - surfaceWeight);
    float a = saturate(surfaceWeight + reflectWeight);
    float2 v = a > 0.0f ? (surface * surfaceWeight + mirrored * reflectWeight) / a : float2(0.0f);
    return float4(v, 0.0f, a);
}
