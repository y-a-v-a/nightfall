// Cloud.metal — CloudPass. Stage 5 of the article: volumetric clouds.
//
//   cloud_trace     trace resolution (render/2 per axis by default, a quarter of
//                   the pixels): raymarch the cloud layer on a curved planet,
//                   Perlin-Worley shapes eroded by Worley detail, lit by the moon
//                   from above (light march, dual-lobe phase, multiple-scattering
//                   octaves, powder), by the city from below (the same emission
//                   pyramid that lights the sky glow and the haze) and by the
//                   sky; aerial perspective towards the camera.
//   cloud_temporal  reprojects last frame's clouds by the cloud distance,
//                   clamps them to this frame's neighbourhood, blends.
// The depth-aware upsample and the composite happen in fog_composite
// (VolumetricFog.metal), which reads cloudLayer directly: one full-screen
// pass for clouds and fog instead of two.
//
// Inputs:  AtmosphereParams (buffer 2), depth, skyViewLUT, cityLightPyramid, noise
// Outputs: cloudLayer, cloudLayerDepth (trace resolution)

#include "Sky.h"
#include "Atmosphere.h"

constexpr sampler cloud_repeat(filter::linear, mip_filter::linear, address::repeat);

#define CLOUD_MAX_DISTANCE 60000.0f
// Scale on the city light reflected by the cloud base (1 = the two-stream
// reflectance alone). Above 1 to stand in for the light that bounces between
// the deck and the lit ground, and for the low cloud seen at a slant. Raised
// from 4 to 5 for look, not physics: the lit deck should read a little more
// clearly over the city (it still stays well below the city's lights).
#define CLOUD_CITY_GAIN 5.0f

struct CloudTraceParams {
    float4 sizes;      // xy trace size (valid region of the trace textures), zw render size
    uint maxSteps;
    uint lightSteps;
    float temporalBlend;
    uint traceScale;   // render pixels per trace pixel along each axis
};

inline float cloud_remap(float v, float l0, float h0, float l1, float h1) {
    return l1 + (v - l0) * (h1 - l1) / max(h0 - l0, 1e-5f);
}

// The planet radius R (m) below comes from the atmosphere parameters (a.planet.x km).

// Height of a point at distance t along a ray (start height y0, direction
// cosine dy) above the curved ground, relative to the flat world y.
inline float cloud_height(float y0, float dy, float t, float R) {
    return y0 + t * dy + t * t * (1.0f - dy * dy) / (2.0f * R);
}

// Distance along the ray to world height H for a ray starting below H.
inline float cloud_distance_up(float y0, float dy, float H, float R) {
    float a = (1.0f - dy * dy) / (2.0f * R);
    float c = H - y0;
    return 2.0f * c / (dy + sqrt(max(dy * dy + 4.0f * a * c, 0.0f)));
}

// Distance along a descending ray (dy < 0) to world height H below its start y0: the nearer
// root of a t^2 + dy t + (y0 - H) = 0, written as 2c / (-dy + sqrt(disc)) (c = y0 - H > 0).
// The textbook (-dy - sqrt(disc)) / 2a cancels catastrophically when a is tiny (a steep view
// down: a ~ 1e-8 .. 1e-11, and exactly 0 straight down). `disc` must be >= 0.
inline float cloud_distance_down(float dy, float c, float disc) {
    return 2.0f * c / max(-dy + sqrt(disc), 1e-30f);
}

// Entry and exit distances of the cloud slab. Returns false when missed.
inline bool cloud_slab(float y0, float dy, float base, float top, float R, thread float& t0, thread float& t1) {
    if (y0 < base) {
        t0 = cloud_distance_up(y0, dy, base, R);
        t1 = cloud_distance_up(y0, dy, top, R);
    } else if (y0 < top) {
        t0 = 0.0f;
        if (dy >= 0.0f) {
            t1 = cloud_distance_up(y0, dy, top, R);
        } else {
            float a = (1.0f - dy * dy) / (2.0f * R);
            float disc = dy * dy - 4.0f * a * (y0 - base);
            t1 = disc >= 0.0f ? cloud_distance_down(dy, y0 - base, disc) : cloud_distance_up(y0, 0.0f, top, R) * 2.0f;
        }
    } else {
        if (dy >= 0.0f) return false;
        float a = (1.0f - dy * dy) / (2.0f * R);
        float discT = dy * dy - 4.0f * a * (y0 - top);
        if (discT < 0.0f) return false;
        t0 = cloud_distance_down(dy, y0 - top, discT);
        float discB = dy * dy - 4.0f * a * (y0 - base);
        // Missing the base, the ray grazes the layer and leaves through the top again (far root;
        // a is not small there, so the textbook form is accurate).
        t1 = discB >= 0.0f ? cloud_distance_down(dy, y0 - base, discB) : (-dy + sqrt(discT)) / (2.0f * a);
    }
    return t1 > t0 && t0 < CLOUD_MAX_DISTANCE;
}

struct CloudTextures {
    texture3d<float> base;
    texture3d<float> detail;
    texture2d<float> weather;
};

// Cloud density in [0, 1] at world position p (y = height above the curved ground).
//
// The layer is built from cells, the way a marine stratocumulus deck looks
// from below: each column of the slab has a thickness t from 0 (a gap) to 1
// (the whole slab), from Worley cells (one per half feature size) roughened
// by Perlin-Worley lumps. Where a cell is thick its base hangs lower and its
// top rises, so the cells have rounded bases and the gaps between them thin
// out to nothing. A large-scale weather field opens wider breaks in the deck.
// `column` returns the column's vertical optical thickness in units of
// (fully dense extinction x slab thickness), which the city lighting below
// uses: thick cells reflect more of the city's light back down.
inline float cloud_density(float3 p, float y, constant AtmosphereParams& a, CloudTextures tx, float lod, float detailLod,
                           bool detailed, thread float& column) {
    column = 0.0f;
    float base = a.clouds.y, thickness = a.clouds.z;
    float h = (y - base) / thickness;
    if (h <= 0.0f || h >= 1.0f) return 0.0f;
    float size = a.cloudShape.y;
    float2 wind = a.cloudShape.zw;
    float4 weather = tx.weather.sample(cloud_repeat, (p.xz + wind) / (size * 8.0f), level(0));
    float coverage = saturate(a.clouds.x + (weather.r - 0.5f) * 0.8f + (weather.a - 0.5f) * 0.3f);
    float type = saturate(a.cloudShape.x + (weather.g - 0.5f) * 0.5f);

    float3 q = (p + float3(wind.x, 0.0f, wind.y)) / (size * 2.0f);
    q.y = (y + h * 200.0f * type) / (size * 1.2f);
    float4 n = tx.base.sample(cloud_repeat, q, level(lod));
    // Cells: inverted Worley fBm, 1 at a cell's centre. Lumps: Perlin-Worley, more of it for cumulus.
    float cells = n.g * 0.55f + n.b * 0.3f + n.a * 0.15f;
    float lowFbm = n.g * 0.625f + n.b * 0.25f + n.a * 0.125f;
    float lumps = saturate(cloud_remap(n.r, lowFbm - 1.0f, 1.0f, 0.0f, 1.0f));
    float shape = mix(cells, lumps, 0.3f + 0.45f * type);
    float t = saturate(cloud_remap(shape, 1.0f - coverage, 1.0f, 0.0f, 1.0f));
    if (t <= 0.0f) return 0.0f;
    // Thick columns: the base drops and the top rises. Cumulus keeps a flatter base.
    float bottom = mix(0.42f, 0.04f, t) * (1.0f - 0.6f * type);
    float top = mix(0.45f, 1.0f, t);
    float profile = smoothstep(bottom, bottom + 0.12f, h) * (1.0f - smoothstep(top - 0.25f, top, h));
    float strength = sqrt(t);
    float d = profile * strength;
    column = strength * max(top - bottom - 0.12f, 0.0f);
    if (!detailed || d <= 0.0f) return d;
    float3 dq = (p + float3(wind.x, 0.0f, wind.y) * 1.3f) / 350.0f;
    dq.y = y / 350.0f;
    float3 dn = tx.detail.sample(cloud_repeat, dq, level(detailLod)).rgb;
    float hf = dn.r * 0.625f + dn.g * 0.25f + dn.b * 0.125f;
    hf = mix(hf, 1.0f - hf, saturate(h * 6.0f));
    // Erode less where the detail is unresolved (far away) and on flat decks.
    float erosion = 0.32f * (1.0f - saturate(detailLod / 4.0f)) * mix(0.6f, 1.0f, type);
    return saturate(cloud_remap(d, hf * erosion, 1.0f, 0.0f, 1.0f));
}

inline float cloud_phase(float cosTheta) {
    return mix(atmo_hg_phase(cosTheta, 0.8f), atmo_hg_phase(cosTheta, -0.25f), 0.3f);
}

// The glow of the air between the camera and a cloud: the city light under each point
// (and the moon and sun), scattered towards the camera. Same terms as the sky-view LUT
// (Sky.metal), but only over this stretch. The sky's own radiance in this direction
// also holds the air above and beyond the cloud, where the city's light is scattered
// mostly by molecules and so is much bluer than the lamps; the low air in front of a
// low deck is lit like the haze, in the lamps' own colour.
static float3 cloud_near_air_glow(texture2d<float> cityPyramid, constant AtmosphereParams& a, float3 dir,
                                  float distM, float3 moonE, float cosMoon, float3 sunE, float cosSun) {
    float g = a.mieExtinction.w;
    float hemiM = atmo_hemi_phase_from_below(g, dir.y);
    float ringM = atmo_ring_phase(g, dir.y);
    float ringR = atmo_ring_phase_rayleigh(dir.y);
    float moonR = atmo_rayleigh_phase(cosMoon), moonM = atmo_hg_phase(cosMoon, g);
    bool sunOn = a.sunE.w > 0.0f;
    float sunR = atmo_rayleigh_phase(cosSun), sunM = atmo_hg_phase(cosSun, g);
    float tKm = distM * 0.001f;
    float3 L = 0.0f, T = 1.0f;
    const int steps = 6;
    for (int i = 0; i < steps; ++i) {
        // Quadratic spacing, as in the sky LUT: the near air is resolved best.
        float f0 = float(i) / float(steps), f1 = float(i + 1) / float(steps);
        float ta = tKm * f0 * f0, tb = tKm * f1 * f1;
        float dt = tb - ta;
        float3 p = a.camera.xyz + dir * (0.5f * (ta + tb) * 1000.0f);
        AtmoMedium m = atmo_medium(a, atmo_altitude_km(a, p.y));
        AtmoCityLight city = atmo_city_light(cityPyramid, a, p);
        float3 S = city.up * (m.scatterR * 0.5f + m.scatterM * hemiM)
                 + city.side * (m.scatterR * ringR + m.scatterM * ringM)
                 + moonE * (m.scatterR * moonR + m.scatterM * moonM);
        if (sunOn) S += sunE * (m.scatterR * sunR + m.scatterM * sunM);
        float3 ext = max(m.extinction, 1e-7f);
        float3 sampleT = exp(-ext * dt);
        L += T * (S - S * sampleT) / ext;
        T *= sampleT;
    }
    return L;
}

kernel void cloud_trace(depth2d<float, access::read> depth [[texture(0)]],
                        texture3d<float> noiseBase [[texture(1)]],
                        texture3d<float> noiseDetail [[texture(2)]],
                        texture2d<float> noiseWeather [[texture(3)]],
                        texture2d<float> skyView [[texture(4)]],
                        texture2d<float> cityPyramid [[texture(5)]],
                        texture2d<float, access::write> outColor [[texture(6)]],
                        texture2d<float, access::write> outDepth [[texture(7)]],
                        constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                        constant AtmosphereParams& a [[buffer(NFBufferIndexPass)]],
                        constant CloudTraceParams& cp [[buffer(NFBufferIndexPass + 1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (any(float2(gid) >= cp.sizes.xy)) return;   // valid region only
    CloudTextures tx = { noiseBase, noiseDetail, noiseWeather };

    // Farthest scene depth under this trace pixel.
    uint s = cp.traceScale;
    float sceneDepth = 0.0f;
    uint2 rsize = uint2(cp.sizes.zw);
    for (uint y = 0; y < s; ++y)
        for (uint x = 0; x < s; ++x) {
            uint2 pxl = min(gid * s + uint2(x, y), rsize - 1u);
            sceneDepth = max(sceneDepth, nf_linear_depth(depth.read(pxl), frame));
        }

    // Sub-pixel jitter of the trace position: the temporal blend turns it
    // into supersampling of the low-resolution trace.
    float2 sub = atmo_r2(frame.frameIndex) - 0.5f;
    float2 uv = (float2(gid) + 0.5f + sub * 0.8f) / cp.sizes.xy;
    float4 pw = frame.invViewProjNoJitter * float4(nf_uv_to_ndc(uv), 1.0f, 1.0f);
    float3 cam = frame.cameraPosition.xyz;
    float3 dir = normalize(pw.xyz / pw.w - cam);
    float3 fwd = -frame.invView[2].xyz;
    float sceneDist = sceneDepth >= NF_SKY_LINEAR_DEPTH * 0.5f ? 1e9f : sceneDepth / max(dot(dir, fwd), 1e-3f);

    float base = a.clouds.y, top = a.clouds.y + a.clouds.z;
    float R = a.planet.x * 1000.0f;                  // planet radius (m)
    float t0, t1;
    float4 result = float4(0.0f, 0.0f, 0.0f, 1.0f);
    float cloudDist = 0.0f;
    if (a.clouds.x > 0.0f && cloud_slab(cam.y, dir.y, base, top, R, t0, t1)) {
        t1 = min(min(t1, CLOUD_MAX_DISTANCE), sceneDist);
        t0 = max(t0, 0.0f);
        cloudDist = t0;
        if (t1 > t0) {
            uint steps = cp.maxSteps;
            float pathLen = t1 - t0;
            // Shorter paths need fewer steps; never step more finely than 1/40 of the slab.
            steps = clamp(uint(pathLen / (a.clouds.z / 40.0f)), 12u, steps);
            float dt = pathLen / float(steps);
            float jitter = fract(atmo_ign(float2(gid)) + 0.61803398875f * float(frame.frameIndex % 64u));
            float sigmaMax = 0.12f * a.clouds.w;           // extinction of fully dense cloud (1/m)
            float3 moonE = a.moonGround.rgb;
            float3 sunE = a.sunGround.rgb * a.sunE.w;
            float cosMoon = dot(dir, a.moonDir.xyz);
            float cosSun = dot(dir, a.sunDir.xyz);
            float phaseMoon = cloud_phase(cosMoon);
            float phaseSun = cloud_phase(cosSun);
            float3 ambient = atmo_sky_ambient(skyView);
            float pixelAngle = 2.0f * frame.tanHalfFovY / cp.sizes.y;
            float3 T = 1.0f;
            float3 L = 0.0f;
            float wDist = 0.0f, wSum = 0.0f;
            float lightStep = a.clouds.z * 0.08f;
            float baseTexel = a.cloudShape.y * 2.0f / 128.0f;
            float t = t0 + jitter * dt;
            bool coarse = true;      // empty-space skipping: big cheap steps until cloud is found
            uint fineLeft = 0;
            for (uint i = 0; i < steps * 2u && t < t1; ++i) {
                float footprint = max(t * pixelAngle, dt * 0.5f);
                float lod = clamp(log2(footprint / baseTexel), 0.0f, 5.0f);
                float detailLod = clamp(log2(footprint / (350.0f / 32.0f)), 0.0f, 5.0f);
                float3 p = cam + dir * t;
                float y = cloud_height(cam.y, dir.y, t, R);
                if (coarse) {
                    float column = 0.0f;
                    float probe = cloud_density(p, y, a, tx, lod + 0.5f, detailLod, false, column);
                    if (probe <= 0.0f) { t += dt * 2.0f; continue; }
                    coarse = false;
                    fineLeft = 6u;
                    t = max(t0, t - dt * 1.5f);         // step back so the cloud edge is not missed
                    continue;
                }
                float column = 0.0f;
                float dens = cloud_density(p, y, a, tx, lod, detailLod, true, column);
                dens *= 1.0f - smoothstep(CLOUD_MAX_DISTANCE * 0.65f, CLOUD_MAX_DISTANCE, t);
                if (dens <= 0.002f) {
                    t += dt;
                    if (fineLeft > 0u) --fineLeft; else coarse = true;
                    continue;
                }
                fineLeft = 6u;
                float sigmaT = dens * sigmaMax;
                float sigmaS = sigmaT * 0.98f;

                // Optical depth towards the moon (and the sun): short march up the light.
                // Heights carry this sample's curvature offset (y - p.y), as the primary
                // sample does: at 60 km it is ~280 m, a third of the slab. Over the light
                // march (at most a few km) the offset changes by metres, which is ignored.
                float tauMoon = 0.0f, tauSun = 0.0f, unused = 0.0f;
                float ls = lightStep;
                float curvature = y - p.y;
                float3 lp = p;
                float3 sp = p;
                for (uint k = 0; k < cp.lightSteps; ++k) {
                    lp += a.moonDir.xyz * ls;
                    tauMoon += cloud_density(lp, lp.y + curvature, a, tx, lod + 1.0f, 5.0f, false, unused) * sigmaMax * ls;
                    if (a.sunE.w > 0.0f) {
                        sp += a.sunDir.xyz * ls;
                        tauSun += cloud_density(sp, sp.y + curvature, a, tx, lod + 1.0f, 5.0f, false, unused) * sigmaMax * ls;
                    }
                    ls *= 1.7f;
                }
                // Optical depth down to the cloud base (city light) and up to
                // the top (sky light), estimated from the local density.
                float below = max(y - base, 0.0f);
                float tauDown = dens * sigmaMax * below * 0.6f;
                float tauUp = dens * sigmaMax * max(top - y, 0.0f) * 0.5f;

                // Multiple scattering approximated by octaves (Wrenninge 2013):
                // each octave scatters less, sees less extinction and is more isotropic.
                float3 moonS = 0.0f;
                float citySc = 0.0f;
                float aK = 1.0f, bK = 1.0f, cK = 1.0f;
                for (int o = 0; o < 3; ++o) {
                    float ph = mix(1.0f / (4.0f * NF_PI), phaseMoon, cK);
                    moonS += moonE * aK * ph * exp(-bK * tauMoon);
                    if (a.sunE.w > 0.0f) moonS += sunE * aK * mix(1.0f / (4.0f * NF_PI), phaseSun, cK) * exp(-bK * tauSun);
                    citySc += aK * exp(-bK * tauDown);
                    aK *= 0.5f; bK *= 0.4f; cK *= 0.5f;
                }
                // Powder: dark edges facing the light where few photons have scattered yet.
                float powder = 1.0f - exp(-2.0f * sigmaT * 60.0f);
                moonS *= mix(1.0f, powder, 0.5f * saturate(0.5f + 0.5f * cosMoon));
                // City light from below. The pyramid gives the lit ground's radiance
                // under this point (blurred to the cloud's height), dimmed by the haze
                // in between, so the deck is brighter over dense districts and fades
                // where the city ends. Seen from below, a cloud base is a diffuse
                // reflector whose reflectance grows with the column's optical
                // thickness: two-stream R = (1-g)tau / (2 + (1-g)tau), g = 0.8.
                // Thick cells reflect ~60 %, their thin edges ~10 %, so the deck
                // shows its cells as brighter and darker patches. citySc/1.75
                // keeps the light concentrated in the lowest part of the base.
                float3 cityL = atmo_city_light_at(cityPyramid, a, float3(p.x, base, p.z));
                float tauColumn = 0.2f * column * sigmaMax * a.clouds.z;
                float reflectance = tauColumn / (2.0f + tauColumn);
                float3 S = sigmaS * (moonS + cityL * (CLOUD_CITY_GAIN * reflectance * citySc / 1.75f)
                                     + ambient * 0.5f * exp(-tauUp * 0.5f));

                float3 sampleT = exp(-sigmaT * dt);
                L += T * (S - S * sampleT) / sigmaT;
                float3 Tnew = T * sampleT;
                float dw = T.g - Tnew.g;
                wDist += t * dw;
                wSum += dw;
                T = Tnew;
                t += dt;
                if (T.g < 0.01f) break;
            }
            cloudDist = wSum > 1e-4f ? wDist / wSum : t0;
            float Tc = T.g;
            // Aerial perspective between the camera and the cloud: the air in
            // front dims the cloud and glows. With a city map the glow is worked
            // out over just this stretch (cloud_near_air_glow); without one it is
            // approximated by the sky radiance.
            float camAltKm = a.camera.w;
            float3 tauAir = atmo_segment_optical_depth(a, camAltKm, dir.y, cloudDist * 0.001f);
            float3 Tair = exp(-tauAir);
            float3 glow = a.city.w > 0.0f ? cloud_near_air_glow(cityPyramid, a, dir, cloudDist, moonE, cosMoon, sunE, cosSun)
                                          : nf_sample_sky(skyView, dir) * (1.0f - Tair);
            L = L * Tair + glow * (1.0f - Tc);
            result = float4(L, Tc);
        }
    }
    outColor.write(result, gid);
    outDepth.write(float4(cloudDist, sceneDepth, 0.0f, 0.0f), gid);
}

kernel void cloud_temporal(texture2d<float> current [[texture(0)]],
                           texture2d<float> currentDepth [[texture(1)]],
                           texture2d<float> history [[texture(2)]],
                           texture2d<float, access::write> outColor [[texture(3)]],
                           constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                           constant CloudTraceParams& cp [[buffer(NFBufferIndexPass + 1)]],
                           constant uint& historyValid [[buffer(NFBufferIndexPass + 2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (any(float2(gid) >= cp.sizes.xy)) return;   // valid region only
    float4 c = current.read(gid);
    int2 size = int2(cp.sizes.xy);
    float4 lo = c, hi = c;
    for (int y = -1; y <= 1; ++y)
        for (int x = -1; x <= 1; ++x) {
            float4 n = current.read(uint2(clamp(int2(gid) + int2(x, y), int2(0), size - 1)));
            lo = min(lo, n);
            hi = max(hi, n);
        }
    float4 result = c;
    if (historyValid != 0u) {
        float2 uv = (float2(gid) + 0.5f) / cp.sizes.xy;
        float4 pw = frame.invViewProjNoJitter * float4(nf_uv_to_ndc(uv), 1.0f, 1.0f);
        float3 dir = normalize(pw.xyz / pw.w - frame.cameraPosition.xyz);
        float dist = currentDepth.read(gid).x;
        dist = dist > 0.0f ? dist : 20000.0f;
        float3 P = frame.cameraPosition.xyz + dir * dist;
        float4 prev = frame.prevViewProjNoJitter * float4(P, 1.0f);
        float2 puv = nf_ndc_to_uv(prev.xy / prev.w);
        if (prev.w > 0.0f && all(puv >= 0.0f) && all(puv <= 1.0f)) {
            constexpr sampler s(filter::linear, address::clamp_to_edge);
            // The history covers last frame's trace region (it moves with dynamic resolution).
            float4 h = history.sample(s, nf_region_uv(puv, nf_prev_render_valid(1.0f / float(cp.traceScale), frame), history));
            h = clamp(h, lo, hi);
            result = mix(c, h, cp.temporalBlend);
        }
    }
    outColor.write(result, gid);
}
