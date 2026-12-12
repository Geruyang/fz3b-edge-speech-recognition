#include "layer.hpp"
#include "quantization.hpp"
#include "sanm_stream.hpp"

#include <cmath>
#include <cstring>

namespace {
constexpr unsigned channels = 512;
constexpr unsigned head_width = 128;
constexpr unsigned qkv_width = 3 * channels;
constexpr unsigned taps = 11;
constexpr unsigned ff_width = 2048;
constexpr float root_head_scale = 0.08838834764831844f;
constexpr float inverse_probability = 1.0f / 32768.0f;

#ifdef SANM_INTERLEAVE_REDUCTIONS
constexpr unsigned reduction_lanes = 16;

float reduce_lanes(const float partial[reduction_lanes]) {
#pragma HLS INLINE
    float pair[8], quad[4], oct[2];
#pragma HLS ARRAY_PARTITION variable=pair complete
#pragma HLS ARRAY_PARTITION variable=quad complete
#pragma HLS ARRAY_PARTITION variable=oct complete
    for (unsigned i = 0; i < 8; ++i) {
#pragma HLS UNROLL
        pair[i] = partial[i * 2] + partial[i * 2 + 1];
    }
    for (unsigned i = 0; i < 4; ++i) {
#pragma HLS UNROLL
        quad[i] = pair[i * 2] + pair[i * 2 + 1];
    }
    for (unsigned i = 0; i < 2; ++i) {
#pragma HLS UNROLL
        oct[i] = quad[i * 2] + quad[i * 2 + 1];
    }
    return oct[0] + oct[1];
}
#endif

#ifdef SANM_ORDERED_FLOAT_KEY
uint32_t ordered_key(float value) {
#pragma HLS INLINE
    uint32_t bits;
    std::memcpy(&bits, &value, sizeof(bits));
    if ((bits & 0x7fffffffU) == 0)
        return 0x80000000U;
    return bits ^ ((bits >> 31) ? 0xffffffffU : 0x80000000U);
}

float maximum(float a, float b) { return ordered_key(a) > ordered_key(b) ? a : b; }
float minimum(float a, float b) { return ordered_key(a) < ordered_key(b) ? a : b; }
#else
float maximum(float a, float b) { return a > b ? a : b; }
float minimum(float a, float b) { return a < b ? a : b; }
#endif

int8_t signed_quantize(float value, float inv_scale) {
#pragma HLS INLINE
    return int8_t(round_even(maximum(-127.0f, minimum(127.0f, value * inv_scale))));
}

#ifdef SANM_PACK_RECIPROCAL
bool near_rounding_boundary(float quotient) {
#pragma HLS INLINE
    // Two rounded FP32 operations at |quotient| <= 256 have much less
    // error than this guard. Recompute using division near any half integer.
    const float absolute = std::fabs(quotient);
    const float fraction = absolute - float(unsigned(absolute));
    return fraction >= 0.5f - 1.0f / 4096 && fraction <= 0.5f + 1.0f / 4096;
}
#endif

void normalize(const float* in, float* out, const float* gamma, const float* beta,
               float eps, unsigned rows, unsigned width) {
#pragma HLS INLINE off
    float local[560];
    float g[560];
    float b[560];
#pragma HLS BIND_STORAGE variable=local type=ram_1p impl=bram
    for (unsigned c = 0; c < width; ++c) {
#pragma HLS PIPELINE II=1
        g[c] = gamma[c];
        b[c] = beta[c];
    }
    for (unsigned r = 0; r < rows; ++r) {
#ifdef SANM_INTERLEAVE_REDUCTIONS
        float mean_terms[reduction_lanes] = {};
        float variance_terms[reduction_lanes] = {};
#pragma HLS ARRAY_PARTITION variable=mean_terms complete
#pragma HLS ARRAY_PARTITION variable=variance_terms complete
#else
        float sum = 0;
#endif
        NORM_LOAD: for (unsigned c = 0; c < width; ++c) {
#pragma HLS PIPELINE II=1
#ifdef SANM_INTERLEAVE_REDUCTIONS
#pragma HLS DEPENDENCE variable=mean_terms inter true distance=16
#endif
            const float value = in[r * width + c];
            local[c] = value;
#ifdef SANM_INTERLEAVE_REDUCTIONS
            mean_terms[c % reduction_lanes] += value;
#else
            sum += value;
#endif
        }
#ifdef SANM_INTERLEAVE_REDUCTIONS
        const float mean = reduce_lanes(mean_terms) / float(width);
#else
        const float mean = sum / float(width);
        float variance = 0;
#endif
        NORM_VARIANCE: for (unsigned c = 0; c < width; ++c) {
#pragma HLS PIPELINE II=1
#ifdef SANM_INTERLEAVE_REDUCTIONS
#pragma HLS DEPENDENCE variable=variance_terms inter true distance=16
#endif
            const float delta = local[c] - mean;
#ifdef SANM_INTERLEAVE_REDUCTIONS
            variance_terms[c % reduction_lanes] += delta * delta;
#else
            variance += delta * delta;
#endif
        }
#ifdef SANM_INTERLEAVE_REDUCTIONS
        const float variance = reduce_lanes(variance_terms);
#endif
        const float inv = 1.0f / std::sqrt(variance / float(width) + eps);
        NORM_WRITE: for (unsigned c = 0; c < width; ++c) {
#pragma HLS PIPELINE II=1
            out[r * width + c] = ((local[c] - mean) * inv) * g[c] + b[c];
        }
    }
}

void project(const float* input, float* output, uint32_t* packed, int32_t* accum,
             const SanmWeightWord* weights, const int32_t* sums, const float* bias,
             float weight_scale, unsigned weight_zero, bool relu, unsigned rows,
             unsigned inputs, unsigned outputs
#ifdef SANM_PARALLEL_BRANCHES
             , float* value_mirror
#endif
             ) {
#pragma HLS INLINE off
    float lo = 0;
    float hi = 0;
    RANGE: for (unsigned i = 0; i < rows * inputs; ++i) {
#pragma HLS PIPELINE II=1
        const float value = input[i];
        lo = minimum(lo, value);
        hi = maximum(hi, value);
    }
    const float scale = hi > lo ? (hi - lo) / 255.0f : 1.0f;
    const unsigned az = unsigned(round_even(-lo / scale));
#ifdef SANM_PACK_ON_LOAD
    sanm_dense_projected(input, scale, weights, sums, bias, output, value_mirror,
                         scale * weight_scale, relu, rows, inputs, outputs, az, weight_zero);
#else
    const unsigned groups = (rows + 3) / 4;
#ifdef SANM_PACK_RECIPROCAL
    const float reciprocal = 1.0f / scale;
    const bool use_reciprocal = scale >= 1.17549435e-38f && reciprocal >= 1.17549435e-38f
                             && std::isfinite(reciprocal);
#endif
    for (unsigned g = 0; g < groups; ++g) {
        float tile[4][sanm_max_width];
#pragma HLS ARRAY_PARTITION variable=tile complete dim=1
#pragma HLS BIND_STORAGE variable=tile type=ram_1p impl=bram
        for (unsigned f = 0; f < 4; ++f) {
            PACK_LOAD: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
                const unsigned row = g * 4 + f;
                tile[f][k] = row < rows ? input[row * inputs + k] : 0;
            }
        }
#ifdef SANM_PACK_RECIPROCAL
        uint32_t words[sanm_max_width];
        uint16_t exceptional_indices[sanm_max_width];
        uint8_t exceptional_masks[sanm_max_width];
#pragma HLS BIND_STORAGE variable=words type=ram_1p impl=bram
#pragma HLS BIND_STORAGE variable=exceptional_indices type=ram_1p impl=bram
#pragma HLS BIND_STORAGE variable=exceptional_masks type=ram_1p impl=bram
        unsigned exceptions = 0;
#endif
        PACK: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
            uint32_t word = 0;
#ifdef SANM_PACK_RECIPROCAL
            unsigned mask = 0;
#endif
            for (unsigned f = 0; f < 4; ++f) {
#pragma HLS UNROLL
#ifdef SANM_PACK_RECIPROCAL
                const float approx = use_reciprocal ? tile[f][k] * reciprocal : 0;
                if (!use_reciprocal || near_rounding_boundary(approx))
                    mask |= 1U << f;
                word |= unsigned_code(approx, az) << (8 * f);
#else
                word |= unsigned_code(tile[f][k] / scale, az) << (8 * f);
#endif
            }
#ifdef SANM_PACK_RECIPROCAL
            words[k] = word;
            if (mask) {
                exceptional_indices[exceptions] = uint16_t(k);
                exceptional_masks[exceptions] = uint8_t(mask);
                ++exceptions;
            }
#else
            packed[g * inputs + k] = word;
#endif
        }
#ifdef SANM_PACK_RECIPROCAL
        PACK_CORRECT: for (unsigned i = 0; i < exceptions; ++i) {
            const unsigned k = exceptional_indices[i];
            const unsigned mask = exceptional_masks[i];
            uint32_t word = words[k];
            CORRECT_LANES: for (unsigned f = 0; f < 4; ++f) {
#pragma HLS PIPELINE II=1
                if ((mask >> f) & 1U) {
                    const unsigned shift = 8 * f;
                    word = (word & ~(255U << shift)) | (unsigned_code(tile[f][k] / scale, az) << shift);
                }
            }
            words[k] = word;
        }
        PACK_WRITE: for (unsigned k = 0; k < inputs; ++k) {
#pragma HLS PIPELINE II=1
            packed[g * inputs + k] = words[k];
        }
#endif
    }
    const float product_scale = scale * weight_scale;
#ifdef SANM_FUSE_RESTORE
    sanm_dense_projected(packed, weights, sums, bias, output, value_mirror, product_scale,
                         relu, rows, inputs, outputs, az, weight_zero);
#else
    sanm_dense(packed, weights, sums, accum, rows, inputs, outputs, az, weight_zero);
    for (unsigned tile = 0; tile < outputs / 16; ++tile) {
        float local_bias[16];
        for (unsigned n = 0; n < 16; ++n) {
#pragma HLS PIPELINE II=1
            local_bias[n] = bias[tile * 16 + n];
        }
        for (unsigned r = 0; r < rows; ++r) {
            RESTORE: for (unsigned n = 0; n < 16; ++n) {
#pragma HLS PIPELINE II=1
                const float value = float(accum[(tile * groups * 4 + r) * 16 + n])
                                    * product_scale + local_bias[n];
                const unsigned channel = tile * 16 + n;
                output[r * outputs + channel] = relu ? maximum(0.0f, value) : value;
#ifdef SANM_PARALLEL_BRANCHES
                // Only the QKV projection shares a compact copy of V with FSMN.
                if (outputs == qkv_width && channel >= 2 * channels)
                    value_mirror[r * channels + channel - 2 * channels] = value;
#endif
            }
        }
    }
#endif
#endif
}

#ifdef SANM_HEAD_BURST
void read_head_rows(const float* head, unsigned rows, hls::stream<float>& values) {
    for (unsigned r = 0; r < rows; ++r) {
        HEAD_BURST: for (unsigned c = 0; c < head_width; ++c) {
#pragma HLS LOOP_FLATTEN off
#pragma HLS PIPELINE II=1
            values.write(head[r * qkv_width + c]);
        }
    }
}

void quantize_head_rows(int8_t codes[sanm_max_rows][head_width], unsigned rows,
                        float inverse, hls::stream<float>& values) {
    for (unsigned r = 0; r < rows; ++r) {
        HEAD_QUANTIZE: for (unsigned c = 0; c < head_width; ++c) {
#pragma HLS PIPELINE II=1
            codes[r][c] = signed_quantize(values.read(), inverse);
        }
    }
}

void load_and_quantize_head(const float* head, int8_t codes[sanm_max_rows][head_width],
                            unsigned rows, float inverse) {
#pragma HLS DATAFLOW
    hls::stream<float> values;
#pragma HLS STREAM variable=values depth=256
    read_head_rows(head, rows, values);
    quantize_head_rows(codes, rows, inverse, values);
}
#endif

float load_head(const float* x, int8_t codes[sanm_max_rows][head_width],
                unsigned rows, unsigned column) {
#pragma HLS INLINE off
#ifdef SANM_HEAD_RANGE_IN_RESTORE
    const unsigned head = column / head_width;
    float max_abs = 0;
    for (unsigned first = 0; first < rows; first += sanm_frame_cache_rows) {
#pragma HLS PIPELINE II=1
        const unsigned block = first / sanm_frame_cache_rows;
        max_abs = maximum(max_abs, x[sanm_head_ranges_base + block * sanm_head_ranges_per_block + head]);
    }
    const float scale = max_abs == 0 ? 1.0f : max_abs / 127.0f;
    const float inverse = 1.0f / scale;
#ifdef SANM_HEAD_BURST
    load_and_quantize_head(x + column, codes, rows, inverse);
#else
    for (unsigned r = 0; r < rows; ++r) {
        LOAD_CODES: for (unsigned c = 0; c < head_width; ++c) {
#pragma HLS PIPELINE II=1
            codes[r][c] = signed_quantize(x[r * qkv_width + column + c], inverse);
        }
    }
#endif
#else
    float cache[sanm_max_rows][head_width];
#pragma HLS BIND_STORAGE variable=cache type=ram_1p impl=bram
    float max_abs = 0;
    for (unsigned r = 0; r < rows; ++r) {
        HEAD_RANGE: for (unsigned c = 0; c < head_width; ++c) {
#pragma HLS PIPELINE II=1
            const float value = x[r * qkv_width + column + c];
            cache[r][c] = value;
            max_abs = maximum(max_abs, std::fabs(value));
        }
    }
    const float scale = max_abs == 0 ? 1.0f : max_abs / 127.0f;
    const float inv_scale = 1.0f / scale;
    for (unsigned r = 0; r < rows; ++r) {
        HEAD_CODES: for (unsigned c = 0; c < head_width; ++c) {
#pragma HLS PIPELINE II=1
            codes[r][c] = signed_quantize(cache[r][c], inv_scale);
        }
    }
#endif
    return scale;
}

#ifdef SANM_ATTENTION_STREAM
#ifdef SANM_ATTENTION_WIDE
constexpr unsigned attention_lanes = 16;
#else
constexpr unsigned attention_lanes = 8;
#endif

#ifdef SANM_FLAT_SCORE_PIPELINE
void attention_dots(const int8_t q[sanm_max_rows][head_width],
                    const int8_t k[sanm_max_rows][head_width],
                    unsigned rows, unsigned valid, hls::stream<int32_t>& dots) {
    constexpr unsigned steps = head_width / attention_lanes;
    int32_t parts[attention_lanes] = {};
#pragma HLS ARRAY_PARTITION variable=parts complete
    unsigned r = 0, j = 0, phase = 0;
    SCORE_TILE: for (unsigned i = 0; i < rows * valid * steps; ++i) {
#pragma HLS PIPELINE II=1
        int32_t total[attention_lanes];
#pragma HLS ARRAY_PARTITION variable=total complete
        for (unsigned lane = 0; lane < attention_lanes; ++lane) {
#pragma HLS UNROLL
            const unsigned channel = phase * attention_lanes + lane;
            const int16_t product = int16_t(q[r][channel]) * k[j][channel];
            total[lane] = (phase == 0 ? 0 : parts[lane]) + product;
            parts[lane] = total[lane];
        }
        if (phase == steps - 1) {
            for (unsigned step = 1; step < attention_lanes; step *= 2) {
#pragma HLS UNROLL
                for (unsigned lane = 0; lane < attention_lanes; ++lane) {
#pragma HLS UNROLL
                    if (lane % (2 * step) == 0) total[lane] += total[lane + step];
                }
            }
            dots.write(total[0]);
            phase = 0;
            if (++j == valid) {
                j = 0;
                ++r;
            }
        } else {
            ++phase;
        }
    }
}

void scale_attention_dots(unsigned count, float scale, hls::stream<int32_t>& dots,
                          hls::stream<float>& scores) {
    for (unsigned i = 0; i < count; ++i) {
#pragma HLS PIPELINE II=1
        scores.write(float(dots.read()) * scale);
    }
}
#else
void attention_scores(const int8_t q[sanm_max_rows][head_width],
                      const int8_t k[sanm_max_rows][head_width],
                      unsigned rows, unsigned valid, float scale,
                      hls::stream<float>& scores) {
    for (unsigned r = 0; r < rows; ++r) {
        for (unsigned j = 0; j < valid; ++j) {
            int32_t parts[attention_lanes] = {};
#pragma HLS ARRAY_PARTITION variable=parts complete
            STREAM_SCORE: for (unsigned c = 0; c < head_width; c += attention_lanes) {
#pragma HLS PIPELINE II=1
                for (unsigned lane = 0; lane < attention_lanes; ++lane) {
#pragma HLS UNROLL
                    parts[lane] += int16_t(q[r][c + lane]) * k[j][c + lane];
                }
            }
            for (unsigned step = 1; step < attention_lanes; step *= 2) {
#pragma HLS UNROLL
                for (unsigned lane = 0; lane < attention_lanes; ++lane) {
#pragma HLS UNROLL
                    if (lane % (2 * step) == 0) parts[lane] += parts[lane + step];
                }
            }
            scores.write(float(parts[0]) * scale);
        }
    }
}
#endif

void attention_probability(unsigned rows, unsigned valid, hls::stream<float>& scores,
                           hls::stream<uint16_t>& probability) {
    for (unsigned r = 0; r < rows; ++r) {
        float work[sanm_max_rows];
        float probability_terms[reduction_lanes] = {};
#pragma HLS ARRAY_PARTITION variable=probability_terms complete
        float largest = 0;
        SCORE_ROW: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
            const float value = scores.read();
            largest = j == 0 ? value : maximum(largest, value);
            work[j] = value;
        }
        NORMALIZE_ROW: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
#pragma HLS DEPENDENCE variable=probability_terms inter true distance=16
            const float value = std::exp(work[j] - largest);
            work[j] = value;
            probability_terms[j % reduction_lanes] += value;
        }
        const float factor = 32768.0f / reduce_lanes(probability_terms);
        PROBABILITY_ROW: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
            probability.write(uint16_t(round_even(work[j] * factor)));
        }
    }
}

void attention_values(const int8_t v[sanm_max_rows][head_width], float* output,
                      unsigned rows, unsigned valid, unsigned first_channel, float scale,
                      hls::stream<uint16_t>& incoming) {
    for (unsigned r = 0; r < rows; ++r) {
        uint16_t probability[sanm_max_rows];
#ifndef SANM_ACCUMULATE_ON_PROBABILITY_READ
        READ_PROBABILITY: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
            probability[j] = incoming.read();
        }
#endif
        for (unsigned c = 0; c < head_width; c += attention_lanes) {
            int32_t parts[attention_lanes] = {};
#pragma HLS ARRAY_PARTITION variable=parts complete
            STREAM_VALUE: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
#ifdef SANM_ACCUMULATE_ON_PROBABILITY_READ
                const uint16_t code = c == 0 ? incoming.read() : probability[j];
                if (c == 0) probability[j] = code;
#else
                const int32_t code = probability[j];
#endif
                for (unsigned lane = 0; lane < attention_lanes; ++lane) {
#pragma HLS UNROLL
                    parts[lane] += code * v[j][c + lane];
                }
            }
            WRITE_VALUE: for (unsigned lane = 0; lane < attention_lanes; ++lane) {
#pragma HLS PIPELINE II=1
                output[r * channels + first_channel + c + lane] = float(parts[lane]) * scale;
            }
        }
    }
}

void attention_rows(const int8_t q[sanm_max_rows][head_width],
                    const int8_t k[sanm_max_rows][head_width],
                    const int8_t v[sanm_max_rows][head_width], float* output,
                    unsigned rows, unsigned valid, unsigned first_channel,
                    float score_scale, float value_scale) {
#pragma HLS DATAFLOW
    hls::stream<float> scores;
    hls::stream<uint16_t> probabilities;
#pragma HLS STREAM variable=scores depth=384
#pragma HLS STREAM variable=probabilities depth=384
#ifdef SANM_FLAT_SCORE_PIPELINE
    hls::stream<int32_t> dots;
#pragma HLS STREAM variable=dots depth=8
    attention_dots(q, k, rows, valid, dots);
    scale_attention_dots(rows * valid, score_scale, dots, scores);
#else
    attention_scores(q, k, rows, valid, score_scale, scores);
#endif
    attention_probability(rows, valid, scores, probabilities);
    attention_values(v, output, rows, valid, first_channel, value_scale, probabilities);
}
#endif

void context_branch(const float* qkv, float* output, unsigned rows, unsigned valid) {
#pragma HLS INLINE off
#pragma HLS ALLOCATION function instances=load_head limit=1
    int8_t q[sanm_max_rows][head_width];
    int8_t k[sanm_max_rows][head_width];
    int8_t v[sanm_max_rows][head_width];
#pragma HLS BIND_STORAGE variable=q type=ram_1p impl=bram
#pragma HLS BIND_STORAGE variable=k type=ram_1p impl=bram
#pragma HLS BIND_STORAGE variable=v type=ram_1p impl=bram
#ifdef SANM_ATTENTION_WIDE
#pragma HLS ARRAY_PARTITION variable=q cyclic factor=16 dim=2
#pragma HLS ARRAY_PARTITION variable=k cyclic factor=16 dim=2
#pragma HLS ARRAY_PARTITION variable=v cyclic factor=16 dim=2
#else
#pragma HLS ARRAY_PARTITION variable=q cyclic factor=8 dim=2
#pragma HLS ARRAY_PARTITION variable=k cyclic factor=8 dim=2
#pragma HLS ARRAY_PARTITION variable=v cyclic factor=8 dim=2
#endif
    for (unsigned h = 0; h < 4; ++h) {
        const unsigned start = h * head_width;
        const float qs = load_head(qkv, q, rows, start);
        const float ks = load_head(qkv, k, rows, channels + start);
        const float vs = load_head(qkv, v, rows, 2 * channels + start);
        const float dot_scale = (qs * ks) * root_head_scale;
#ifdef SANM_ATTENTION_STREAM
        attention_rows(q, k, v, output, rows, valid, start, dot_scale, vs * inverse_probability);
#else
        for (unsigned r = 0; r < rows; ++r) {
            float scores[sanm_max_rows];
            uint16_t probability[sanm_max_rows];
            float largest = 0;
            for (unsigned j = 0; j < valid; ++j) {
                int32_t parts[8] = {};
#pragma HLS ARRAY_PARTITION variable=parts complete
                SCORE: for (unsigned c = 0; c < head_width; c += 8) {
#pragma HLS PIPELINE II=1
                    for (unsigned lane = 0; lane < 8; ++lane) {
#pragma HLS UNROLL
                        parts[lane] += int16_t(q[r][c+lane]) * k[j][c+lane];
                    }
                }
                int32_t dot = 0;
                for (unsigned lane = 0; lane < 8; ++lane)
                    dot += parts[lane];
                const float value = float(dot) * dot_scale;
                scores[j] = value;
                largest = j == 0 ? value : maximum(largest, value);
            }
#ifdef SANM_INTERLEAVE_REDUCTIONS
            float probability_terms[reduction_lanes] = {};
#pragma HLS ARRAY_PARTITION variable=probability_terms complete
#else
            float sum = 0;
#endif
            SOFTMAX_EXP: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
#ifdef SANM_INTERLEAVE_REDUCTIONS
#pragma HLS DEPENDENCE variable=probability_terms inter true distance=16
#endif
                scores[j] = std::exp(scores[j] - largest);
#ifdef SANM_INTERLEAVE_REDUCTIONS
                probability_terms[j % reduction_lanes] += scores[j];
#else
                sum += scores[j];
#endif
            }
#ifdef SANM_INTERLEAVE_REDUCTIONS
            const float sum = reduce_lanes(probability_terms);
#endif
            const float factor = 32768.0f / sum;
            SOFTMAX_CODES: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
                probability[j] = uint16_t(round_even(scores[j] * factor));
            }
            for (unsigned c = 0; c < head_width; c += 8) {
                int32_t parts[8] = {};
#pragma HLS ARRAY_PARTITION variable=parts complete
                VALUE_DOT: for (unsigned j = 0; j < valid; ++j) {
#pragma HLS PIPELINE II=1
                    const int32_t code = probability[j];
                    for (unsigned lane = 0; lane < 8; ++lane) {
#pragma HLS UNROLL
                        parts[lane] += code * v[j][c+lane];
                    }
                }
                for (unsigned lane = 0; lane < 8; ++lane)
                    output[r * channels + start + c + lane] = float(parts[lane]) * (vs * inverse_probability);
            }
        }
#endif
    }
}

#ifdef SANM_BLOCKED_FILTER
void filter_local(const float signal[sanm_max_rows], float wave_max, const float* weights,
                  float result[sanm_max_rows], unsigned rows, unsigned valid) {
#pragma HLS INLINE off
    float wt[taps];
    int8_t coeff[taps];
    int8_t code[sanm_max_rows + taps - 1];
    int8_t window[taps] = {};
#pragma HLS ARRAY_PARTITION variable=coeff complete
#pragma HLS ARRAY_PARTITION variable=window complete
    float weight_max = 0;
    FILTER_TAPS: for (unsigned t = 0; t < taps; ++t) {
#pragma HLS PIPELINE II=1
        wt[t] = weights[t];
        weight_max = maximum(weight_max, std::fabs(wt[t]));
    }
    const float ss = wave_max == 0 ? 1.0f : wave_max / 127.0f;
    const float ws = weight_max == 0 ? 1.0f : weight_max / 127.0f;
    const float is = 1.0f / ss;
    const float iw = 1.0f / ws;
    const float restored_scale = ss * ws;
    FILTER_CODES: for (unsigned t = 0; t < taps; ++t) {
#pragma HLS PIPELINE II=1
        coeff[t] = signed_quantize(wt[t], iw);
    }
    FILTER_INPUT: for (unsigned r = 0; r < valid + taps - 1; ++r) {
#pragma HLS PIPELINE II=1
        code[r] = r >= 5 && r - 5 < valid ? signed_quantize(signal[r - 5], is) : 0;
    }
    for (unsigned t = 1; t < taps; ++t)
        window[t] = code[t - 1];
    FILTER_WINDOW: for (unsigned r = 0; r < rows; ++r) {
#pragma HLS PIPELINE II=1
        float value = 0;
        if (r < valid) {
            for (unsigned t = 0; t + 1 < taps; ++t) {
#pragma HLS UNROLL
                window[t] = window[t + 1];
            }
            window[taps - 1] = code[r + taps - 1];
            int32_t dot = 0;
            for (unsigned t = 0; t < taps; ++t) {
#pragma HLS UNROLL
                dot += int16_t(window[t]) * coeff[t];
            }
            value = float(dot) * restored_scale + signal[r];
        }
        result[r] = value;
    }
}
#endif

void filter_branch(const float* values, const float* filter, float* output,
                   unsigned rows, unsigned valid, unsigned stride) {
#pragma HLS INLINE off
#ifdef SANM_BLOCKED_FILTER
    constexpr unsigned block = 8;
    float signal[block][sanm_max_rows];
    float filtered[block][sanm_max_rows];
#pragma HLS BIND_STORAGE variable=signal type=ram_1p impl=bram
#pragma HLS BIND_STORAGE variable=filtered type=ram_1p impl=bram
    for (unsigned c = 0; c < channels; c += block) {
        float maxima[block] = {};
#pragma HLS ARRAY_PARTITION variable=maxima complete
        for (unsigned r = 0; r < valid; ++r) {
            LOAD_BLOCK: for (unsigned i = 0; i < block; ++i) {
#pragma HLS PIPELINE II=1
                const float value = values[r * stride + c + i];
                signal[i][r] = value;
                maxima[i] = maximum(maxima[i], std::fabs(value));
            }
        }
        for (unsigned i = 0; i < block; ++i)
            filter_local(signal[i], maxima[i], filter + (c + i) * taps, filtered[i], rows, valid);
        for (unsigned r = 0; r < rows; ++r) {
            WRITE_BLOCK: for (unsigned i = 0; i < block; ++i) {
#pragma HLS PIPELINE II=1
                output[r * channels + c + i] = filtered[i][r];
            }
        }
    }
#else
    for (unsigned c = 0; c < channels; ++c) {
        float signal[sanm_max_rows];
        int8_t code[sanm_max_rows + taps - 1];
        float local_taps[taps];
        int8_t coefficients[taps];
#pragma HLS ARRAY_PARTITION variable=coefficients complete
        float wave_max = 0;
        float weight_max = 0;
        FILTER_RANGE: for (unsigned r = 0; r < valid; ++r) {
#pragma HLS PIPELINE II=1
            const float value = values[r * stride + c];
            signal[r] = value;
            wave_max = maximum(wave_max, std::fabs(value));
        }
        for (unsigned t = 0; t < taps; ++t) {
#pragma HLS PIPELINE II=1
            const float w = filter[c * taps + t];
            local_taps[t] = w;
            weight_max = maximum(weight_max, std::fabs(w));
        }
        const float ss = wave_max == 0 ? 1.0f : wave_max / 127.0f;
        const float ws = weight_max == 0 ? 1.0f : weight_max / 127.0f;
        const float is = 1.0f / ss;
        const float iw = 1.0f / ws;
        for (unsigned t = 0; t < taps; ++t) {
#pragma HLS PIPELINE II=1
            coefficients[t] = signed_quantize(local_taps[t], iw);
        }
        for (unsigned r = 0; r < valid + taps - 1; ++r) {
#pragma HLS PIPELINE II=1
            code[r] = r >= 5 && r - 5 < valid ? signed_quantize(signal[r - 5], is) : 0;
        }
        // A single new sample advances the 11-tap window.
        int8_t window[taps] = {};
#pragma HLS ARRAY_PARTITION variable=window complete
        for (unsigned t = 1; t < taps; ++t)
            window[t] = code[t - 1];
        FILTER_WINDOW: for (unsigned r = 0; r < rows; ++r) {
#pragma HLS PIPELINE II=1
            if (r >= valid) {
                output[r * channels + c] = 0;
                continue;
            }
            int32_t dot = 0;
            for (unsigned t = 0; t + 1 < taps; ++t) {
#pragma HLS UNROLL
                window[t] = window[t+1];
            }
            window[taps-1] = code[r+taps-1];
            for (unsigned t = 0; t < taps; ++t) {
#pragma HLS UNROLL
                dot += int16_t(window[t]) * coefficients[t];
            }
            output[r * channels + c] = float(dot) * (ss * ws) + signal[r];
        }
    }
#endif
}

#ifdef SANM_PARALLEL_BRANCHES
void attention_and_filter(const float* qkv, float* context,
                          const float* v, const float* taps_data, float* filtered,
                          unsigned rows, unsigned valid) {
#pragma HLS DATAFLOW
    context_branch(qkv, context, rows, valid);
    filter_branch(v, taps_data, filtered, rows, valid, channels);
}
#endif
}

extern "C" unsigned sanm_layer(
    const float* input, float* output, const SanmWeightWord* weights,
    const int32_t* weight_sums, const float* parameters, float* workspace,
#ifdef SANM_PARALLEL_BRANCHES
    float* branch_workspace,
#endif
    uint32_t* packed, int32_t* accumulator, unsigned rows,
    unsigned valid_rows, unsigned input_width) {
#pragma HLS INTERFACE m_axi port=input bundle=activations depth=107520 max_read_burst_length=64
#pragma HLS INTERFACE m_axi port=output bundle=activations depth=98304 max_write_burst_length=64
#pragma HLS INTERFACE m_axi port=weights bundle=weights depth=201216 max_read_burst_length=64 num_read_outstanding=4
#pragma HLS INTERFACE m_axi port=parameters bundle=parameters depth=12394 max_read_burst_length=64
#pragma HLS INTERFACE m_axi port=weight_sums bundle=parameters depth=4608 max_read_burst_length=64
#pragma HLS INTERFACE m_axi port=workspace bundle=workspace depth=884736 max_read_burst_length=64 max_write_burst_length=64
#ifdef SANM_PARALLEL_BRANCHES
#pragma HLS INTERFACE m_axi port=branch_workspace bundle=filter_work depth=196608 max_read_burst_length=64 max_write_burst_length=64
#endif
#pragma HLS INTERFACE m_axi port=packed bundle=packed depth=98304 max_read_burst_length=64 max_write_burst_length=64
#pragma HLS INTERFACE m_axi port=accumulator bundle=accumulator depth=393216 max_read_burst_length=64 max_write_burst_length=64
#pragma HLS INTERFACE s_axilite port=rows bundle=control
#pragma HLS INTERFACE s_axilite port=valid_rows bundle=control
#pragma HLS INTERFACE s_axilite port=input_width bundle=control
#pragma HLS INTERFACE s_axilite port=return bundle=control
#pragma HLS ALLOCATION function instances=project limit=1
#pragma HLS ALLOCATION function instances=normalize limit=1
    if (rows == 0 || rows > sanm_max_rows || valid_rows == 0 || valid_rows > rows ||
        (input_width != channels && input_width != 560))
        return 1;
    float* a = workspace;
    float* b = workspace + sanm_workspace_plane;
    float* residual = workspace + 2 * sanm_workspace_plane;
    const float* norm1 = parameters + 10;
    const float* norm2 = norm1 + 2 * input_width;
    const float* biases = norm2 + 2 * channels;
    const float* filter = biases + qkv_width + channels + ff_width + channels;
    const unsigned o = input_width * qkv_width / 16;
    const unsigned e = o + channels * channels / 16;
    const unsigned c = e + channels * ff_width / 16;
#ifdef SANM_PARALLEL_BRANCHES
    float* const filtered = branch_workspace + sanm_residual_words;
#define SANM_MIRROR_ARGUMENT , branch_workspace
#else
    float* const filtered = residual;
#define SANM_MIRROR_ARGUMENT
#endif

    normalize(input, b, norm1, norm1 + input_width, parameters[8], rows, input_width);
    project(b, a, packed, accumulator, weights, weight_sums, biases,
            parameters[0], unsigned(parameters[4]), false, rows, input_width, qkv_width
            SANM_MIRROR_ARGUMENT);
#ifdef SANM_PARALLEL_BRANCHES
    attention_and_filter(a, b, branch_workspace, filter, filtered, rows, valid_rows);
#else
    context_branch(a, b, rows, valid_rows);
    filter_branch(a + 2 * channels, filter, filtered, rows, valid_rows, qkv_width);
#endif
    project(b, a, packed, accumulator, weights + o, weight_sums + qkv_width,
            biases + qkv_width, parameters[1], unsigned(parameters[5]), false,
            rows, channels, channels SANM_MIRROR_ARGUMENT);
    ATTENTION_RESIDUAL: for (unsigned i = 0; i < rows * channels; ++i) {
#pragma HLS PIPELINE II=1
        const float attention = a[i] + filtered[i];
        residual[i] = input_width == channels ? input[i] + attention : attention;
    }
    normalize(residual, b, norm2, norm2 + channels, parameters[9], rows, channels);
    project(b, a, packed, accumulator, weights + e, weight_sums + qkv_width + channels,
            biases + qkv_width + channels, parameters[2], unsigned(parameters[6]), true,
            rows, channels, ff_width SANM_MIRROR_ARGUMENT);
    project(a, b, packed, accumulator, weights + c, weight_sums + qkv_width + channels + ff_width,
            biases + qkv_width + channels + ff_width, parameters[3], unsigned(parameters[7]), false,
            rows, ff_width, channels SANM_MIRROR_ARGUMENT);
#undef SANM_MIRROR_ARGUMENT
    FF_RESIDUAL: for (unsigned i = 0; i < rows * channels; ++i) {
#pragma HLS PIPELINE II=1
        output[i] = residual[i] + b[i];
    }
    return 0;
}
