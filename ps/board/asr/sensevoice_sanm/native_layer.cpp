#include "hardware/candidates/sensevoice_sanm/kernel/layer.hpp"

extern "C" unsigned sensevoice_native_layer(const float* input, float* output,
    const void* weights, const int32_t* sums, const float* params, unsigned rows,
    unsigned valid, unsigned width) {
    static float workspace[2 * sanm_workspace_plane + sanm_residual_words];
    static float branch[2 * sanm_residual_words];
    static uint32_t packed[sanm_workspace_plane / 4];
    static int32_t accumulator[sanm_workspace_plane];
    return sanm_layer(input, output, static_cast<const SanmWeightWord*>(weights),
        sums, params, workspace, branch, packed, accumulator, rows, valid, width);
}
