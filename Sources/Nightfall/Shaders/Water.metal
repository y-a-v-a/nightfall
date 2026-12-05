// Water.metal — WaterPass. Stage 7 of the article.
//
// Water surfaces (scene waterSurfaces) drawn into sceneColor, velocity and
// depth, after the opaque scene has been lit and fogged: planes as a displaced
// grid (water_vertex), meshes as their own triangles (water_mesh_vertex).
//
// Waves: 6 Gerstner waves around the surface's dominant wavelength and
// direction (they move the grid), plus the small ripples (4–40 cm, shading
// only), which come from a tileable texture filled once per frame
// (water_ripple_field, see WaterRipples in WaterPass.swift). Each main wave
// fades out once it gets smaller than about 4 pixels; the ripple texture is
// read at the mip level that matches the pixel. What is too small to see
// becomes roughness, so far water does not shimmer.
//
// Per pixel:
//   refraction  bend the view ray at the surface, step it to the opaque depth
//               below and look up the copied scene there. If the bent lookup
//               lands on something in front of the water, use the straight one.
//   absorption  Beer–Lambert exp(-(absorption + scattering) * path length),
//               plus light scattered towards the eye by the water itself:
//               ambient, and an analytic glow around each underwater lamp.
//   caustics    waves focus light on the floor. Light refracted at a surface
//               of height h(x, z) lands on the floor at depth D displaced by
//               about D * (1 - 1/n) * grad h. The local brightness is
//               1 / det(I + D * (1 - 1/n) * Hessian(h)), the change of area
//               of a small patch of light. Two light sources are focused:
//               the moon, refracted on its way in (n differs a little per
//               colour, so the bright lines have faint coloured edges), and
//               each underwater lamp, whose light the underside of the
//               surface reflects back down (totally, past the critical
//               angle). The deflection there is twice the slope, which is why
//               a pool at night shows a bright network from its own lamp.
//   reflection  Fresnel (exact dielectric). The front-most surface at a pixel
//               reads the reflection ForwardReflections traced at reduced
//               resolution; water seen through glass uses sky + panorama.
//   specular    moon and the clustered area lights that can make a visible
//               highlight (fw_eval_specular_lights), front-most surface only.
//   shoreline   the surface fades in over the first few cm of water depth.
//   from below  the surface reflects the pool (total internal reflection past
//               the critical angle) and transmits the sky above it (coarse).
//
// Inputs:  waterSurfaces, ripple field (water.ripplesA/B), gbufferAlbedo and gbufferNormal
//          (the floor under the water, for caustics), sceneColor copy, opaque linear depth (a copy of linearDepthPyramid
//          mip 0: this pass writes the water into mip 0, so it must not read it), skyViewLUT,
//          distantLightsPanorama, fogVolume, fogFar*, lightingResources,
//          ForwardReflections (front depth, reflection, guide)
// Outputs: sceneColor, velocity, depth, linearDepthPyramid mip 0 (water pixels)

#include "ForwardShading.h"

#define WATER_WAVES 6u

// Keep in sync with WaterPass.swift (WaterParams).
struct WaterParams {
    float4 settings;   // x underwater lamp count, y ripple tile (m, 0 = no ripple field), z caustics (1/0), w shoreline softness (m)
    float4 misc;       // x time (s), y frame index, z pixel angle (rad), w 1 when ForwardReflections ran
    uint4 lamps[2];    // indices of up to 8 lamps near the water (chosen on the CPU)
};

struct Wave {
    float2 dir;
    float k;           // 2 pi / wavelength
    float amplitude;
    float omega;
    float phase;
};

// Gravity and capillary dispersion: omega^2 = g k + (sigma / rho) k^3.
inline float water_omega(float k) { return sqrt(9.81f * k + 7.4e-5f * k * k * k); }

// Main wave i of the surface: 0.5x .. 1.6x the dominant wavelength, amplitude
// following the wavelength, directions spread around the surface's.
inline Wave water_wave(NFWaterSurface s, uint i) {
    Wave w;
    float baseLength = max(s.waves.y, 0.05f);
    float spread = s.waveDirection.z;
    float h = nf_random(i * 7919u + 13u);
    float f = 0.5f + 1.1f * float(i) / float(WATER_WAVES - 1u);
    float wavelength = baseLength * f;
    w.amplitude = s.waves.x * f * 0.55f;
    float angle = (h - 0.5f) * NF_PI * (0.25f + 1.5f * spread);
    float2 d = s.waveDirection.xy;
    float c = cos(angle), sn = sin(angle);
    w.dir = float2(d.x * c - d.y * sn, d.x * sn + d.y * c);
    w.k = 2.0f * NF_PI / wavelength;
    w.omega = water_omega(w.k) * s.waves.w;
    w.phase = nf_random(i * 104729u + 7u) * 2.0f * NF_PI;
    return w;
}

// Height derivatives at world xz: gradient (x, z) and Hessian (xx, xz, zz).
// `footprint` (m) fades out waves that are too small for the pixel.
struct WaveSlope {
    float2 gradient;
    float3 hessian;
    float slopeVariance;         // mean squared slope of the waves faded out (adds roughness)
};

// MARK: - Ripple field

// The ripples: a tileable texture of height derivatives (WaterRipples in WaterPass.swift),
// read twice, the second time rotated by 63 degrees and 1.37x smaller, so the 2 m tile does
// not repeat visibly. Each copy carries half the ripples' variance.
struct WaterRippleField {
    texture2d<float> a;          // dh/dx, dh/dz, d2h/dx2, d2h/dz2
    texture2d<float> b;          // d2h/dxdz, |grad h|^2
    float tile;                  // m; 0 = no ripples
    float amplitude;             // per-surface scale
};

constexpr sampler water_ripple_sampler(filter::linear, mip_filter::linear, address::repeat);

#define WATER_RIPPLE_ROT_C 0.45399f      // cos 63 degrees
#define WATER_RIPPLE_ROT_S 0.89101f
#define WATER_RIPPLE_SCALE 1.37f

// Adds the ripples at xz to `r`, blurred over `filterSize` metres: it reads the mip level whose
// texels are that wide, so waves shorter than about two of them are averaged out. The slope
// variance they had (|grad h|^2 averaged minus the averaged gradient squared) goes into
// slopeVariance.
inline void water_add_ripples(thread WaveSlope& r, WaterRippleField f, float2 xz, float filterSize) {
    if (f.tile <= 0.0f || f.amplitude <= 0.0f) return;
    float texel = f.tile / float(f.a.get_width());
    float k = f.amplitude * 0.70710678f;
    for (uint layer = 0; layer < 2u; ++layer) {
        // u = s R x. A copy of the field h(u) scaled to h(s R x) / s has the same slopes and
        // s times the curvature: gradient R^T g, Hessian s R^T H R.
        float c = layer == 0u ? 1.0f : WATER_RIPPLE_ROT_C;
        float sn = layer == 0u ? 0.0f : WATER_RIPPLE_ROT_S;
        float sc = layer == 0u ? 1.0f : WATER_RIPPLE_SCALE;
        float2 u = sc * float2(c * xz.x - sn * xz.y, sn * xz.x + c * xz.y);
        float lod = log2(max(filterSize * sc / texel, 1.0f));
        float4 A = f.a.sample(water_ripple_sampler, u / f.tile, level(lod));
        float2 B = f.b.sample(water_ripple_sampler, u / f.tile, level(lod)).xy;
        float2 g = A.xy;
        float hxx = A.z, hxz = B.x, hzz = A.w;
        // R^T g and R^T H R for R = [c -s; s c].
        float2 gw = float2(c * g.x + sn * g.y, -sn * g.x + c * g.y);
        float wxx = c * c * hxx + 2.0f * c * sn * hxz + sn * sn * hzz;
        float wzz = sn * sn * hxx - 2.0f * c * sn * hxz + c * c * hzz;
        float wxz = (c * c - sn * sn) * hxz + c * sn * (hzz - hxx);
        r.gradient += k * gw;
        r.hessian += k * sc * float3(wxx, wxz, wzz);
        r.slopeVariance += k * k * max(B.y - dot(g, g), 0.0f);
    }
}

// The ripple field: one texel per thread, sum of the waves (WaterRipples.waves: kx, kz
// in rad/m, amplitude in m, phase). Waves have whole wavelengths across the tile, so the
// texture wraps. Mips are built afterwards by a blit.
kernel void water_ripple_field(texture2d<float, access::write> outA [[texture(0)]],
                               texture2d<float, access::write> outB [[texture(1)]],
                               constant float4& p [[buffer(NFBufferIndexPass)]],    // x time, y tile (m), z wave count
                               constant float4* waves [[buffer(NFBufferIndexPass + 1)]],
                               uint2 gid [[thread_position_in_grid]]) {
    uint2 size = uint2(outA.get_width(), outA.get_height());
    if (gid.x >= size.x || gid.y >= size.y) return;
    float2 x = (float2(gid) + 0.5f) / float2(size) * p.y;
    float2 g = 0.0f;
    float3 h = 0.0f;
    uint count = uint(p.z);
    for (uint i = 0; i < count; ++i) {
        float4 w = waves[i];
        float2 kv = w.xy;
        float theta = dot(kv, x) - water_omega(length(kv)) * p.x + w.w;
        float sn = sin(theta), cs = cos(theta);
        g += w.z * cs * kv;
        h -= w.z * sn * float3(kv.x * kv.x, kv.x * kv.y, kv.y * kv.y);
    }
    outA.write(float4(g, h.x, h.z), gid);
    outB.write(float4(h.y, dot(g, g), 0.0f, 0.0f), gid);
}

// MARK: - Waves at a point

// Main waves (analytic, faded by footprint) plus the ripple field blurred over `rippleFilter` (m).
inline WaveSlope water_slope(NFWaterSurface s, float2 xz, float time, float footprint, WaterRippleField ripples,
                             float rippleFilter) {
    WaveSlope r;
    r.gradient = 0.0f;
    r.hessian = 0.0f;
    r.slopeVariance = 0.0f;
    for (uint i = 0; i < WATER_WAVES; ++i) {
        Wave w = water_wave(s, i);
        float wavelength = 2.0f * NF_PI / w.k;
        float fade = saturate(wavelength / (8.0f * footprint) - 1.0f);
        // A sine of slope amplitude a k has mean squared slope (a k)^2 / 2. The part of the
        // wave that is too small to draw still scatters light, so it becomes roughness.
        float ak = w.amplitude * w.k;
        r.slopeVariance += 0.5f * ak * ak * (1.0f - fade * fade);
        if (fade <= 0.0f) continue;
        float theta = w.k * dot(w.dir, xz) - w.omega * time + w.phase;
        float a = w.amplitude * fade;
        r.gradient += a * w.k * cos(theta) * w.dir;
        float hk = -a * w.k * w.k * sin(theta);
        r.hessian += hk * float3(w.dir.x * w.dir.x, w.dir.x * w.dir.y, w.dir.y * w.dir.y);
    }
    water_add_ripples(r, ripples, xz, rippleFilter);
    return r;
}

// Ripple height scale of a surface: full once its main waves are 2 mm or more.
inline float water_ripple_amplitude(NFWaterSurface s) { return saturate(s.waves.x / 0.002f); }

// MARK: - Caustics

// Ripple blur for the caustic lookups and for the surface normal, in pixel footprints.
// Caustic lines are sharper than the surface's slopes, so they keep finer detail; finer
// still and they flicker under the temporal filter.
#define WATER_CAUSTIC_LOD 2.0f
#define WATER_NORMAL_LOD 4.0f
// The bright core of a pool lamp (filament and reflector behind the lens), as a fraction of
// the lens radius. It sets how much the lamp blurs its own caustics (water_focus).
#define WATER_LAMP_CORE 0.25f
// Angular radius of the moon (rad).
#define WATER_MOON_RADIUS 0.0045f

// Brightness of light focused by the surface, per colour: 1 / |det(I + k H)| for the Hessian
// H at the point the light crossed the surface and lever arm k (see the header). It is
// infinite on the focal lines; the 0.2 floor keeps it under 5x and smooth enough for the
// temporal filter.
//
// A light of radius r, at distance l1 from the surface, smears the pattern on a floor l2
// further on over r * l2 / l1: every point of the light casts its own copy, shifted. So the
// Hessian is read blurred over that size (the caller picks the mip level). For the moon this
// is about a centimetre; for a pool lamp just under the surface it is tens of centimetres,
// which leaves only the longer ripples and makes its pattern soft.
inline float3 water_focus(float3 H, float3 k) {
    float3 a = 1.0f + k * H.x, d = 1.0f + k * H.z, b = k * H.y;
    float3 det = a * d - b * b;
    return rsqrt(det * det + 0.04f);
}

// Gerstner displacement of the main waves (vertices).
inline float3 water_displace(NFWaterSurface s, float2 xz, float time) {
    float3 o = 0.0f;
    float q = s.waves.z;
    for (uint i = 0; i < WATER_WAVES; ++i) {
        Wave w = water_wave(s, i);
        float theta = w.k * dot(w.dir, xz) - w.omega * time + w.phase;
        o.y += w.amplitude * sin(theta);
        o.xz -= q * w.amplitude * cos(theta) * w.dir;
    }
    return o;
}

struct WaterVaryings {
    float4 position [[position]];
    float3 world;
    float2 restXZ;               // undisplaced position (waves are evaluated here)
    uint surface [[flat]];
};

// The grid: `grid.x` cells per side, `grid.y` = 1 to displace vertices by the
// waves (0 when the cells are much larger than the waves, see WaterPass.swift).
vertex WaterVaryings water_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant WaterParams& p [[buffer(NFBufferIndexPass)]],
                                  constant uint2& grid [[buffer(NFBufferIndexPass + 1)]],
                                  constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                  constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFWaterSurface s = scene.waterSurfaces[iid];
    WaterVaryings o;
    o.surface = iid;
    if (s.extent.z != 0.0f) {          // mesh water is not supported yet
        o.position = float4(2.0f, 2.0f, -1.0f, 1.0f);
        o.world = 0.0f; o.restXZ = 0.0f;
        return o;
    }
    const uint2 corner[6] = { uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(1, 0), uint2(1, 1), uint2(0, 1) };
    uint cell = vid / 6u;
    uint n = max(grid.x, 1u);
    uint2 c = uint2(cell % n, cell / n) + corner[vid % 6u];
    float2 local = (float2(c) / float(n) * 2.0f - 1.0f) * s.extent.xy;
    float4 world = s.transform * float4(local.x, 0.0f, local.y, 1.0f);
    // Keep the rim fixed so the surface meets the walls.
    float rim = (c.x == 0u || c.y == 0u || c.x == n || c.y == n) ? 0.0f : 1.0f;
    float3 P = world.xyz;
    if (grid.y != 0u) P += water_displace(s, world.xz, p.misc.x) * float3(rim, 1.0f, rim);
    o.world = P;
    o.restXZ = world.xz;
    o.position = frame.viewProj * float4(P, 1.0f);
    return o;
}

// Mesh water (`WaterSurface.Geometry.mesh`): the mesh's top surface, vertex-pulled from
// the scene buffers (drawn indexed with baseVertex = submesh vertex offset and
// baseInstance = water surface index). The mesh is not displaced: waves are
// shading-only here (normals, caustics), which suits pools whose waves are
// millimetres high and whose outline must meet the walls exactly.
vertex WaterVaryings water_mesh_vertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                       constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                       constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFWaterSurface s = scene.waterSurfaces[iid];
    float4 world = s.transform * float4(scene.vertices[vid].position, 1.0f);
    WaterVaryings o;
    o.surface = iid;
    o.world = world.xyz;
    o.restXZ = world.xz;
    o.position = frame.viewProj * world;
    return o;
}

struct WaterOut {
    float4 color [[color(0)]];
    float2 velocity [[color(1)]];
    float linearDepth [[color(2)]];   // linearDepthPyramid mip 0
};

// Single scattering of a point light (intensity I, cd) along the segment
// P + T * t, t in [0, L], inside water: integral of I / r^2 over the segment
// (closed form with atan), times the scattering coefficient and an isotropic phase.
inline float3 water_lamp_glow(float3 I, float3 c, float3 P, float3 T, float L, float3 sigmaS, float3 sigmaT) {
    float tc = clamp(dot(c - P, T), 0.0f, L);
    float3 closest = P + T * tc;
    float h = max(length(c - closest), 0.05f);
    float t0 = (0.0f - dot(c - P, T)), t1 = (L - dot(c - P, T));
    float angle = atan(t1 / h) - atan(t0 / h);
    float3 attenuation = exp(-sigmaT * (tc + h));
    return sigmaS * I * (angle / h) * (1.0f / (4.0f * NF_PI)) * attenuation;
}

// Reflection seen by this fragment: the traced one for the front-most surface
// (ForwardReflections), otherwise sky + distant-city panorama.
inline FWReflection water_reflection(bool front, texture2d<float> accum, texture2d<float> guide, float2 pixel, float linearDepth,
                                     texture2d<float> sky, texture2d<float> panorama, float3 R, float2 invRenderSize,
                                     float2 reflValid) {
    FWReflection r;
    float4 t = front ? fw_front_reflection(accum, guide, pixel, linearDepth, invRenderSize, reflValid) : float4(0.0f, 0.0f, 0.0f, -1.0f);
    // The traced reflection holds hits and sky; the city lights come from the panorama in this
    // pixel's own (rippled) mirror direction, so ripples break them into streaks per pixel.
    if (t.w >= 0.0f) { r.radiance = t.rgb + fw_distant_light_panorama(panorama, R) * fw_front_miss_fraction(t.w); r.distance = t.w; }
    else { r.radiance = fw_sky_radiance(sky, panorama, R); r.distance = 1.0e4f; }
    return r;
}

// Light the waves focus onto the floor point `floorP` (seen at `uvR`), as outgoing radiance
// to add to the floor's own (see the header). `footprint`: size of a pixel on the floor (m).
inline float3 water_caustics(NFWaterSurface s, constant NFSceneResources& scene, constant NFLightingResources& lighting,
                             constant WaterParams& p, WaterRippleField ripples,
                             texture2d<float> gAlbedo, texture2d<float> gNormal, float2 uvR, float3 floorP,
                             float surfaceY, float time, float footprint, float n, float3 sigmaT,
                             constant NFFrameUniforms& frame) {
    constant NFSceneUniforms& su = *scene.uniforms;
    float D = max(surfaceY - floorP.y, 0.0f);
    if (D <= 0.0f) return 0.0f;
    uint2 q = min(uint2(uvR * frame.renderSize), uint2(frame.renderSize) - 1u);
    float3 diffuse = gAlbedo.read(q).rgb * NF_INV_PI;
    float3 Nf = nf_oct_decode(gNormal.read(q).xy);
    float3 added = 0.0f;

    // The moon, refracted on its way in. The opaque pass lit the floor with the moonlight
    // spread evenly; add the difference the focusing makes. The focusing ripple is where the
    // moonlight entered the water, up the refracted moon ray, not straight above (looking
    // straight up gave every point of a vertical wall the same ripple: vertical stripes).
    float3 Lm = su.directionalLight.xyz;
    if (Lm.y > 0.0f && su.directionalLight.w > 0.0f) {
        float3 down = refract(-Lm, float3(0.0f, 1.0f, 0.0f), 1.0f / n);
        float slant = 1.0f / max(-down.y, 0.3f);
        float2 entry = floorP.xz - down.xz * (D * slant);
        float blur = max(footprint * WATER_CAUSTIC_LOD, WATER_MOON_RADIUS * D * slant);
        WaveSlope fs = water_slope(s, entry, time, footprint, ripples, blur);
        // Water's index is about 0.3% lower for red and 0.3% higher for blue than for green.
        float3 k = D * slant * (1.0f - 1.0f / (n * float3(0.997f, 1.0f, 1.003f)));
        float3 focus = water_focus(fs.hessian, k);
        float into = 1.0f - fw_fresnel_dielectric(Lm.y, 1.0f / n);
        float3 E = su.directionalColor.rgb * su.directionalLight.w * saturate(dot(Nf, -down)) * into
                 * nf_moon_visibility_fast(lighting, floorP + Nf * 0.02f) * exp(-sigmaT * D * slant);
        added += diffuse * E * (focus - 1.0f);
    }

    // Each underwater lamp, reflected back down by the underside of the surface. It acts as a
    // mirror image of the lamp, as far above the surface as the lamp is below it. The light
    // leaves the lamp, meets the surface at S and lands on the floor; past the critical angle
    // (48.6 degrees) all of it is reflected. The slope at S turns the ray by twice its angle,
    // over the distance from S to the floor.
    uint count = min(uint(p.settings.x), 8u);
    for (uint i = 0; i < count; ++i) {
        uint li = p.lamps[i >> 2u][i & 3u];
        if (li >= su.areaLightCount) continue;
        NFAreaLight light = scene.areaLights[li];
        float3 c = light.position.xyz;
        float dc = surfaceY - c.y;
        if (dc <= 0.0f) continue;
        float3 image = float3(c.x, surfaceY + dc, c.z);
        float3 v = floorP - image;
        float L = length(v);
        if (L < 1e-3f) continue;
        float3 dir = v / L;
        float cosTheta = (dc + D) / L;                                    // angle of incidence at S
        float3 S = image + v * (dc / (dc + D));
        float R = fw_fresnel_dielectric(cosTheta, n);
        float3 I = fw_area_light_intensity(light, normalize(S - c));
        float3 E = I * (R * saturate(dot(Nf, -dir)) / (L * L)) * exp(-sigmaT * L);
        if (all(E <= 0.0f)) continue;
        // From the lamp to S is l1 = L dc / (dc + D), from S to the floor l2 = L D / (dc + D).
        float blur = max(footprint * WATER_CAUSTIC_LOD, WATER_LAMP_CORE * light.right.w * D / dc);
        WaveSlope fs = water_slope(s, S.xz, time, footprint, ripples, blur);
        float k = min(2.0f * L * (D / (dc + D)) / max(cosTheta, 0.25f), 20.0f);
        added += diffuse * E * water_focus(fs.hessian, float3(k));
    }
    // No caustics in the last few centimetres before the shoreline.
    return added * saturate(D / 0.3f);
}

// Front-surface pre-pass (ForwardReflections): normal, roughness and reflectance of the
// water at this pixel. The normal is filtered for a footprint twice the pixel's, because
// reflections are traced at reduced resolution; the waves too small for that footprint
// become roughness, which the trace turns into a blur over a few frames.
fragment float4 water_front_fragment(WaterVaryings in [[stage_in]],
                                     constant WaterParams& p [[buffer(NFBufferIndexPass)]],
                                     texture2d<float> ripplesA [[texture(0)]],
                                     texture2d<float> ripplesB [[texture(1)]],
                                     constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                     constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    NFWaterSurface s = scene.waterSurfaces[in.surface];
    WaterRippleField ripples = { ripplesA, ripplesB, p.settings.y, water_ripple_amplitude(s) };
    float3 cam = frame.cameraPosition.xyz;
    float3 V = normalize(cam - in.world);
    float surfaceY = s.extent.z != 0.0f ? in.world.y : s.transform[3].y;
    bool fromAbove = cam.y >= surfaceY;
    // Geometric mean of the footprint's short and long axes: a grazing reflection
    // should stay sharp across and streak along the view direction.
    float footprint = max(2.0f * fw_view_depth(in.position) * p.misc.z / sqrt(max(abs(V.y), 0.02f)), 1e-4f);
    WaveSlope slope = water_slope(s, in.restXZ, p.misc.x, footprint, ripples, footprint * WATER_NORMAL_LOD);
    float r0 = max(s.absorption.w, 0.02f);
    float roughness = sqrt(sqrt(r0 * r0 * r0 * r0 + 2.0f * slope.slopeVariance));
    float3 N = normalize(float3(-slope.gradient.x, 1.0f, -slope.gradient.y));
    if (!fromAbove) N = -N;
    float n = max(s.scattering.w, 1.0f);
    float F = fw_fresnel_dielectric(max(dot(N, V), 1e-3f), fromAbove ? 1.0f / n : n);
    return float4(nf_oct_encode(N), roughness, max(F, 1e-3f));
}

fragment WaterOut water_fragment(WaterVaryings in [[stage_in]],
                                 bool frontFacing [[front_facing]],
                                 constant WaterParams& p [[buffer(NFBufferIndexPass)]],
                                 constant NFLightingResources& lighting [[buffer(NFBufferIndexPass + 1)]],
                                 texture2d<float> sceneCopy [[texture(0)]],
                                 texture2d<float> linearDepth [[texture(1)]],      // opaque only (a copy, see the header)
                                 texture2d<float> skyViewLUT [[texture(2)]],
                                 texture2d<float> panorama [[texture(3)]],
                                 texture3d<float> fogVolume [[texture(4)]],
                                 texture2d<float> fogFarScatter [[texture(5)]],
                                 texture2d<float> fogFarTransmittance [[texture(6)]],
                                 depth2d<float, access::read> frontDepth [[texture(7)]],
                                 texture2d<float> reflAccum [[texture(8)]],
                                 texture2d<float> reflGuide [[texture(9)]],
                                 texture2d<float> ripplesA [[texture(10)]],
                                 texture2d<float> ripplesB [[texture(11)]],
                                 texture2d<float> gAlbedo [[texture(12)]],
                                 texture2d<float> gNormal [[texture(13)]],
                                 constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                 constant NFSceneResources& scene [[buffer(NFBufferIndexScene)]]) {
    constant NFSceneUniforms& su = *scene.uniforms;
    // Only the front-most surface has a traced reflection and lamp highlights;
    // anything behind glass gets sky + panorama.
    bool front = p.misc.w > 0.0f && fw_is_front(frontDepth, in.position);
    NFWaterSurface s = scene.waterSurfaces[in.surface];
    float3 cam = frame.cameraPosition.xyz;
    float3 P = in.world;
    float3 toCam = cam - P;
    float distance = length(toCam);
    float3 V = toCam / distance;
    float2 uv = in.position.xy * frame.invRenderSize;
    float waterDepth = fw_view_depth(in.position);          // linear view depth of the surface
    // Plane water lies at the transform's height; mesh water at its own (flat) surface.
    float surfaceY = s.extent.z != 0.0f ? in.world.y : s.transform[3].y;
    bool fromAbove = cam.y >= surfaceY;
    float time = p.misc.x;
    float n = max(s.scattering.w, 1.0f);
    float3 sigmaS = s.scattering.rgb;
    float3 sigmaT = s.absorption.rgb + sigmaS;
    float roughness = max(s.absorption.w, 0.02f);
    WaterRippleField ripples = { ripplesA, ripplesB, p.settings.y, water_ripple_amplitude(s) };

    // Normal from the wave slopes, filtered to the pixel footprint.
    // Length of the pixel along the view direction on the water (the long axis at grazing angles).
    // Twice the pixel: ripples close to pixel size become roughness instead of
    // single-pixel lamp glints that flicker from frame to frame.
    float footprint = max(2.0f * waterDepth * p.misc.z / max(abs(V.y), 0.02f), 1e-4f);
    WaveSlope slope = water_slope(s, in.restXZ, time, footprint, ripples, footprint * WATER_NORMAL_LOD);
    // GGX alpha^2 grows by about twice the slope variance (perceptual roughness = sqrt(alpha)).
    float alpha = sqrt(roughness * roughness * roughness * roughness + 2.0f * slope.slopeVariance);
    roughness = sqrt(alpha);
    float3 N = normalize(float3(-slope.gradient.x, 1.0f, -slope.gradient.y));
    if (!fromAbove) N = -N;
    float NdotV = max(dot(N, V), 1e-3f);
    float eta = fromAbove ? 1.0f / n : n;
    float F = fw_fresnel_dielectric(NdotV, eta);
    float3 T = refract(-V, N, eta);
    bool tir = all(T == 0.0f);

    // Opaque scene straight behind the surface (for the shoreline and as a fallback).
    float opaqueDepth = linearDepth.read(uint2(in.position.xy)).r;
    float3 opaqueP = cam - V * distance * (opaqueDepth / waterDepth);
    float straightPath = max(length(opaqueP - P), 0.0f);
    float verticalDepth = fromAbove ? max(surfaceY - opaqueP.y, 0.0f) : 1.0f;
    float3 background = sceneCopy.sample(nf_linear_clamp, nf_render_uv(uv, frame), level(0)).rgb;

    float shadowNoise = nf_shadow_noise(uint2(in.position.xy), frame.frameIndex);
    float3 color;
    float3 Rdir = reflect(-V, N);
    float3 refracted = 0.0f;

    if (fromAbove) {
        // Refraction validated against depth.
        float2 uvR = uv;
        float pathLength = straightPath;
        float3 floorP = opaqueP;
        if (!tir) {
            float3 bent = P + T * min(straightPath, 30.0f);
            float3 proj = fw_project(bent, frame);
            float2 uvB = clamp(proj.xy, float2(0.001f), float2(0.999f));
            float depthB = linearDepth.sample(nf_point_clamp, nf_render_uv(uvB, frame), level(0)).r;
            float3 surfaceAtB = fw_project(P, frame);       // the water lies at about this depth
            // Off screen (near the bottom edge the bent ray often leaves it): keep the
            // straight lookup; clamping to the edge row smears it into stripes.
            bool onScreen = all(proj.xy > 0.001f) && all(proj.xy < 0.999f);
            if (onScreen && proj.z > 0.0f && depthB > surfaceAtB.z - 0.02f) {
                uvR = uvB;
                floorP = fw_world_from_linear(uvB, depthB, frame);
                pathLength = length(floorP - P);
            }
        }
        float floorDepth = linearDepth.sample(nf_point_clamp, nf_render_uv(uvR, frame), level(0)).r;
        float3 floorColor = sceneCopy.sample(nf_linear_clamp, nf_render_uv(uvR, frame), level(0)).rgb;
        // Undo the fog the fog pass put on the floor; the water's own fog is applied below.
        FWFog floorFog = fw_fog_sample(fogVolume, fogFarScatter, fogFarTransmittance, uvR, nf_render_valid(0.5f, frame), floorDepth, su);
        floorColor = max((floorColor - floorFog.scatter) / max(floorFog.transmittance, float3(1e-3f)), 0.0f);

        // The opaque pass lit the floor as if the pool were dry. Light reaching it
        // crosses the water too (straight down for light from above, about as far
        // sideways for the lamps in the walls), so absorb along that path as well.
        // This doubles the tint with depth: the deep end goes darker and bluer.
        floorColor *= exp(-sigmaT * max(surfaceY - floorP.y, 0.0f));
        if (p.settings.z > 0.0f) {
            floorColor = max(floorColor + water_caustics(s, scene, lighting, p, ripples, gAlbedo, gNormal, uvR, floorP,
                                                         surfaceY, time, max(length(floorP - cam) * p.misc.z, 1e-4f),
                                                         n, sigmaT, frame), 0.0f);
        }
        float3 transmittance = exp(-sigmaT * pathLength);
        // Light scattered by the water towards the eye: ambient plus lamp glow.
        float3 albedo = sigmaS / max(sigmaT, float3(1e-5f));
        float3 inScatter = albedo * (1.0f - transmittance) * su.ambient.rgb;
        float3 Tdir = tir ? -V : T;
        // Only the lamps WaterPass found near the water (not every light in the scene).
        uint count = min(uint(p.settings.x), 8u);
        for (uint k = 0; k < count; ++k) {
            uint i = p.lamps[k >> 2u][k & 3u];
            if (i >= su.areaLightCount) continue;
            NFAreaLight light = scene.areaLights[i];
            float3 c = light.position.xyz;
            if (c.y > surfaceY) continue;
            // A lamp in some other pool (plane water: outside its rectangle; mesh water: far away).
            float2 reach = s.extent.z != 0.0f ? float2(20.0f) : s.extent.xy + 1.0f;
            float2 centre = s.extent.z != 0.0f ? P.xz : s.transform[3].xz;
            if (any(abs(c.xz - centre) > reach)) continue;
            float3 I = fw_area_light_intensity(light, normalize(P + Tdir * min(pathLength, 2.0f) - c));
            inScatter += water_lamp_glow(I, c, P, Tdir, pathLength, sigmaS, sigmaT);
        }
        refracted = floorColor * transmittance + inScatter;

        // Reflection and specular.
        Rdir.y = max(Rdir.y, 0.01f);
        Rdir = normalize(Rdir);
        FWReflection refl = water_reflection(front, reflAccum, reflGuide, in.position.xy, waterDepth, skyViewLUT, panorama, Rdir,
                                             frame.invRenderSize, fw_reflection_valid(reflAccum, frame));
        float3 f0 = float3((n - 1.0f) * (n - 1.0f) / ((n + 1.0f) * (n + 1.0f)));
        float3 specular = front ? fw_eval_specular_lights(scene, lighting, uv, waterDepth, P, N, V, f0, roughness, shadowNoise, 0.0f)
                                : float3(0.0f);
        color = F * refl.radiance + (1.0f - F) * refracted;
        specular += fw_moon_specular(scene, lighting, P, N, V, f0, roughness, waterDepth, shadowNoise);
        color += specular;

        // Shoreline: fade the surface in over the first few cm of depth.
        float shore = saturate(verticalDepth / max(p.settings.w, 1e-3f));
        FWFog fog = fw_fog_sample(fogVolume, fogFarScatter, fogFarTransmittance, uv, nf_render_valid(0.5f, frame), waterDepth, su);
        color = fw_apply_fog(color, fog);
        color = mix(background, color, shore);

        WaterOut o;
        o.color = float4(min(color, float3(60000.0f)), 1.0f);
        o.linearDepth = waterDepth;
        float2 surfaceVelocity = fw_static_velocity(P, frame);
        o.velocity = fw_reflection_velocity(P, V, refl.distance, F, surfaceVelocity, frame);
        return o;
    }

    // From below: reflect the pool, transmit the world above (coarse: sky + panorama, and
    // the screen where the bent ray lands on something).
    FWReflection refl = water_reflection(front, reflAccum, reflGuide, in.position.xy, waterDepth, skyViewLUT, panorama, Rdir,
                                         frame.invRenderSize, fw_reflection_valid(reflAccum, frame));
    float3 above = tir ? 0.0f : fw_sky_radiance(skyViewLUT, panorama, T);
    color = F * refl.radiance + (1.0f - F) * above;
    // Water between the camera and the surface.
    float3 transmittance = exp(-sigmaT * distance);
    color = color * transmittance + (sigmaS / max(sigmaT, float3(1e-5f))) * (1.0f - transmittance) * su.ambient.rgb;
    WaterOut o;
    o.color = float4(min(color, float3(60000.0f)), 1.0f);
    o.linearDepth = waterDepth;
    o.velocity = fw_static_velocity(P, frame);
    return o;
}
