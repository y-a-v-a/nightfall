// Sky.metal — SkyPass. Stage 5 of the article: the night sky.
//
//   sky_transmittance_lut   256 x 64, when the atmosphere changes (Hillaire 2020)
//   sky_multiscattering_lut 32 x 32, when the atmosphere changes (Hillaire 2020)
//   sky_city_resample       city emission map -> 512^2 pyramid (nits), when the map changes
//   sky_view_lut            192 x 108 every frame: moon (+ sun) single + multiple
//                           scattering, and the urban sky glow integrated along
//                           each view ray from the city emission pyramid
//   sky_background          sky pixels of sceneColor: LUT (cubic B-spline, so no
//                           Mach bands), moon disc with phase and limb darkening,
//                           star field, sun disc
//
// Inputs:  environment (AtmosphereParams at buffer 2), depth, scene texture table
// Outputs: skyTransmittanceLUT, skyMultiScatteringLUT, skyViewLUT, cityLightPyramid,
//          sceneColor at sky pixels (depth 0)

#include "Sky.h"
#include "Atmosphere.h"

// MARK: - Transmittance LUT

kernel void sky_transmittance_lut(texture2d<float, access::write> out [[texture(0)]],
                                  constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
    uv = float2(atmo_from_sub_uv_to_unit(uv.x, ATMO_TRANSMITTANCE_W), atmo_from_sub_uv_to_unit(uv.y, ATMO_TRANSMITTANCE_H));
    float r, mu;
    atmo_transmittance_r_mu(a, uv, r, mu);
    float tTop = max(atmo_ray_sphere(r, mu, a.planet.y), 0.0f);
    const int steps = 40;
    float dt = tTop / float(steps);
    float3 tau = 0.0f;
    for (int i = 0; i < steps; ++i) {
        float t = (float(i) + 0.5f) * dt;
        float rr = sqrt(r * r + t * t + 2.0f * r * mu * t);
        tau += atmo_medium(a, rr - a.planet.x).extinction * dt;
    }
    out.write(float4(exp(-tau), 1.0f), gid);
}

// MARK: - Multiple-scattering LUT (Hillaire 2020, section 5.5)

kernel void sky_multiscattering_lut(texture2d<float, access::write> out [[texture(0)]],
                                    texture2d<float> transmittance [[texture(1)]],
                                    constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                                    uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(ATMO_MULTISCAT_RES);
    uv = float2(atmo_from_sub_uv_to_unit(uv.x, ATMO_MULTISCAT_RES), atmo_from_sub_uv_to_unit(uv.y, ATMO_MULTISCAT_RES));
    float muS = uv.x * 2.0f - 1.0f;
    float r = a.planet.x + saturate(uv.y + 1e-4f) * (a.planet.y - a.planet.x);
    float3 sunDir = float3(0.0f, muS, sqrt(saturate(1.0f - muS * muS)));
    float3 origin = float3(0.0f, r, 0.0f);

    const int sqrtSamples = 8;
    const int steps = 20;
    const float isotropic = 1.0f / (4.0f * NF_PI);
    float3 lumTotal = 0.0f;
    float3 fmsTotal = 0.0f;
    for (int i = 0; i < sqrtSamples; ++i) {
        for (int j = 0; j < sqrtSamples; ++j) {
            float theta = 2.0f * NF_PI * (float(i) + 0.5f) / float(sqrtSamples);
            float cosPhi = 1.0f - 2.0f * (float(j) + 0.5f) / float(sqrtSamples);
            float sinPhi = sqrt(saturate(1.0f - cosPhi * cosPhi));
            float3 dir = float3(cos(theta) * sinPhi, cosPhi, sin(theta) * sinPhi);
            float mu = dir.y;
            bool ground = atmo_hits_ground(a, r, mu);
            float tEnd = ground ? atmo_ray_sphere(r, mu, a.planet.x) : atmo_ray_sphere(r, mu, a.planet.y);
            tEnd = max(tEnd, 0.0f);
            float dt = tEnd / float(steps);
            float3 T = 1.0f, L = 0.0f, fms = 0.0f;
            for (int s = 0; s < steps; ++s) {
                float t = (float(s) + 0.5f) * dt;
                float3 p = origin + dir * t;
                float rr = length(p);
                AtmoMedium m = atmo_medium(a, rr - a.planet.x);
                float3 scatter = m.scatterR + m.scatterM;
                float3 ext = max(m.extinction, 1e-7f);
                float3 sampleT = exp(-ext * dt);
                float muL = dot(p / rr, sunDir);
                float3 Tl = atmo_transmittance(transmittance, a, rr, muL);
                float3 S = scatter * isotropic * Tl;
                L += T * (S - S * sampleT) / ext;
                fms += T * (scatter - scatter * sampleT) / ext;
                T *= sampleT;
            }
            if (ground) {
                float3 p = origin + dir * tEnd;
                float3 n = normalize(p);
                float3 Tl = atmo_transmittance(transmittance, a, length(p), dot(n, sunDir));
                L += T * Tl * saturate(dot(n, sunDir)) * a.cityGlow.w * NF_INV_PI;
            }
            lumTotal += L;
            fmsTotal += fms;
        }
    }
    float invN = 1.0f / float(sqrtSamples * sqrtSamples);
    // Uniform sphere sampling: integral = mean * 4pi, times the isotropic phase 1/4pi.
    float3 L2 = lumTotal * invN;
    float3 fms = fmsTotal * invN;
    float3 psi = L2 / max(1.0f - fms, 1e-3f);
    out.write(float4(psi, 1.0f), gid);
}

// MARK: - City emission pyramid

kernel void sky_city_resample(texture2d<float, access::write> out [[texture(0)]],
                              constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                              uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    constant NFSceneUniforms& su = *scene.uniforms;
    int index = su.cityEmissionTexture;
    float3 c = 0.0f;
    if (index >= 0 && uint(index) < su.textureCount) {
        texture2d<float> src = scene.textures[index].texture;
        float2 size = float2(out.get_width(), out.get_height());
        // 4 x 4 box filter: correct for sources up to 4x the pyramid size.
        for (int y = 0; y < 4; ++y) {
            for (int x = 0; x < 4; ++x) {
                float2 uv = (float2(gid) + (float2(x, y) + 0.5f) / 4.0f) / size;
                c += src.sample(nf_linear_clamp, uv, level(0)).rgb;
            }
        }
        c *= su.cityEmissionScale / 16.0f;
    }
    out.write(float4(max(c, 0.0f), 1.0f), gid);
}

// MARK: - Sky-view LUT

struct SkyLight {
    float3 dir;
    float3 E;     // illuminance at the top of the atmosphere (lux)
};

// Adds Rayleigh + Mie single scattering and multiple scattering of one light.
inline float3 sky_light_scatter(SkyLight l, float3 p, float r, float3 viewDir, AtmoMedium m, float g,
                                texture2d<float> transmittance, texture2d<float> multiscat,
                                constant AtmosphereParams& a) {
    float muL = dot(p / r, l.dir);
    float3 Tl = atmo_transmittance_soft(transmittance, a, r, muL);
    float cosTheta = dot(viewDir, l.dir);
    float3 single = Tl * (m.scatterR * atmo_rayleigh_phase(cosTheta) + m.scatterM * atmo_cs_phase(cosTheta, g));
    float3 multi = atmo_multiscattering(multiscat, a, r, muL) * (m.scatterR + m.scatterM);
    return l.E * (single + multi);
}

kernel void sky_view_lut(texture2d<float, access::write> out [[texture(0)]],
                         texture2d<float> transmittance [[texture(1)]],
                         texture2d<float> multiscat [[texture(2)]],
                         texture2d<float> cityPyramid [[texture(3)]],
                         constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
    float3 dir = nf_sky_view_dir(uv);

    float Rb = a.planet.x, Rt = a.planet.y;
    float camAlt = clamp(a.camera.w, 0.0005f, Rt - Rb - 0.01f);
    float r0 = Rb + camAlt;
    float3 origin = float3(0.0f, r0, 0.0f);
    bool ground = atmo_hits_ground(a, r0, dir.y);
    float tEnd = ground ? atmo_ray_sphere(r0, dir.y, Rb) : atmo_ray_sphere(r0, dir.y, Rt);
    tEnd = max(tEnd, 0.0f);

    SkyLight moon = { a.moonDir.xyz, a.moonE.rgb };
    SkyLight sun = { a.sunDir.xyz, a.sunE.rgb };
    bool sunOn = a.sunE.w > 0.0f;
    float g = a.mieExtinction.w;
    bool cityOn = a.city.w > 0.0f;
    float hemiM = atmo_hemi_phase_from_below(g, dir.y);
    float ringM = atmo_ring_phase(g, dir.y);

    float3 L = 0.0f, T = 1.0f;
    // Segment 0: the first 60 km, where the city light lives (32 steps,
    // quadratic spacing so nearby haze is resolved). Segment 1: the rest of
    // the atmosphere (12 steps, moon and sun only).
    for (int seg = 0; seg < 2; ++seg) {
        float t0 = seg == 0 ? 0.0f : min(60.0f, tEnd);
        float t1 = seg == 0 ? min(60.0f, tEnd) : tEnd;
        if (t1 <= t0) continue;
        int steps = seg == 0 ? 32 : 12;
        for (int i = 0; i < steps; ++i) {
            float f0 = float(i) / float(steps), f1 = float(i + 1) / float(steps);
            float ta = t0 + (t1 - t0) * f0 * f0;
            float tb = t0 + (t1 - t0) * f1 * f1;
            float dt = tb - ta;
            float t = 0.5f * (ta + tb);
            float3 p = origin + dir * t;
            float r = length(p);
            float alt = r - Rb;
            AtmoMedium m = atmo_medium(a, alt);
            float3 S = sky_light_scatter(moon, p, r, dir, m, g, transmittance, multiscat, a);
            if (sunOn) S += sky_light_scatter(sun, p, r, dir, m, g, transmittance, multiscat, a);
            if (seg == 0 && cityOn) {
                // Urban sky glow: the city below this point, seen through the
                // air and fog between the ground and here, scattered by the
                // molecules (isotropic-ish) and aerosols (forward-peaked) into
                // the view ray.
                // The same function the fog uses (Atmosphere.h atmo_city_light):
                // upward light plus the lamps' sideways light.
                float2 xz = a.camera.xz + dir.xz * (t * 1000.0f);
                float worldY = (alt - a.planet.z) * 1000.0f;
                AtmoCityLight city = atmo_city_light(cityPyramid, a, float3(xz.x, worldY, xz.y));
                S += city.up * (m.scatterR * 0.5f + m.scatterM * hemiM)
                   + city.side * (m.scatterR * atmo_ring_phase_rayleigh(dir.y) + m.scatterM * ringM);
            }
            float3 ext = max(m.extinction, 1e-7f);
            float3 sampleT = exp(-ext * dt);
            L += T * (S - S * sampleT) / ext;
            T *= sampleT;
        }
    }
    if (ground) {
        // The ray ends on the planet: the city's own light (blurred to what one
        // LUT texel covers) plus moonlight (and sunlight) on dark ground.
        float3 p = origin + dir * tEnd;
        float3 n = normalize(p);
        float tM = tEnd * 1000.0f;
        float2 xz = a.camera.xz + dir.xz * tM;
        float3 groundL = atmo_city_ground(cityPyramid, a, xz, tM * 0.03f) * a.cityGlow.rgb;
        float3 Tl = atmo_transmittance_soft(transmittance, a, length(p), dot(n, moon.dir));
        groundL += moon.E * Tl * saturate(dot(n, moon.dir)) * a.cityGlow.w * NF_INV_PI;
        if (sunOn) {
            float3 Ts = atmo_transmittance_soft(transmittance, a, length(p), dot(n, sun.dir));
            groundL += sun.E * Ts * saturate(dot(n, sun.dir)) * a.cityGlow.w * NF_INV_PI;
        }
        L += T * groundL;
    }
    if (!cityOn) {
        // No emission map: the painted fallback glow (Environment.atmosphere.skyGlow).
        float e = saturate(dir.y);
        float w = dir.y >= 0.0f ? pow(1.0f - e, max(a.skyGlowFallback.w, 1.0f)) : 0.3f;
        L += a.skyGlowFallback.rgb * w;
    }
    out.write(float4(L, 1.0f), gid);
}

// MARK: - Background helpers

// Cubic B-spline sample of the sky-view LUT (4 bilinear taps). Smooth first
// derivative, so wide night gradients show no Mach bands at the texel seams.
inline float3 sky_sample_bspline(texture2d<float> lut, float2 uv) {
    float2 size = float2(lut.get_width(), lut.get_height());
    float2 p = uv * size - 0.5f;
    float2 i = floor(p);
    float2 f = p - i;
    float2 f2 = f * f, f3 = f2 * f;
    float2 w0 = (1.0f - 3.0f * f + 3.0f * f2 - f3) / 6.0f;
    float2 w1 = (4.0f - 6.0f * f2 + 3.0f * f3) / 6.0f;
    float2 w2 = (1.0f + 3.0f * f + 3.0f * f2 - 3.0f * f3) / 6.0f;
    float2 w3 = f3 / 6.0f;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 h0 = (i - 0.5f + w1 / g0) / size;
    float2 h1 = (i + 1.5f + w3 / g1) / size;
    float3 c = g0.y * (g0.x * lut.sample(nf_sky_sampler, float2(h0.x, h0.y), level(0)).rgb
                     + g1.x * lut.sample(nf_sky_sampler, float2(h1.x, h0.y), level(0)).rgb)
             + g1.y * (g0.x * lut.sample(nf_sky_sampler, float2(h0.x, h1.y), level(0)).rgb
                     + g1.x * lut.sample(nf_sky_sampler, float2(h1.x, h1.y), level(0)).rgb);
    return max(c, 0.0f);
}

// Normalised (luminance 1) colour of a black body, fit good to a few percent
// over 2000-15000 K.
inline float3 sky_blackbody(float kelvin) {
    float t = kelvin / 100.0f;
    float r = t <= 66.0f ? 1.0f : saturate(1.292936f * pow(t - 60.0f, -0.1332047f));
    float g = t <= 66.0f ? saturate(0.3900816f * log(t) - 0.6318414f) : saturate(1.1298909f * pow(t - 60.0f, -0.0755148f));
    float b = t >= 66.0f ? 1.0f : (t <= 19.0f ? 0.0f : saturate(0.5432068f * log(t - 10.0f) - 1.1962541f));
    float3 c = nf_srgb_to_linear(float3(r, g, b));
    return c / max(nf_luminance(c), 1e-4f);
}

// Direction -> cube face index and face coordinates in [0, 1)^2.
inline uint sky_cube_face(float3 d, thread float2& f) {
    float3 ad = abs(d);
    uint face;
    float2 uv;
    if (ad.x >= ad.y && ad.x >= ad.z) { face = d.x > 0.0f ? 0u : 1u; uv = float2(d.z, d.y) / ad.x; }
    else if (ad.y >= ad.z)            { face = d.y > 0.0f ? 2u : 3u; uv = float2(d.x, d.z) / ad.y; }
    else                              { face = d.z > 0.0f ? 4u : 5u; uv = float2(d.x, d.y) / ad.z; }
    f = uv * 0.5f + 0.5f;
    return face;
}

inline float3 sky_cube_dir(uint face, float2 f) {
    float2 uv = f * 2.0f - 1.0f;
    float3 d;
    switch (face) {
        case 0: d = float3(1.0f, uv.y, uv.x); break;
        case 1: d = float3(-1.0f, uv.y, uv.x); break;
        case 2: d = float3(uv.x, 1.0f, uv.y); break;
        case 3: d = float3(uv.x, -1.0f, uv.y); break;
        case 4: d = float3(uv.x, uv.y, 1.0f); break;
        default: d = float3(uv.x, uv.y, -1.0f); break;
    }
    return normalize(d);
}

// Procedural star field. Each cell of a cube-map grid (128^2 per face) holds
// one candidate star; its magnitude follows the real sky's count law,
// N(< m) = 10^(0.48 m + 0.95) stars over the whole sphere, so bright stars are
// rare and faint ones common. Stars fainter than the limiting magnitude are
// dropped. Each star is a Gaussian about one render pixel wide evaluated on
// the un-jittered view ray, so it neither moves with the TAA jitter nor
// flickers; `pixelAngle` is the angular size of one render pixel.
inline float3 sky_stars(float3 d, float pixelAngle, constant AtmosphereParams& a) {
    if (d.y < -0.02f || a.stars.x <= 0.0f) return 0.0f;
    const float R = 128.0f;
    const float logN = log10(6.0f * R * R);
    float2 f;
    uint face = sky_cube_face(d, f);
    float2 cell = floor(f * R);
    float sigma = max(pixelAngle * 0.7f, 2e-5f);
    float limit = a.stars.y;
    uint seed = uint(a.stars.z * 7919.0f);
    // Only this pixel's cell: stars sit in the middle 70% of their cell and
    // their footprint (a few pixels) is far smaller than the 15% margin at
    // any sensible field of view, so neighbouring cells never contribute.
    float2 c = cell;
    uint h = nf_hash(uint3(uint(c.x) + face * 131u, uint(c.y), seed));
    float u = (float(h & 0xFFFFFFu) + 0.5f) / 16777216.0f;
    float mag = max((log10(u) + logN - 0.95f) / 0.48f, -1.5f);
    if (mag > limit) return 0.0f;
    uint h2 = nf_hash(h ^ 0x9E3779B9u);
    float2 jitter = 0.15f + 0.7f * float2(float(h2 & 0xFFFFu), float(h2 >> 16)) / 65535.0f;
    float3 sd = sky_cube_dir(face, (c + jitter) / R);
    float3 cr = cross(d, sd);
    float w = exp(-0.5f * dot(cr, cr) / (sigma * sigma));
    if (w < 1e-3f) return 0.0f;
    uint h3 = nf_hash(h2 + 0x632BE5ABu);
    float rt = float(h3 & 0xFFFFu) / 65535.0f;
    // Mostly white and blue-white, a minority of orange giants.
    float kelvin = rt < 0.18f ? mix(3200.0f, 4200.0f, rt / 0.18f) : mix(5000.0f, 11000.0f, (rt - 0.18f) / 0.82f);
    // Scintillation: a few Hz, stronger through more air.
    float phase = float(h3 >> 16) / 65535.0f * 6.2831853f;
    float t = a.misc.x;
    float flick = sin(t * 7.3f + phase) * 0.6f + sin(t * 13.1f + phase * 2.3f) * 0.4f;
    float airmass = 1.0f - smoothstep(0.0f, 0.6f, d.y);
    // Twinkling is the air's turbulence: none in vacuum (horizon.y = 0).
    float twinkle = 1.0f + a.stars.w * a.horizon.y * (0.15f + 0.6f * airmass) * flick;
    float fade = saturate(limit - mag);                 // faint stars fade in, no popping
    float peak = a.stars.x * exp2(-1.3287712f * mag);   // 10^(-0.4 m)
    return sky_blackbody(kelvin) * peak * w * twinkle * fade;
}

// Albedo pattern of the lunar disc (maria), mean about 0.85, on disc coords.
inline float sky_moon_albedo(float2 p) {
    float m = 0.0f;
    m += 0.55f * exp(-dot(p - float2(-0.25f, 0.30f), p - float2(-0.25f, 0.30f)) * 9.0f);   // Imbrium
    m += 0.45f * exp(-dot(p - float2(0.18f, 0.22f), p - float2(0.18f, 0.22f)) * 18.0f);    // Serenitatis
    m += 0.40f * exp(-dot(p - float2(0.35f, 0.05f), p - float2(0.35f, 0.05f)) * 22.0f);    // Tranquillitatis
    m += 0.35f * exp(-dot(p - float2(-0.55f, -0.05f), p - float2(-0.55f, -0.05f)) * 6.0f); // Procellarum
    m += 0.25f * exp(-dot(p - float2(0.45f, -0.35f), p - float2(0.45f, -0.35f)) * 25.0f);  // Fecunditatis
    m += 0.20f * exp(-dot(p - float2(0.60f, 0.30f), p - float2(0.60f, 0.30f)) * 40.0f);    // Crisium
    return 1.0f - 0.38f * saturate(m) + 0.04f;
}

// MARK: - Planet

// The planet (Environment.planet, AtmosphereParams planet*) along `dir`: its radiance (nits)
// and how much of the pixel it covers (`coverage`, 0..1, antialiased over about a pixel).
// A sphere of angular radius R lit by the sun with Lambert's law (so its phase follows from
// the directions), albedo from the equirectangular texture or the mean colour, plus an
// optional thin limb glow for a planet with air. The night side is black and opaque.
inline float3 sky_planet(float3 dir, float pixelAngle, constant NFSceneResources& scene, constant AtmosphereParams& a,
                         thread float& coverage) {
    coverage = 0.0f;
    if (a.planetSun.w <= 0.0f) return float3(0.0f);
    float R = a.planetDir.w;
    float3 C = a.planetDir.xyz;
    float cosA = dot(dir, C);
    if (cosA < cos(R + 2.0f * pixelAngle)) return float3(0.0f);
    // sin and angle of the offset from the centre, accurate for small discs (acos of a cosine
    // near 1 is not).
    float d = length(cross(dir, C));
    float ang = atan2(d, cosA);
    coverage = 1.0f - smoothstep(R - 0.6f * pixelAngle, R + 0.6f * pixelAngle, ang);
    if (coverage <= 0.0f) return float3(0.0f);
    // The visible point of the sphere (centre at distance 1, radius sin R) and its normal.
    float sR = sin(R);
    float dd = min(d, sR * 0.9995f);
    float t = cosA - sqrt(max(sR * sR - dd * dd, 0.0f));
    float3 N = normalize(dir * t - C);
    float mu0 = dot(N, a.sunDir.xyz);
    float3 albedo = a.planetAlbedo.rgb;
    int tex = int(a.planetAlbedo.w);
    if (tex >= 0 && uint(tex) < scene.uniforms->textureCount) {
        // Planet frame: z = pole, x = the meridian facing the viewer at rotation 0, y = east.
        float3 pole = a.planetAxis.xyz;
        float3 x = -C - dot(-C, pole) * pole;
        if (dot(x, x) < 1e-8f) { float3 b; nf_basis(pole, x, b); }
        x = normalize(x);
        float3 y = cross(pole, x);
        float lon = atan2(dot(N, y), dot(N, x)) + a.planetAxis.w;
        float lat = asin(clamp(dot(N, pole), -1.0f, 1.0f));
        float2 tuv = float2(fract(lon * (0.5f * NF_INV_PI) + 1.0f), 0.5f - lat * NF_INV_PI);
        texture2d<float> t2 = scene.textures[tex].texture;
        // A pixel spans pixelAngle / sin R of the unit sphere: that many radians of longitude.
        float lod = log2(max(float(t2.get_width()) * 0.5f * NF_INV_PI * pixelAngle / max(sR, 1e-6f), 1.0f));
        constexpr sampler planetSampler(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);
        albedo = t2.sample(planetSampler, tuv, level(lod)).rgb * a.planetLimb.w;
    }
    float3 E = a.planetSun.rgb;
    float3 L = albedo * E * (max(mu0, 0.0f) * NF_INV_PI);
    if (any(a.planetLimb.rgb > 0.0f)) {
        // Thin air along the limb: brightest at grazing view, on the day side, reaching a little
        // past the terminator (sunlight crosses the atmosphere there).
        float z = saturate(dot(N, -dir));
        float rim = pow(1.0f - z, 3.0f);
        float day = smoothstep(-0.15f, 0.35f, mu0);
        L += a.planetLimb.rgb * E * (NF_INV_PI * rim * day);
    }
    return L;
}

// MARK: - Background

kernel void sky_background(depth2d<float, access::read> depth [[texture(0)]],
                           texture2d<float> skyView [[texture(1)]],
                           texture2d<float> transmittance [[texture(2)]],
                           texture2d<float, access::write> sceneColor [[texture(3)]],
                           constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                           constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]],
                           constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= uint(frame.renderSize.x) || gid.y >= uint(frame.renderSize.y)) return;
    if (depth.read(gid) > 0.0f) return;
    float2 uv = nf_pixel_uv(gid, frame.invRenderSize);
    float3 dir = nf_view_ray(uv, frame);
    float pixelAngle = 2.0f * frame.tanHalfFovY * frame.invRenderSize.y;
    float r0 = a.planet.x + max(a.camera.w, 0.0005f);
    // How much of this pixel lies above the planet's geometric horizon: below it the planet
    // itself hides the sun, moon, planet and stars.
    float above = atmo_horizon_coverage(a, dir, pixelAngle);

    float3 c;
    if (a.horizon.y > 0.0f) {
        c = sky_sample_bspline(skyView, nf_sky_view_uv(dir));
    } else {
        // No air: nothing scatters, so above the horizon the sky is black (or the painted glow,
        // if the content asks for one) and below it is the planet's lit surface from the LUT.
        // The horizon is a hard edge here, which the LUT's smooth filter would smear: the ground
        // is sampled at least 2.5 texels below the horizon row and the edge is the pixel's own.
        float3 sky = 0.0f;
        if (a.city.w <= 0.0f && dir.y >= 0.0f) {
            sky = a.skyGlowFallback.rgb * pow(1.0f - saturate(dir.y), max(a.skyGlowFallback.w, 1.0f));
        }
        float3 ground = 0.0f;
        if (above < 1.0f) {
            float eH = asin(clamp(a.horizon.x, -1.0f, 0.0f));
            float vH = 0.5f + 0.5f * sqrt(abs(eH) / (0.5f * NF_PI));
            float2 guv = nf_sky_view_uv(dir);
            guv.y = max(guv.y, vH + 2.5f / float(skyView.get_height()));
            ground = sky_sample_bspline(skyView, guv);
        }
        c = mix(ground, sky, above);
    }

    // Moon disc: Lommel-Seeliger shading for the phase, mild limb darkening,
    // maria, faint earthshine; normalised on the CPU so the disc integrates
    // to the content's moon illuminance. Not drawn when the content uses the
    // moon only as a light (Environment.Moon.discVisible).
    float coverage = 0.0f;
    float R = a.moonDir.w;
    float cosA = dot(dir, a.moonDir.xyz);
    if (a.horizon.z > 0.0f && cosA > cos(R + 4.0f * pixelAngle) && a.moonGround.x + a.moonGround.y + a.moonGround.z > 0.0f) {
        float3 ax = a.moonDisc.xyz;
        float3 ay = cross(a.moonDir.xyz, ax);
        float2 p = float2(dot(dir, ax), dot(dir, ay)) / R;
        float rr = length(p);
        float px = pixelAngle / R;
        coverage = (1.0f - smoothstep(1.0f - 0.6f * px, 1.0f + 0.6f * px, rr)) * above;
        float2 q = rr > 0.999f ? p * (0.999f / rr) : p;
        float z = sqrt(max(0.0f, 1.0f - dot(q, q)));
        float alpha = a.moonGround.w;
        float3 s = float3(sin(alpha), 0.0f, cos(alpha));
        float mu0 = dot(float3(q, z), s);
        float lit = smoothstep(-0.02f, 0.02f, mu0);
        float ls = max(mu0, 0.0f) / (max(mu0, 0.0f) + z + 1e-4f);
        float limb = 0.82f + 0.18f * sqrt(z);
        float shade = (ls * lit * limb + 0.0004f) * sky_moon_albedo(q);
        c += a.moonGround.rgb * shade * a.moonDisc.w * coverage;
    }

    // The planet (Environment.planet): a lit sphere that hides the stars behind it.
    float planetCoverage = 0.0f;
    float3 planetL = sky_planet(dir, pixelAngle, scene, a, planetCoverage);
    c = mix(c, planetL, planetCoverage * above);
    coverage = max(coverage, planetCoverage * above);

    // Stars on the un-jittered ray, dimmed by the air along the view, hidden by the planet's
    // horizon and by the moon and planet discs.
    float4 ps = frame.invViewProjNoJitter * float4(nf_uv_to_ndc(uv), 1.0f, 1.0f);
    float3 stableDir = normalize(ps.xyz / ps.w - frame.cameraPosition.xyz);
    float3 stars = sky_stars(stableDir, pixelAngle, a);
    if (any(stars > 0.0f)) {
        c += stars * atmo_transmittance(transmittance, a, r0, stableDir.y) * (1.0f - coverage) * above;
    }

    // Sun disc: illuminance / solid angle with limb darkening (mean 0.8 over the disc), dimmed by
    // the air along its direction and cut by the horizon pixel by pixel. About 1.9e9 nits in
    // space, far past what rgba16Float holds: the pixel is clamped to NF_RADIANCE_MAX and the
    // light the clamp removes reaches the picture as glare (SkyPass's sun glare, OutputPass).
    if (a.sunE.w > 0.0f) {
        float Rs = a.sunDir.w;
        // atan2 of sine and cosine: acos of a cosine this close to 1 is off by 0.0003 rad in
        // float, 7 % of the disc's radius.
        float ang = atan2(length(cross(dir, a.sunDir.xyz)), dot(dir, a.sunDir.xyz));
        if (ang < Rs + 2.0f * pixelAngle) {
            float cov = 1.0f - smoothstep(Rs - pixelAngle, Rs + pixelAngle, ang);
            float mu = sqrt(saturate(1.0f - (ang / Rs) * (ang / Rs)));
            float limb = 1.0f - 0.6f * (1.0f - mu);
            c += a.sunDisc.rgb / (NF_PI * Rs * Rs * 0.8f) * limb * cov * above * (1.0f - coverage);
        }
    }
    sceneColor.write(float4(nf_clamp_radiance(c), 1.0f), gid);
}
