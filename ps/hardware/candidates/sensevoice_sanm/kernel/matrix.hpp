#pragma once

#include <cstdint>

#ifdef __SYNTHESIS__
#include <ap_int.h>
using SanmWeightWord = ap_uint<128>;
#else
struct SanmWeightWord {
    uint8_t bytes[16];
};
#endif

#ifdef SANM_WIDE_FILTER
using SanmBranchWord = SanmWeightWord;
constexpr unsigned sanm_branch_lanes = 4;
#else
using SanmBranchWord = float;
constexpr unsigned sanm_branch_lanes = 1;
#endif

#ifdef SANM_VECTOR_FFN
using SanmAccumulatorWord = SanmWeightWord;
#else
using SanmAccumulatorWord = int32_t;
#endif

constexpr unsigned sanm_max_rows = 192;
constexpr unsigned sanm_max_width = 2048;
constexpr unsigned sanm_columns_per_tile = 16;
constexpr unsigned sanm_rows_per_group = 4;
#ifdef SANM_HEAD_RANGE_IN_RESTORE
constexpr unsigned sanm_head_ranges_base = sanm_max_rows * 1536;
constexpr unsigned sanm_head_ranges_per_block = 12;
constexpr unsigned sanm_frame_cache_rows = SANM_FRAME_CACHE_ROWS;
#endif

// Activation word: four frame lanes, one input column, starting at the low byte.
// DDR weight word: one input column and sixteen output columns. Words are
// ordered by output tile, then input column. Output is tile/row/column order
// and includes zero-padded rows on the tail.
extern "C" unsigned sanm_matrix(const uint32_t* activation,
                                const SanmWeightWord* weights,
                                const int32_t* column_sum,
                                int32_t* output,
                                unsigned rows, unsigned inputs, unsigned outputs,
                                unsigned activation_zero, unsigned weight_zero);

unsigned sanm_dense(const uint32_t* activation, const SanmWeightWord* weights,
                    const int32_t* column_sum, int32_t* output,
                    unsigned rows, unsigned inputs, unsigned outputs,
                    unsigned activation_zero, unsigned weight_zero);

#ifdef SANM_FUSE_RESTORE
unsigned sanm_dense_projected(
#ifdef SANM_PACK_ON_LOAD
    const float* activation, float activation_scale,
#else
    const uint32_t* activation,
#endif
    const SanmWeightWord* weights, const int32_t* column_sum,
    const float* bias, float* output, SanmBranchWord* value_mirror, float scale, bool relu,
    unsigned rows, unsigned inputs, unsigned outputs, unsigned activation_zero, unsigned weight_zero
#ifdef SANM_VECTOR_FFN
    , SanmWeightWord* wide_ffn
#endif
    );
#endif
