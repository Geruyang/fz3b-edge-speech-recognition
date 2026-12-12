#ifndef SANM_FAST_GREEDY_H
#define SANM_FAST_GREEDY_H

#include <arm_neon.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static unsigned greedy_winner(const float *projection, const float *bias, unsigned classes) {
    float best = bias[0] + projection[0];
    if (isnan(best)) return 0;  /* std::max_element keeps its first element here. */
    float32x4_t values_a = vdupq_n_f32(best), values_b = values_a;
    uint32x4_t ids_a = vdupq_n_u32(0), ids_b = ids_a;
    const uint32_t initial_ids[4] = {0, 1, 2, 3};
    uint32x4_t indices = vld1q_u32(initial_ids);
    const uint32x4_t index_step = vdupq_n_u32(8), offset = vdupq_n_u32(4);
    unsigned i = 0;
    for (; i + 8 <= classes; i += 8) {
        const float32x4_t logits_a = vaddq_f32(vld1q_f32(bias + i), vld1q_f32(projection + i));
        const float32x4_t logits_b = vaddq_f32(vld1q_f32(bias + i + 4), vld1q_f32(projection + i + 4));
        const uint32x4_t replace_a = vcgtq_f32(logits_a, values_a);
        const uint32x4_t replace_b = vcgtq_f32(logits_b, values_b);
        values_a = vbslq_f32(replace_a, logits_a, values_a);
        values_b = vbslq_f32(replace_b, logits_b, values_b);
        ids_a = vbslq_u32(replace_a, indices, ids_a);
        ids_b = vbslq_u32(replace_b, vaddq_u32(indices, offset), ids_b);
        indices = vaddq_u32(indices, index_step);
    }
    float finalists[8];
    uint32_t candidates[8];
    vst1q_f32(finalists, values_a);
    vst1q_f32(finalists + 4, values_b);
    vst1q_u32(candidates, ids_a);
    vst1q_u32(candidates + 4, ids_b);
    unsigned winner = 0;
    for (unsigned lane = 0; lane < 8; ++lane) {
        if (finalists[lane] > best || (finalists[lane] == best && candidates[lane] < winner)) {
            best = finalists[lane];
            winner = candidates[lane];
        }
    }
    for (; i < classes; ++i) {
        const float value = bias[i] + projection[i];
        if (value > best) {
            best = value;
            winner = i;
        }
    }
    return winner;
}

static void greedy_json_chars(FILE *out, const char *text) {
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p) {
        if (*p == '\\' || *p == '"') fprintf(out, "\\%c", *p);
        else if (*p < 0x20) fprintf(out, "\\u%04x", *p);
        else fputc(*p, out);
    }
}

static void greedy_string(FILE *out, const char *text) {
    fputc('"', out);
    greedy_json_chars(out, text);
    fputc('"', out);
}

/* Fixed SenseVoice vocab and CTC metadata. No FST or hotwords on this path. */
static char *greedy_result(char *const *table, const uint32_t *winners, unsigned frames) {
    uint32_t ids[192];
    unsigned timestamps[192];
    unsigned used = 0;
    uint32_t previous = UINT32_MAX;
    if (frames == 0 || frames > 192) return NULL;
    for (unsigned i = 0; i < frames; ++i) {
        unsigned token = winners[i];
        if (token && token != previous) {
            ids[used] = token;
            timestamps[used++] = i;
        }
        previous = token;
    }
    char *json = NULL;
    size_t bytes = 0;
    FILE *out = open_memstream(&json, &bytes);
    if (!out) return NULL;
    fputs("{\"lang\": ", out);
    greedy_string(out, used >= 3 ? table[ids[0]] : "");
    fputs(", \"emotion\": ", out);
    greedy_string(out, used >= 3 ? table[ids[1]] : "");
    fputs(", \"event\": ", out);
    greedy_string(out, used >= 3 ? table[ids[2]] : "");
    fputs(", \"text\": \"", out);
    for (unsigned i = 4; i < used; ++i)
        greedy_json_chars(out, table[ids[i]]);
    fputs("\", \"timestamps\": [", out);
    const float frame_seconds = 0.06f;
    for (unsigned i = 4; i < used; ++i) {
        if (i != 4) fputs(", ", out);
        fprintf(out, "%.2f", frame_seconds * (float)(timestamps[i] - 4));
    }
    fputs("], \"tokens\": [", out);
    for (unsigned i = 4; i < used; ++i) {
        if (i != 4) fputs(", ", out);
        greedy_string(out, table[ids[i]]);
    }
    fputs("], \"words\": []}", out);
    if (fclose(out) != 0) {
        free(json);
        return NULL;
    }
    return json;
}

static int greedy_vocab(const char *path, char **tokens, unsigned vocabulary) {
    FILE *file = fopen(path, "rb");
    if (!file) return -1;
    char *line = NULL;
    size_t capacity = 0;
    unsigned count = 0;
    int error = 0;
    while (getline(&line, &capacity, file) >= 0) {
        size_t len = strlen(line);
        while (len && (line[len - 1] == '\n' || line[len - 1] == '\r')) line[--len] = 0;
        char *split = strrchr(line, ' ');
        if (!split || split == line) { error = 1; break; }
        *split++ = 0;
        char *end;
        unsigned long id = strtoul(split, &end, 10);
        if (end == split || *end || id >= vocabulary || tokens[id]) { error = 1; break; }
        if (strncmp(line, "\xe2\x96\x81", 3) == 0) {
            line[2] = ' ';
            tokens[id] = strdup(line + 2);
        } else tokens[id] = strdup(line);
        if (!tokens[id]) { error = 1; break; }
        ++count;
    }
    if (ferror(file)) error = 1;
    fclose(file);
    free(line);
    return !error && count == vocabulary ? 0 : -1;
}

#endif
