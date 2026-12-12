/* In-memory mono 16 kHz PCM16 RIFF/WAVE reader for the framed benchmark. */
#ifndef SANM_PROFILE_PCM16_H
#define SANM_PROFILE_PCM16_H

#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

static uint16_t read_le16(const unsigned char *p) {
    return (uint16_t)((uint16_t)p[0] | (uint16_t)p[1] << 8);
}

static uint32_t read_le32(const unsigned char *p) {
    return (uint32_t)read_le16(p) | (uint32_t)read_le16(p + 2) << 16;
}

static int mono_pcm16(const unsigned char *fmt, uint32_t size) {
    static const unsigned char pcm_guid[] = {1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113};
    if (size < 16 || read_le16(fmt + 2) != 1 || read_le32(fmt + 4) != 16000 ||
        read_le32(fmt + 8) != 32000 || read_le16(fmt + 12) != 2 || read_le16(fmt + 14) != 16)
        return 0;
    const unsigned encoding = read_le16(fmt);
    return encoding == 1 || (encoding == 65534 && size >= 40 && read_le16(fmt + 16) >= 22 &&
                              read_le16(fmt + 18) == 16 && memcmp(fmt + 24, pcm_guid, sizeof(pcm_guid)) == 0);
}

static float *decode_pcm16(const unsigned char *bytes, size_t size, int32_t *samples) {
    if (size < 12 || memcmp(bytes, "RIFF", 4) || memcmp(bytes + 8, "WAVE", 4) ||
        read_le32(bytes + 4) != size - 8)
        return NULL;
    const unsigned char *pcm = NULL;
    uint32_t pcm_size = 0;
    int found_fmt = 0;
    size_t offset = 12;
    while (size - offset >= 8) {
        const unsigned char *header = bytes + offset;
        const unsigned char *chunk = header + 8;
        const uint32_t chunk_size = read_le32(header + 4);
        offset += 8;
        if (chunk_size > size - offset) return NULL;
        if (memcmp(header, "fmt ", 4) == 0) {
            if (found_fmt || !mono_pcm16(chunk, chunk_size)) return NULL;
            found_fmt = 1;
        } else if (memcmp(header, "data", 4) == 0) {
            if (pcm || !chunk_size || chunk_size % 2) return NULL;
            pcm = chunk;
            pcm_size = chunk_size;
        }
        offset += chunk_size;
        if (chunk_size % 2 && offset < size) ++offset;
    }
    if (offset != size || !found_fmt || !pcm)
        return NULL;
#if SIZE_MAX < UINT64_MAX
    if (pcm_size / 2 > SIZE_MAX / sizeof(float)) return NULL;
#endif
    *samples = (int32_t)(pcm_size / 2);
    float *out = malloc((size_t)*samples * sizeof(*out));
    if (!out) return NULL;
    for (int32_t i = 0; i < *samples; ++i) {
        const int32_t code = read_le16(pcm + (size_t)i * 2);
        const int32_t signed_value = code >= 32768 ? code - 65536 : code;
        out[i] = (float)signed_value / 32768.0f;
    }
    return out;
}

#endif
