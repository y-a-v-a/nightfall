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
// NF_RT_MASK_WATER. Every helper takes an optional `mask` (default
// NF_RT_MASK_ALL, which sees everything), e.g.
//   nf_trace_closest(scene, P, dir, tMin, tMax, NF_RT_MASK_OPAQUE)   // skip glass and water
//   nf_trace_occluded(scene, P, L, tMin, tMax, NF_RT_MASK_OPAQUE)    // shadow ray through glass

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
    return (scene.uniforms->flags & 1u) != 0u;
}

// Closest hit along a ray. All scene geometry is opaque.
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
    auto result = isect.intersect(ry, scene.accelerationStructure, mask);
    if (result.type == intersection_type::triangle) {
        r.hit = true;
        r.distance = result.distance;
        r.instanceIndex = result.instance_id;
        r.geometryIndex = result.geometry_id;
        r.primitiveIndex = result.primitive_id;
        r.barycentrics = result.triangle_barycentric_coord;
        r.frontFacing = result.triangle_front_facing;
    }
    return r;
}

// Any hit (shadow / visibility rays). True when something blocks the segment.
inline bool nf_trace_occluded(constant NFSceneResources& scene, float3 origin, float3 direction, float tMin, float tMax,
                              uint mask = NF_RT_MASK_ALL) {
    if (!nf_scene_has_ray_tracing(scene)) return false;
    ray ry(origin, direction, tMin, tMax);
    intersector<triangle_data, instancing> isect;
    isect.assume_geometry_type(geometry_type::triangle);
    isect.force_opacity(forced_opacity::opaque);
    isect.accept_any_intersection(true);
    auto result = isect.intersect(ry, scene.accelerationStructure, mask);
    return result.type != intersection_type::none;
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
