// RayTracing.h — tracing rays against the scene and turning a hit into a
// shaded surface. Owner: foundation. Used by DiffuseGIPass, ReflectionPass,
// WaterPass, TransparentPass and DebugRayTracePass.
//
// The scene acceleration structure lives in the NFSceneResources argument
// buffer. Instance i of the TLAS is scene instance i; geometry g of a BLAS is
// submesh g of that instance's mesh. Instances without the ray-traced flag
// have mask 0 and are never hit. Check NFFrameFlagRayTracing (or
// NFSceneUniforms.flags & 1) before tracing.
//
// Instance masks (ShaderTypes.h): NF_RT_MASK_OPAQUE, NF_RT_MASK_GLASS,
// NF_RT_MASK_WATER, NF_RT_MASK_CUTOUT. Alpha-tested cutouts are handled
// inside the helpers (a mask with NF_RT_MASK_OPAQUE sees them, holes and
// all). Every helper takes an optional `mask` (default NF_RT_MASK_ALL,
// which sees everything), e.g.
//   nf_trace_closest(scene, P, dir, tMin, tMax, NF_RT_MASK_OPAQUE)   // skip glass and water
//   nf_trace_occluded(scene, P, L, tMin, tMax, NF_RT_MASK_OPAQUE)    // shadow ray through glass
// Shadow and visibility queries (nf_trace_occluded, and any helper given
// NF_RT_MASK_SHADOW_RAY) skip instances that cast no shadow (ShaderTypes.h).

#ifndef NF_RAY_TRACING_H
#define NF_RAY_TRACING_H

#include "SceneAccess.h"

using namespace metal::raytracing;

struct NFRayHit {
    bool hit;
    float distance;
    uint instanceIndex;
    uint geometryIndex;
    uint primitiveIndex;
    float2 barycentrics;
    bool frontFacing;
};

inline bool nf_scene_has_ray_tracing(constant NFSceneResources& scene) {
    return (scene.uniforms->flags & NF_SCENE_FLAG_RAY_TRACING) != 0u;
}

// The TLAS instance mask for a helper's `mask` (kind bits, plus
// NF_RT_MASK_SHADOW_RAY for shadow queries): the kinds of shadow-casting
// instances, and of the instances that cast no shadow unless this is a
// shadow query.
inline uint nf_rt_instance_mask(uint mask) {
    uint kinds = mask & NF_RT_MASK_KINDS;
    return (mask & NF_RT_MASK_SHADOW_RAY) != 0u ? kinds : (kinds | (kinds << NF_RT_MASK_NO_SHADOW_SHIFT));
}

// Instance masks of the two queries a helper runs: the fast one (cutout
// instances left out) and the alpha-testing one over the cutout instances.
inline uint nf_rt_fast_mask(uint mask) {
    return nf_rt_instance_mask(mask) & ~(NF_RT_MASK_CUTOUT | (NF_RT_MASK_CUTOUT << NF_RT_MASK_NO_SHADOW_SHIFT));
}
inline uint nf_rt_cutout_mask(uint mask) {
    return nf_rt_instance_mask(mask | NF_RT_MASK_CUTOUT) & (NF_RT_MASK_CUTOUT | (NF_RT_MASK_CUTOUT << NF_RT_MASK_NO_SHADOW_SHIFT));
}

// MARK: - Alpha-tested cutouts (see ShaderTypes.h, "Choosing what a ray sees")

// True when the scene has cutout instances and the caller's mask would see
// them (any mask with NF_RT_MASK_OPAQUE or NF_RT_MASK_CUTOUT).
inline bool nf_rt_trace_cutouts(constant NFSceneResources& scene, uint mask) {
    return (scene.uniforms->flags & NF_SCENE_FLAG_CUTOUTS) != 0u && (mask & (NF_RT_MASK_OPAQUE | NF_RT_MASK_CUTOUT)) != 0u;
}

// What a candidate (non-opaque) triangle of a cutout instance is.
#define NF_RT_CANDIDATE_REJECT 0u   // a hole of an alpha-tested surface (or water the mask leaves out)
#define NF_RT_CANDIDATE_SOLID  1u   // alpha test passed: an ordinary hit
#define NF_RT_CANDIDATE_GLASS  2u   // an alpha-blend (glass) submesh

// Alpha test of one triangle of `instanceIndex` at barycentrics `bary`: the
// same alpha as the G-buffer and shadow maps (base colour alpha x vertex
// alpha x base-colour texture alpha, at the sharpest mip) against the
// material's cutoff.
inline uint nf_rt_classify_candidate(constant NFSceneResources& scene, uint instanceIndex, uint geometry, uint primitive,
                                     float2 bary) {
    NFInstance inst = scene.instances[instanceIndex];
    NFMaterial m = scene.materials[scene.instanceMaterials[inst.materialOffset + geometry]];
    if (m.alphaMode == NFAlphaModeBlend) return NF_RT_CANDIDATE_GLASS;
    if (m.alphaMode != NFAlphaModeMask) return NF_RT_CANDIDATE_SOLID;
    NFSubmesh sub = scene.submeshes[inst.firstSubmesh + geometry];
    uint base = sub.indexOffset + primitive * 3u;
    NFVertex v0 = scene.vertices[sub.vertexOffset + scene.indices[base + 0]];
    NFVertex v1 = scene.vertices[sub.vertexOffset + scene.indices[base + 1]];
    NFVertex v2 = scene.vertices[sub.vertexOffset + scene.indices[base + 2]];
    float3 w = float3(1.0f - bary.x - bary.y, bary.x, bary.y);
    float2 uv = v0.uv0 * w.x + v1.uv0 * w.y + v2.uv0 * w.z;
    float vertexAlpha = nf_unpack_rgba8(v0.color).a * w.x + nf_unpack_rgba8(v1.color).a * w.y + nf_unpack_rgba8(v2.color).a * w.z;
    float alpha = m.baseColor.a * vertexAlpha * nf_sample_scene_texture_level(scene, m.baseColorTexture, uv, 0.0f, float4(1.0f)).a;
    return alpha >= m.alphaCutoff ? NF_RT_CANDIDATE_SOLID : NF_RT_CANDIDATE_REJECT;
}

// Closest hit among the cutout instances only, in (tMin, tMax). Cutout
// instances are non-opaque as a whole (SceneGPU.instanceOpacityOptions), so
// every triangle comes here as a candidate and is classified by its resolved
// material: opaque submeshes always commit, alpha-tested ones only where
// their alpha passes. Glass submeshes count as hits when
// `glassIsSolid`, otherwise rays pass through them. Returns false when
// nothing is hit before tMax; `r` is left alone then. `mask`: the caller's
// (only NF_RT_MASK_SHADOW_RAY matters here).
inline bool nf_trace_cutouts_closest(constant NFSceneResources& scene, float3 origin, float3 direction, float tMin, float tMax,
                                     bool glassIsSolid, thread NFRayHit& r, uint mask = NF_RT_MASK_ALL) {
    ray ry(origin, direction, tMin, tMax);
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    intersection_query<triangle_data, instancing> q;
    q.reset(ry, scene.accelerationStructure, nf_rt_cutout_mask(mask), params);
    while (q.next()) {
        if (q.get_candidate_intersection_type() != intersection_type::triangle) continue;
        uint kind = nf_rt_classify_candidate(scene, q.get_candidate_instance_id(), q.get_candidate_geometry_id(),
                                             q.get_candidate_primitive_id(), q.get_candidate_triangle_barycentric_coord());
        if (kind == NF_RT_CANDIDATE_SOLID || (kind == NF_RT_CANDIDATE_GLASS && glassIsSolid)) q.commit_triangle_intersection();
    }
    if (q.get_committed_intersection_type() != intersection_type::triangle) return false;
    r.hit = true;
    r.distance = q.get_committed_distance();
    r.instanceIndex = q.get_committed_instance_id();
    r.geometryIndex = q.get_committed_geometry_id();
    r.primitiveIndex = q.get_committed_primitive_id();
    r.barycentrics = q.get_committed_triangle_barycentric_coord();
    r.frontFacing = q.is_committed_triangle_front_facing();
    return true;
}

// True when a cutout instance blocks (tMin, tMax) (any hit; same rules).
inline bool nf_trace_cutouts_occluded(constant NFSceneResources& scene, float3 origin, float3 direction, float tMin, float tMax,
                                      bool glassIsSolid, uint mask = NF_RT_MASK_ALL | NF_RT_MASK_SHADOW_RAY) {
    ray ry(origin, direction, tMin, tMax);
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    params.accept_any_intersection(true);
    intersection_query<triangle_data, instancing> q;
    q.reset(ry, scene.accelerationStructure, nf_rt_cutout_mask(mask), params);
    while (q.next()) {
        if (q.get_candidate_intersection_type() != intersection_type::triangle) continue;
        uint kind = nf_rt_classify_candidate(scene, q.get_candidate_instance_id(), q.get_candidate_geometry_id(),
                                             q.get_candidate_primitive_id(), q.get_candidate_triangle_barycentric_coord());
        if (kind == NF_RT_CANDIDATE_SOLID || (kind == NF_RT_CANDIDATE_GLASS && glassIsSolid)) {
            q.commit_triangle_intersection();
            q.abort();
        }
    }
    return q.get_committed_intersection_type() != intersection_type::none;
}

// Closest hit along a ray. Glass counts as a hit (force_opacity(opaque));
// alpha-tested cutouts only where their alpha passes.
inline NFRayHit nf_trace_closest(constant NFSceneResources& scene, float3 origin, float3 direction, float tMin, float tMax,
                                 uint mask = NF_RT_MASK_ALL) {
    NFRayHit r;
    r.hit = false;
    r.distance = tMax;
    r.instanceIndex = 0; r.geometryIndex = 0; r.primitiveIndex = 0;
    r.barycentrics = float2(0.0f);
    r.frontFacing = true;
    if (!nf_scene_has_ray_tracing(scene)) return r;
    ray ry(origin, direction, tMin, tMax);
    intersector<triangle_data, instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.force_opacity(forced_opacity::opaque);
    auto result = isect.intersect(ry, scene.accelerationStructure, nf_rt_fast_mask(mask));
    if (result.type == intersection_type::triangle) {
        r.hit = true;
        r.distance = result.distance;
        r.instanceIndex = result.instance_id;
        r.geometryIndex = result.geometry_id;
        r.primitiveIndex = result.primitive_id;
        r.barycentrics = result.triangle_barycentric_coord;
        r.frontFacing = result.triangle_front_facing;
    }
    if (nf_rt_trace_cutouts(scene, mask))
        nf_trace_cutouts_closest(scene, origin, direction, tMin, r.distance, (mask & NF_RT_MASK_GLASS) != 0u, r, mask);
    return r;
}

// Any hit (shadow / visibility rays). True when something blocks the segment.
// Glass blocks; alpha-tested cutouts block where their alpha passes.
// Instances that cast no shadow never block (always a shadow query).
inline bool nf_trace_occluded(constant NFSceneResources& scene, float3 origin, float3 direction, float tMin, float tMax,
                              uint mask = NF_RT_MASK_ALL) {
    if (!nf_scene_has_ray_tracing(scene)) return false;
    mask |= NF_RT_MASK_SHADOW_RAY;
    ray ry(origin, direction, tMin, tMax);
    intersector<triangle_data, instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.force_opacity(forced_opacity::opaque);
    isect.accept_any_intersection(true);
    auto result = isect.intersect(ry, scene.accelerationStructure, nf_rt_fast_mask(mask));
    if (result.type != intersection_type::none) return true;
    return nf_rt_trace_cutouts(scene, mask)
        && nf_trace_cutouts_occluded(scene, origin, direction, tMin, tMax, (mask & NF_RT_MASK_GLASS) != 0u, mask);
}

// A hit turned into everything shading needs.
struct NFShadedHit {
    NFSurfaceHit geometry;
    NFSurface surface;
    float3 normal;      // world, normal-mapped, facing the ray origin
};

// Fetches vertex attributes and evaluates the material at a hit.
// `lod` is the texture mip level to use (rays have no derivatives; 0 is sharpest).
inline NFShadedHit nf_shade_hit(constant NFSceneResources& scene, NFRayHit h, float3 rayDirection, float lod) {
    NFShadedHit s;
    s.geometry = nf_fetch_surface(scene, h.instanceIndex, h.geometryIndex, h.primitiveIndex, h.barycentrics);
    NFMaterial m = scene.materials[s.geometry.materialIndex];
    s.surface = nf_eval_material(scene, m, s.geometry.uv, s.geometry.color, lod);
    float3 n = nf_apply_normal_map(s.geometry.normal, s.geometry.tangent, s.surface.tangentNormal);
    // Face the viewer (back faces of double-sided geometry, interpolation artefacts).
    if (dot(n, rayDirection) > 0.0f) n = -n;
    s.normal = n;
    return s;
}

#endif // NF_RAY_TRACING_H
