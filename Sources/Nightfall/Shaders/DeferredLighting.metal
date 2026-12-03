// DeferredLighting.metal — DeferredLightingPass. Stage 2 of the article.
//
// PLACEHOLDER, to be replaced: the moon as one directional light, every area
// light treated as a point light (AreaLights.h), simple GGX + Lambert, no
// shadows (shadowMask = 1), no clusters (loops over all lights).
//
// The real pass: textured area lights via linearly transformed cosines (rect,
// disk, tube, sphere), clustered light lists (Clusters.h), PCSS visibility
// from Shadows.h written into shadowMask and multiplied in, tinted shadows
// through coloured glass.
//
// Inputs:  depth, gbufferAlbedo/Normal/Material, scene lights, shadow maps
// Outputs: directDiffuse (diffuse radiance, albedo applied), directSpecular,
//          shadowMask (r = moon visibility)

#include "GBuffer.h"
#include "AreaLights.h"
#include "Shadows.h"

kernel void deferred_lighting_placeholder(depth2d<float, access::read> depth [[texture(0)]],
                                          texture2d<float, access::read> gAlbedo [[texture(1)]],
                                          texture2d<float, access::read> gNormal [[texture(2)]],
                                          texture2d<float, access::read> gMaterial [[texture(3)]],
                                          texture2d<float, access::write> outDiffuse [[texture(4)]],
                                          texture2d<float, access::write> outSpecular [[texture(5)]],
                                          texture2d<float, access::write> outShadowMask [[texture(6)]],
                                          constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                          constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= outDiffuse.get_width() || gid.y >= outDiffuse.get_height()) return;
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

    float3 diffuse = 0.0f, specular = 0.0f;
    constant NFSceneUniforms& su = *scene.uniforms;

    // Moon: illuminance (lux) along its direction.
    float3 Lm = su.moonDirection.xyz;
    float NdotL = saturate(dot(N, Lm));
    if (NdotL > 0.0f && su.moonDirection.w > 0.0f) {
        float3 E = su.moonColor.rgb * su.moonDirection.w * NdotL;
        diffuse += nf_diffuse_brdf(diffuseColor) * E;
        specular += nf_specular_brdf(N, V, Lm, f0, roughness) * E;
    }

    for (uint i = 0; i < su.areaLightCount; ++i) {
        nf_eval_area_light(scene.areaLights[i], P, N, V, diffuseColor, f0, roughness, diffuse, specular);
    }

    outDiffuse.write(float4(diffuse, 0.0f), gid);
    outSpecular.write(float4(specular, 0.0f), gid);
}
