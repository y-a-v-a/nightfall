// Output.metal — OutputPass: the last pass. Presentation stage of the article.
//
// final = display( tonemap( exposure * (postColor + bloom + lensFlare) ) )
// with an AgX-style tone curve (log2 encoding + sigmoid, which gives the
// filmic shoulder), vignette, film grain and dithering before 8-bit output.
// Also draws the debug views.
//
// Inputs:  postColor, bloomPyramid (mip 0), lensFlare, exposure buffer, and
//          for debug views the G-buffer, lighting terms and `debug`.
// Output:  final (drawable or off-screen target, sRGB or linear format).
//
// Not done yet: colour-grade LUT, EDR (rgba16Float) output.

#include "Fullscreen.h"

struct OutputParams {
    float bloomStrength;
    float vignette;
    float grain;
    uint flags;          // bit 0: target is sRGB (hardware encodes), bit 1: dither, bit 2: clamp tone mapper
};

// AgX (Troy Sobotka), polynomial fit of the default contrast curve.
// Matrices are column-major like the GLSL original.
static float3 agx_contrast(float3 x) {
    float3 x2 = x * x;
    float3 x4 = x2 * x2;
    return 15.5f * x4 * x2 - 40.14f * x4 * x + 31.96f * x4 - 6.868f * x2 * x + 0.4298f * x2 + 0.1191f * x - 0.00232f;
}

static float3 agx_tonemap(float3 linearRec709) {
    const float3x3 inset = float3x3(0.842479062253094f, 0.0423282422610123f, 0.0423756549057051f,
                                    0.0784335999999992f, 0.878468636469772f, 0.0784336f,
                                    0.0792237451477643f, 0.0791661274605434f, 0.879142973793104f);
    const float3x3 outset = float3x3(1.19687900512017f, -0.0528968517574562f, -0.0529716355144438f,
                                     -0.0980208811401368f, 1.15190312990417f, -0.0980434501171241f,
                                     -0.0990297440797205f, -0.0989611768448433f, 1.15107367264116f);
    const float minEv = -12.47393f;
    const float maxEv = 4.026069f;
    float3 v = inset * max(linearRec709, 0.0f);
    v = clamp(log2(max(v, 1e-10f)), minEv, maxEv);
    v = (v - minEv) / (maxEv - minEv);
    v = agx_contrast(v);
    v = outset * v;
    return pow(saturate(v), 2.2f);   // display-linear
}

static float3 tonemap(float3 c, uint flags) {
    if ((flags & 4u) != 0u) return saturate(c);
    return agx_tonemap(c);
}

static float3 heat(float t) {
    t = saturate(t);
    return saturate(float3(1.5f - abs(4.0f * t - 3.0f), 1.5f - abs(4.0f * t - 2.0f), 1.5f - abs(4.0f * t - 1.0f)));
}

fragment float4 output_fragment(NFFullscreenVaryings in [[stage_in]],
                                constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                constant NFExposure& exposure [[buffer(NFBufferIndexPass)]],
                                constant OutputParams& params [[buffer(NFBufferIndexPass + 1)]],
                                texture2d<float> postColor [[texture(0)]],
                                texture2d<float> bloom [[texture(1)]],
                                texture2d<float> lensFlare [[texture(2)]],
                                texture2d<float> gAlbedo [[texture(3)]],
                                texture2d<float> gNormal [[texture(4)]],
                                texture2d<float> gMaterial [[texture(5)]],
                                texture2d<float> gEmissive [[texture(6)]],
                                texture2d<float> velocity [[texture(7)]],
                                texture2d<float> linearDepth [[texture(8)]],
                                texture2d<float> directDiffuse [[texture(9)]],
                                texture2d<float> directSpecular [[texture(10)]],
                                texture2d<float> giDiffuse [[texture(11)]],
                                texture2d<float> reflections [[texture(12)]],
                                texture2d<float> shadowMask [[texture(13)]],
                                texture2d<float> debugTexture [[texture(14)]],
                                texture2d<float> sceneColor [[texture(15)]]) {
    float2 uv = in.uv;
    float exposureValue = exposure.exposure;
    // `display` holds display-referred values in [0, 1] (sRGB-encoded meaning).
    float3 display = float3(0.0f);
    uint view = frame.debugView;

    if (view == NFDebugViewFinal) {
        float3 c = postColor.sample(nf_linear_clamp, uv).rgb;
        c += bloom.sample(nf_linear_clamp, uv, level(0)).rgb * params.bloomStrength;
        c += lensFlare.sample(nf_linear_clamp, uv).rgb;
        c *= exposureValue;
        // Vignette (cos^4-like falloff), applied in scene-linear space.
        float2 p = uv * 2.0f - 1.0f;
        p.x *= frame.outputSize.x / frame.outputSize.y;
        float r2 = dot(p, p) * 0.25f;
        c *= mix(1.0f, 1.0f / ((1.0f + r2) * (1.0f + r2)), params.vignette * 4.0f);
        display = nf_linear_to_srgb(tonemap(c, params.flags));
        // Film grain: zero-mean noise, strongest in the mid-tones.
        float g = nf_random(nf_hash(uint3(uint2(in.position.xy), frame.frameIndex))) - 0.5f;
        float lum = nf_luminance(display);
        display += g * params.grain * 4.0f * lum * (1.0f - lum);
    } else if (view == NFDebugViewAlbedo) {
        display = nf_linear_to_srgb(gAlbedo.sample(nf_point_clamp, uv).rgb);
    } else if (view == NFDebugViewNormal) {
        display = nf_oct_decode(gNormal.sample(nf_point_clamp, uv).xy) * 0.5f + 0.5f;
    } else if (view == NFDebugViewRoughness) {
        display = float3(gMaterial.sample(nf_point_clamp, uv).r);
    } else if (view == NFDebugViewMetallic) {
        display = float3(gMaterial.sample(nf_point_clamp, uv).g);
    } else if (view == NFDebugViewDepth) {
        float z = linearDepth.sample(nf_point_clamp, uv, level(0)).r;
        // Log scale: 0.5 m white -> 1 km black; sky dark blue.
        float t = saturate(log2(max(z, 0.5f) / 0.5f) / log2(2000.0f));
        display = z >= NF_SKY_LINEAR_DEPTH * 0.5f ? float3(0.05f, 0.05f, 0.15f) : float3(1.0f - t);
    } else if (view == NFDebugViewVelocity) {
        // Grey = still. Red/green = motion along +x / +y (uv), scaled so 1% of the screen is fully saturated.
        float2 v = velocity.sample(nf_point_clamp, uv).xy;
        display = float3(saturate(0.5f + v * 50.0f), 0.5f);
    } else if (view == NFDebugViewEmissive) {
        display = nf_linear_to_srgb(tonemap(gEmissive.sample(nf_point_clamp, uv).rgb * exposureValue, params.flags));
    } else if (view == NFDebugViewDirect) {
        float3 c = directDiffuse.sample(nf_point_clamp, uv).rgb + directSpecular.sample(nf_point_clamp, uv).rgb;
        display = nf_linear_to_srgb(tonemap(c * exposureValue, params.flags));
    } else if (view == NFDebugViewGI) {
        display = nf_linear_to_srgb(tonemap(giDiffuse.sample(nf_point_clamp, uv).rgb * exposureValue, params.flags));
    } else if (view == NFDebugViewReflections) {
        float4 r = reflections.sample(nf_point_clamp, uv);
        display = nf_linear_to_srgb(tonemap(r.rgb * exposureValue, params.flags));
    } else if (view == NFDebugViewShadows) {
        display = float3(shadowMask.sample(nf_point_clamp, uv).r);
    } else if (view == NFDebugViewSceneColor) {
        display = nf_linear_to_srgb(tonemap(sceneColor.sample(nf_linear_clamp, uv).rgb * exposureValue, params.flags));
    } else {
        // Pass-written views (clusters, fog, ray-traced): `debug` holds display-referred linear colour.
        display = nf_linear_to_srgb(saturate(debugTexture.sample(nf_point_clamp, uv).rgb));
    }

    if ((params.flags & 2u) != 0u) {
        // Triangular dither of +-1 LSB in display space, before 8-bit quantisation.
        float n1 = nf_ign(in.position.xy, frame.frameIndex);
        float n2 = nf_ign(in.position.xy + 17.0f, frame.frameIndex + 7u);
        display += (n1 + n2 - 1.0f) / 255.0f;
    }
    display = saturate(display);
    // sRGB targets encode in hardware, so hand them linear values.
    float3 outColor = (params.flags & 1u) != 0u ? nf_srgb_to_linear(display) : display;
    return float4(outColor, 1.0f);
}
