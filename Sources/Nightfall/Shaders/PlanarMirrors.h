// PlanarMirrors.h — the mirror planes chosen for this frame, and the mirror mask.
// Owner: forward group (ForwardReflectionsPass writes the mask; TransparentPass and
// DistantLightsPass read it).
//
// Flat glass reflects the city like a mirror: each distant light shows as a dim, sharp
// point. DistantLightsPass draws those points itself, mirrored across each chosen plane
// (PlanarMirror.swift picks up to NF_MAX_MIRROR_PLANES per frame), and weights them by
// the `mirrorMask`:
//
//   mirrorMask (rg16Float, render size, NOT jittered, temporally resolved)
//     r = how much of a mirrored light reaches the eye here: the pane's total slab
//         reflectance (both faces) x the share of the reflection ray that left the
//         house (ForwardReflections' miss fraction). The haze is not in here: the
//         lights take it from the mirrored camera, over the whole path eye -> pane -> light;
//     g = slot of the plane in this frame's list (1..NF_MAX_MIRROR_PLANES), 0 = no mirror
//         here. Small integers, so rg16Float holds them exactly; the resolve maps last
//         frame's slots to this frame's (MirrorMaskParams.previousSlot).
//
// Glass on a chosen plane leaves the city out of its own reflection (the panorama), so
// each light is counted once.

#ifndef NF_PLANAR_MIRRORS_H
#define NF_PLANAR_MIRRORS_H

#include "Common.h"

#define NF_MAX_MIRROR_PLANES 4

// Keep in sync with PlanarMirrorGPU in ForwardReflectionsPass.swift.
struct NFMirrorPlane {
    float4 plane;       // xyz unit normal facing the camera, w offset: dot(n, p) + w = 0 on the plane
    float4 boundsMin;   // xyz world bounds of the reflecting surface, w = slot id 1..4 (as float)
    float4 boundsMax;   // xyz, w = 0
};

struct NFMirrorPlanes {
    uint4 count;        // x = planes, yzw = 0
    NFMirrorPlane planes[NF_MAX_MIRROR_PLANES];
};

// The id of the chosen plane that the surface point P (normal N, linear depth `lin`)
// lies in, or 0. Mirror of PlanarMirrors.planeID.
inline uint nf_mirror_plane_id(constant NFMirrorPlanes& mirrors, float3 P, float3 N, float lin) {
    float tolerance = 0.02f + 0.002f * lin;     // depth buffer precision at this distance
    uint count = min(mirrors.count.x, uint(NF_MAX_MIRROR_PLANES));
    for (uint i = 0; i < count; ++i) {
        NFMirrorPlane m = mirrors.planes[i];
        if (abs(dot(m.plane.xyz, N)) <= 0.995f) continue;
        if (abs(dot(m.plane.xyz, P) + m.plane.w) >= tolerance) continue;
        if (any(P < m.boundsMin.xyz - tolerance) || any(P > m.boundsMax.xyz + tolerance)) continue;
        return uint(m.boundsMin.w + 0.5f);
    }
    return 0u;
}

#endif // NF_PLANAR_MIRRORS_H
