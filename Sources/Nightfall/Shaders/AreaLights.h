// AreaLights.h — lighting a surface point with area lights and the moon.
// Owner: DeferredLightingPass. Used by TransparentPass, WaterPass and (for
// in-scattering) VolumetricFogPass, so every pass lights surfaces the same way.
//
// ---------------------------------------------------------------------------
// HOW TO USE (forward passes)
// ---------------------------------------------------------------------------
//
//   Swift: enc.setBuffer(frame.buffer(.lightingResources), offset: 0, index: K)
//   Metal:
//       #include "AreaLights.h"
//       #include "Shadows.h"      // for visibility
//       #include "Clusters.h"     // for the light lists
//       constant NFLightingResources& lighting [[buffer(K)]]
//
//       NFLTCSurface s = nf_ltc_surface(lighting, P, N, V, diffuseColor, f0, roughness);
//       float3 diffuse = 0, specular = 0;
//       NF_FOR_EACH_CLUSTER_LIGHT(lighting.clusterGrid, lighting.clusterIndices, frame, P, li) {
//           NFAreaLight light = scene.areaLights[li];
//           NFLightSample ls = nf_eval_area_light_ltc(lighting, s, light);
//           float3 vis = nf_area_light_visibility(lighting, light, P, Ngeo, noise);   // Shadows.h
//           diffuse += ls.diffuse * vis;  specular += ls.specular * vis;
//       }
//       NFLightSample moon = nf_eval_moon(*scene.uniforms, N, V, diffuseColor, f0, roughness);
//       float3 moonVis = nf_moon_visibility(lighting, P, Ngeo, linearDepth, noise);     // Shadows.h
//
//   Results are outgoing radiance (cd/m^2) towards V: diffuse has the diffuse
//   colour applied, specular has Fresnel applied. Visibility is NOT included;
//   multiply it in yourself (the article: "the BRDF integral over the emitter
//   is unshadowed and visibility is multiplied in separately").
//
//   Cheaper variants for when the LTC tables are not bound:
//     nf_eval_area_light(...)            closest-point approximation (old signature, kept)
//     nf_area_light_illuminance(light, P, thread float3& L)   light arriving at P from
//                                        the light (lux * colour) and its direction, for fog.
//
// ---------------------------------------------------------------------------
// Method
// ---------------------------------------------------------------------------
// Linearly transformed cosines (Heitz, Dupuy, Hill, Neubelt 2016). Every shape
// becomes a flat outline facing the shading point (nf_area_light_shape):
//   rect   its 4 corners (right x up, emitting along forward)
//   disk   a circle
//   spot   the disk, times a smooth cone falloff
//   sphere the silhouette circle seen from P (on the tangent cone), so it
//          covers exactly the sphere's solid angle
//   tube   the capsule's silhouette: a rectangle along the axis facing P,
//          lengthened by pi*r/4 at each end to include the end caps' area
// Circles are integrated as a same-area square for diffuse (spheres use the
// exact sphere formula instead), and for specular as an octagon when the
// light looks large next to the lobe's width, else as the square.
// The polygon is moved into the cosine space of the GGX lobe (inverse LTC
// matrix from ltcMatrix) for specular, and into the tangent frame (identity
// LTC) for diffuse. Edges are integrated without clipping into a vector form
// factor; horizon clipping uses the sphere approximation of Hill & Heitz
// (ltcAmplitude.w). Textured rect lights fetch the prefiltered texture at the
// point the form factor "looks at" with a blur that grows with the lobe's
// footprint (Heitz et al. 2016, section 5.3). Range: every light fades to zero
// with a smooth window of the distance from P to the emitting shape.
//
// Convention: polygon vertices go counter-clockwise around -forward (right,
// up, -right, -up), so right x up = -forward.

#ifndef NF_AREA_LIGHTS_H
#define NF_AREA_LIGHTS_H

#include "BRDF.h"
#include "LightingResources.h"

#define NF_LTC_LUT_SIZE 64.0f
#define NF_LTC_LUT_SCALE ((NF_LTC_LUT_SIZE - 1.0f) / NF_LTC_LUT_SIZE)
#define NF_LTC_LUT_BIAS (0.5f / NF_LTC_LUT_SIZE)
// Polygons use at most this many vertices (disk, sphere silhouette; 16 only
// for the specular of near-mirror surfaces).
#define NF_LTC_MAX_VERTICES 16
// Radius of the area-matched octagon relative to the disk radius:
// sqrt(pi / (4 * sin(pi / 4) * 2 / 2)) = sqrt(pi / (2 * sqrt(2))).
#define NF_LTC_OCTAGON_SCALE 1.05390f
// Same for a 16-gon: sqrt(2 pi / (16 sin(2 pi / 16))). Used for specular on
// near-mirror surfaces (glass, water, polished floors), where the octagon's
// corners would be visible in the highlight.
#define NF_LTC_HEXADECAGON_SCALE 1.01300f
// Prefiltered light textures: content fills [border, 1 - border] of a layer.
#define NF_LIGHT_TEXTURE_BORDER 0.125f
#define NF_LIGHT_TEXTURE_SIZE 256.0f

constexpr sampler nf_ltc_sampler(filter::linear, mip_filter::none, address::clamp_to_edge);
constexpr sampler nf_light_texture_sampler(filter::linear, mip_filter::linear, address::clamp_to_edge);

// Smooth window so a light fades to zero at its range. `distance` is measured
// from the emitting surface.
inline float nf_range_window(float distance, float range) {
    float x = distance / max(range, 1e-3f);
    float x2 = x * x;
    float w = saturate(1.0f - x2 * x2);
    return w * w;
}

// Outgoing radiance of one light towards the viewer, before visibility.
struct NFLightSample {
    float3 diffuse;    // diffuse colour applied
    float3 specular;   // Fresnel applied
};

// MARK: - Shape helpers

// Distance from P to the light's emitting shape (0 inside it).
inline float nf_area_light_distance(NFAreaLight light, float3 P) {
    float3 d = P - light.position.xyz;
    switch (light.shape) {
        case NFLightShapeRect: {
            float2 q = float2(dot(d, light.right.xyz), dot(d, light.up.xyz));
            float2 c = clamp(q, -float2(light.right.w, light.up.w), float2(light.right.w, light.up.w));
            float z = dot(d, light.forward.xyz);
            return length(float3(q - c, z));
        }
        case NFLightShapeDisk:
        case NFLightShapeSpot: {
            float z = dot(d, light.forward.xyz);
            float2 q = float2(dot(d, light.right.xyz), dot(d, light.up.xyz));
            float lq = length(q);
            float r = max(lq - light.right.w, 0.0f);
            return sqrt(r * r + z * z);
        }
        case NFLightShapeTube: {
            float t = clamp(dot(d, light.right.xyz), -light.right.w, light.right.w);
            return max(length(d - t * light.right.xyz) - light.up.w, 0.0f);
        }
        default:   // sphere
            return max(length(d) - light.right.w, 0.0f);
    }
}

// Smooth cone falloff of a spot light (1 for other shapes).
inline float nf_spot_cone(NFAreaLight light, float3 P) {
    if (light.shape != NFLightShapeSpot) return 1.0f;
    float3 toP = normalize(P - light.position.xyz);
    float t = saturate((dot(toP, light.forward.xyz) - light.forward.w) / max(light.luminance.w - light.forward.w, 1e-4f));
    return t * t * (3.0f - 2.0f * t);
}

// The emitting shape of a light as seen from a shading point P: a flat
// rectangle (rect, tube silhouette) or a flat circle (disk, spot, sphere
// silhouette), given by its centre and two half-axes, relative to P.
// ex x ey points back towards P (the shape faces P).
struct NFLightOutline {
    float3 center;
    float3 ex;            // half-axis along "right" (rectangle half width / circle radius)
    float3 ey;            // half-axis along "up"
    bool round;           // circle (disk, spot, sphere) instead of rectangle
    bool backFace;        // P sees the back of a two-sided rect (texture u runs the other way)
    float attenuation;    // range window times spot cone
};

// Finds the shape of `light` seen from P. Returns false when the light cannot
// reach P (out of range, behind a one-sided emitter, outside a spot cone).
inline bool nf_area_light_shape(NFAreaLight light, float3 P, thread NFLightOutline& s) {
    s.backFace = false;
    s.round = false;
    float window = nf_range_window(nf_area_light_distance(light, P), light.position.w);
    if (window <= 0.0f) return false;
    float3 c = light.position.xyz - P;     // light centre relative to P
    float3 fwd = light.forward.xyz;
    float3 r = light.right.xyz, u = light.up.xyz;
    s.attenuation = window;
    switch (light.shape) {
        case NFLightShapeRect: {
            float side = -dot(c, fwd);          // > 0: P is on the emitting side
            bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u;
            if (side <= 0.0f && !twoSided) return false;
            s.center = c;
            // Seen from behind: mirror "right" so the winding faces P.
            s.backFace = side < 0.0f;
            s.ex = r * (s.backFace ? -light.right.w : light.right.w);
            s.ey = u * light.up.w;
            return true;
        }
        case NFLightShapeDisk:
        case NFLightShapeSpot: {
            float side = -dot(c, fwd);
            bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u && light.shape == NFLightShapeDisk;
            if (side <= 0.0f && !twoSided) return false;
            if (light.shape == NFLightShapeSpot) {
                float cone = nf_spot_cone(light, P);
                if (cone <= 0.0f) return false;
                s.attenuation *= cone;
            }
            s.center = c;
            s.ex = r * light.right.w;
            s.ey = (side >= 0.0f ? u : -u) * light.right.w;
            s.round = true;
            return true;
        }
        case NFLightShapeTube: {
            // Silhouette rectangle along the axis, facing P.
            float3 perp = -c - r * dot(-c, r);      // from the axis towards P
            float pl = length(perp);
            if (pl < 1e-5f) return false;
            float3 toP = perp / pl;
            float3 w = cross(r, toP);               // right x w = -toP
            float rt = light.up.w;
            // The visible outline runs through the tangent points, which sit
            // rt^2 / pl towards P and rt * sqrt(1 - rt^2 / pl^2) to each side.
            // The end caps add pi * rt / 4 of length at each end.
            float k2 = min(rt * rt / max(pl * pl, 1e-8f), 0.9999f);
            s.center = c + toP * (rt * rt / pl);
            s.ex = r * (light.right.w + 0.78539816f * rt);
            s.ey = w * (rt * sqrt(1.0f - k2));
            return true;
        }
        default: {   // sphere: the circle where the cone from P touches it
            float d2 = dot(c, c);
            float rs = light.right.w;
            float k2 = min(rs * rs / max(d2, 1e-8f), 0.9999f);
            float3 toP = -c * rsqrt(max(d2, 1e-8f));
            float rad = rs * sqrt(1.0f - k2);
            float3 t, b;
            nf_basis(toP, t, b);                     // t x b = toP, so b x t = -toP
            s.center = c * (1.0f - k2);
            s.ex = b * rad;
            s.ey = t * rad;
            s.round = true;
            return true;
        }
    }
}

// Corners of the shape as a quad. Circles become a square with the same area.
// Vertices 0, 1, 3 span the emitter (0->1 along ex, 0->3 along ey).
inline void nf_light_shape_quad(NFLightOutline s, thread float3* pts) {
    float k = s.round ? 0.88622693f : 1.0f;   // sqrt(pi) / 2
    float3 ex = s.ex * k, ey = s.ey * k;
    pts[0] = s.center - ex - ey; pts[1] = s.center + ex - ey;
    pts[2] = s.center + ex + ey; pts[3] = s.center - ex + ey;
}

// Corners of a circle as an octagon with the same area.
inline void nf_light_shape_octagon(NFLightOutline s, thread float3* pts) {
    float3 ex = s.ex * NF_LTC_OCTAGON_SCALE, ey = s.ey * NF_LTC_OCTAGON_SCALE, c = s.center;
    const float k = 0.70710678f;
    pts[0] = c + ex;            pts[1] = c + (ex + ey) * k;
    pts[2] = c + ey;            pts[3] = c + (ey - ex) * k;
    pts[4] = c - ex;            pts[5] = c - (ex + ey) * k;
    pts[6] = c - ey;            pts[7] = c + (ex - ey) * k;
}

// Corners of a circle as a 16-gon with the same area (same winding as the octagon).
inline void nf_light_shape_hexadecagon(NFLightOutline s, thread float3* pts) {
    float3 ex = s.ex * NF_LTC_HEXADECAGON_SCALE, ey = s.ey * NF_LTC_HEXADECAGON_SCALE;
    for (uint i = 0; i < 16u; ++i) {
        float a = float(i) * (2.0f * NF_PI / 16.0f);
        pts[i] = s.center + ex * cos(a) + ey * sin(a);
    }
}

// The emitting polygon of `light` seen from P, vertices relative to P:
// 4 corners for rectangles, an octagon for circles. Returns false when the
// light cannot reach P. Kept for passes that want the polygon itself.
inline bool nf_area_light_polygon(NFAreaLight light, float3 P, thread float3* pts, thread uint& count,
                                  thread float& attenuation, thread bool& backFace) {
    NFLightOutline s;
    if (!nf_area_light_shape(light, P, s)) return false;
    attenuation = s.attenuation;
    backFace = s.backFace;
    if (s.round) { nf_light_shape_octagon(s, pts); count = 8; }
    else { nf_light_shape_quad(s, pts); count = 4; }
    return true;
}

// MARK: - LTC integration

// Edge integral (Hill & Heitz 2016, cubic fit of theta / (2 pi sin(theta))).
// v1, v2 unit vectors. Returns acos(v1.v2) / (2 pi) * normalize(cross(v1, v2)),
// so the sum over a polygon's edges is its vector form factor.
inline float3 nf_ltc_edge(float3 v1, float3 v2) {
    float x = dot(v1, v2);
    float y = abs(x);
    float a = 0.8543985f + (0.4965155f + 0.0145206f * y) * y;
    float b = 3.4175940f + (4.1616724f + y) * y;
    float v = a / b;
    float thetaOverSin = x > 0.0f ? v : 0.5f * rsqrt(max(1.0f - x * x, 1e-7f)) - v;
    return cross(v1, v2) * thetaOverSin;
}

// Vector form factor of a polygon (vertices relative to the shading point,
// already transformed into cosine space). |F| is the unclipped form factor.
// Fixed vertex count so the loops unroll and the vertices stay in registers;
// `M` moves the vertices into the lobe's space first.
template <uint N>
inline float3 nf_ltc_polygon_vector_n(float3x3 M, thread const float3* p) {
    float3 v[N];
    for (uint i = 0; i < N; ++i) v[i] = normalize(M * p[i]);
    float3 sum = 0.0f;
    for (uint i = 0; i < N; ++i) sum += nf_ltc_edge(v[i], v[(i + 1u) % N]);
    return sum;   // nf_ltc_edge already includes the 1 / (2 pi)
}

// Any polygon from nf_area_light_polygon (4 or 8 vertices).
inline float3 nf_ltc_polygon_vector(thread const float3* p, uint count) {
    return count == 4u ? nf_ltc_polygon_vector_n<4>(float3x3(1.0f), p) : nf_ltc_polygon_vector_n<8>(float3x3(1.0f), p);
}

// Horizon-clipped form factor from a vector form factor (sphere approximation).
inline float nf_ltc_clipped_form_factor(constant NFLightingResources& R, float3 F) {
    float len = length(F);
    if (len < 1e-7f) return 0.0f;
    float z = F.z / len;
    float2 uv = float2(z * 0.5f + 0.5f, saturate(len)) * NF_LTC_LUT_SCALE + NF_LTC_LUT_BIAS;
    float scale = R.ltcAmplitude.sample(nf_ltc_sampler, uv).w;
    return len * scale;
}

// Where the lobe "looks at" on a textured rect (vertices 0, 1, 3 in cosine
// space) and how blurred the lookup should be: returns (u, v, lod).
inline float3 nf_ltc_texture_lookup(float3 p0, float3 p1, float3 p3) {
    float3 V1 = p1 - p0, V2 = p3 - p0;
    float3 ortho = cross(V1, V2);
    float area2 = dot(ortho, ortho);
    float distArea = dot(ortho, p0);
    // Orthogonal projection of the shading point (origin) onto the plane.
    float3 Pp = distArea * ortho / max(area2, 1e-12f) - p0;
    float d11 = dot(V1, V1), d12 = dot(V1, V2);
    float3 V2o = V2 - V1 * (d12 / max(d11, 1e-12f));
    float2 uv;
    uv.y = dot(V2o, Pp) / max(dot(V2o, V2o), 1e-12f);
    uv.x = dot(V1, Pp) / max(d11, 1e-12f) - d12 / max(d11, 1e-12f) * uv.y;
    // Distance to the plane relative to the light's size: the cosine lobe's
    // footprint, in units of the light's width.
    float d = abs(distArea) / max(pow(area2, 0.75f), 1e-12f);
    float lod = log2(max(d * NF_LIGHT_TEXTURE_SIZE * 0.75f * 1.2f, 1e-4f));
    return float3(uv, lod);
}

inline float3 nf_light_texture(constant NFLightingResources& R, int textureIndex, float3 lookup, bool backFace) {
    if (textureIndex < 0 || uint(textureIndex) >= R.lightTextureLayerCount) return float3(1.0f);
    int layer = R.lightTextureLayers[textureIndex];
    if (layer < 0) return float3(1.0f);
    // Texture u runs along -right (right-to-left as seen from the emitting
    // side), so the texture reads correctly when you look at the light; v
    // runs from +up (top row) down.
    float2 uv = float2(backFace ? lookup.x : 1.0f - lookup.x, 1.0f - lookup.y);
    uv = NF_LIGHT_TEXTURE_BORDER + (1.0f - 2.0f * NF_LIGHT_TEXTURE_BORDER) * uv;
    return R.lightTextures.sample(nf_light_texture_sampler, uv, uint(layer), level(max(lookup.z, 0.0f))).rgb;
}

// MARK: - Per-surface LTC state

// Computed once per shading point and shared by every light.
struct NFLTCSurface {
    float3 P;
    float3x3 toTangent;      // world -> tangent frame (T1 towards V, T2, N); the diffuse LTC
    float3x3 toSpecular;     // world -> cosine space of the GGX lobe
    float3 diffuseColor;
    float3 specularWeight;   // f0 * norm + (1 - f0) * fresnel weight
    float alpha;             // GGX alpha = roughness^2 (picks the polygon detail)
    float specularDet;       // det of the lobe's inverse matrix (small-light shortcut)
};

inline NFLTCSurface nf_ltc_surface(constant NFLightingResources& R, float3 P, float3 N, float3 V,
                                   float3 diffuseColor, float3 f0, float roughness) {
    NFLTCSurface s;
    s.P = P;
    s.diffuseColor = diffuseColor;
    float NdotV = saturate(dot(N, V));
    float3 T1 = V - N * dot(V, N);
    float l = length(T1);
    if (l < 1e-4f) { float3 b; nf_basis(N, T1, b); } else { T1 /= l; }
    float3 T2 = cross(N, T1);
    s.toTangent = transpose(float3x3(T1, T2, N));
    float2 uv = float2(saturate(roughness), sqrt(1.0f - NdotV)) * NF_LTC_LUT_SCALE + NF_LTC_LUT_BIAS;
    float4 t1 = R.ltcMatrix.sample(nf_ltc_sampler, uv);
    float4 t2 = R.ltcAmplitude.sample(nf_ltc_sampler, uv);
    float3x3 Minv = float3x3(float3(t1.x, 0.0f, t1.y), float3(0.0f, 1.0f, 0.0f), float3(t1.z, 0.0f, t1.w));
    s.toSpecular = Minv * s.toTangent;
    s.specularWeight = f0 * t2.x + (1.0f - f0) * t2.y;
    s.alpha = saturate(roughness) * saturate(roughness);
    s.specularDet = t1.x * t1.w - t1.y * t1.z;
    return s;
}

// A light whose bounding radius is below this fraction of its distance is
// "small" for the diffuse lobe: integrating its outline and treating it as a
// point differ by under ~1 %.
#define NF_LTC_SMALL_DIFFUSE 0.1f
// Same for the specular lobe, as a fraction of alpha (the lobe's width in radians).
#define NF_LTC_SMALL_SPECULAR 0.2f

// Unshadowed diffuse and specular radiance from one area light.
inline NFLightSample nf_eval_area_light_ltc(constant NFLightingResources& R, NFLTCSurface s, NFAreaLight light) {
    NFLightSample out;
    out.diffuse = 0.0f;
    out.specular = 0.0f;
    // Whole light below the surface's horizon: nothing to integrate.
    // (The tangent frame's z is the normal; right.w + up.w bounds every shape.)
    float heightAboveSurface = (s.toTangent * (light.position.xyz - s.P)).z;
    if (heightAboveSurface < -(light.right.w + abs(light.up.w))) return out;
    NFLightOutline shape;
    if (!nf_area_light_shape(light, s.P, shape)) return out;
    float3 L = light.luminance.rgb * shape.attenuation;
    bool textured = light.shape == NFLightShapeRect && light.textureIndex >= 0;

    // How big the light looks. Small next to a lobe: treat it as a point
    // (solid angle times the lobe's value towards it); no outline needed.
    float distance = max(length(shape.center), 1e-4f);
    float3 toLight = shape.center / distance;
    float boundRadius = light.right.w + abs(light.up.w);
    bool smallDiffuse = boundRadius < NF_LTC_SMALL_DIFFUSE * distance;
    bool smallSpecular = boundRadius < NF_LTC_SMALL_SPECULAR * s.alpha * distance;
    // Solid angle of the outline seen from P (area times its tilt, over d^2).
    float outlineArea = shape.round ? NF_PI : 4.0f;
    float solidAngle = outlineArea * abs(dot(cross(shape.ex, shape.ey), toLight)) / (distance * distance);
    bool needQuad = !(smallDiffuse || light.shape == NFLightShapeSphere) || !smallSpecular || textured;
    float3 quad[4];
    if (needQuad) nf_light_shape_quad(shape, quad);

    // Diffuse. Spheres: exact (sin^2 of the angular radius, towards the
    // centre). Small lights: a point. Disks and spots: a square of the same
    // area; the cosine lobe is too wide to tell it from a circle except
    // right at the light.
    float ffd;
    if (light.shape == NFLightShapeSphere) {
        float3 c = light.position.xyz - s.P;
        float d2 = max(dot(c, c), 1e-8f);
        float k2 = min(light.right.w * light.right.w / d2, 1.0f);
        ffd = nf_ltc_clipped_form_factor(R, s.toTangent * (c * rsqrt(d2)) * k2);
    } else if (smallDiffuse) {
        ffd = max((s.toTangent * toLight).z, 0.0f) * solidAngle * (1.0f / NF_PI);
    } else {
        ffd = nf_ltc_clipped_form_factor(R, nf_ltc_polygon_vector_n<4>(s.toTangent, quad));
    }

    // Specular. Small next to the lobe: the lobe's value towards the light
    // times its solid angle. Otherwise a circle needs its real outline (an
    // octagon) only when it looks large next to the lobe's width (~alpha
    // radians); else the same-area square gives the same integral. On
    // near-mirror surfaces a light much larger than the lobe shows its
    // outline sharply, so it gets 16 corners.
    float ffs;
    if (smallSpecular) {
        float3 w = s.toSpecular * toLight;
        float len = max(length(w), 1e-6f);
        ffs = max(w.z / len, 0.0f) * (1.0f / NF_PI) * s.specularDet / (len * len * len) * solidAngle;
    } else {
        float3 Fs;
        float circleRadius = length(shape.ex);
        if (shape.round && circleRadius > 2.0f * s.alpha * distance) {
            float3 poly[16];
            nf_light_shape_hexadecagon(shape, poly);
            Fs = nf_ltc_polygon_vector_n<16>(s.toSpecular, poly);
        } else if (shape.round && circleRadius * 4.0f > s.alpha * distance) {
            float3 oct[8];
            nf_light_shape_octagon(shape, oct);
            Fs = nf_ltc_polygon_vector_n<8>(s.toSpecular, oct);
        } else {
            Fs = nf_ltc_polygon_vector_n<4>(s.toSpecular, quad);
        }
        ffs = nf_ltc_clipped_form_factor(R, Fs);
    }

    float3 texd = 1.0f, texs = 1.0f;
    if (textured) {
        float3x3 Md = s.toTangent, Ms = s.toSpecular;
        texd = nf_light_texture(R, light.textureIndex, nf_ltc_texture_lookup(Md * quad[0], Md * quad[1], Md * quad[3]), shape.backFace);
        texs = nf_light_texture(R, light.textureIndex, nf_ltc_texture_lookup(Ms * quad[0], Ms * quad[1], Ms * quad[3]), shape.backFace);
    }
    out.diffuse = s.diffuseColor * L * texd * ffd;
    out.specular = s.specularWeight * L * texs * ffs;
    return out;
}

// MARK: - The directional light (sun or moon, with an angular size)

// The directional light reflected towards V, before visibility. It is the sun
// when it is up, else the moon (su.directionalLight, Environment.directionalLight);
// the "moon" in this function's name and in the Shadows.h cascade helpers
// means that light. It is a disc of angular radius su.directionalColor.w and
// illuminance su.directionalLight.w (lux). Specular uses the closest
// direction inside the disc to the mirror direction, with the GGX lobe
// widened by the disc and renormalised, so highlights on glossy floors have
// the light's real size.
inline NFLightSample nf_eval_moon(constant NFSceneUniforms& su, float3 N, float3 V,
                                  float3 diffuseColor, float3 f0, float roughness) {
    NFLightSample out;
    out.diffuse = 0.0f;
    out.specular = 0.0f;
    float E = su.directionalLight.w;
    if (E <= 0.0f) return out;
    float3 L = su.directionalLight.xyz;
    float sinR = sin(su.directionalColor.w), cosR = cos(su.directionalColor.w);
    // Disc partly below the horizon: smooth cosine over the disc's extent.
    float NdotL = dot(N, L);
    float NdotLs = NdotL > sinR ? NdotL : (NdotL > -sinR ? (NdotL + sinR) * (NdotL + sinR) / (4.0f * sinR) : 0.0f);
    if (NdotLs <= 0.0f) return out;
    float3 Ec = su.directionalColor.rgb * E;
    out.diffuse = nf_diffuse_brdf(diffuseColor) * Ec * NdotLs;

    float3 Rr = reflect(-V, N);
    float DdotR = dot(L, Rr);
    float3 S = Rr - DdotR * L;
    float3 Lp = DdotR < cosR ? normalize(cosR * L + normalize(S + 1e-6f * N) * sinR) : Rr;
    float alpha = nf_alpha(roughness);
    float alphaWide = saturate(alpha + 0.5f * sinR);
    float norm = (alpha * alpha) / (alphaWide * alphaWide);
    float NdotLp = saturate(dot(N, Lp));
    out.specular = nf_specular_brdf(N, V, Lp, f0, roughness) * Ec * NdotLp * norm;
    return out;
}

// MARK: - Cheap approximations (no LTC tables needed)

// Light arriving at P from the light (illuminance on a surface facing it,
// lux * colour), and the direction towards the light in `L`. Uses the solid
// angle of the shape seen from P, the range window and the spot cone. For
// in-scattering (fog) and other places without a surface.
inline float3 nf_area_light_illuminance(NFAreaLight light, float3 P, thread float3& L) {
    float3 toLight = light.position.xyz - P;
    float d2 = max(dot(toLight, toLight), 1e-8f);
    float d = sqrt(d2);
    L = toLight / d;
    float window = nf_range_window(nf_area_light_distance(light, P), light.position.w);
    if (window <= 0.0f) return float3(0.0f);
    float3 lum = light.luminance.rgb * window;
    float cosE = dot(-L, light.forward.xyz);
    bool twoSided = (light.flags & NFLightFlagTwoSided) != 0u;
    float projectedArea;
    switch (light.shape) {
        case NFLightShapeRect:
            projectedArea = 4.0f * light.right.w * light.up.w * (twoSided ? abs(cosE) : saturate(cosE));
            break;
        case NFLightShapeDisk:
            projectedArea = NF_PI * light.right.w * light.right.w * (twoSided ? abs(cosE) : saturate(cosE));
            break;
        case NFLightShapeSpot:
            projectedArea = NF_PI * light.right.w * light.right.w * saturate(cosE) * nf_spot_cone(light, P);
            break;
        case NFLightShapeTube: {
            float r = light.up.w;
            float sinA = length(cross(L, light.right.xyz));
            projectedArea = 4.0f * r * light.right.w * sinA + NF_PI * r * r;
            break;
        }
        default: {
            float r = light.right.w;
            projectedArea = NF_PI * r * r;
            break;
        }
    }
    // Solid angle ~ projected area / d^2, kept finite inside the emitter.
    float size2 = max(light.right.w * light.right.w, light.up.w * light.up.w);
    return lum * projectedArea / max(d2, size2 + 1e-4f);
}

// Closest-point approximation (the original signature, kept for callers that
// do not bind NFLightingResources, e.g. ray-traced hit shading). Adds the
// light's diffuse and specular outgoing radiance towards V.
inline void nf_eval_area_light(NFAreaLight light, float3 P, float3 N, float3 V,
                               float3 diffuseColor, float3 f0, float roughness,
                               thread float3& diffuse, thread float3& specular) {
    float3 L;
    float3 E = nf_area_light_illuminance(light, P, L);
    float NdotL = saturate(dot(N, L));
    if (NdotL <= 0.0f || all(E <= 0.0f)) return;
    E *= NdotL;
    diffuse += nf_diffuse_brdf(diffuseColor) * E;
    // Widen the lobe by the light's apparent size so tiny roughness does not
    // turn a big emitter into a pin-prick (Karis 2013 normalisation).
    float d = max(length(light.position.xyz - P), 1e-3f);
    float size = max(light.right.w, light.up.w);
    float alpha = nf_alpha(roughness);
    float alphaWide = saturate(alpha + 0.5f * size / d);
    specular += nf_specular_brdf(N, V, L, f0, roughness) * E * (alpha * alpha) / (alphaWide * alphaWide);
}

#endif // NF_AREA_LIGHTS_H
