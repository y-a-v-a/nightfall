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
// Reflections: the `reflections` texture where it is valid for this pane (see
// tr_reflections_valid), else screen-space march, else BVH ray, else sky +
// distant-city panorama. Lamp highlights go through fw_eval_local_lights
// (ForwardShading.h): clustered LTC area lights with shadow-map visibility.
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
    float4 settings;   // x reflection steps, y ray traced (1/0), z second-surface reflection (1/0), w glass thickness (m)
    float4 misc;       // x frame index, y largest copy mip, z pixel angle (rad), w 0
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
    o.tangent = float4(m3 * v.tangent.xyz, v.tangent.w);
    o.uv = v.uv0;
    o.color = nf_unpack_rgba8(v.color);
    return o;
}

// Everything about the pane at this pixel, shared by the colour and velocity outputs.
struct GlassShading {
    float3 added;
    float3 transmittance;
    float reflectance;           // luminance of the total reflectance
    float frost;                 // 0 clear .. 1 fully frosted
    float reflectionDistance;
};

// The `reflections` texture holds the reflection of the *opaque* surface behind the
// pane, computed with that surface's normal and roughness. It is only the pane's
// reflection when that surface lies in the pane's plane (glass resting on a mirror
// or a polished counter): same normal, same depth, and the pass is confident.
inline bool tr_reflections_valid(float4 refl, float3 gbufferNormal, float3 N, float opaqueDepth, float paneDepth) {
    return refl.a > 0.5f && dot(gbufferNormal, N) > 0.999f && abs(opaqueDepth - paneDepth) < 0.03f;
}

inline GlassShading tr_shade(GlassVaryings in, bool frontFacing, constant TransparentParams& p,
                             constant NFDrawData& draw, constant NFLightingResources& lighting,
                             texture2d<float> sceneCopy, texture2d<float> linearDepth, texture2d<float> skyViewLUT,
                             texture2d<float> panorama, texture3d<float> fogVolume, texture2d<float> reflections,
                             texture2d<float> gbufferNormal, texture2d<float> fogFarScatter,
                             texture2d<float> fogFarTransmittance, constant NFFrameUniforms& frame, constant NFSceneResources& scene) {
    constant NFSceneUniforms& su = *scene.uniforms;
    NFMaterial m = scene.materials[draw.materialIndex];
    NFSurface s = nf_eval_material(scene, m, in.uv, in.color, 0.0f);
    float3 cam = frame.cameraPosition.xyz;
    float3 P = in.world;
    float distance = length(cam - P);
    float3 V = (cam - P) / distance;
    float3 N = normalize(in.normal);
    if (!frontFacing) N = -N;
    N = nf_apply_normal_map(N, in.tangent, s.tangentNormal);
    if (dot(N, V) < 0.0f) N = reflect(N, V);          // keep shading normals facing the eye
    float NdotV = max(dot(N, V), 1e-3f);
    float2 uv = in.position.xy * frame.invRenderSize;
    float paneDepth = in.position.w;

    float n = m.ior > 1.0f ? m.ior : 1.5f;
    float roughness = max(s.roughness, 0.02f);
    float R = fw_fresnel_dielectric(NdotV, 1.0f / n);
    float T = 1.0f - R;
    float Rtotal = R + T * T * R / max(1.0f - R * R, 1e-4f);
    float Ttotal = T * T / max(1.0f - R * R, 1e-4f);
    float cosT = sqrt(max(1.0f - (1.0f - NdotV * NdotV) / (n * n), 1e-4f));
    float amount = m.transmission.a;
    float3 tint = pow(max(m.transmission.rgb, float3(1e-4f)), 1.0f / cosT);
    float3 transmittance = Ttotal * tint * amount;

    // Reflection.
    FWReflectionInputs env = { sceneCopy, linearDepth, skyViewLUT, panorama };
    float jitter = nf_ign(in.position.xy, uint(p.misc.x));
    float3 Rdir = reflect(-V, N);
    float lod = clamp(roughness * p.misc.y * 1.5f, 0.0f, p.misc.y);
    uint2 pixel = uint2(in.position.xy);
    float4 stored = reflections.read(pixel);
    float3 gN = nf_oct_decode(gbufferNormal.read(pixel).rg);
    float opaqueDepth = linearDepth.read(pixel).r;
    FWReflection front;
    if (tr_reflections_valid(stored, gN, N, opaqueDepth, paneDepth)) {
        front.radiance = stored.rgb;
        front.distance = 10.0f;
    } else {
        front = fw_reflection(scene, env, P + N * 0.005f, Rdir, fw_reflection_steps(p.settings.x, Rtotal), lod,
                              p.settings.y > 0.0f && Rtotal > 0.12f, jitter, frame);
    }
    float3 reflected = R * front.radiance;
    float backWeight = Rtotal - R;                    // light that bounced off the back face
    if (p.settings.z > 0.0f && backWeight > 0.02f) {
        // The back face's image is shifted sideways by 2 t tan(theta_t) along the surface.
        float3 along = normalize(-V - N * dot(-V, N) + 1e-5f);
        float shift = 2.0f * p.settings.w * sqrt(max(1.0f - cosT * cosT, 0.0f)) / cosT;
        float3 P2 = P - N * p.settings.w + along * shift;
        float3 r2 = 0.0f;
        float d2 = 0.0f;
        float c2 = fw_ssr(env, P2, Rdir, uint(p.settings.x) / 2u, lod, jitter, frame, r2, d2);
        float3 back = mix(front.radiance, r2, c2);
        reflected += backWeight * back * tint * tint;   // crosses the glass twice
    } else {
        reflected += backWeight * front.radiance;
    }

    // Lamp highlights (front face, plus the back face seen through the glass) and any
    // diffuse part of non-clear glass.
    float3 diffuseColor = s.albedo * (1.0f - amount);
    float3 diffuse = 0.0f, specular = 0.0f;
    float3 f0 = float3((n - 1.0f) * (n - 1.0f) / ((n + 1.0f) * (n + 1.0f)));
    float shadowNoise = nf_shadow_noise(pixel, frame.frameIndex);
    fw_eval_local_lights(scene, lighting, uv, paneDepth, P, N, V, diffuseColor, f0, roughness, shadowNoise, diffuse, specular);
    float3 color = reflected + specular * (1.0f + Ttotal) + diffuse + s.emissive + diffuseColor * su.ambient.rgb;
    color += fw_moon_specular(scene, lighting, P, N, V, f0, roughness, paneDepth, shadowNoise);

    // Frosted glass: the scene behind is blurred by the roughness, and seen bent by refraction.
    float frost = smoothstep(0.04f, 0.3f, roughness);
    if (frost > 0.0f) {
        float3 Tdir = refract(-V, N, 1.0f / n);
        float3 behind = fw_project(P + Tdir * 0.3f, frame);
        float blurLod = clamp(log2(max(1.0f, roughness * 0.25f * frame.renderSize.y)), 0.0f, p.misc.y);
        float3 blurred = sceneCopy.sample(nf_linear_clamp, behind.xy, level(blurLod)).rgb;
        color += transmittance * frost * blurred;
        transmittance *= 1.0f - frost;
    }

    // Fog for this pane: what the pane adds is fogged at its own depth.
    float4 fog = fw_fog_sample(fogVolume, fogFarScatter, fogFarTransmittance, uv, paneDepth, su);
    color = color * fog.a + fog.rgb * (1.0f - nf_luminance(transmittance));

    GlassShading g;
    g.added = min(color, float3(60000.0f));
    g.transmittance = saturate(transmittance);
    g.reflectance = Rtotal;
    g.frost = frost;
    g.reflectionDistance = front.distance;
    return g;
}

struct GlassOut {
    float4 added [[color(0), index(0)]];
    float4 transmittance [[color(0), index(1)]];
};

fragment GlassOut transparent_fragment(GlassVaryings in [[stage_in]],
                                       bool frontFacing [[front_facing]],
                                       constant TransparentParams& p [[buffer(NFBufferIndexPass + 1)]],
                                       constant NFDrawData& draw [[buffer(NFBufferIndexPass)]],
                                       constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 2)]],
                                       texture2d<float> sceneCopy [[texture(0)]],
                                       texture2d<float> linearDepth [[texture(1)]],
                                       texture2d<float> skyViewLUT [[texture(2)]],
                                       texture2d<float> panorama [[texture(3)]],
                                       texture3d<float> fogVolume [[texture(4)]],
                                       texture2d<float> reflections [[texture(5)]],
                                       texture2d<float> gbufferNormal [[texture(6)]],
                                       texture2d<float> fogFarScatter [[texture(7)]],
                                       texture2d<float> fogFarTransmittance [[texture(8)]],
                                       constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                       constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    GlassShading g = tr_shade(in, frontFacing, p, draw, lighting, sceneCopy, linearDepth, skyViewLUT, panorama, fogVolume,
                              reflections, gbufferNormal, fogFarScatter, fogFarTransmittance, frame, scene);
    GlassOut o;
    o.added = float4(g.added, 0.0f);
    o.transmittance = float4(g.transmittance, 1.0f);
    return o;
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
