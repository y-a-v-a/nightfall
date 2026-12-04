// Skin.metal — SkinPass. Stage 6 of the article.
//
// Separable screen-space subsurface scattering (Jimenez et al. 2015) on skin
// pixels (shading model 1). Light that enters skin comes out a few mm away,
// redder light further. That is a blur of the *diffuse* light over the skin
// surface, with a wider blur for red. Specular stays sharp.
//
//   1. skin_width_*   rasterise the skin draws into `skin.width`: the scatter
//                     width in metres of each pixel's material (0 = not skin).
//   2. skin_blur_x    diffuse irradiance (diffuse light / diffuse colour) per
//                     pixel, blurred along x with the skin profile kernel.
//   3. skin_composite blur along y, multiply back by the diffuse colour, and
//                     add (blurred - unblurred) diffuse light to sceneColor.
//
// The kernel spans +-width metres on the skin. It is turned into pixels with
// the pixel's depth, so it shrinks with distance. Samples on a different
// surface (depth jump) or off the skin fall back to the centre value, so light
// does not bleed between skin and background.
//
// The unblurred diffuse light is recomputed exactly as LightingComposite does:
// directDiffuse + diffuseColor * giDiffuse.rgb * occlusion (giDiffuse.rgb
// already carries the ray-traced occlusion; giDiffuse.a is for specular only).

#include "Common.h"
#include "Fullscreen.h"

// Keep in sync with SkinPass.swift (SkinParams). Kernel: rgb weight, w offset in [-1, 1] x width.
struct SkinParams {
    float4 misc;          // x pixels per metre at 1 m depth, y sample count, zw 0
};

struct SkinDraw {
    NFDrawData draw;
    float4 width;         // x scatter width (m)
};

struct SkinVaryings {
    float4 position [[position]];
    float width [[flat]];
};

vertex SkinVaryings skin_width_vertex(uint vid [[vertex_id]],
                                      constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                      constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                                      constant SkinDraw& d [[buffer(NFBufferIndexPass)]]) {
    NFVertex v = scene.vertices[vid];
    NFInstance inst = scene.instances[d.draw.instanceIndex];
    SkinVaryings o;
    o.position = frame.viewProj * (inst.modelMatrix * float4(v.position, 1.0f));
    o.width = d.width.x;
    return o;
}

fragment float4 skin_width_fragment(SkinVaryings in [[stage_in]]) {
    return float4(in.width, 0.0f, 0.0f, 0.0f);
}

inline float3 skin_diffuse_color(float4 albedo, float4 material) {
    return albedo.rgb * (1.0f - material.g);
}

// Diffuse light of a pixel as LightingComposite adds it.
inline float3 skin_diffuse_light(uint2 p, texture2d<float> directDiffuse, texture2d<float> gi,
                                 texture2d<float> albedo, texture2d<float> material) {
    float4 a = albedo.read(p), m = material.read(p), g = gi.read(p);
    return directDiffuse.read(p).rgb + skin_diffuse_color(a, m) * g.rgb * m.b;
}

inline float3 skin_irradiance(uint2 p, texture2d<float> directDiffuse, texture2d<float> gi,
                              texture2d<float> albedo, texture2d<float> material) {
    float3 dc = max(skin_diffuse_color(albedo.read(p), material.read(p)), float3(1e-3f));
    return skin_diffuse_light(p, directDiffuse, gi, albedo, material) / dc;
}

// Weight of a neighbour sample: 0 = use it, 1 = use the centre instead (the sample is
// off the skin, or on another surface, judged by the depth jump).
inline float skin_reject(uint2 q, float depth, float width, texture2d<float> widthTex, texture2d<float> linearDepth) {
    if (widthTex.read(q).r <= 0.0f) return 1.0f;
    return saturate(abs(linearDepth.read(q).r - depth) / max(width * 0.5f, 1e-4f));
}

kernel void skin_blur_x(constant SkinParams& p [[buffer(NFBufferIndexPass)]],
                        constant float4* taps [[buffer(NFBufferIndexPass + 1)]],
                        texture2d<float> directDiffuse [[texture(0)]],
                        texture2d<float> gi [[texture(1)]],
                        texture2d<float> albedo [[texture(2)]],
                        texture2d<float> material [[texture(3)]],
                        texture2d<float> linearDepth [[texture(4)]],
                        texture2d<float> widthTex [[texture(5)]],
                        texture2d<float, access::write> out [[texture(6)]],
                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    float width = widthTex.read(gid).r;
    if (width <= 0.0f) { out.write(float4(0.0f), gid); return; }
    float depth = linearDepth.read(gid).r;
    float scale = width * p.misc.x / depth;                   // pixels per unit of kernel offset
    float3 c = skin_irradiance(gid, directDiffuse, gi, albedo, material);
    float3 sum = c * taps[0].rgb;
    int w = int(frame.renderSize.x);   // valid region only
    for (uint i = 1; i < uint(p.misc.y); ++i) {
        int x = int(floor(float(gid.x) + 0.5f + taps[i].w * scale));
        if (x < 0 || x >= w) { sum += c * taps[i].rgb; continue; }
        uint2 q = uint2(uint(x), gid.y);
        float3 v = skin_irradiance(q, directDiffuse, gi, albedo, material);
        sum += mix(v, c, skin_reject(q, depth, width, widthTex, linearDepth)) * taps[i].rgb;
    }
    out.write(float4(sum, 0.0f), gid);
}

fragment float4 skin_composite(NFFullscreenVaryings in [[stage_in]],
                               constant SkinParams& p [[buffer(NFBufferIndexPass)]],
                               constant float4* taps [[buffer(NFBufferIndexPass + 1)]],
                               texture2d<float> directDiffuse [[texture(0)]],
                               texture2d<float> gi [[texture(1)]],
                               texture2d<float> albedo [[texture(2)]],
                               texture2d<float> material [[texture(3)]],
                               texture2d<float> linearDepth [[texture(4)]],
                               texture2d<float> widthTex [[texture(5)]],
                               texture2d<float> blurredX [[texture(6)]],
                               constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]]) {
    uint2 gid = uint2(in.position.xy);
    float width = widthTex.read(gid).r;
    if (width <= 0.0f) return float4(0.0f);
    float depth = linearDepth.read(gid).r;
    float scale = width * p.misc.x / depth;
    float3 c = blurredX.read(gid).rgb;
    float3 irradiance = c * taps[0].rgb;
    int h = int(frame.renderSize.y);   // valid region only
    for (uint i = 1; i < uint(p.misc.y); ++i) {
        int y = int(floor(float(gid.y) + 0.5f + taps[i].w * scale));
        if (y < 0 || y >= h) { irradiance += c * taps[i].rgb; continue; }
        uint2 q = uint2(gid.x, uint(y));
        irradiance += mix(blurredX.read(q).rgb, c, skin_reject(q, depth, width, widthTex, linearDepth)) * taps[i].rgb;
    }
    float3 dc = skin_diffuse_color(albedo.read(gid), material.read(gid));
    float3 before = skin_diffuse_light(gid, directDiffuse, gi, albedo, material);
    return float4(irradiance * max(dc, float3(1e-3f)) - before, 0.0f);
}
