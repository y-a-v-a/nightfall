// LightingComposite.metal — LightingCompositePass: combines the lighting terms
// of opaque pixels into sceneColor. Sky pixels (depth 0) are left as SkyPass
// and CloudPass wrote them.
//
// sceneColor = directDiffuse + directSpecular
//            + diffuseColor * giDiffuse.rgb * AO          (giDiffuse = irradiance / pi)
//            + envBRDF * lerp(fallback, reflections.rgb, reflections.a)   (not for regolith)
//            + emissive
// where AO = material occlusion (giDiffuse.rgb already carries the ray-traced
// occlusion, so giDiffuse.a is not multiplied in again) and the reflection
// fallback for zero confidence is the GI term (a rough ambient specular).
// reflections.rgb is straight (not premultiplied by reflections.a; see
// Reflection.metal), so the lerp applies the confidence exactly once.
// SkinPass recomputes the diffuse part with the same formula (Skin.metal).

#include "GBuffer.h"
#include "BRDF.h"

kernel void lighting_composite(depth2d<float, access::read> depth [[texture(0)]],
                               texture2d<float, access::read> gAlbedo [[texture(1)]],
                               texture2d<float, access::read> gNormal [[texture(2)]],
                               texture2d<float, access::read> gMaterial [[texture(3)]],
                               texture2d<float, access::read> gEmissive [[texture(4)]],
                               texture2d<float, access::read> directDiffuse [[texture(5)]],
                               texture2d<float, access::read> directSpecular [[texture(6)]],
                               texture2d<float, access::read> giDiffuse [[texture(7)]],
                               texture2d<float, access::read> reflections [[texture(8)]],
                               texture2d<float, access::write> sceneColor [[texture(9)]],
                               constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= sceneColor.get_width() || gid.y >= sceneColor.get_height()) return;
    float d = depth.read(gid);
    if (d <= 0.0f) return;   // sky: keep what SkyPass / CloudPass wrote

    float4 a = gAlbedo.read(gid);
    uint shadingModel = uint(a.a * 255.0f + 0.5f);
    float3 emissive = gEmissive.read(gid).rgb;
    if (shadingModel == NFShadingModelUnlitEmissive) {
        sceneColor.write(float4(emissive, 1.0f), gid);
        return;
    }
    float4 m = gMaterial.read(gid);
    float roughness = m.r, metallic = m.g, occlusion = m.b;
    float3 N = nf_oct_decode(gNormal.read(gid).xy);
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 P = nf_world_position(uv, d, frame);
    float3 V = normalize(frame.cameraPosition.xyz - P);
    float NdotV = saturate(dot(N, V));

    float3 diffuseColor = a.rgb * (1.0f - metallic);
    float3 f0 = mix(float3(0.04f), a.rgb, metallic);
    float4 gi = giDiffuse.read(gid);
    float4 refl = reflections.read(gid);
    // giDiffuse.rgb already carries ray-traced occlusion; gi.a is kept for specular occlusion only.
    float ao = occlusion;

    float3 color = directDiffuse.read(gid).rgb + directSpecular.read(gid).rgb;
    color += diffuseColor * gi.rgb * ao;
    // Regolith: its hemispherical-directional reflectance (uniform light, any viewer) is its
    // albedo within 4 % (BRDF.h), so the bounce light is diffuseColor * irradiance / pi like
    // Lambert's; it has no specular lobe, so no environment specular either.
    if (shadingModel != NFShadingModelRegolith) {
        float3 specularLight = mix(gi.rgb * ao, refl.rgb, saturate(refl.a));
        color += nf_env_brdf_approx(f0, roughness, NdotV) * specularLight;
    }
    color += emissive;
    sceneColor.write(float4(nf_clamp_radiance(color), 1.0f), gid);
}
