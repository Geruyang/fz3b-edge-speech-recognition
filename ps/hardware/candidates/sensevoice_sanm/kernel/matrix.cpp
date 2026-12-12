#include "matrix.hpp"

#include "quantization.hpp"
#include "sanm_stream.hpp"
#ifdef SANM_HEAD_RANGE_IN_RESTORE
#include <cstring>
#endif

namespace {
constexpr unsigned frames = sanm_rows_per_group;
constexpr unsigned columns = sanm_columns_per_tile;
#ifndef SANM_FRAME_CACHE_ROWS
#define SANM_FRAME_CACHE_ROWS 192
#endif
constexpr unsigned cached_rows = SANM_FRAME_CACHE_ROWS;
static_assert(cached_rows && cached_rows <= sanm_max_rows && cached_rows % frames == 0);
constexpr unsigned max_groups = cached_rows / frames;
constexpr unsigned max_width = sanm_max_width;
#ifdef SANM_DUAL_FRAME_GROUP
constexpr unsigned parallel_groups = 2;
static_assert(max_groups % parallel_groups == 0);
#else
constexpr unsigned parallel_groups = 1;
#endif
#ifdef SANM_PACKED_DSP_MAC
constexpr unsigned packed_lane_bits = 18;
constexpr unsigned packed_accumulation_length = 4;
constexpr uint32_t packed_lane_mask = (1U << packed_lane_bits) - 1;
#ifdef __SYNTHESIS__
using PackedPartial = ap_uint<2 * packed_lane_bits>;
#else
using PackedPartial = uint64_t;
#endif
static_assert(packed_accumulation_length * 255U * 255U <= packed_lane_mask);
#endif

struct ResultRow {
    int32_t cells[columns];
};

uint8_t weight_lane(SanmWeightWord word, unsigned lane) {
#pragma HLS INLINE
#ifdef __SYNTHESIS__
    return word.range(8 * lane + 7, 8 * lane);
#else
    return word.bytes[lane];
#endif
}

void read_weights(const SanmWeightWord* memory, unsigned words,
                  hls::stream<SanmWeightWord>& queue) {
    WEIGHT_DDR: for (unsigned i = 0; i < words; ++i) {
#pragma HLS PIPELINE II=1
        queue.write(memory[i]);
    }
}

void matrix_tiles(const uint32_t logical[max_groups][max_width],
                  const int32_t row_sum[max_groups][frames],
                  hls::stream<SanmWeightWord>& weight_queue,
                  const int32_t* column_sum, hls::stream<ResultRow>& result_queue,
                  unsigned groups, unsigned rows, unsigned inputs, unsigned tiles,
                  unsigned za, unsigned zw) {
    SanmWeightWord weight_tile[max_width];
#pragma HLS BIND_STORAGE variable=weight_tile type=ram_1p impl=bram
    OUTPUT_TILE: for (unsigned tile = 0; tile < tiles; ++tile) {
        int32_t correction[columns];
#pragma HLS ARRAY_PARTITION variable=correction complete
        SUMS: for (unsigned n = 0; n < columns; ++n) {
#pragma HLS PIPELINE II=1
            correction[n] = int32_t(inputs * za * zw) - int32_t(za) * column_sum[tile * columns + n];
        }
        STAGE_WEIGHTS: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
            weight_tile[k] = weight_queue.read();
        }
        FRAME_GROUP: for (unsigned group = 0; group < groups; group += parallel_groups) {
            uint32_t sums[parallel_groups][frames][columns] = {};
#pragma HLS ARRAY_PARTITION variable=sums complete dim=0
#ifdef SANM_PACKED_DSP_MAC
            PackedPartial packed_sums[parallel_groups][frames / 2][columns] = {};
#pragma HLS ARRAY_PARTITION variable=packed_sums complete dim=0
#endif
            DOT_PRODUCTS: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
                const SanmWeightWord w = weight_tile[k];
                for (unsigned g = 0; g < parallel_groups; ++g) {
#pragma HLS UNROLL
                    const uint32_t a = g == 0 || group + g < groups ? logical[group + g][k] : 0;
                    for (unsigned n = 0; n < columns; ++n) {
#pragma HLS UNROLL
                        const uint8_t weight = weight_lane(w, n);
#if defined(SANM_PACKED_DSP_PRODUCTS) || defined(SANM_PACKED_DSP_MAC)
                        for (unsigned f = 0; f < frames; f += 2) {
#pragma HLS UNROLL
                            const uint8_t low = uint8_t(a >> (8 * f));
                            const uint8_t high = uint8_t(a >> (8 * (f + 1)));
#ifdef SANM_PACKED_DSP_MAC
                            // Four products per digit fit before the radix-2^18 carry.
#ifdef __SYNTHESIS__
                            const ap_uint<26> packed_pair = (ap_uint<26>(high) << packed_lane_bits) | low;
                            const PackedPartial product = packed_pair * ap_uint<8>(weight);
#else
                            const uint32_t packed_pair = (uint32_t(high) << packed_lane_bits) | low;
                            const PackedPartial product = PackedPartial(packed_pair) * weight;
#endif
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                            const unsigned step = k % packed_accumulation_length;
                            const PackedPartial acc = (step == 0 ? PackedPartial(0)
                                : packed_sums[g][f / 2][n]) + product;
                            packed_sums[g][f / 2][n] = acc;
                            if (step == packed_accumulation_length - 1 || k + 1 == inputs) {
                                sums[g][f][n] += uint32_t(acc) & packed_lane_mask;
                                sums[g][f + 1][n] += uint32_t(acc >> packed_lane_bits);
                            }
#else
                            // Each unsigned 8x8 product fits in 16 bits, so the two
                            // output halves are independent even at 255 * 255.
#ifdef __SYNTHESIS__
                            const ap_uint<24> packed_pair = (ap_uint<24>(high) << 16) | low;
                            const ap_uint<32> product = packed_pair * ap_uint<8>(weight);
#else
                            const uint32_t packed_pair = (uint32_t(high) << 16) | low;
                            const uint32_t product = packed_pair * weight;
#endif
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                            sums[g][f][n] += uint16_t(product);
                            sums[g][f + 1][n] += uint16_t(product >> 16);
#endif
                        }
#else
                        for (unsigned f = 0; f < frames; ++f) {
#pragma HLS UNROLL
                            const uint8_t activation = uint8_t(a >> (8 * f));
                            const uint16_t product = uint16_t(weight) * activation;
#pragma HLS BIND_OP variable=product op=mul impl=dsp
                            sums[g][f][n] += product;
                        }
#endif
                    }
                }
            }
            ROWS: for (unsigned row = 0; row < parallel_groups * frames; ++row) {
#pragma HLS PIPELINE II=1
                const unsigned g = row / frames;
                const unsigned f = row % frames;
                if (parallel_groups > 1 && group + g >= groups) continue;
                ResultRow result;
#pragma HLS ARRAY_PARTITION variable=result.cells complete
                for (unsigned n = 0; n < columns; ++n) {
#pragma HLS UNROLL
                    const int32_t centered = int32_t(sums[g][f][n]) + correction[n]
                                             - int32_t(zw) * row_sum[group + g][f];
                    result.cells[n] = (group * frames + row < rows) ? centered : 0;
                }
                result_queue.write(result);
            }
        }
    }
}

void store_output(int32_t* target, unsigned tiles, unsigned result_rows,
                  unsigned output_stride, hls::stream<ResultRow>& queue) {
    WRITE_TILES: for (unsigned tile = 0; tile < tiles; ++tile) {
        WRITE_ROWS: for (unsigned row = 0; row < result_rows; ++row) {
            const ResultRow packet = queue.read();
            WRITE_COLUMNS: for (unsigned n = 0; n < columns; ++n) {
#pragma HLS PIPELINE II=1
                target[(tile * output_stride + row) * columns + n] = packet.cells[n];
            }
        }
    }
}

#ifdef SANM_FUSE_RESTORE
void store_projected(float* target, float* mirror, const float* bias,
                     unsigned tiles, unsigned result_rows, unsigned valid_rows,
                     float scale, bool relu, hls::stream<ResultRow>& queue
#ifdef SANM_HEAD_RANGE_IN_RESTORE
                     , float* ranges
#endif
                     ) {
    constexpr unsigned value_base = 1024;
    const unsigned width = tiles * columns;
#ifdef SANM_HEAD_RANGE_IN_RESTORE
    uint32_t head_max[sanm_head_ranges_per_block] = {};
#pragma HLS ARRAY_PARTITION variable=head_max complete
#endif
    PROJECT_TILE: for (unsigned tile = 0; tile < tiles; ++tile) {
        float local_bias[columns];
        PROJECT_BIAS: for (unsigned n = 0; n < columns; ++n) {
#pragma HLS PIPELINE II=1
            local_bias[n] = bias[tile * columns + n];
        }
        PROJECT_ROW: for (unsigned row = 0; row < result_rows; ++row) {
            const ResultRow packet = queue.read();
            if (row >= valid_rows)
                continue;
            PROJECT_WRITE: for (unsigned n = 0; n < columns; ++n) {
#pragma HLS PIPELINE II=1
                const unsigned channel = tile * columns + n;
                const float value = float(packet.cells[n]) * scale + local_bias[n];
                target[row * width + channel] = relu && value < 0.0f ? 0.0f : value;
#ifdef SANM_HEAD_RANGE_IN_RESTORE
                if (width == 1536) {
                    uint32_t bits;
                    std::memcpy(&bits, &value, sizeof(bits));
                    const uint32_t magnitude = bits & 0x7fffffffU;
                    const unsigned head = channel / 128;
                    head_max[head] = magnitude > head_max[head] ? magnitude : head_max[head];
                }
#endif
                if (width == 1536 && channel >= value_base)
                    mirror[row * 512 + channel - value_base] = value;
            }
        }
    }
#ifdef SANM_HEAD_RANGE_IN_RESTORE
    if (width == 1536) {
        WRITE_HEAD_RANGE: for (unsigned head = 0; head < sanm_head_ranges_per_block; ++head) {
#pragma HLS PIPELINE II=1
            float maximum;
            const uint32_t bits = head_max[head];
            std::memcpy(&maximum, &bits, sizeof(maximum));
            ranges[head] = maximum;
        }
    }
#endif
}
#endif

template <bool restore>
void run_dataflow(const uint32_t logical[max_groups][max_width],
                  const int32_t row_sum[max_groups][frames],
                  const SanmWeightWord* weights, const int32_t* column_sum, int32_t* output,
                  unsigned groups, unsigned rows, unsigned inputs, unsigned tiles,
                  unsigned weight_words, unsigned result_rows, unsigned output_stride,
                  unsigned za, unsigned zw,
                  const float* bias, float* projected, float* mirror, float scale, bool relu
#ifdef SANM_HEAD_RANGE_IN_RESTORE
                  , float* ranges
#endif
                  ) {
#pragma HLS DATAFLOW
    hls::stream<SanmWeightWord> next_tile;
    hls::stream<ResultRow> completed;
#pragma HLS STREAM variable=next_tile depth=2048
#pragma HLS BIND_STORAGE variable=next_tile type=fifo impl=bram
#pragma HLS STREAM variable=completed depth=32
    read_weights(weights, weight_words, next_tile);
    matrix_tiles(logical, row_sum, next_tile, column_sum, completed,
                 groups, rows, inputs, tiles, za, zw);
#ifdef SANM_FUSE_RESTORE
    if constexpr (restore)
        store_projected(projected, mirror, bias, tiles, result_rows, rows, scale, relu, completed
#ifdef SANM_HEAD_RANGE_IN_RESTORE
                        , ranges
#endif
                        );
    else
#endif
        store_output(output, tiles, result_rows, output_stride, completed);
}

template <bool restore>
unsigned dense(const uint32_t* activation, const SanmWeightWord* weights,
               const int32_t* column_sum, int32_t* output, const float* bias,
               float* projected, float* mirror, float scale, bool relu, unsigned rows,
               unsigned inputs, unsigned outputs, unsigned activation_zero, unsigned weight_zero
#ifdef SANM_PACK_ON_LOAD
               , const float* source = nullptr, float activation_scale = 1.0f
#endif
               ) {
#pragma HLS INLINE off
    if (rows == 0 || rows > sanm_max_rows || inputs == 0 || inputs > max_width ||
        outputs == 0 || outputs > max_width || outputs % columns ||
        activation_zero > 255 || weight_zero > 255) {
        return 1;
    }
    uint32_t logical[max_groups][max_width];
    int32_t row_sum[max_groups][frames];
    int32_t local_column_sum[max_width];
    float local_bias[max_width];
#pragma HLS BIND_STORAGE variable=logical type=ram_1p impl=bram
#pragma HLS ARRAY_PARTITION variable=row_sum complete dim=2
#ifdef SANM_DUAL_FRAME_GROUP
#pragma HLS ARRAY_PARTITION variable=logical cyclic factor=2 dim=1
#pragma HLS ARRAY_PARTITION variable=row_sum cyclic factor=2 dim=1
#endif
#pragma HLS BIND_STORAGE variable=local_column_sum type=ram_1p impl=bram
    LOAD_SUMS: for (unsigned n = 0; n < outputs; ++n) {
#pragma HLS PIPELINE II=1
        local_column_sum[n] = column_sum[n];
    }
    if constexpr (restore) {
        LOCAL_BIAS: for (unsigned n = 0; n < outputs; ++n) {
#pragma HLS PIPELINE II=1
            local_bias[n] = bias[n];
        }
    }
    const unsigned tiles = outputs / columns;
    const unsigned all_groups = (rows + frames - 1) / frames;
    ACT_BLOCK: for (unsigned offset = 0; offset < all_groups; offset += max_groups) {
        const unsigned remaining_groups = all_groups - offset;
        const unsigned groups = remaining_groups < max_groups ? remaining_groups : max_groups;
        const unsigned remaining_rows = rows - offset * frames;
        const unsigned block_rows = remaining_rows < cached_rows ? remaining_rows : cached_rows;
        LOAD_GROUPS: for (unsigned group = 0; group < groups; ++group) {
            int32_t sums[frames] = {};
#pragma HLS ARRAY_PARTITION variable=sums complete
#ifdef SANM_PACK_ON_LOAD
            float tile[frames][max_width];
#pragma HLS ARRAY_PARTITION variable=tile complete dim=1
#pragma HLS BIND_STORAGE variable=tile type=ram_1p impl=bram
            if constexpr (restore) {
                for (unsigned f = 0; f < frames; ++f) {
                    const unsigned row = (offset + group) * frames + f;
                    PACK_LOAD: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
                        tile[f][k] = row < rows ? source[row * inputs + k] : 0;
                    }
                }
            }
#endif
            LOAD_INPUT: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
                uint32_t word = 0;
#ifdef SANM_PACK_ON_LOAD
                if constexpr (restore) {
                    for (unsigned f = 0; f < frames; ++f) {
#pragma HLS UNROLL
                        const unsigned code = unsigned_code(tile[f][k] / activation_scale,
                                                            activation_zero);
                        word |= code << (8 * f);
                    }
                } else
#endif
                    word = activation[(offset + group) * inputs + k];
                logical[group][k] = word;
                for (unsigned f = 0; f < frames; ++f) {
#pragma HLS UNROLL
                    sums[f] += uint8_t(word >> (8 * f));
                }
            }
            for (unsigned f = 0; f < frames; ++f) {
#pragma HLS UNROLL
                row_sum[group][f] = sums[f];
            }
        }
        if constexpr (restore) {
            run_dataflow<true>(logical, row_sum, weights, local_column_sum, nullptr,
                               groups, block_rows, inputs, tiles, tiles * inputs,
                               groups * frames, all_groups * frames, activation_zero, weight_zero,
                               local_bias, projected + offset * frames * outputs,
                               mirror + offset * frames * 512, scale, relu
#ifdef SANM_HEAD_RANGE_IN_RESTORE
                               , projected + sanm_head_ranges_base +
                                 (offset / max_groups) * sanm_head_ranges_per_block
#endif
                               );
        } else {
            run_dataflow<false>(logical, row_sum, weights, local_column_sum,
                                output + offset * frames * columns, groups, block_rows, inputs,
                                tiles, tiles * inputs, groups * frames, all_groups * frames,
                                activation_zero, weight_zero, nullptr, nullptr, nullptr, 0, false
#ifdef SANM_HEAD_RANGE_IN_RESTORE
                                , nullptr
#endif
                                );
        }
    }
    return 0;
}
}

unsigned sanm_dense(const uint32_t* activation, const SanmWeightWord* weights,
                    const int32_t* column_sum, int32_t* output,
                    unsigned rows, unsigned inputs, unsigned outputs,
                    unsigned activation_zero, unsigned weight_zero) {
    return dense<false>(activation, weights, column_sum, output, nullptr, nullptr, nullptr,
                        0, false, rows, inputs, outputs, activation_zero, weight_zero);
}

#ifdef SANM_FUSE_RESTORE
unsigned sanm_dense_projected(
#ifdef SANM_PACK_ON_LOAD
    const float* activation, float activation_scale,
#else
    const uint32_t* activation,
#endif
    const SanmWeightWord* weights, const int32_t* column_sum,
    const float* bias, float* output, float* value_mirror, float scale, bool relu,
    unsigned rows, unsigned inputs, unsigned outputs, unsigned activation_zero, unsigned weight_zero) {
#ifdef SANM_PACK_ON_LOAD
    return dense<true>(nullptr, weights, column_sum, nullptr, bias, output, value_mirror, scale,
                       relu, rows, inputs, outputs, activation_zero, weight_zero,
                       activation, activation_scale);
#else
    return dense<true>(activation, weights, column_sum, nullptr, bias, output, value_mirror,
                       scale, relu, rows, inputs, outputs, activation_zero, weight_zero);
#endif
}
#endif

extern "C" unsigned sanm_matrix(const uint32_t* activation, const SanmWeightWord* weights,
                                const int32_t* column_sum, int32_t* output,
                                unsigned rows, unsigned inputs, unsigned outputs,
                                unsigned activation_zero, unsigned weight_zero) {
#pragma HLS INTERFACE m_axi port=activation bundle=activations depth=98304 max_read_burst_length=64
#pragma HLS INTERFACE m_axi port=weights bundle=parameters depth=262144 max_read_burst_length=64 num_read_outstanding=4
#pragma HLS INTERFACE m_axi port=column_sum bundle=parameters depth=2048 max_read_burst_length=64
#pragma HLS INTERFACE m_axi port=output bundle=result depth=393216 max_write_burst_length=64
#pragma HLS INTERFACE s_axilite port=rows bundle=control
#pragma HLS INTERFACE s_axilite port=inputs bundle=control
#pragma HLS INTERFACE s_axilite port=outputs bundle=control
#pragma HLS INTERFACE s_axilite port=activation_zero bundle=control
#pragma HLS INTERFACE s_axilite port=weight_zero bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
    return sanm_dense(activation, weights, column_sum, output, rows, inputs, outputs,
                      activation_zero, weight_zero);
}
