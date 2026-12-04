// DeferredLighting.metal — DeferredLightingPass. Stage 2 of the article.
//
// Per opaque pixel: the moon (a directional light with the moon's angular
// size, cascaded PCSS shadows) plus every area light listed in the pixel's
// cluster, each evaluated with linearly transformed cosines (AreaLights.h),
// unshadowed, then multiplied by its own visibility (Shadows.h), which may be
// tinted by coloured glass.
//
// Inputs:  depth, gbufferAlbedo/Normal/Material, scene area lights and
//          environment, lightingResources (LTC tables, light textures,
//          clusters, shadow maps)
// Outputs: directDiffuse (diffuse radiance, albedo applied), directSpecular,
//          shadowMask (r = moon visibility; for tinted light, its luminance)
//
// Also here: a Monte Carlo reference that integrates the same lights by
// sampling their surfaces (for checking the LTC fits), and the kernels that
// prefilter rect-light emission textures.

#include "GBuffer.h"
#include "AreaLights.h"
#include "Shadows.h"
#include "Clusters.h"

struct DeferredLightingParams {
    uint shadows;            // 1: multiply light by its shadow-map visibility
    uint referenceSamples;   // Monte Carlo samples per light (reference kernel)
    uint _pad0;
    uint _pad1;
};

// Breaks up the 6-bit mantissa steps of rg11b10Float in slow gradients:
// +-half a step of relative noise that averages out under TAA.
inline float3 nf_dither_r11g11b10(float3 c, float noise) {
    return c * (1.0f + (noise - 0.5f) * (1.0f / 48.0f));
}

kernel void deferred_lighting(depth2d<float, access::read> depth [[texture(0)]],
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
    if (gid.x >= outDiffuse.get_width() || gid.y >= outDiffuse.get_height()) return;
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

    constant NFSceneUniforms& su = *scene.uniforms;
    float3 diffuse = 0.0f, specular = 0.0f;

    NFLightSample moon = nf_eval_moon(su, Ns, V, diffuseColor, f0, roughness);
    float3 moonVis = shadows ? nf_moon_visibility(lighting, P, N, linearDepth, noise) : float3(1.0f);
    diffuse += moon.diffuse * moonVis;
    specular += moon.specular * moonVis;
    outShadowMask.write(float4(nf_luminance(moonVis), 1.0f, 1.0f, 1.0f), gid);

    NFLTCSurface s = nf_ltc_surface(lighting, P, Ns, V, diffuseColor, f0, roughness);
    NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_at_world(frame, P)];
    for (uint i = 0; i < cluster.count; ++i) {
        NFAreaLight light = scene.areaLights[lighting.clusterIndices[cluster.offset + i]];
        NFLightSample ls = nf_eval_area_light_ltc(lighting, s, light);
        float3 sum = ls.diffuse + ls.specular;
        if (max3(sum.x, sum.y, sum.z) <= 0.0f) continue;
        float3 vis = shadows ? nf_area_light_visibility(lighting, light, P, N, noise) : float3(1.0f);
        diffuse += ls.diffuse * vis;
        specular += ls.specular * vis;
    }

    float dn = nf_ign(float2(gid) + 31.0f, frame.frameIndex + 11u);
    outDiffuse.write(float4(nf_dither_r11g11b10(diffuse, dn), 0.0f), gid);
    outSpecular.write(float4(nf_dither_r11g11b10(specular, 1.0f - dn), 0.0f), gid);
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
                               thread float3& diffuse, thread float3& specular) {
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
    float NdotV = dot(N, V);
    float3 Ns = NdotV < 0.02f ? normalize(N + V * (0.02f - NdotV)) : N;

    constant NFSceneUniforms& su = *scene.uniforms;
    NFLightSample moon = nf_eval_moon(su, Ns, V, diffuseColor, f0, roughness);
    float3 diffuse = moon.diffuse, specular = moon.specular;
    NFClusterEntry cluster = lighting.clusterGrid[nf_cluster_at_world(frame, P)];
    for (uint i = 0; i < cluster.count; ++i) {
        uint li = lighting.clusterIndices[cluster.offset + i];
        float3 dd, ss;
        nf_reference_light(scene, scene.areaLights[li], P, Ns, V, diffuseColor, f0, roughness,
                           params.referenceSamples, nf_hash(uint3(gid, frame.frameIndex * 131u + li)), dd, ss);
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
