// Output.metal — OutputPass: the last pass. Presentation stage of the article.
//
// final = encode(dither(grain(LUT(display(vignette(WB(exposure ·
//                (keep·postColor + bloom + lensFlare))))))))
// where bloom is the light the glare moved (BloomPass) and keep·postColor stands for
// postColor − share·taken (taken = postColor, or its part over the bloom threshold), per channel.
//
// Display transforms (scene-linear Rec.709 in, display-linear out):
//   agx   — AgX-style: inset matrix (pulls saturated colours slightly towards
//           the achromatic axis so they have a path to white), log2 encoding
//           over a fixed stop range, a tunable sigmoid (pivot slope, toe and
//           shoulder powers, solved on the CPU so the curve meets 0 and 1),
//           outset matrix.
//   aces  — Stephen Hill's fit of the ACES RRT + sRGB ODT.
//   clamp — saturate (debugging exposure).
// After agx/aces, `hueRestore` rotates the hue (in Oklab) back towards the
// scene hue, keeping lightness and chroma, so a sodium lamp stays orange and a
// tail light red until they desaturate on the way to white. Out-of-gamut
// results are pulled towards grey at constant luminance, never clipped per
// channel.
//
// Then: 3D grade LUT (32³, in gamma-2.2 display encoding), film grain
// (zero-mean, scaled by sqrt(ISO/800), shaped l·(1-l) so black and white stay
// clean), triangular dither whose amplitude never exceeds the distance to 0 or
// 1 (so blacks are not lifted), and output encoding: sRGB targets get linear
// values (hardware encodes), rgba16Float + EDR gets extended linear values up
// to the EDR headroom (1.0 = SDR white; middle grey at the same level as in
// SDR; ACES stays within SDR white, see output_bake_lut).
//
// Inputs:  postColor, bloomPyramid (mip 0), lensFlare, exposure buffer, grade
//          LUT, and for debug views the G-buffer, lighting terms and `debug`.
// Output:  final.

#include "Fullscreen.h"
#include "ColorScience.h"

struct OutputParams {
    float4 wbRow0;     // white balance 3×3 (rows), applied to scene-linear colour
    float4 wbRow1;
    float4 wbRow2;
    float4 curveA;     // x pivot (encoded), y pivot output, z slope, w log2 min
    float4 curveB;     // x log2 max, y toe power, z shoulder power, w toe scale
    float4 curveC;     // x shoulder scale, y hue restore, z grade intensity, w LUT size
    float4 film;       // x 1 = add the glare (bloom), y vignette, z grain amplitude, w EDR headroom (0 = SDR)
    float4 lens;       // x chromatic aberration (output px at the corner), y distortion, z aspect, w AgX inset strength
    float4 sharpen;    // x RCAS sharpness (0 = off), y/z log2 range of the baked LUT, w its size
    float4 bloomKeep;  // rgb = 1 - the share the glare took per channel, w = its threshold (0 = it took from all of the image)
    uint flags;        // see OutputFlag
    float ditherLSB;   // one step of the target's encoding (1/255 for 8-bit, 1/1023 for 10-bit unorm, …)
    uint _pad1, _pad2;
};

// The sun's glare. The sun's disc (about 1.9e9 nits in space) cannot be stored in the 16-bit
// float picture: SkyPass clamps it to NF_RADIANCE_MAX, so the bloom chain spreads only the
// clipped part and the sun would not flare. The light the clamp removed is added back here, in
// fp32, as the same glare the bloom levels make: level i as a Gaussian of sigma about 0.75 · 2^(i+1)
// output pixels with the level's RGB weight, around the sun's position, times the share of the
// disc that is visible (output_sun_visibility: on screen, above the horizon, not behind geometry,
// times what the cloud layer in front of it lets through).
#define NF_SUN_GLARE_SAMPLES 64u
#define NF_SUN_GLARE_MAX_LEVELS 8u

struct SunGlareParams {
    float4 dir;          // xyz unit vector towards the sun, w = angular radius (rad)
    float4 excess;       // rgb = clipped illuminance of the whole disc / output pixel solid angle (nits), w = horizon cos
    float4 weights[NF_SUN_GLARE_MAX_LEVELS];   // rgb = weight of bloom level i, w = its sigma (output pixels)
    uint levels;         // 0 = off
    uint clouds;         // 1 = texture 1 is CloudPass's cloud layer (a = transmittance)
    uint _pad1, _pad2;
};

// One thread: the share of the sun's disc that reaches the picture (64 points on the disc,
// each on screen, above the horizon and in front of nothing, weighted by the transmittance of
// the cloud layer there: the same factor the fog composite dims the stored disc by), and its
// centre in output uv.
kernel void output_sun_visibility(depth2d<float, access::read> depth [[texture(0)]],
                                  texture2d<float, access::read> cloudLayer [[texture(1)]],
                                  constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                  constant SunGlareParams& g [[buffer(NFBufferIndexPass)]],
                                  device float4* result [[buffer(NFBufferIndexPass + 1)]],
                                  uint tid [[thread_position_in_grid]]) {
    if (tid != 0u) return;
    float3 s = g.dir.xyz;
    float3 t, b;
    nf_basis(s, t, b);
    float4 cc = frame.viewProjNoJitter * float4(frame.cameraPosition.xyz + s, 1.0f);
    float2 centre = cc.w > 0.0f ? nf_ndc_to_uv(cc.xy / cc.w) : float2(-10.0f);
    float visible = 0.0f;
    float2 csize = float2(cloudLayer.get_width(), cloudLayer.get_height());
    for (uint i = 0u; i < NF_SUN_GLARE_SAMPLES; ++i) {
        // Vogel spiral over the disc.
        float r = sqrt((float(i) + 0.5f) / float(NF_SUN_GLARE_SAMPLES));
        float phi = float(i) * 2.39996323f;
        float3 d = normalize(s + (t * cos(phi) + b * sin(phi)) * (r * tan(g.dir.w)));
        if (d.y <= g.excess.w) continue;                       // below the planet's horizon
        float4 c = frame.viewProjNoJitter * float4(frame.cameraPosition.xyz + d, 1.0f);
        if (c.w <= 0.0f) continue;
        float2 uv = nf_ndc_to_uv(c.xy / c.w);
        if (any(uv <= 0.0f) || any(uv >= 1.0f)) continue;      // off screen: no glare from it
        uint2 px = min(uint2(uv * frame.renderSize), uint2(frame.renderSize) - 1u);
        if (depth.read(px) > 0.0f) continue;                   // geometry in front
        float through = 1.0f;
        if (g.clouds != 0u) {
            uint2 cq = min(uint2(uv * csize), uint2(csize) - 1u);
            through = saturate(cloudLayer.read(cq).a);
        }
        visible += through;
    }
    result[0] = float4(visible / float(NF_SUN_GLARE_SAMPLES), centre, 0.0f);
}

// Glare (nits) the clipped sun adds at output uv.
static float3 sun_glare(float2 uv, constant NFFrameUniforms& frame, constant SunGlareParams& g, float4 vis) {
    if (g.levels == 0u || vis.x <= 0.0f) return float3(0.0f);
    float2 d = (uv - vis.yz) * frame.outputSize;
    float r2 = dot(d, d);
    float3 sum = 0.0f;
    for (uint i = 0u; i < min(g.levels, NF_SUN_GLARE_MAX_LEVELS); ++i) {
        float sigma = g.weights[i].w;
        float s2 = sigma * sigma;
        sum += g.weights[i].rgb * (exp(-0.5f * r2 / s2) / (2.0f * NF_PI * s2));
    }
    return sum * g.excess.rgb * vis.x;
}

enum OutputFlag : uint {
    OutputFlagSRGBTarget = 1u << 0,
    OutputFlagDither     = 1u << 1,
    OutputFlagClamp      = 1u << 2,
    OutputFlagACES       = 1u << 3,
    OutputFlagEDR        = 1u << 4,
    OutputFlagLUT        = 1u << 5,
    OutputFlagLens       = 1u << 6,
    OutputFlagAureole    = 1u << 7,   // add DistantLightsPass's blurred aureole (texture 17)
};

// MARK: - Tone curve

static inline float hyperbolic(float t, float power) {
    return t / pow(1.0f + pow(t, power), 1.0f / power);
}

// Sigmoid in the log-encoded domain through (pivot, pivotY) with the given slope.
static inline float tone_curve(float x, constant OutputParams& p) {
    float xp = p.curveA.x, yp = p.curveA.y, slope = p.curveA.z;
    if (x >= xp) {
        float S = p.curveC.x;
        return yp + S * hyperbolic(slope * (x - xp) / S, p.curveB.z);
    }
    float T = p.curveB.w;
    return yp - T * hyperbolic(slope * (xp - x) / T, p.curveB.y);
}

static float3 agx_display(float3 c, constant OutputParams& p) {
    const float3x3 inset = float3x3(0.842479062253094f, 0.0423282422610123f, 0.0423756549057051f,
                                    0.0784335999999992f, 0.878468636469772f, 0.0784336f,
                                    0.0792237451477643f, 0.0791661274605434f, 0.879142973793104f);
    const float3x3 outset = float3x3(1.19687900512017f, -0.0528968517574562f, -0.0529716355144438f,
                                     -0.0980208811401368f, 1.15190312990417f, -0.0980434501171241f,
                                     -0.0990297440797205f, -0.0989611768448433f, 1.15107367264116f);
    float minEv = p.curveA.w, maxEv = p.curveB.x;
    // Inset strength (lens.w): 1 = AgX's matrix (early path to white), 0 = none (saturated lights stay
    // saturated longer; hue restore then keeps them from skewing).
    float3 v = mix(max(c, 0.0f), inset * max(c, 0.0f), p.lens.w);
    v = clamp(log2(max(v, 1e-10f)), minEv, maxEv);
    v = (v - minEv) / (maxEv - minEv);
    v = float3(tone_curve(v.x, p), tone_curve(v.y, p), tone_curve(v.z, p));
    v = mix(v, outset * v, p.lens.w);
    return pow(saturate(v), 2.2f);   // display-linear, 0…1 (× headroom for EDR)
}

static float3 aces_display(float3 c) {
    const float3x3 inMat = float3x3(0.59719f, 0.07600f, 0.02840f,
                                    0.35458f, 0.90834f, 0.13383f,
                                    0.04823f, 0.01566f, 0.83777f);
    const float3x3 outMat = float3x3(1.60475f, -0.10208f, -0.00327f,
                                     -0.53108f, 1.10813f, -0.07276f,
                                     -0.07367f, -0.00605f, 1.07602f);
    float3 v = inMat * (max(c, 0.0f) * 1.8f);
    float3 a = v * (v + 0.0245786f) - 0.000090537f;
    float3 b = v * (0.983729f * v + 0.4329510f) + 0.238081f;
    return saturate(outMat * (a / b));
}

// Rotate the display colour's Oklab hue towards the scene colour's hue.
static float3 restore_hue(float3 display, float3 scene, float amount) {
    if (amount <= 0.0f) return display;
    float3 labIn = nf_linear_to_oklab(max(scene, 0.0f));
    float3 labOut = nf_linear_to_oklab(max(display, 0.0f));
    float chromaIn = length(labIn.yz);
    float chromaOut = length(labOut.yz);
    if (chromaIn < 1e-4f * max(labIn.x, 1e-4f) || chromaOut < 1e-6f) return display;
    // Relative chroma of the scene colour: near-greys keep the display hue.
    float w = amount * smoothstep(0.0f, 0.05f, chromaIn / max(labIn.x, 1e-4f));
    float2 dirIn = labIn.yz / chromaIn;
    float2 dirOut = labOut.yz / chromaOut;
    float2 dir = normalize(mix(dirOut, dirIn, w) + 1e-6f);
    return nf_oklab_to_linear(float3(labOut.x, dir * chromaOut));
}

// Bring a display-linear colour into [0, limit] by desaturating towards its luminance.
static float3 gamut_compress(float3 c, float limit) {
    float y = clamp(nf_luminance(c), 0.0f, limit);
    float t = 1.0f;
    for (int i = 0; i < 3; ++i) {
        float d = c[i] - y;
        if (c[i] > limit && d > 1e-6f) t = min(t, (limit - y) / d);
        if (c[i] < 0.0f && d < -1e-6f) t = min(t, -y / d);
    }
    return y + (c - y) * saturate(t);
}

// RCAS-style sharpening (AMD FSR 1, robust contrast-adaptive sharpening) of
// postColor at this pixel, in a max-channel-compressed space so lamps get no
// dark ring; the limiter keeps the result inside the neighbourhood range.
// The temporal history stays unsharpened: this runs on the display path only.
static inline float3 rcas_map(float3 c, float e) { float3 x = c * e; return x / (1.0f + max(x.r, max(x.g, x.b))); }
static inline float3 rcas_unmap(float3 t, float e) { return t / (max(1.0f - max(t.r, max(t.g, t.b)), 1e-4f) * e); }

static float3 rcas(texture2d<float> src, uint2 gid, float e, float sharpness) {
    int2 g = int2(gid);
    int2 mx = int2(src.get_width(), src.get_height()) - 1;
    float3 c = nf_sanitize(src.read(uint2(clamp(g, int2(0), mx))).rgb);
    if (sharpness <= 0.0f) return c;
    float3 n = rcas_map(nf_sanitize(src.read(uint2(clamp(g + int2(0, -1), int2(0), mx))).rgb), e);
    float3 s = rcas_map(nf_sanitize(src.read(uint2(clamp(g + int2(0, 1), int2(0), mx))).rgb), e);
    float3 w = rcas_map(nf_sanitize(src.read(uint2(clamp(g + int2(-1, 0), int2(0), mx))).rgb), e);
    float3 ea = rcas_map(nf_sanitize(src.read(uint2(clamp(g + int2(1, 0), int2(0), mx))).rgb), e);
    float3 m = rcas_map(c, e);
    float3 mn = min(min(n, s), min(w, ea));
    float3 mxv = max(max(n, s), max(w, ea));
    float3 hitMin = mn / (4.0f * mxv + 1e-5f);
    float3 hitMax = (1.0f - mxv) / (4.0f * mn - 4.0f - 1e-5f);
    float3 lobeRGB = max(-hitMin, hitMax);
    float lobe = max(-0.1875f, min(max(lobeRGB.r, max(lobeRGB.g, lobeRGB.b)), 0.0f)) * sharpness;
    float3 r = (lobe * (n + s + w + ea) + m) / (4.0f * lobe + 1.0f);
    r = clamp(r, min(mn, m), max(mxv, m));
    return rcas_unmap(max(r, 0.0f), e);
}

// RCAS's change at the pixel nearest to `uv` (for the lens path, which samples between pixels).
static float3 rcas_delta(texture2d<float> src, float2 uv, float e, float sharpness) {
    int2 mx = int2(src.get_width(), src.get_height()) - 1;
    uint2 p = uint2(clamp(int2(floor(uv * float2(src.get_width(), src.get_height()))), int2(0), mx));
    return rcas(src, p, e, sharpness) - nf_sanitize(src.read(p).rgb);
}

static float3 heat(float t) {
    t = saturate(t);
    return saturate(float3(1.5f - abs(4.0f * t - 3.0f), 1.5f - abs(4.0f * t - 2.0f), 1.5f - abs(4.0f * t - 1.0f)));
}

// Simple tone map used by the debug views (unchanged behaviour: AgX-style curve).
static float3 debug_tonemap(float3 c, constant OutputParams& p) {
    if ((p.flags & OutputFlagClamp) != 0u) return saturate(c);
    return agx_display(c, p);
}

// Smooth value noise for grain clumping (grain is not white per-pixel noise).
static float value_noise(float2 x, uint seed) {
    float2 i = floor(x), f = fract(x);
    float2 u = f * f * (3.0f - 2.0f * f);
    uint2 ii = uint2(int2(i) + 4096);
    float a = nf_random(nf_hash(uint3(ii, seed)));
    float b = nf_random(nf_hash(uint3(ii + uint2(1, 0), seed)));
    float c = nf_random(nf_hash(uint3(ii + uint2(0, 1), seed)));
    float d = nf_random(nf_hash(uint3(ii + uint2(1, 1), seed)));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

// The whole display transform for one LUT cell: scene-linear (exposed, white-balanced) colour in,
// display value out (sRGB-encoded for SDR, extended linear for EDR). Runs only when settings change.
kernel void output_bake_lut(texture3d<float, access::write> baked [[texture(0)]],
                            texture3d<float> gradeLUT [[texture(1)]],
                            constant OutputParams& params [[buffer(NFBufferIndexPass)]],
                            uint3 gid [[thread_position_in_grid]]) {
    uint n = baked.get_width();
    if (any(gid >= uint3(n))) return;
    float3 x = float3(gid) / float(n - 1);
    float3 c = exp2(mix(float3(params.sharpen.y), float3(params.sharpen.z), x));
    bool edr = (params.flags & OutputFlagEDR) != 0u;
    float headroom = edr ? params.film.w : 1.0f;
    // Display-linear with 1.0 = SDR white, and middle grey (0.18 scene) at the same absolute
    // level in SDR and EDR for every display transform.
    float3 lin;
    if ((params.flags & OutputFlagClamp) != 0u) {
        lin = min(c, headroom);
    } else if ((params.flags & OutputFlagACES) != 0u) {
        // Hill's fit is the ACES RRT with the 100-nit sRGB output transform: an SDR curve. Scaling
        // its output by the headroom would put middle grey `headroom` times too bright, and scaling
        // its input as well would change its contrast; an extended-range ACES needs the HDR output
        // transforms, which are a different curve. So in EDR it stays SDR (0…1, highlights do not
        // use the headroom); AgX is the tone mapper with an extended-range shoulder.
        lin = restore_hue(aces_display(c), c, params.curveC.y);
        lin = gamut_compress(lin, 1.0f);
    } else {
        // The EDR AgX curve is solved for the headroom (ColorGrading.toneCurve): its 0…1 output
        // times the headroom keeps middle grey where SDR has it.
        lin = restore_hue(agx_display(c, params), c, params.curveC.y);
        lin = gamut_compress(lin, 1.0f);
        lin *= headroom;
    }
    // Grade LUT, in gamma-2.2 encoding of the display colour with 1.0 = SDR white, so a colour in
    // the SDR range is graded the same in SDR and EDR. EDR colours above SDR white are graded as
    // the same colour scaled down to fit (by its largest channel) and scaled back up: continuous
    // at white, and the hue of a highlight follows the grade's highlight tint.
    if ((params.flags & OutputFlagLUT) != 0u) {
        float g = params.curveC.w;
        float m = max(max(lin.r, max(lin.g, lin.b)), 1.0f);
        float3 enc = pow(saturate(lin / m), 1.0f / 2.2f);
        float3 graded = gradeLUT.sample(nf_linear_clamp, enc * ((g - 1.0f) / g) + 0.5f / g).rgb;
        enc = mix(enc, graded, params.curveC.z);
        lin = pow(saturate(enc), 2.2f) * m;
    }
    float3 outV = edr ? lin : nf_linear_to_srgb(saturate(lin));
    baked.write(float4(outV, 1.0f), gid);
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
                                texture2d<float> sceneColor [[texture(15)]],
                                texture3d<float> bakedLUT [[texture(16)]],
                                texture2d<float> aureole [[texture(17)]],
                                constant SunGlareParams& sunGlare [[buffer(NFBufferIndexPass + 2)]],
                                device const float4* sunVisibility [[buffer(NFBufferIndexPass + 3)]]) {
    float2 uv = in.uv;
    float2 ruv = nf_render_uv(uv, frame);   // for the render-size debug textures
    float exposureValue = nf_exposure_value(exposure, frame);
    // `display` holds display-referred values in [0, 1] (sRGB-encoded meaning) for SDR.
    float3 display = float3(0.0f);
    float3 edrLinear = float3(0.0f);
    bool edr = (params.flags & OutputFlagEDR) != 0u;
    float headroom = edr ? params.film.w : 1.0f;
    uint view = frame.debugView;

    if (view == NFDebugViewFinal) {
        // Optional lens distortion and lateral chromatic aberration (sampling side).
        float3 c;
        float2 centred = (uv - 0.5f) * float2(params.lens.z, 1.0f);
        float r2 = dot(centred, centred);
        float2 suv = uv;
        if ((params.flags & OutputFlagLens) != 0u) {
            suv = 0.5f + (uv - 0.5f) * (1.0f + params.lens.y * r2) / (1.0f + params.lens.y * 0.3f);
            float2 dir = (suv - 0.5f) * frame.invOutputSize.x * params.lens.x * 2.0f / max(params.lens.z * 0.5f, 1e-3f);
            dir *= float2(1.0f, params.lens.z);
            c.r = postColor.sample(nf_linear_clamp, suv + dir).r;
            c.g = postColor.sample(nf_linear_clamp, suv).g;
            c.b = postColor.sample(nf_linear_clamp, suv - dir).b;
            // Output sharpening still applies: each channel gets RCAS's change at the pixel nearest
            // to where it was sampled (the bilinear sample keeps the sub-pixel position).
            if (params.sharpen.x > 0.0f) {
                c.r += rcas_delta(postColor, suv + dir, exposureValue, params.sharpen.x).r;
                c.g += rcas_delta(postColor, suv, exposureValue, params.sharpen.x).g;
                c.b += rcas_delta(postColor, suv - dir, exposureValue, params.sharpen.x).b;
                c = max(c, 0.0f);
            }
        } else {
            c = rcas(postColor, uint2(in.position.xy), exposureValue, params.sharpen.x);
        }
        c = nf_sanitize(c);
        // Glare: bloom holds the light the glare moved (already weighted); the image gives up the same
        // share of what BloomPass took from it: all of it, or with a threshold the part over it (the
        // same per-pixel soft knee), so light under the threshold stays where it is.
        if (params.film.x > 0.0f) {
            float3 taken = params.bloomKeep.w > 0.0f ? nf_bloom_knee(c, exposureValue, params.bloomKeep.w) : c;
            c = c - (1.0f - params.bloomKeep.rgb) * taken + nf_sanitize(bloom.sample(nf_linear_clamp, suv, level(0)).rgb);
            // The part of the sun the 16-bit picture could not hold, as the same glare (fp32 here).
            if (sunGlare.levels > 0u) c += sun_glare(suv, frame, sunGlare, sunVisibility[0]);
        }
        c += nf_sanitize(lensFlare.sample(nf_linear_clamp, suv).rgb);
        // The haze aureole around the city lights (a smooth glow, quarter size). Added here rather than
        // into postColor: a separate full-size pass for it cost about 0.75 ms. It skips the glare,
        // which would barely change a glow this soft.
        if ((params.flags & OutputFlagAureole) != 0u) c += nf_sanitize(aureole.sample(nf_linear_clamp, suv).rgb);
        c *= exposureValue;
        // The double exposure (extra stops for the far field) is already in postColor: the temporal
        // resolve pass applies it before it resolves (taa_far_exposure).
        // White balance (von Kries in CAT02 space, built on the CPU), scene-linear.
        c = float3(dot(params.wbRow0.xyz, c), dot(params.wbRow1.xyz, c), dot(params.wbRow2.xyz, c));
        // Vignette (cos^4-like natural falloff), scene-linear.
        float2 pv = uv * 2.0f - 1.0f;
        pv.x *= params.lens.z;
        float rv = dot(pv, pv) * 0.25f;
        c *= mix(1.0f, 1.0f / ((1.0f + rv) * (1.0f + rv)), saturate(params.film.y * 4.0f));
        c = max(c, 0.0f);

        // Display transform + hue restore + gamut + grade + encoding, baked into a 3D LUT over log2
        // scene colour (output_bake_lut). SDR entries are sRGB-encoded, EDR entries extended linear.
        float3 v = (log2(max(c, exp2(params.sharpen.y))) - params.sharpen.y) / (params.sharpen.z - params.sharpen.y);
        float nb = params.sharpen.w;
        float3 baked = bakedLUT.sample(nf_linear_clamp, saturate(v) * ((nb - 1.0f) / nb) + 0.5f / nb).rgb;
        float3 lin = baked;
        // Film grain: clumped zero-mean noise, ∝ l(1-l) on the sRGB-encoded value so pure black and
        // white stay clean. In EDR it grains the SDR range the same way (in sRGB encoding) and leaves
        // what is at or above SDR white alone.
        float grain = 0.0f;
        if (params.film.z > 0.0f) {
            uint seed = frame.frameIndex;
            float2 px = in.position.xy;
            grain = ((nf_random(nf_hash(uint3(uint2(px), seed))) - 0.5f) * 0.55f
                   + (value_noise(px * 0.55f, seed * 3u + 1u) - 0.5f) * 0.9f) * params.film.z * 4.0f;
        }
        if (edr) {
            float3 l = nf_linear_to_srgb(saturate(lin));
            float3 grained = saturate(l + grain * l * (1.0f - l));
            edrLinear = max(lin + nf_srgb_to_linear(grained) - nf_srgb_to_linear(l), 0.0f);
        } else {
            display = saturate(baked);
            float3 l = display;
            display += grain * l * (1.0f - l);
        }
    } else if (view == NFDebugViewAlbedo) {
        display = nf_linear_to_srgb(gAlbedo.sample(nf_point_clamp, ruv).rgb);
    } else if (view == NFDebugViewNormal) {
        display = nf_oct_decode(gNormal.sample(nf_point_clamp, ruv).xy) * 0.5f + 0.5f;
    } else if (view == NFDebugViewRoughness) {
        display = float3(gMaterial.sample(nf_point_clamp, ruv).r);
    } else if (view == NFDebugViewMetallic) {
        display = float3(gMaterial.sample(nf_point_clamp, ruv).g);
    } else if (view == NFDebugViewDepth) {
        float z = linearDepth.sample(nf_point_clamp, ruv, level(0)).r;
        // Log scale: 0.5 m white -> 1 km black; sky dark blue.
        float t = saturate(log2(max(z, 0.5f) / 0.5f) / log2(2000.0f));
        display = z >= NF_SKY_LINEAR_DEPTH * 0.5f ? float3(0.05f, 0.05f, 0.15f) : float3(1.0f - t);
    } else if (view == NFDebugViewVelocity) {
        // Grey = still. Red/green = motion along +x / +y (uv), scaled so 1% of the screen is fully saturated.
        float2 v = velocity.sample(nf_point_clamp, ruv).xy;
        display = float3(saturate(0.5f + v * 50.0f), 0.5f);
    } else if (view == NFDebugViewEmissive) {
        display = nf_linear_to_srgb(debug_tonemap(gEmissive.sample(nf_point_clamp, ruv).rgb * exposureValue, params));
    } else if (view == NFDebugViewDirect) {
        float3 c = directDiffuse.sample(nf_point_clamp, ruv).rgb + directSpecular.sample(nf_point_clamp, ruv).rgb;
        display = nf_linear_to_srgb(debug_tonemap(c * exposureValue, params));
    } else if (view == NFDebugViewGI) {
        display = nf_linear_to_srgb(debug_tonemap(giDiffuse.sample(nf_point_clamp, ruv).rgb * exposureValue, params));
    } else if (view == NFDebugViewReflections) {
        float4 r = reflections.sample(nf_point_clamp, ruv);
        display = nf_linear_to_srgb(debug_tonemap(r.rgb * exposureValue, params));
    } else if (view == NFDebugViewShadows) {
        display = float3(shadowMask.sample(nf_point_clamp, ruv).r);
    } else if (view == NFDebugViewSceneColor) {
        display = nf_linear_to_srgb(debug_tonemap(nf_sanitize(sceneColor.sample(nf_linear_clamp, ruv).rgb) * exposureValue, params));
    } else {
        // Pass-written views (clusters, fog, ray-traced): `debug` holds display-referred linear colour.
        display = nf_linear_to_srgb(saturate(debugTexture.sample(nf_point_clamp, ruv).rgb));
    }
    (void)heat;

    if (edr && view == NFDebugViewFinal) return float4(edrLinear, 1.0f);
    if (edr) return float4(nf_srgb_to_linear(saturate(display)), 1.0f);

    if ((params.flags & OutputFlagDither) != 0u) {
        // Triangular dither of ±1 LSB of the target's encoding (8- or 10-bit) in display space before
        // quantisation. In the final image the amplitude never exceeds the distance to 0 or 1, so the
        // noise is never clipped and black stays exactly black. Debug views get plain ±1 LSB dither.
        float n1 = nf_ign(in.position.xy, frame.frameIndex);
        float n2 = nf_ign(in.position.xy + 17.0f, frame.frameIndex + 7u);
        float3 amp = float3(params.ditherLSB);
        if (view == NFDebugViewFinal) amp = min(amp, min(max(display, 0.0f), max(1.0f - display, 0.0f)));
        display += (n1 + n2 - 1.0f) * amp;
    }
    display = saturate(display);
    // sRGB targets encode in hardware, so hand them linear values.
    float3 outColor = (params.flags & OutputFlagSRGBTarget) != 0u ? nf_srgb_to_linear(display) : display;
    return float4(outColor, 1.0f);
}
