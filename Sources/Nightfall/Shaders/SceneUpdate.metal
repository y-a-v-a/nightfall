// SceneUpdate.metal — SceneUpdatePass. Stage 1 of the article (culling, LOD,
// instance upload, TLAS refit).
//
// The pass currently culls on the CPU and refits the TLAS with an
// acceleration-structure encoder, so it has no GPU kernel of its own. This
// kernel is reserved for GPU-driven culling (writing indirect draw arguments
// from NFInstance bounds) and is compiled but not dispatched.

#include "Common.h"

kernel void scene_update_reserved(constant NFFrameUniforms& frame [[buffer(NFBufferIndexFrame)]],
                                  uint gid [[thread_position_in_grid]]) {
}
