// ForwardPanorama.h — layout of `distantLightsPanorama`, the city lights seen
// from the camera in every direction. Owner: forward group (DistantLightsPass
// writes it; WaterPass and TransparentPass read it for reflections that leave
// the screen). Anyone else may read it the same way.
//
// Equirectangular, 2048 x 1024, rgba16Float, radiance in nits (haze applied):
//   u = azimuth / 2pi + 0.5, azimuth = atan2(x, -z): -Z (the city in the demo)
//       is the centre column, the seam is behind it at +Z;
//   v = polar angle / pi: v = 0 straight up, v = 1 straight down.

#ifndef NF_FORWARD_PANORAMA_H
#define NF_FORWARD_PANORAMA_H

#include "Common.h"

inline float2 fw_panorama_uv(float3 dir) {
    float u = atan2(dir.x, -dir.z) * (0.5f / NF_PI) + 0.5f;
    float v = acos(clamp(dir.y, -1.0f, 1.0f)) * (1.0f / NF_PI);
    return float2(u, v);
}

// Solid angle (sr) of a texel in row position `py` (texels, 0 at the top).
inline float fw_panorama_texel_solid_angle(float py, float2 size) {
    float theta = clamp(py / size.y, 0.0f, 1.0f) * NF_PI;
    return (2.0f * NF_PI / size.x) * (NF_PI / size.y) * max(sin(theta), 1e-3f);
}

constexpr sampler fw_panorama_sampler(filter::linear, address::repeat, t_address::clamp_to_edge);

// Distance stored by ForwardReflections for a sample whose ray missed (or was not traced).
// Hits store their real distance, at most a few hundred metres.
#define FW_MISS_DISTANCE 1.0e4f

// Fraction of a front-surface reflection lookup that came from rays that missed, from its
// (bilinearly blended) stored distance. The panorama is added per pixel in that proportion.
inline float fw_front_miss_fraction(float storedDistance) {
    return saturate(storedDistance / FW_MISS_DISTANCE);
}

// Radiance of the distant city lights arriving from direction `dir` (unit, world space).
// A texel covers about 0.18 degrees, several screen pixels in a sharp reflection, and
// most texels hold a single light. Plain bilinear filtering turns each light into a
// visible square, so this uses a cubic B-spline (4 bilinear taps): soft round dots.
inline float3 fw_distant_light_panorama(texture2d<float> panorama, float3 dir) {
    float2 size = float2(panorama.get_width(), panorama.get_height());
    float2 t = fw_panorama_uv(dir) * size - 0.5f;
    float2 base = floor(t), f = t - base;
    float2 f2 = f * f, f3 = f2 * f;
    float2 w0 = (1.0f - 3.0f * f + 3.0f * f2 - f3) / 6.0f;
    float2 w1 = (4.0f - 6.0f * f2 + 3.0f * f3) / 6.0f;
    float2 w2 = (1.0f + 3.0f * f + 3.0f * f2 - 3.0f * f3) / 6.0f;
    float2 w3 = f3 / 6.0f;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 c0 = (base - 0.5f + w1 / g0) / size;      // texel centres sit at +0.5
    float2 c1 = (base + 1.5f + w3 / g1) / size;
    float3 a = panorama.sample(fw_panorama_sampler, float2(c0.x, c0.y), level(0)).rgb;
    float3 b = panorama.sample(fw_panorama_sampler, float2(c1.x, c0.y), level(0)).rgb;
    float3 c = panorama.sample(fw_panorama_sampler, float2(c0.x, c1.y), level(0)).rgb;
    float3 d = panorama.sample(fw_panorama_sampler, float2(c1.x, c1.y), level(0)).rgb;
    return g0.y * (g0.x * a + g1.x * b) + g1.y * (g0.x * c + g1.x * d);
}

// Screen angle (radians) of one render pixel at the image centre.
inline float fw_pixel_angle(constant NFFrameUniforms& frame) {
    return 2.0f * frame.tanHalfFovY * frame.invRenderSize.y;
}

// Distant city lights seen in a smooth mirror (glass, calm water), as sharp points.
// A panorama texel is ~0.18 degrees: 4-5 screen pixels at 2560 x 1440 with a normal lens, 40
// with a 200 mm lens. Filtered (fw_distant_light_panorama), each light becomes a soft disc
// that wide, which reads as a grey veil or a trail of blurred dots, not as a reflection.
// Here each light is rebuilt as a point. The splat spread it over 3x3 texels (up to 4x4 near a
// texel corner, the outer texels holding ~2.5 %); the texel that is the brightest of its 3x3
// block owns it. Its energy is the sum of that block (so energy is kept, to ~2.5 % near a
// corner) and its position the block's brightness-weighted centre (sub-texel accurate).
// It is drawn as a Gaussian 0.7 pixel wide, like the lights seen directly. Two lights in
// neighbouring texels merge into one.
// Only used with long lenses (a texel over 6-12 pixels). The panorama keeps at most 2 lights
// a texel, so one rebuilt point often stands for a whole cluster of city lights. With a normal
// lens those points are too bright and too sparse and read as snow on the glass; there the
// filtered panorama (soft dots ~4 pixels wide) looks better. A finer fix needs the
// reflections drawn as mirrored sprites (noted as future work).
inline float3 fw_distant_light_mirror(texture2d<float> panorama, float3 dir, float pixelAngle) {
    float2 sizeF = float2(panorama.get_width(), panorama.get_height());
    float texelAngle = 2.0f * NF_PI / sizeF.x;
    float sharp = smoothstep(6.0f, 12.0f, texelAngle / max(pixelAngle, 1e-7f));
    float3 soft = sharp < 1.0f ? fw_distant_light_panorama(panorama, dir) : float3(0.0f);
    if (sharp <= 0.0f) return soft;

    // 5x5 texels around the nearest one: candidate owners are the 3x3 in the middle (the
    // light can then be up to ~1 texel from `dir`; the Gaussian reaches 0.44 texel at most).
    int2 size = int2(sizeF);
    float2 t = fw_panorama_uv(dir) * sizeF - 0.5f;       // texel centres at whole numbers
    int2 c0 = int2(round(t)) - 2;
    float3 energy[5][5];
    float lum[5][5], omega[5];
    for (int y = 0; y < 5; ++y) {
        int row = clamp(c0.y + y, 0, size.y - 1);
        omega[y] = fw_panorama_texel_solid_angle(float(row) + 0.5f, sizeF);
        for (int x = 0; x < 5; ++x) {
            int col = (c0.x + x) % size.x;
            if (col < 0) col += size.x;
            float3 v = panorama.read(uint2(col, row)).rgb;
            energy[y][x] = v * omega[y];
            lum[y][x] = nf_luminance(v);
        }
    }
    float sigma = 0.7f * pixelAngle;
    float inv2s2 = 0.5f / (sigma * sigma);
    float norm = 1.0f / (2.0f * NF_PI * sigma * sigma);
    float3 points = 0.0f;
    for (int cy = 1; cy <= 3; ++cy) {
        for (int cx = 1; cx <= 3; ++cx) {
            float lc = lum[cy][cx];
            if (lc <= 0.0f) continue;
            bool owner = true;
            float3 E = 0.0f;
            float2 m = 0.0f;
            float w = 0.0f;
            for (int dy = -1; dy <= 1; ++dy) {
                for (int dx = -1; dx <= 1; ++dx) {
                    float ln = lum[cy + dy][cx + dx];
                    // Ties go to the earlier texel, so a light is never owned twice.
                    if (ln > lc || (ln == lc && dy * 3 + dx < 0)) owner = false;
                    float e = ln * omega[cy + dy];
                    E += energy[cy + dy][cx + dx];
                    m += e * float2(dx, dy);
                    w += e;
                }
            }
            if (!owner) continue;
            float2 uv = (float2(c0 + int2(cx, cy)) + 0.5f + m / w) / sizeF;
            float az = (uv.x - 0.5f) * 2.0f * NF_PI, th = saturate(uv.y) * NF_PI;
            float3 L = float3(sin(az) * sin(th), cos(th), -cos(az) * sin(th));
            float3 d = dir - L;
            points += E * (norm * exp(-dot(d, d) * inv2s2));
        }
    }
    return mix(soft, points, sharp);
}

#endif // NF_FORWARD_PANORAMA_H
