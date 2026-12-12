#pragma once

#include "matrix.hpp"

constexpr unsigned sanm_workspace_plane = sanm_max_rows * sanm_max_width;
constexpr unsigned sanm_residual_words = sanm_max_rows * 512;
#ifdef SANM_WIDE_SKIP
using SanmPackedWord = SanmWeightWord;
#else
using SanmPackedWord = uint32_t;
#endif
#ifdef SANM_WIDE_LAYER_IO
using SanmActivationWord = SanmWeightWord;
#else
using SanmActivationWord = float;
#endif
#ifdef SANM_RAW_OUTPUT_RANGE
// Two FP32 words, min then max, valid after successful layer completion.
// The next submission may reuse this scratch. These are extrema of the
// returned layer output, before the next layer's channel normalization.
constexpr unsigned sanm_output_range_offset = 2 * sanm_workspace_plane - 2;
#endif

// Parameter order:
//   scales[4], zero_points[4], epsilon[2], norm1 gamma/beta, norm2 gamma/beta,
//   QKV/out/expand/contract biases, 512 x 11 FSMN taps.
// Weight words and column sums follow QKV, out, expand, contract order.
// Workspace is two sanm_workspace_plane regions and one sanm_residual_words region.
extern "C" unsigned sanm_layer(
    const SanmActivationWord* input, SanmActivationWord* output, const SanmWeightWord* weights,
    const int32_t* weight_sums, const float* parameters, float* workspace,
#ifdef SANM_PARALLEL_BRANCHES
    SanmBranchWord* branch_workspace, // Two sanm_residual_words FP32 planes on a separate AXI master.
#endif
    SanmPackedWord* packed, SanmAccumulatorWord* accumulator, unsigned rows,
    unsigned valid_rows, unsigned input_width);
