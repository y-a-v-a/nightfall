// Atmosphere.h — the shared medium model of the atmosphere group (SkyPass,
// CloudPass, VolumetricFogPass). Owner: SkyPass. Other passes should include
// Sky.h or Fog.h instead; this header is their implementation detail.
//
// One parameter block, AtmosphereParams, is built on the CPU every frame
// (Passes/AtmosphereCommon.swift) and bound at buffer(2) by all three passes,
// so the sky glow, the haze glow and the cloud under-lighting all come from
// the same city emission pyramid through the same formula
// (atmo_city_upwelling). That is what keeps them consistent where they meet.
//
// Units: the planet-scale atmosphere (Rayleigh, Mie, ozone, radii) works in
// kilometres and 1/km, the units of the Bruneton model it follows. The unit
// does not change float32's precision (a 6360 km radius holds to ~0.5 m in
// metres and in kilometres alike); what costs precision near the ground is
// differences such as r^2 - R^2, which the LUT parametrisation takes once (rho)
// and the near-ground code avoids by working with altitudes (atmo_altitude_km,
// flat-earth segments). Everything near the ground (fog, clouds, world
// positions) works in metres and 1/m, matching the rest of the renderer.

#ifndef NF_ATMOSPHERE_H
#define NF_ATMOSPHERE_H

#include "Common.h"

// Mirrors AtmosphereParams in Passes/AtmosphereCommon.swift (all float4).
struct AtmosphereParams {
    float4 rayleigh;        // rgb scattering at sea level (1/km), w = scale height (km)
    float4 mie;             // rgb scattering at sea level (1/km), w = scale height (km)
    float4 mieExtinction;   // rgb extinction at sea level (1/km), w = phase g
    float4 ozone;           // rgb absorption at the peak (1/km), w = peak altitude (km)
    float4 planet;          // x ground radius (km), y top radius (km), z altitude of world y = 0 (km), w ozone half width (km)
    float4 moonDir;         // xyz unit vector towards the moon, w = angular radius (rad)
    float4 moonE;           // rgb illuminance at the top of the atmosphere (lux), w = illuminated fraction
    float4 moonDisc;        // xyz unit axis across the disc towards the lit limb, w = 1 / (disc solid angle * mean shading)
    float4 moonGround;      // rgb illuminance at the ground as set by the content (lux), w = phase angle (rad)
    float4 sunDir;          // xyz towards the sun, w = angular radius (rad)
    float4 sunE;            // rgb illuminance at the top of the atmosphere (lux), w = 1 when the sun contributes
    float4 sunGround;       // rgb illuminance at the ground (lux), w = 0
    float4 cityBounds;      // xy = world XZ min, zw = world XZ max of the emission map
    float4 city;            // x emission sheet world y (m), y world size of a mip-0 texel (m), z mip count, w = 1 when a map is present
    float4 cityGlow;        // rgb multiplier on city light, w = ground albedo used below the horizon
    float4 skyGlowFallback; // rgb painted horizon glow (nits) used when there is no map, w = falloff exponent
    float4 fog;             // x extinction at base height (1/m), y height falloff (1/m), z base height (world y, m), w phase g
    float4 fogAlbedo;       // rgb single-scattering albedo, w = froxel range (m)
    float4 marine;          // x extinction inside the marine layer (1/m), y top (world y, m), z fade thickness (m), w = 0
    float4 fogNoise;        // x amount [0,1], y feature size (m), zw = wind offset (m, world XZ)
    float4 fogFar;          // x far distance for sky pixels (m), y sharp-lobe weight, z sharp-lobe g, w = slice constant (m)
    float4 stars;           // x peak nits of a magnitude-0 star, y limiting magnitude, z seed, w twinkle
    float4 clouds;          // x coverage, y base (world y, m), z thickness (m), w density scale
    float4 cloudShape;      // x type (0 stratus .. 1 cumulus), y feature size (m), zw = wind offset (m, world XZ)
    float4 camera;          // xyz camera world position, w = camera altitude above sea level (km)
    float4 misc;            // x time (s), y frame index, z = 1 when a sky-view LUT is valid, w = 0
    float4 citySide;        // x sideways lamp intensity per m² / map luminance (Environment.cityHorizontalEmission),
                            // y fraction of it with no upward cutoff (Environment.cityUnshieldedFraction), zw = 0
    float4 horizon;         // x cos(zenith) of the planet's geometric horizon seen from the camera (<= 0),
                            // y air amount [0, 1] (0 = vacuum: stars do not twinkle), z = 1 when the moon disc is drawn, w = 0
    float4 sunDisc;         // rgb illuminance of the whole sun disc after the air along its direction (lux), w = 0
    float4 planetDir;       // xyz unit vector towards the planet's centre, w = angular radius (rad)
    float4 planetAxis;      // xyz unit north pole, w = rotation about it (rad)
    float4 planetAlbedo;    // rgb mean albedo x scale, w = albedo texture index (-1 = none)
    float4 planetLimb;      // rgb limb glow (fraction of a white disc's sunlit radiance), w = albedo scale for the texture
    float4 planetSun;       // rgb sun illuminance on the planet (lux, no air), w = 1 when there is a planet
};

#define ATMO_TRANSMITTANCE_W 256
#define ATMO_TRANSMITTANCE_H 64
#define ATMO_MULTISCAT_RES 32

constexpr sampler atmo_lut_sampler(filter::linear, address::clamp_to_edge);
constexpr sampler atmo_city_sampler(filter::linear, mip_filter::linear, address::clamp_to_zero);

// MARK: - Altitudes

// Altitude above sea level (km) of a world y (m).
inline float atmo_altitude_km(constant AtmosphereParams& a, float worldY) {
    return worldY * 0.001f + a.planet.z;
}

// MARK: - Phase functions (all normalised over the sphere)

inline float atmo_rayleigh_phase(float cosTheta) {
    return 3.0f / (16.0f * NF_PI) * (1.0f + cosTheta * cosTheta);
}

inline float atmo_hg_phase(float cosTheta, float g) {
    float g2 = g * g;
    float d = max(1.0f + g2 - 2.0f * g * cosTheta, 1e-4f);
    return (1.0f - g2) / (4.0f * NF_PI * d * sqrt(d));
}

// Cornette-Shanks: Henyey-Greenstein with a better backward lobe (Mie).
inline float atmo_cs_phase(float cosTheta, float g) {
    float g2 = g * g;
    float k = 3.0f / (8.0f * NF_PI) * (1.0f - g2) / (2.0f + g2);
    float d = max(1.0f + g2 - 2.0f * g * cosTheta, 1e-4f);
    return k * (1.0f + cosTheta * cosTheta) / (d * sqrt(d));
}

// Integral of a phase function of asymmetry g over the lower hemisphere of
// incoming directions (light travelling upwards), for scattering towards
// `rayDir`'s camera (out direction = -rayDir). First-order expansion of the
// phase function: 0.5 - 0.75 g rayDir.y, clamped. Isotropic gives 0.5.
inline float atmo_hemi_phase_from_below(float g, float rayDirY) {
    return clamp(0.5f - 0.75f * g * rayDirY, 0.05f, 1.0f);
}

// MARK: - Planet geometry (km)

// Distance along a ray from radius r with cosine-of-zenith mu to a sphere of
// radius R. Returns -1 when there is no forward intersection.
inline float atmo_ray_sphere(float r, float mu, float R) {
    float disc = r * r * (mu * mu - 1.0f) + R * R;
    if (disc < 0.0f) return -1.0f;
    float s = sqrt(disc);
    float t0 = -r * mu - s;
    float t1 = -r * mu + s;
    if (t0 > 0.0f) return t0;
    if (t1 > 0.0f) return t1;
    return -1.0f;
}

inline bool atmo_hits_ground(constant AtmosphereParams& a, float r, float mu) {
    return mu < 0.0f && r * r * (mu * mu - 1.0f) + a.planet.x * a.planet.x >= 0.0f;
}

// Whether a direction from the camera (unit, world) lies above the planet's geometric
// horizon. Uses the horizon worked out on the CPU in double precision (horizon.x): in float,
// r^2 - R^2 for a camera a few metres up a 1737 km Moon is lost to rounding.
inline bool atmo_above_horizon(constant AtmosphereParams& a, float3 dir) {
    return dir.y > a.horizon.x;
}

// Fraction (0..1) of a pixel of angular size `pixelAngle` along `dir` that lies above the
// geometric horizon (a soft edge one pixel wide, so the horizon is antialiased like any edge).
inline float atmo_horizon_coverage(constant AtmosphereParams& a, float3 dir, float pixelAngle) {
    return saturate((dir.y - a.horizon.x) / max(pixelAngle, 1e-6f) + 0.5f);
}

// MARK: - Medium (km)

struct AtmoMedium {
    float3 scatterR;    // Rayleigh scattering (1/km)
    float3 scatterM;    // Mie scattering (1/km)
    float3 extinction;  // total extinction (1/km)
};

inline AtmoMedium atmo_medium(constant AtmosphereParams& a, float altitudeKm) {
    float h = max(altitudeKm, 0.0f);
    float dR = exp(-h / a.rayleigh.w);
    float dM = exp(-h / a.mie.w);
    float dO = max(0.0f, 1.0f - abs(h - a.ozone.w) / a.planet.w);
    AtmoMedium m;
    m.scatterR = a.rayleigh.rgb * dR;
    m.scatterM = a.mie.rgb * dM;
    m.extinction = m.scatterR + a.mieExtinction.rgb * dM + a.ozone.rgb * dO;
    return m;
}

// Optical depth (no unit) of the Rayleigh + Mie atmosphere straight up from
// altitude h0 to h1 (km), closed form. Ozone is ignored (it sits far above
// anything this is used for).
inline float3 atmo_vertical_optical_depth(constant AtmosphereParams& a, float h0, float h1) {
    h0 = max(h0, 0.0f);
    h1 = max(h1, h0);
    float3 r = a.rayleigh.rgb * a.rayleigh.w * (exp(-h0 / a.rayleigh.w) - exp(-h1 / a.rayleigh.w));
    float3 m = a.mieExtinction.rgb * a.mie.w * (exp(-h0 / a.mie.w) - exp(-h1 / a.mie.w));
    return r + m;
}

// Optical depth of the Rayleigh + Mie atmosphere along a straight segment of
// length t (km) starting at altitude h0 (km) with direction cosine dy, in a
// flat-earth approximation (good to a few tens of km). Used for aerial
// perspective of clouds and distant geometry.
inline float3 atmo_segment_optical_depth(constant AtmosphereParams& a, float h0, float dy, float t) {
    float h1 = h0 + dy * t;
    if (abs(dy) < 1e-3f) {
        AtmoMedium m = atmo_medium(a, h0 + 0.5f * dy * t);
        return (m.scatterR + a.mieExtinction.rgb * exp(-max(h0, 0.0f) / a.mie.w)) * t;
    }
    float lo = min(h0, h1), hi = max(h0, h1);
    return atmo_vertical_optical_depth(a, lo, hi) / abs(dy);
}

// MARK: - LUT parameterisations (Hillaire 2020 / Bruneton 2017)

inline float atmo_from_unit_to_sub_uv(float u, float res) { return (u + 0.5f / res) * (res / (res + 1.0f)); }
inline float atmo_from_sub_uv_to_unit(float u, float res) { return (u - 0.5f / res) * (res / (res - 1.0f)); }

// (r, mu) -> transmittance LUT uv.
inline float2 atmo_transmittance_uv(constant AtmosphereParams& a, float r, float mu) {
    float Rb = a.planet.x, Rt = a.planet.y;
    float H = sqrt(max(0.0f, Rt * Rt - Rb * Rb));
    float rho = sqrt(max(0.0f, r * r - Rb * Rb));
    float disc = r * r * (mu * mu - 1.0f) + Rt * Rt;
    float d = max(0.0f, -r * mu + sqrt(max(disc, 0.0f)));
    float dMin = Rt - r;
    float dMax = rho + H;
    float xMu = (d - dMin) / max(dMax - dMin, 1e-6f);
    float xR = rho / H;
    return float2(xMu, xR);
}

inline void atmo_transmittance_r_mu(constant AtmosphereParams& a, float2 uv, thread float& r, thread float& mu) {
    float Rb = a.planet.x, Rt = a.planet.y;
    float xMu = uv.x, xR = uv.y;
    float H = sqrt(max(0.0f, Rt * Rt - Rb * Rb));
    float rho = H * xR;
    r = sqrt(rho * rho + Rb * Rb);
    float dMin = Rt - r;
    float dMax = rho + H;
    float d = dMin + xMu * (dMax - dMin);
    mu = d == 0.0f ? 1.0f : (H * H - rho * rho - d * d) / (2.0f * r * d);
    mu = clamp(mu, -1.0f, 1.0f);
}

// Transmittance from radius r (km) towards the top of the atmosphere along
// a direction with cosine-of-zenith mu. Zero when the ray hits the ground.
inline float3 atmo_transmittance(texture2d<float> lut, constant AtmosphereParams& a, float r, float mu) {
    if (atmo_hits_ground(a, r, mu)) return float3(0.0f);
    float2 uv = atmo_transmittance_uv(a, r, mu);
    uv = float2(atmo_from_unit_to_sub_uv(uv.x, ATMO_TRANSMITTANCE_W), atmo_from_unit_to_sub_uv(uv.y, ATMO_TRANSMITTANCE_H));
    return lut.sample(atmo_lut_sampler, uv, level(0)).rgb;
}

// Same, but fades smoothly through the horizon instead of a hard cut (for
// lights: the moon sinking below the horizon).
inline float3 atmo_transmittance_soft(texture2d<float> lut, constant AtmosphereParams& a, float r, float mu) {
    float muHorizon = -sqrt(max(0.0f, 1.0f - (a.planet.x * a.planet.x) / (r * r)));
    float fade = smoothstep(muHorizon - 0.01f, muHorizon + 0.01f, mu);
    float2 uv = atmo_transmittance_uv(a, r, max(mu, muHorizon + 1e-4f));
    uv = float2(atmo_from_unit_to_sub_uv(uv.x, ATMO_TRANSMITTANCE_W), atmo_from_unit_to_sub_uv(uv.y, ATMO_TRANSMITTANCE_H));
    return lut.sample(atmo_lut_sampler, uv, level(0)).rgb * fade;
}

// Multiple-scattering LUT: u = cos(light zenith) * 0.5 + 0.5, v = altitude fraction.
inline float3 atmo_multiscattering(texture2d<float> lut, constant AtmosphereParams& a, float r, float muLight) {
    float2 uv = float2(saturate(muLight * 0.5f + 0.5f), saturate((r - a.planet.x) / (a.planet.y - a.planet.x)));
    uv = float2(atmo_from_unit_to_sub_uv(uv.x, ATMO_MULTISCAT_RES), atmo_from_unit_to_sub_uv(uv.y, ATMO_MULTISCAT_RES));
    return lut.sample(atmo_lut_sampler, uv, level(0)).rgb;
}

// MARK: - City light

// Mean luminance (nits) of the city seen in the lower hemisphere from a point
// at world XZ `xz`, `heightM` metres above the emission sheet: the city
// emission pyramid sampled with a footprint that grows with height (a point
// h metres up gathers half its light from within ~1.7 h). Zero outside the
// map. Multiply by the transmittance of whatever lies between the ground and
// the point.
inline float3 atmo_city_upwelling(texture2d<float> pyramid, constant AtmosphereParams& a, float2 xz, float heightM) {
    if (a.city.w <= 0.0f) return float3(0.0f);
    float2 size = a.cityBounds.zw - a.cityBounds.xy;
    float2 uv = (xz - a.cityBounds.xy) / size;
    float footprint = max(heightM, 1.0f) * 2.5f;
    float lod = clamp(log2(footprint / a.city.y), 0.0f, a.city.z - 1.0f);
    return pyramid.sample(atmo_city_sampler, uv, level(lod)).rgb * a.cityGlow.rgb;
}

// City luminance of the ground itself at world XZ, blurred to `footprintM`.
inline float3 atmo_city_ground(texture2d<float> pyramid, constant AtmosphereParams& a, float2 xz, float footprintM) {
    if (a.city.w <= 0.0f) return float3(0.0f);
    float2 uv = (xz - a.cityBounds.xy) / (a.cityBounds.zw - a.cityBounds.xy);
    float lod = clamp(log2(max(footprintM, 1.0f) / a.city.y), 0.0f, a.city.z - 1.0f);
    return pyramid.sample(atmo_city_sampler, uv, level(lod)).rgb;
}

// MARK: - Fog medium (m)

// Extinction (1/m) of the height fog alone at world y.
inline float atmo_height_fog(constant AtmosphereParams& a, float y) {
    float e = -a.fog.y * (y - a.fog.z);
    return a.fog.x * exp(min(e, 4.0f));
}

// Extinction (1/m) of the marine layer at world y.
inline float atmo_marine_layer(constant AtmosphereParams& a, float y) {
    if (a.marine.x <= 0.0f) return 0.0f;
    float fade = max(a.marine.z, 1.0f);
    return a.marine.x * (1.0f - smoothstep(a.marine.y - 0.5f * fade, a.marine.y + 0.5f * fade, y));
}

// Total fog extinction (1/m) without noise.
inline float atmo_fog_extinction(constant AtmosphereParams& a, float y) {
    return atmo_height_fog(a, y) + atmo_marine_layer(a, y);
}

// Fog optical depth straight up from world y0 to y1 (y1 >= y0), closed form, of
// the clamped density atmo_height_fog describes: exponential above
// yc = baseHeight - 4 / heightFalloff, constant (fog.x * e^4) below it.
inline float atmo_fog_vertical_optical_depth(constant AtmosphereParams& a, float y0, float y1) {
    y1 = max(y1, y0);
    float k = max(a.fog.y, 1e-6f);
    float e0 = min(-k * (y0 - a.fog.z), 4.0f);
    float e1 = min(-k * (y1 - a.fog.z), 4.0f);
    float tau = a.fog.x / k * max(exp(e0) - exp(e1), 0.0f);
    // The part of the segment below yc, where the density is clamped.
    float yc = a.fog.z - 4.0f / k;
    tau += a.fog.x * 54.598150f * max(0.0f, min(y1, yc) - y0);       // e^4
    if (a.marine.x > 0.0f) {
        float top = a.marine.y;
        tau += a.marine.x * max(0.0f, min(y1, top) - y0);
    }
    return tau;
}

// Transmittance (rgb) of the fog and the low air between two world points
// (m): height fog and marine layer in closed form (atmo_fog_vertical_optical_depth
// divided by the direction cosine), plus the Rayleigh + Mie air
// (atmo_segment_optical_depth). The same medium the far fog raymarch
// integrates, without the near-camera noise. Fog.h points off-screen users
// (the distant-light panorama) here.
inline float3 atmo_view_transmittance(constant AtmosphereParams& a, float3 from, float3 to) {
    float3 d = to - from;
    float len = length(d);
    if (len < 1e-3f) return float3(1.0f);
    float dy = d.y / len;
    float tauFog;
    if (abs(dy) < 1e-3f) {
        tauFog = atmo_fog_extinction(a, 0.5f * (from.y + to.y)) * len;
    } else {
        tauFog = atmo_fog_vertical_optical_depth(a, min(from.y, to.y), max(from.y, to.y)) / abs(dy);
    }
    float3 tauAir = atmo_segment_optical_depth(a, atmo_altitude_km(a, from.y), dy, len * 0.001f);
    return exp(-(tauFog + tauAir));
}

// Height above which the fog is negligible (world y, m).
inline float atmo_fog_ceiling(constant AtmosphereParams& a) {
    float heightFog = a.fog.z + 7.0f / max(a.fog.y, 1e-4f);
    float marine = a.marine.x > 0.0f ? a.marine.y + a.marine.z : -1e9f;
    return max(heightFog, marine);
}

// Fog phase: the user's Henyey-Greenstein lobe plus a narrow forward lobe
// for the aureole around the moon in haze.
inline float atmo_fog_phase(constant AtmosphereParams& a, float cosTheta) {
    float broad = atmo_hg_phase(cosTheta, a.fog.w);
    float sharp = atmo_hg_phase(cosTheta, a.fogFar.z);
    return mix(broad, sharp, a.fogFar.y);
}

// Upwelling city light reaching a point in the fog at world position p,
// attenuated by the fog and the low atmosphere between the ground and p.
// Returns radiance (nits) averaged over the lower hemisphere.
inline float3 atmo_city_light_at(texture2d<float> pyramid, constant AtmosphereParams& a, float3 p) {
    float h = p.y - a.city.x;
    float3 L = atmo_city_upwelling(pyramid, a, p.xz, h);
    if (all(L <= 0.0f)) return float3(0.0f);
    // Light reaches p along slant paths; 1.5x the vertical depth is the mean
    // for a cosine-weighted hemisphere truncated at grazing angles. Forward
    // scattering in the haze puts part of the light back on track: (1 - g).
    float tauFog = atmo_fog_vertical_optical_depth(a, a.city.x, max(p.y, a.city.x)) * 1.5f * (1.0f - 0.5f * a.fog.w);
    // The air below a few km: sea-level extinction times height is close
    // enough (the Rayleigh scale height is 8 km).
    float hKm = max(p.y - a.city.x, 0.0f) * 0.001f;
    float3 tauAir = (a.rayleigh.rgb + a.mieExtinction.rgb * exp(-atmo_altitude_km(a, a.city.x) / a.mie.w)) * hKm * 1.5f;
    return L * exp(-tauFog - tauAir);
}

// Complete elliptic integral of the second kind, E(m) (Hastings, error < 4e-5).
inline float atmo_ellip_e(float m) {
    float m1 = max(1.0f - m, 1e-6f);
    return 1.0f + m1 * (0.4630151f + 0.1077812f * m1) + m1 * (0.2452727f + 0.0412496f * m1) * log(1.0f / m1);
}

// Henyey-Greenstein phase (1/sr) for light arriving horizontally from every
// compass direction equally, seen along a view ray with vertical component
// dirY. Exact (closed form of the average over azimuth). For g = 0.7 it is
// 2.2x isotropic for a horizontal view and 0.28x looking straight up, which
// is why lamp-lit haze glows on the horizon and not overhead.
inline float atmo_ring_phase(float g, float dirY) {
    float cosE = sqrt(saturate(1.0f - dirY * dirY));
    float A = 1.0f + g * g, B = 2.0f * abs(g) * cosE;
    float m = 2.0f * B / (A + B);
    return (1.0f - g * g) * NF_INV_PI * 0.25f * 2.0f * atmo_ellip_e(m) / (NF_PI * max(A - B, 1e-4f) * sqrt(A + B));
}

// Rayleigh phase (1/sr) for light arriving horizontally from every compass
// direction, seen along a view ray with vertical component dirY.
inline float atmo_ring_phase_rayleigh(float dirY) {
    return 3.0f / (16.0f * NF_PI) * (1.0f + 0.5f * saturate(1.0f - dirY * dirY));
}

// City light arriving at a point in the air, in two parts:
//   up    radiance (nits) of the city below, seen through the haze and air
//         between it and the point (what the emission map describes);
//   side  illuminance (lux) from the lamps all around, arriving almost
//         horizontally. A lamp field of intensity k·L per m² (k =
//         citySide.x, L = map luminance) at height h below the point gives
//         2π·k·L·ln(1 + 0.15/τ), τ being the optical depth of haze and air
//         between the lamps and the point: the haze both carries the light
//         (lamps up to h/τ away contribute) and hides it (above a thick
//         layer, little arrives).
// In-scattered radiance per unit scattering coefficient is then
//   up · atmo_hemi_phase_from_below(g, dirY) + side · atmo_ring_phase(g, dirY).
struct AtmoCityLight {
    float3 up;
    float3 side;
};

inline AtmoCityLight atmo_city_light(texture2d<float> pyramid, constant AtmosphereParams& a, float3 p) {
    AtmoCityLight o = { float3(0.0f), float3(0.0f) };
    if (a.city.w <= 0.0f) return o;
    float h = max(p.y - a.city.x, 0.0f);
    float tauFogCol = atmo_fog_vertical_optical_depth(a, a.city.x, max(p.y, a.city.x));
    float hKm = h * 0.001f;
    float3 tauAirCol = (a.rayleigh.rgb + a.mieExtinction.rgb * exp(-atmo_altitude_km(a, a.city.x) / a.mie.w)) * hKm;
    // Upward light: slant paths average 1.5x the vertical depth; forward
    // scattering in the haze puts part of the light back on track.
    float3 Lup = atmo_city_upwelling(pyramid, a, p.xz, h);
    o.up = Lup * exp(-tauFogCol * 1.5f * (1.0f - 0.5f * a.fog.w) - tauAirCol * 1.5f);
    if (a.citySide.x > 0.0f) {
        // Forward scattering keeps most of what the haze scatters out of a
        // near-horizontal beam travelling on in nearly the same direction, so
        // only part of the haze's optical depth removes sideways light: the
        // same (1 - g/2) the upward term above uses. The air (Rayleigh, nearly
        // isotropic) removes it fully.
        float tauAir = dot(tauAirCol, float3(0.2126f, 0.7152f, 0.0722f));
        float tau = max(tauFogCol * (1.0f - 0.5f * a.fog.w) + tauAir, 1e-3f);
        // The lamps that matter lie within about h/tau (where the slant
        // optical depth reaches 1); average the map over that radius.
        float radius = clamp(max(h, 30.0f) / tau, 500.0f, 15000.0f);
        float3 Lwide = atmo_city_ground(pyramid, a, p.xz, 2.0f * radius) * a.cityGlow.rgb;
        // Street lamps are shielded: they send their light out sideways, up to
        // about 15° above the horizontal. A point at height h is reached only
        // by lamps beyond h·cot(15°) = 3.73·h, which turns the ln(1 + 0.56/tau)
        // of an unshielded field into ln(1 + 0.15/tau). The rest of what a
        // city shows sideways (lit windows, signs, floodlit façades, headlights;
        // fraction citySide.y) has no cutoff and keeps ln(1 + 0.56/tau).
        float unshielded = saturate(a.citySide.y);
        float field = mix(log(1.0f + 0.15f / tau), log(1.0f + 0.56f / tau), unshielded);
        o.side = Lwide * (2.0f * NF_PI * a.citySide.x * field);
    }
    return o;
}

// Average sky radiance from the upper hemisphere, from five taps of the
// sky-view LUT (cheap; used for ambient light in fog and clouds).
inline float3 atmo_sky_ambient(texture2d<float> skyView) {
    constexpr sampler s(filter::linear, address::repeat, t_address::clamp_to_edge);
    // v for elevations 90 deg (0.0) and 30 deg (0.5 - 0.5 * sqrt(1/3)).
    float v30 = 0.5f - 0.5f * sqrt(1.0f / 3.0f);
    float3 c = skyView.sample(s, float2(0.0f, 0.01f), level(0)).rgb;
    c += skyView.sample(s, float2(0.00f, v30), level(0)).rgb;
    c += skyView.sample(s, float2(0.25f, v30), level(0)).rgb;
    c += skyView.sample(s, float2(0.50f, v30), level(0)).rgb;
    c += skyView.sample(s, float2(0.75f, v30), level(0)).rgb;
    return c * 0.2f;
}

// MARK: - Misc

// Interleaved gradient noise without the frame offset.
inline float atmo_ign(float2 p) {
    return fract(52.9829189f * fract(0.06711056f * p.x + 0.00583715f * p.y));
}

// R2 low-discrepancy offset for frame n, in [0, 1)^2.
inline float2 atmo_r2(uint n) {
    return fract(float2(0.7548776662f, 0.5698402910f) * float(n & 1023u) + 0.5f);
}

// Mean transmittance of the cloud deck (CloudPass's slab, Environment.clouds) along the segment
// from -> to, for the distant lights' panorama and mirrors, whose directions the screen-space
// cloud layer does not cover: a fraction `coverage` of the lines of sight through the slab meet
// cloud, at about half the dense extinction (Cloud.metal: 0.12 /m x density) on average over the
// slab. Flat slab (the curvature offset is ignored). 1 when the segment does not reach the slab,
// which is the usual case of a camera and lights below the deck.
inline float nf_cloud_deck_mean_transmittance(constant AtmosphereParams& a, float3 from, float3 to) {
    if (a.clouds.x <= 0.0f || a.clouds.w <= 0.0f) return 1.0f;
    float base = a.clouds.y, top = a.clouds.y + a.clouds.z;
    float lo = min(from.y, to.y), hi = max(from.y, to.y);
    float len = length(to - from);
    float rise = hi - lo;
    float path;
    if (rise > 1e-3f * len) {
        float crossed = min(hi, top) - max(lo, base);      // vertical extent inside the slab
        if (crossed <= 0.0f) return 1.0f;
        path = crossed * len / rise;
    } else {
        // Level, or nearly: the whole segment is inside the slab or outside it.
        float mid = 0.5f * (lo + hi);
        if (mid <= base || mid >= top) return 1.0f;
        path = len;
    }
    return 1.0f - saturate(a.clouds.x) * (1.0f - exp(-0.06f * a.clouds.w * path));
}

#endif // NF_ATMOSPHERE_H
