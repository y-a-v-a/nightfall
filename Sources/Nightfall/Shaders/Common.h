// Common.h — included by every pass. Math helpers shared across the renderer.
// Owner: foundation. Changes here affect every pass; keep them additive.

#ifndef NF_COMMON_H
#define NF_COMMON_H

#include <metal_stdlib>
#include "ShaderTypes.h"

using namespace metal;

#define NF_PI 3.14159265358979f
#define NF_INV_PI 0.31830988618379f

// Samplers. Use these rather than declaring new ones so behaviour is uniform.
constexpr sampler nf_linear_clamp(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler nf_point_clamp(filter::nearest, mip_filter::nearest, address::clamp_to_edge);
constexpr sampler nf_linear_repeat(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));

// MARK: - Colour

inline float nf_luminance(float3 c) { return dot(c, float3(0.2126f, 0.7152f, 0.0722f)); }

// Lighting is stored in absolute nits in 16-bit float targets (rgba16Float, rg11b10Float), whose
// largest finite value is about 65000: anything above becomes +inf, and inf turns into NaN in the
// first filter. The sun's disc (about 1.9e9 nits) and its mirror glints go far past that. Every
// pass that writes lighting a daylight sun can push that high clamps it here, scaling all three
// channels by the same factor so the colour of a clipped highlight is kept. NaN becomes 0 (the
// test is on the bits: fast math lets the compiler assume isnan() is false).
#define NF_RADIANCE_MAX 60000.0f

inline float3 nf_clamp_radiance(float3 c) {
    uint3 bits = as_type<uint3>(c);
    c = select(max(c, 0.0f), float3(0.0f), (bits & 0x7fffffffu) > 0x7f800000u);
    float m = max(max(c.x, c.y), c.z);
    return m > NF_RADIANCE_MAX ? c * (NF_RADIANCE_MAX / m) : c;
}

inline float3 nf_srgb_to_linear(float3 c) {
    return select(pow((c + 0.055f) / 1.055f, 2.4f), c / 12.92f, c <= 0.04045f);
}

inline float3 nf_linear_to_srgb(float3 c) {
    return select(1.055f * pow(c, 1.0f / 2.4f) - 0.055f, c * 12.92f, c <= 0.0031308f);
}

inline float4 nf_unpack_rgba8(uint c) {
    return float4(c & 0xFF, (c >> 8) & 0xFF, (c >> 16) & 0xFF, (c >> 24) & 0xFF) / 255.0f;
}

// MARK: - Octahedral normals (matches Octahedral in Math.swift)

inline float2 nf_oct_wrap(float2 v) {
    return (1.0f - abs(v.yx)) * select(float2(-1.0f), float2(1.0f), v >= 0.0f);
}

// Unit vector -> [-1, 1]^2 (store in rg16Snorm).
inline float2 nf_oct_encode(float3 n) {
    n /= (abs(n.x) + abs(n.y) + abs(n.z));
    float2 p = n.z >= 0.0f ? n.xy : nf_oct_wrap(n.xy);
    return p;
}

inline float3 nf_oct_decode(float2 e) {
    float3 n = float3(e.x, e.y, 1.0f - abs(e.x) - abs(e.y));
    float t = saturate(-n.z);
    n.xy += select(float2(t), float2(-t), n.xy >= 0.0f);
    return normalize(n);
}

// MARK: - Depth and positions (reverse-Z, infinite far plane)

// Device depth -> linear view depth (-z_view, metres). depth = near / viewDepth.
inline float nf_linear_depth(float deviceDepth, constant NFFrameUniforms& frame) {
    return deviceDepth > 0.0f ? frame.nearPlane / deviceDepth : NF_SKY_LINEAR_DEPTH;
}

// Pixel uv (0..1, y down) -> NDC (y up).
inline float2 nf_uv_to_ndc(float2 uv) { return float2(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f); }
inline float2 nf_ndc_to_uv(float2 ndc) { return float2(ndc.x * 0.5f + 0.5f, 0.5f - ndc.y * 0.5f); }

// World position from a pixel uv and device depth (uses the jittered matrices,
// matching what was rasterised this frame).
inline float3 nf_world_position(float2 uv, float deviceDepth, constant NFFrameUniforms& frame) {
    float4 p = frame.invViewProj * float4(nf_uv_to_ndc(uv), deviceDepth, 1.0f);
    return p.xyz / p.w;
}

// World-space direction from the camera through a pixel (unit length).
inline float3 nf_view_ray(float2 uv, constant NFFrameUniforms& frame) {
    float4 p = frame.invViewProj * float4(nf_uv_to_ndc(uv), 1.0f, 1.0f);
    return normalize(p.xyz / p.w - frame.cameraPosition.xyz);
}

// Pixel centre uv for a thread position in a texture of `size`.
inline float2 nf_pixel_uv(uint2 gid, float2 invSize) { return (float2(gid) + 0.5f) * invSize; }

// MARK: - Sub-rectangle rendering (docs/ARCHITECTURE.md, "Render-size textures")
//
// Render-size textures are allocated once at `renderCapacity` (the largest
// scale dynamic resolution may pick) and only the top-left `renderSize`
// texels are valid this frame. A texture registered at `.render(s)` has
// `ceil(renderSize * s)` valid texels. Never read outside the valid region:
// clamp texel coordinates to it and turn screen uvs (0..1 over the image)
// into texture uvs with these helpers, which also clamp to the centres of
// the edge texels so bilinear taps never reach the unused texels.

// Screen uv -> texture uv for a texture with `valid` valid texels out of `size`.
inline float2 nf_region_uv(float2 uv, float2 valid, float2 size) {
    return clamp(uv * valid, float2(0.5f), valid - 0.5f) / size;
}
// Same, for any 2D texture (size from the texture).
inline float2 nf_region_uv(float2 uv, float2 valid, texture2d<float> t) {
    return nf_region_uv(uv, valid, float2(t.get_width(), t.get_height()));
}
// Valid size of a `.render(s)` texture this frame and last frame.
inline float2 nf_render_valid(float s, constant NFFrameUniforms& frame) { return ceil(frame.renderSize * s - 1e-3f); }
inline float2 nf_prev_render_valid(float s, constant NFFrameUniforms& frame) { return ceil(frame.prevRenderSize * s - 1e-3f); }
// Screen uv -> texture uv of a full render-size texture (this frame's region).
inline float2 nf_render_uv(float2 uv, constant NFFrameUniforms& frame) {
    return clamp(uv * frame.renderSize, float2(0.5f), frame.renderSize - 0.5f) * frame.invRenderCapacity;
}
// Screen uv -> texture uv of a full render-size history texture (last frame's region).
inline float2 nf_prev_render_uv(float2 uv, constant NFFrameUniforms& frame) {
    return clamp(uv * frame.prevRenderSize, float2(0.5f), frame.prevRenderSize - 0.5f) * frame.invRenderCapacity;
}
// Clamp a texel coordinate into a valid region of `valid` texels.
inline uint2 nf_clamp_texel(int2 p, float2 valid) { return uint2(clamp(p, int2(0), int2(valid) - 1)); }
inline uint2 nf_clamp_render_texel(int2 p, constant NFFrameUniforms& frame) { return nf_clamp_texel(p, frame.renderSize); }
// Valid size of mip `level` of a render-size pyramid whose mip 0 has `valid0`
// valid texels: each level halves, rounding down (DepthPyramid.metal).
inline int2 nf_mip_valid(float2 valid0, uint level) { return max(int2(valid0) >> int(level), int2(1)); }
// Screen uv -> texture uv for a trilinear lookup at `lod` in a render-size
// mip chain built over the valid region (region_downsample_color): clamped to
// the valid region of the coarser of the two levels the lookup blends.
inline float2 nf_region_uv_lod(float2 uv, float2 valid0, texture2d<float> t, float lod) {
    float2 size0 = float2(t.get_width(), t.get_height());
    uint k = uint(ceil(max(lod, 0.0f)));
    float2 sizeK = float2(max(int2(size0) >> int(k), int2(1)));
    float2 validK = float2(nf_mip_valid(valid0, k));
    float2 x = uv * valid0 / size0 * sizeK;          // texel position at level k
    return clamp(x, float2(0.5f), validK - 0.5f) / sizeK;
}

// MARK: - Random numbers

inline uint nf_hash(uint x) {
    x ^= x >> 16; x *= 0x7feb352dU; x ^= x >> 15; x *= 0x846ca68bU; x ^= x >> 16;
    return x;
}

inline uint nf_hash(uint2 v) { return nf_hash(v.x ^ nf_hash(v.y)); }
inline uint nf_hash(uint3 v) { return nf_hash(v.x ^ nf_hash(v.y ^ nf_hash(v.z))); }

// Uniform float in [0, 1).
inline float nf_random(uint seed) { return float(nf_hash(seed) >> 8) * (1.0f / 16777216.0f); }

// Interleaved gradient noise (Jimenez), animated per frame. Good for dithering.
inline float nf_ign(float2 pixel, uint frameIndex) {
    pixel += 5.588238f * float(frameIndex & 63u);
    return fract(52.9829189f * fract(0.06711056f * pixel.x + 0.00583715f * pixel.y));
}

// MARK: - Sampling

inline float3 nf_cosine_hemisphere(float2 u, float3 n) {
    float r = sqrt(u.x);
    float phi = 2.0f * NF_PI * u.y;
    float3 t = abs(n.z) < 0.999f ? normalize(cross(float3(0, 0, 1), n)) : float3(1, 0, 0);
    float3 b = cross(n, t);
    return normalize(t * (r * cos(phi)) + b * (r * sin(phi)) + n * sqrt(max(0.0f, 1.0f - u.x)));
}

// Orthonormal basis around n (Duff et al. 2017).
inline void nf_basis(float3 n, thread float3& t, thread float3& b) {
    float s = n.z >= 0.0f ? 1.0f : -1.0f;
    float a = -1.0f / (s + n.z);
    float c = n.x * n.y * a;
    t = float3(1.0f + s * n.x * n.x * a, s * c, -s * n.x);
    b = float3(c, s + n.y * n.y * a, -n.y);
}

// Double exposure (RenderSettings.Post.farExposureOffset): the gain for a surface at this linear
// view depth. It is applied to sceneColor before the temporal resolve (taa_far_exposure), so the
// temporal filter smooths its edge like any other edge; passes drawn after the resolve (the city
// lights) apply it themselves, and screen traces that read last frame's image divide it out.
inline float nf_far_exposure_gain(float linearDepth, constant NFFrameUniforms& frame) {
    if (frame.farExposure.x == 0.0f) return 1.0f;
    return exp2(frame.farExposure.x * smoothstep(frame.farExposure.y, frame.farExposure.z, linearDepth));
}

#endif // NF_COMMON_H
