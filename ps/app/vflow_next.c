/* Run the frozen sherpa front/back ends with the original ORT graph or SANM cuts. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "onnxruntime_c_api.h"
#include "pcm16.h"
#include "tail_bias.h"
#include "greedy.h"
#include <sys/ioctl.h>
#include "hardware/candidates/sensevoice_sanm/native_rtl/metrics/sanm_metrics.h"
_Static_assert(sizeof(struct sanm_metrics) == 144, "SANM_METRICS layout");
#include "sherpa_c_api.h"
#include "board/pl/sensevoice_sanm/sanm_device.h"
#include "sanm_asset_identity.h"
#include "sanm_interface.h"

#define PREFIX_TENSOR "/encoder/embed/Add_1_output_0"
#define FRAME_MASK "/encoder/Unsqueeze_1_output_0"
#define ATTENTION_MASK "/encoder/encoders0.0/self_attn/Equal_output_0"
#define MID_INPUT "/encoder/encoders.48/Add_1_output_0"
#define MID_OUTPUT "/encoder/after_norm/Add_1_output_0"
#define FIXED_WAV_BYTES 321744

enum Backend { ORIGINAL, NATIVE, PL };

struct Bank {
    const void *mapping;
    size_t size;
    size_t sum_offset;
    size_t param_offset;
};

struct Request {
    unsigned rows, valid, layers, fell_back;
    double model_begin, model_end, prefix_wall, mid_wall, tail_wall, mid_copy_wall;
    double receive_wall, receive_write_wall, tail_bias_wall, greedy_wall;
    __u64 chain, begin_copy_ns, final_copy_ns, boundary_read_ns, boundary_write_ns;
    struct sanm_run runs[SANM_LAYER_COUNT];
    double layer_wall[SANM_LAYER_COUNT];
};

unsigned sensevoice_native_layer(const float *input, float *output, const void *weights,
                                 const int32_t *sums, const float *params, unsigned rows,
                                 unsigned valid, unsigned width);

static const OrtApiBase *runtime_base;
static const OrtApi *ort;
static OrtApi intercepted;
static const OrtEnv *ort_env;
static OrtSession *interface, *prefix, *mid, *tail, *fallback;
static OrtMemoryInfo *memory;
static struct Bank banks[SANM_LAYER_COUNT];
static struct Request request;
static struct sanm_info pl_info;
static const char *package, *model_path, *trace;
static enum Backend backend;
static unsigned limit, request_id, threads, tail_threads, run_calls, create_calls;
static unsigned no_spin, measure_request_usage, inplace_tail, bound_norm;
static unsigned trace_metrics, fast_greedy, replay_rows;
static unsigned serve_wav, brief;
static const char *ort_profile;
static const char *save_optimized;
static unsigned preoptimized;
static OrtSession *profile_session;
static const char *replay_path;
static char *greedy_tokens[CTC_CLASSES];
static uint32_t greedy_winners[SANM_MAX_ROWS];
static float replay_tensor[SANM_MAX_ROWS * SANM_WIDTH], blank_logits[SANM_MAX_ROWS];
static struct ctc_bias_pool bias_pool;
static int pl_fd = -1;
static float output_a[SANM_MAX_ROWS * SANM_WIDTH];
static float output_b[SANM_MAX_ROWS * SANM_WIDTH];

static double now(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) != 0) abort();
    return (double)t.tv_sec + (double)t.tv_nsec * 1e-9;
}

static void die(const char *message) {
    fprintf(stderr, "%s\n", message);
    exit(3);
}

static void checked(OrtStatus *status) {
    if (!status) return;
    fprintf(stderr, "ORT %s: %s\n", runtime_base->GetVersionString(), ort->GetErrorMessage(status));
    ort->ReleaseStatus(status);
    exit(4);
}

static void device_checked(int error, const char *stage, unsigned layer) {
    if (error == 0) return;
    const struct sanm_run *receipt = &request.runs[layer];
    fprintf(stderr, "PL %s failed at layer %u chain=%" PRIu64 " sequence=%u status=%u "
                    "result=%d drained_ns=%" PRIu64 ": %s\n",
            stage, layer, (uint64_t)request.chain, receipt->sequence, receipt->status,
            receipt->result, (uint64_t)receipt->drained_ns, strerror(-error));
    exit(5);
}

static void path_at(char path[PATH_MAX], const char *dir, const char *file) {
    const int written = snprintf(path, PATH_MAX, "%s/%s", dir, file);
    if (written < 0 || written >= PATH_MAX) die("path exceeds PATH_MAX");
}

static void trace_buffer(const char *role, unsigned layer, const void *data, size_t length) {
    if (!trace) return;
    char file[128], path[PATH_MAX];
    snprintf(file, sizeof(file), "request-%02u-layer-%02u-%s.bin", request_id, layer, role);
    path_at(path, trace, file);
    FILE *out = fopen(path, "wbx");
    if (!out || fwrite(data, 1, length, out) != length || fclose(out) != 0) die("trace write failed");
}

static void shape(const OrtValue *value, enum ONNXTensorElementDataType dtype, size_t rank, int64_t *dims) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    size_t observed_rank = 0;
    enum ONNXTensorElementDataType observed_type;
    checked(ort->GetTensorTypeAndShape(value, &info));
    checked(ort->GetDimensionsCount(info, &observed_rank));
    checked(ort->GetTensorElementType(info, &observed_type));
    if (observed_rank != rank || observed_type != dtype) die("unexpected ORT tensor rank or type");
    checked(ort->GetDimensions(info, dims, rank));
    ort->ReleaseTensorTypeAndShapeInfo(info);
}

static void *data(const OrtValue *value) {
    void *result = NULL;
    checked(ort->GetTensorMutableData((OrtValue *)value, &result));
    return result;
}

static OrtValue *as_tensor(float *source, unsigned rows) {
    OrtValue *value = NULL;
    const int64_t dims[] = {1, rows, SANM_WIDTH};
    checked(ort->CreateTensorWithDataAsOrtValue(memory, source, rows * SANM_WIDTH * sizeof(float),
                                                dims, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &value));
    return value;
}

static void stop_spinning(OrtSessionOptions *options) {
    checked(ort->AddSessionConfigEntry(options, "session.intra_op.allow_spinning", "0"));
    checked(ort->AddSessionConfigEntry(options, "session.inter_op.allow_spinning", "0"));
}

static OrtSession *open_session(const char *path, unsigned workers) {
    OrtSessionOptions *opts = NULL;
    OrtSession *session = NULL;
    checked(ort->CreateSessionOptions(&opts));
    checked(ort->SetIntraOpNumThreads(opts, (int)workers));
    if (no_spin) stop_spinning(opts);
    checked(ort->CreateSession(ort_env, path, opts, &session));
    ort->ReleaseSessionOptions(opts);
    return session;
}

static OrtSession *open_partition(const char *name, unsigned workers) {
    char path[PATH_MAX];
    path_at(path, package, name);
    return open_session(path, workers);
}

static void map_native_banks(void) {
    for (unsigned i = 0; i < limit; ++i) {
        struct Bank *bank = &banks[i];
        char name[64], path[PATH_MAX];
        snprintf(name, sizeof(name), "layer-%02u.bin", i);
        path_at(path, package, name);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        struct stat meta;
        if (fd < 0 || fstat(fd, &meta) != 0 || !S_ISREG(meta.st_mode)) die("SANM bank unavailable");
        bank->sum_offset = sanm_asset_layout[i].sums;
        bank->param_offset = sanm_asset_layout[i].params;
        bank->size = sanm_asset_layout[i].bytes;
        if (meta.st_size != (off_t)bank->size) die("SANM bank length mismatch");
        bank->mapping = mmap(NULL, bank->size, PROT_READ, MAP_PRIVATE, fd, 0);
        close(fd);
        if (bank->mapping == MAP_FAILED) die("SANM bank mmap failed");
    }
}

static void save_argmax(const OrtValue *logits) {
    if (!trace) return;
    int64_t dims[3];
    shape(logits, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, dims);
    if (dims[0] != 1 || dims[1] < 1 || dims[1] > 10000 || dims[2] != 25055)
        die("unexpected logits shape for argmax trace");
    uint32_t *ids = malloc((size_t)dims[1] * sizeof(*ids));
    if (!ids) die("argmax allocation failed");
    const float *frame = data(logits);
    for (int64_t i = 0; i < dims[1]; ++i, frame += dims[2]) {
        unsigned best = 0;
        for (unsigned j = 1; j < (unsigned)dims[2]; ++j)
            if (frame[j] > frame[best]) best = j;
        ids[i] = best;
    }
    trace_buffer("argmax-u32le", 70, ids, (size_t)dims[1] * sizeof(*ids));
    free(ids);
}

static unsigned mask_count(const OrtValue *frame_mask, const OrtValue *attention_mask, unsigned rows) {
    int64_t f[3], a[4];
    shape(frame_mask, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, f);
    shape(attention_mask, ONNX_TENSOR_ELEMENT_DATA_TYPE_BOOL, 4, a);
    if (f[0] != 1 || f[1] != 1 || f[2] != rows || a[0] != 1 || a[1] != 1 || a[2] != 1 || a[3] != rows)
        die("bad prefix masks");
    const float *valid = data(frame_mask);
    const uint8_t *invalid = data(attention_mask);
    unsigned length = 0;
    while (length < rows && valid[length] == 1.0f) ++length;
    for (unsigned i = 0; i < rows; ++i)
        if (valid[i] != (float)(i < length) || invalid[i] != (uint8_t)(i >= length))
            return 0;
    return length;
}

static float *normalize_boundary(float *input, unsigned rows) {
    const char *input_names[] = {MID_INPUT};
    const char *output_names[] = {MID_OUTPUT};
    OrtValue *tensor = as_tensor(input, rows);
    float *destination = input == output_a ? output_b : output_a;
    OrtValue *value = bound_norm ? as_tensor(destination, rows) : NULL;
    const double started = now();
    checked(ort->Run(mid, NULL, input_names, (const OrtValue *const *)&tensor, 1, output_names, 1, &value));
    request.mid_wall = now() - started;
    int64_t dims[3];
    shape(value, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, dims);
    if (dims[0] != 1 || dims[1] != rows || dims[2] != SANM_WIDTH) die("mid normalization shape mismatch");
    if (bound_norm) {
        if (data(value) != destination) die("ORT did not use supplied normalization tensor");
    } else {
        const double copying = now();
        memcpy(destination, data(value), rows * SANM_WIDTH * sizeof(float));
        request.mid_copy_wall = now() - copying;
    }
    ort->ReleaseValue(value);
    ort->ReleaseValue(tensor);
    return destination;
}

static float *run_layers(float *input, unsigned rows, unsigned valid) {
    const unsigned length = rows * SANM_WIDTH * sizeof(float);
    if (backend == PL) {
        struct sanm_begin started = {0};
        device_checked(fz_sanm_begin(pl_fd, input, rows, valid, 0, &started), "BEGIN", 0);
        request.chain = started.chain;
        request.begin_copy_ns = started.copy_ns;
        if (trace) trace_buffer("in-f32le", 0, input, rows * SANM_ENTRY_WIDTH * sizeof(float));
    }
    float *current = input;
    for (unsigned i = 0; i < limit; ++i) {
        if (i == SANM_HOST_BOUNDARY) {
            if (backend == PL) {
                current = output_a;
                device_checked(fz_sanm_read(pl_fd, request.chain, current, length, &request.boundary_read_ns),
                               "READ before after_norm", i);
            }
            current = normalize_boundary(current, rows);
            if (backend == PL) {
                device_checked(fz_sanm_replace(pl_fd, request.chain, current, length, &request.boundary_write_ns),
                               "REPLACE after after_norm", i);
                trace_buffer("in-f32le", i, current, length);
            }
        }
        const double started = now();
        if (backend == PL) {
            device_checked(fz_sanm_run(pl_fd, request.chain, i, &request.runs[i]), "RUN", i);
            const struct sanm_run *receipt = &request.runs[i];
            if (receipt->chain != request.chain || receipt->layer != i || receipt->result != 0 ||
                !receipt->sequence || (i && receipt->sequence <= request.runs[i - 1].sequence) ||
                receipt->entered_ns > receipt->started_ns || receipt->started_ns > receipt->irq_ns ||
                receipt->irq_ns > receipt->drained_ns || receipt->drained_ns > receipt->returned_ns)
                die("malformed successful SANM receipt");
        } else {
            float *destination = current == output_a ? output_b : output_a;
            const unsigned width = i ? SANM_WIDTH : SANM_ENTRY_WIDTH;
            const struct Bank *bank = &banks[i];
            const uint8_t *base = bank->mapping;
            trace_buffer("in-f32le", i, current, rows * width * sizeof(float));
            if (sensevoice_native_layer(current, destination, base,
                    (const int32_t *)(base + bank->sum_offset),
                    (const float *)(base + bank->param_offset), rows, valid, width) != 0)
                die("native SANM layer rejected input");
            current = destination;
        }
        request.layer_wall[i] = now() - started;
        ++request.layers;
        if (trace_metrics) {
            const struct sanm_run *receipt = &request.runs[i];
            struct sanm_metrics snapshot = {.chain = receipt->chain, .sequence = receipt->sequence, .layer = i};
            if (ioctl(pl_fd, SANM_METRICS, &snapshot) != 0)
                device_checked(-errno, "METRICS", i);
            if (snapshot.chain != receipt->chain || snapshot.sequence != receipt->sequence ||
                snapshot.layer != i || snapshot.words[0] != SANM_METRICS_MAGIC ||
                snapshot.words[31] != ~SANM_METRICS_MAGIC)
                die("DMA snapshot and successful RUN do not match");
            trace_buffer("dma-metrics", i, &snapshot, sizeof(snapshot));
        }
        if (backend == PL && (trace || i + 1 == limit)) {
            current = output_a;
            device_checked(fz_sanm_read(pl_fd, request.chain, current, length, &request.final_copy_ns),
                           "READ", i);
        }
        trace_buffer("out-f32le", i, current, length);
    }
    return current;
}

#include "pl_ctc.h"

static OrtStatus *open_hybrid(const OrtSessionOptions *opts, OrtSession **session) {
    checked(ort->CreateSessionFromArray(ort_env, sanm_interface_onnx, sizeof(sanm_interface_onnx),
                                       opts, &interface));
    prefix = open_partition("prefix.onnx", threads);
    mid = limit == SANM_LAYER_COUNT ? open_partition("mid.onnx", threads) : NULL;
    const char *file = limit == 1 ? "tail-01.onnx" : limit == 50 ? "tail-50.onnx" : "tail-70.onnx";
    tail = pl_ctc ? open_ctc_prefix(tail_threads) :
                    open_partition((inplace_tail || fast_greedy) ? "tail-70-inplace.onnx" : file, tail_threads);
    checked(ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory));
    *session = interface;
    return NULL;
}

static OrtSessionOptions *without_spin(const OrtSessionOptions *options) {
    OrtSessionOptions *configured = NULL;
    if (no_spin) {
        checked(ort->CloneSessionOptions(options, &configured));
        stop_spinning(configured);
    }
    return configured;
}

static OrtStatus *capture_create(const OrtEnv *env, const char *path, const OrtSessionOptions *opts,
                                 OrtSession **session) {
    ++create_calls;
    ort_env = env;
    OrtSessionOptions *configured = without_spin(opts);
    if (ort_profile) checked(ort->EnableProfiling(configured, ort_profile));
    if (save_optimized) checked(ort->SetOptimizedModelFilePath(configured, save_optimized));
    if (preoptimized) checked(ort->SetSessionGraphOptimizationLevel(configured, ORT_DISABLE_ALL));
    if (configured) opts = configured;
    OrtStatus *status = backend == ORIGINAL ? ort->CreateSession(env, path, opts, session) : open_hybrid(opts, session);
    if (!status && ort_profile) profile_session = *session;
    if (configured) ort->ReleaseSessionOptions(configured);
    return status;
}

static OrtStatus *capture_create_array(const OrtEnv *env, const void *bytes, size_t length,
                                       const OrtSessionOptions *opts, OrtSession **session) {
    ++create_calls;
    ort_env = env;
    OrtSessionOptions *configured = without_spin(opts);
    if (ort_profile) checked(ort->EnableProfiling(configured, ort_profile));
    if (save_optimized) checked(ort->SetOptimizedModelFilePath(configured, save_optimized));
    if (preoptimized) checked(ort->SetSessionGraphOptimizationLevel(configured, ORT_DISABLE_ALL));
    if (configured) opts = configured;
    OrtStatus *status = backend == ORIGINAL ? ort->CreateSessionFromArray(env, bytes, length, opts, session) :
                                            open_hybrid(opts, session);
    if (!status && ort_profile) profile_session = *session;
    if (configured) ort->ReleaseSessionOptions(configured);
    return status;
}

static OrtStatus *capture_run(OrtSession *session, const OrtRunOptions *opts,
                             const char *const *names, const OrtValue *const *input, size_t input_count,
                             const char *const *outputs, size_t output_count, OrtValue **result) {
    if (input_count != 4 || output_count != 1 || strcmp(outputs[0], "logits") ||
        (backend != ORIGINAL && session != interface))
        die("unexpected sherpa SenseVoice ORT call");
    ++run_calls;
    request.model_begin = now();
    if (trace) {
        int64_t dims[3];
        shape(input[0], ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, dims);
        if (dims[0] != 1 || dims[1] <= 0 || dims[1] > 10000 || dims[2] != SANM_ENTRY_WIDTH)
            die("unexpected sherpa frontend dimensions");
        trace_buffer("features-f32le", 70, data(input[0]), (size_t)dims[1] * SANM_ENTRY_WIDTH * sizeof(float));
    }
    if (backend == ORIGINAL) {
        OrtStatus *status = ort->Run(session, opts, names, input, input_count, outputs, output_count, result);
        request.model_end = now();
        if (!status) save_argmax(result[0]);
        return status;
    }
    const char *prefix_outputs[] = {PREFIX_TENSOR, FRAME_MASK, ATTENTION_MASK};
    OrtValue *prefix_values[3] = {0};
    const double prefix_begin = now();
    checked(ort->Run(prefix, opts, names, input, input_count, prefix_outputs, 3, prefix_values));
    request.prefix_wall = now() - prefix_begin;
    int64_t dims[3];
    shape(prefix_values[0], ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, dims);
    if (dims[0] != 1 || dims[1] <= 0 || dims[1] > INT_MAX || dims[2] != SANM_ENTRY_WIDTH)
        die("unsupported prefix shape");
    request.rows = (unsigned)dims[1];
    request.valid = request.rows <= SANM_MAX_ROWS ? mask_count(prefix_values[1], prefix_values[2], request.rows) : 0;
    OrtStatus *status;
    if (!request.valid) {
        if (backend == PL) die("unsupported PL tensor; no accelerator or fallback submitted");
        request.fell_back = 1;
        if (!fallback) fallback = open_session(model_path, threads);
        status = ort->Run(fallback, opts, names, input, input_count, outputs, output_count, result);
    } else {
        if (fast_greedy) {
            int64_t count[1];
            shape(input[1], ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, 1, count);
            if (count[0] != 1 || (int64_t)((int32_t *)data(input[1]))[0] + 4 != request.valid)
                die("fast greedy requires exact SenseVoice frame length");
        }
        if (replay_path && replay_rows != request.rows) die("replay tensor length differs from speech");
        float *last = replay_path ? replay_tensor : run_layers(data(prefix_values[0]), request.rows, request.valid);
        OrtValue *last_tensor = as_tensor(last, request.rows);
        const char *input_for_limit = limit == 1 ? "/encoder/encoders0.0/Add_output_0" :
            limit == 50 ? MID_INPUT : "/encoder/tp_encoders.19/Add_1_output_0";
        const char *tail_names[] = {input_for_limit, FRAME_MASK, ATTENTION_MASK};
        const OrtValue *tail_values[] = {last_tensor, prefix_values[1], prefix_values[2]};
        const double tail_begin = now();
        status = pl_ctc ? run_ctc(opts, tail_names, tail_values) :
                 ort->Run(tail, opts, tail_names, tail_values, limit == SANM_LAYER_COUNT ? 1 : 3,
                          outputs, output_count, result);
        if (inplace_tail && !status) {
            int64_t logits_dims[3];
            shape(result[0], ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, logits_dims);
            if (logits_dims[0] != 1 || logits_dims[1] != request.rows || logits_dims[2] != CTC_CLASSES)
                die("unexpected in-place CTC projection dimensions");
            const double bias_begin = now();
            ctc_bias_run(&bias_pool, data(result[0]), request.rows);
            request.tail_bias_wall = now() - bias_begin;
        }
        request.tail_wall = now() - tail_begin;
        ort->ReleaseValue(last_tensor);
    }
    for (unsigned i = 0; i < 3; ++i) ort->ReleaseValue(prefix_values[i]);
    request.model_end = now();
    if (!status && fast_greedy) {
        if (!pl_ctc) {
            int64_t logits_dims[3];
            shape(result[0], ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 3, logits_dims);
            if (logits_dims[0] != 1 || logits_dims[1] != request.rows || logits_dims[2] != CTC_CLASSES)
                die("unexpected shape of fast greedy projection");
            const float *rows = data(result[0]);
            const double greedy_begin = now();
            for (unsigned row = 0; row < request.rows; ++row)
                greedy_winners[row] = greedy_winner(rows + row * CTC_CLASSES, ctc_bias, CTC_CLASSES);
            request.greedy_wall = now() - greedy_begin;
            ort->ReleaseValue(result[0]);
        }
        trace_buffer("argmax-u32le", 70, greedy_winners, request.rows * sizeof(*greedy_winners));
        result[0] = NULL;
        const int64_t blank_shape[] = {1, request.rows, 1};
        checked(ort->CreateTensorWithDataAsOrtValue(memory, blank_logits, request.rows * sizeof(float),
                  blank_shape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, result));
    } else if (!status) save_argmax(result[0]);
    return status;
}

static const OrtApi *capture_api(uint32_t version) {
    const OrtApi *original = runtime_base->GetApi(version);
    if (!original || version != ORT_API_VERSION) return original;
    ort = original;
    intercepted = *original;
    intercepted.CreateSession = capture_create;
    intercepted.CreateSessionFromArray = capture_create_array;
    intercepted.Run = capture_run;
    return &intercepted;
}

static const char *capture_version(void) { return runtime_base->GetVersionString(); }

const OrtApiBase *OrtGetApiBase(void) {
    static const OrtApiBase proxy = {capture_api, capture_version};
    if (!runtime_base) {
        const OrtApiBase *(*actual)(void) = dlsym(RTLD_NEXT, "OrtGetApiBase");
        if (!actual) die("actual ORT entry point unavailable");
        runtime_base = actual();
        if (strcmp(runtime_base->GetVersionString(), "1.17.1") != 0) die("expected ORT 1.17.1");
    }
    return &proxy;
}

static unsigned number(const char *text, unsigned max) {
    char *end;
    const unsigned long converted = strtoul(text, &end, 10);
    if (end == text || *end || converted > max) die("invalid number");
    return (unsigned)converted;
}

static void from_hex(const char *input, size_t size, uint8_t *output) {
    if (strlen(input) != size * 2) die("bad identity hex length");
    for (size_t i = 0; i < size; ++i) {
        const char *digits = "0123456789abcdef";
        const char *hi = strchr(digits, input[i * 2]);
        const char *lo = strchr(digits, input[i * 2 + 1]);
        if (!hi || !lo) die("bad lowercase hex identity");
        output[i] = (uint8_t)(((hi - digits) << 4) | (lo - digits));
    }
}

static void open_pl(const char *build_id) {
    uint8_t expected[12], model[32], manifest[32];
    if (!build_id) die("PL requires --device-id HEX24");
    from_hex(build_id, sizeof(expected), expected);
    from_hex(SANM_EXPECTED_MODEL_SHA256, sizeof(model), model);
    from_hex(SANM_EXPECTED_MANIFEST_SHA256, sizeof(manifest), manifest);
    pl_fd = fz_sanm_open(NULL);
    if (pl_fd < 0) die("SANM device open failed");
    device_checked(fz_sanm_info(pl_fd, &pl_info), "INFO", 0);
    if (pl_info.abi_version != SANM_ABI_VERSION || pl_info.layers != SANM_LAYER_COUNT ||
        pl_info.max_rows != SANM_MAX_ROWS ||
        (pl_info.flags & (SANM_INFO_READY | SANM_INFO_FAULT)) != SANM_INFO_READY ||
        memcmp(pl_info.model_sha256, model, sizeof(model)) ||
        memcmp(pl_info.bank_manifest_sha256, manifest, sizeof(manifest)) ||
        memcmp(pl_info.build_id, expected, sizeof(expected)))
        die("SANM device identity or readiness mismatch");
}

static void receive_fixture(const char *path) {
    const double waiting = now();
    uint8_t wav[FIXED_WAV_BYTES];
    if (fread(wav, 1, sizeof(wav), stdin) != sizeof(wav)) die("incomplete fixed WAV request");
    const double received = now();
    FILE *file = fopen(path, "wb");
    if (!file || fwrite(wav, 1, sizeof(wav), file) != sizeof(wav) || fclose(file) != 0)
        die("cannot stage received WAV");
    request.receive_wall = received - waiting;
    request.receive_write_wall = now() - received;
}

static unsigned char *receive_framed_wav(uint32_t *byte_count) {
    const double waiting = now();
    unsigned char header[4];
    size_t header_bytes = fread(header, 1, sizeof(header), stdin);
    if (serve_wav && header_bytes == 0 && feof(stdin) && !ferror(stdin)) return NULL;
    if (header_bytes != sizeof(header)) die("incomplete WAV frame header");
    *byte_count = read_le32(header);
    if (*byte_count < 44 || (serve_wav && *byte_count > 1024 * 1024))
        die("invalid WAV frame size");
    unsigned char *bytes = malloc(*byte_count);
    if (!bytes) die("cannot allocate WAV frame");
    if (fread(bytes, 1, *byte_count, stdin) != *byte_count) die("incomplete WAV frame payload");
    request.receive_wall = now() - waiting;
    return bytes;
}

static double cpu_ms(struct timeval before, struct timeval after) {
    return 1000.0 * (after.tv_sec - before.tv_sec) + 0.001 * (after.tv_usec - before.tv_usec);
}

static double read_usage(struct rusage *process, struct rusage *main_thread) {
    const double begin = now();
    if (getrusage(RUSAGE_SELF, process) || getrusage(RUSAGE_THREAD, main_thread))
        die("getrusage failed");
    return now() - begin;
}

static void print_layers(void) {
    for (unsigned i = 0; i < request.layers; ++i) {
        const struct sanm_run *r = &request.runs[i];
        printf("{\"event\":\"layer\",\"request\":%u,\"index\":%u,\"wall_ms\":%.6f",
               request_id, i, request.layer_wall[i] * 1000);
        if (backend == PL)
            printf(",\"chain\":%" PRIu64 ",\"sequence\":%u,\"status\":%u,"
                   "\"entered_ns\":%" PRIu64 ",\"weights_copy_ns\":%" PRIu64 ",\"started_ns\":%" PRIu64
                   ",\"irq_ns\":%" PRIu64 ",\"drained_ns\":%" PRIu64 ",\"returned_ns\":%" PRIu64,
                   (uint64_t)r->chain, r->sequence, r->status, (uint64_t)r->entered_ns,
                   (uint64_t)r->weights_copy_ns, (uint64_t)r->started_ns, (uint64_t)r->irq_ns,
                   (uint64_t)r->drained_ns, (uint64_t)r->returned_ns);
        puts("}");
    }
}

int main(int argc, char **argv) {
    if (argc < 9 || (strcmp(argv[1], "cpu") && strcmp(argv[1], "native") && strcmp(argv[1], "pl"))) {
        fprintf(stderr, "Usage: sensevoice_sanm cpu|native|pl MODEL TOKENS WAV PACKAGE LAYERS THREADS RUNS "
                        "[--stdin|--framed-wav|--serve-wav] [--brief] [--ort-profile PREFIX] [--trace DIR] [--device-id HEX24] [--no-spin] "
                        "[--request-usage] [--tail-threads 1|2|4] [--inplace-tail] [--bound-norm] "
                        "[--trace-metrics] [--pl-ctc] [--fast-greedy] [--replay-tail F32LE]\n");
        return 2;
    }
    backend = !strcmp(argv[1], "cpu") ? ORIGINAL : !strcmp(argv[1], "native") ? NATIVE : PL;
    model_path = argv[2];
    package = argv[5];
    limit = number(argv[6], SANM_LAYER_COUNT);
    threads = number(argv[7], 4);
    const unsigned runs = number(argv[8], 10000);
    if (!threads || !runs || (backend == ORIGINAL && limit) ||
        (backend != ORIGINAL && limit != 1 && limit != 50 && limit != SANM_LAYER_COUNT))
        die("CPU requires zero layers and SANM requires 1, 50, or 70 layers");
    unsigned stdin_mode = 0, framed_mode = 0;
    const char *id = NULL;
    for (int i = 9; i < argc; ++i) {
        if (!strcmp(argv[i], "--stdin")) stdin_mode = 1;
        else if (!strcmp(argv[i], "--framed-wav")) framed_mode = 1;
        else if (!strcmp(argv[i], "--serve-wav") && !serve_wav) serve_wav = 1;
        else if (!strcmp(argv[i], "--brief") && !brief) brief = 1;
        else if (!strcmp(argv[i], "--ort-profile") && !ort_profile && i + 1 < argc)
            ort_profile = argv[++i];
        else if (!strcmp(argv[i], "--save-optimized") && !save_optimized && i + 1 < argc)
            save_optimized = argv[++i];
        else if (!strcmp(argv[i], "--preoptimized-model") && !preoptimized) preoptimized = 1;
        else if (!strcmp(argv[i], "--trace") && i + 1 < argc && !trace) trace = argv[++i];
        else if (!strcmp(argv[i], "--device-id") && i + 1 < argc && !id) id = argv[++i];
        else if (!strcmp(argv[i], "--no-spin") && !no_spin) no_spin = 1;
        else if (!strcmp(argv[i], "--inplace-tail") && !inplace_tail) inplace_tail = 1;
        else if (!strcmp(argv[i], "--bound-norm") && !bound_norm) bound_norm = 1;
        else if (!strcmp(argv[i], "--pl-ctc") && !pl_ctc) pl_ctc = 1;
        else if (!strcmp(argv[i], "--fast-greedy") && !fast_greedy) fast_greedy = 1;
        else if (!strcmp(argv[i], "--replay-tail") && i + 1 < argc && !replay_path) replay_path = argv[++i];
        else if (!strcmp(argv[i], "--trace-metrics") && !trace_metrics) trace_metrics = 1;
        else if (!strcmp(argv[i], "--request-usage") && !measure_request_usage) measure_request_usage = 1;
        else if (!strcmp(argv[i], "--tail-threads") && i + 1 < argc && !tail_threads && backend != ORIGINAL) {
            tail_threads = number(argv[++i], 4);
            if (tail_threads != 1 && tail_threads != 2 && tail_threads != 4) die("invalid tail thread count");
        }
        else die("unknown or duplicate option");
    }
    if ((stdin_mode + framed_mode + serve_wav) > 1)
        die("choose only one WAV receive protocol");
    if (serve_wav) {
        if (trace || trace_metrics || replay_path) die("serve mode cannot write profiling traces");
        framed_mode = 1;
        brief = 1;
    }
    if (brief && trace_metrics) die("brief output would omit the matching layer receipts");
    if (ort_profile && (backend != ORIGINAL || serve_wav || !no_spin))
        die("operator profiling requires a finite non-spinning CPU run");
    if ((save_optimized || preoptimized) && (backend != ORIGINAL || !no_spin ||
        (save_optimized && (preoptimized || ort_profile || serve_wav))))
        die("invalid preoptimized CPU graph options");
    if (!tail_threads) tail_threads = threads;
    setvbuf(stdout, NULL, _IOLBF, 0);
    const double started = now();
    if (pl_ctc) {
        if (backend != PL || limit != SANM_LAYER_COUNT || inplace_tail || replay_path)
            die("PL CTC requires a complete 70-layer PL chain");
        fast_greedy = 1;
        no_spin = 1;
    }
    if (fast_greedy && (backend == ORIGINAL || limit != SANM_LAYER_COUNT || inplace_tail || !no_spin))
        die("fast greedy requires complete partition, no spinning and an independent PS mode");
    if (fast_greedy && greedy_vocab(argv[3], greedy_tokens, CTC_CLASSES)) die("invalid frozen vocabulary");
    if (replay_path) {
        if (backend != NATIVE || limit != SANM_LAYER_COUNT) die("replay is CPU-only with the complete partition");
        FILE *source = fopen(replay_path, "rb");
        struct stat info;
        const size_t row_bytes = SANM_WIDTH * sizeof(float);
        if (!source || fstat(fileno(source), &info) != 0 || !S_ISREG(info.st_mode) ||
            info.st_size <= 0 || info.st_size > (off_t)sizeof(replay_tensor) || info.st_size % row_bytes ||
            fread(replay_tensor, 1, info.st_size, source) != (size_t)info.st_size || fclose(source))
            die("invalid frozen replay tensor");
        replay_rows = info.st_size / row_bytes;
    } else if (backend == NATIVE) map_native_banks();
    if ((inplace_tail || bound_norm) && (backend == ORIGINAL || limit != SANM_LAYER_COUNT))
        die("PS experiments require a complete 70-layer partition");
    if (inplace_tail && !no_spin) die("in-place tail requires ORT workers to stop spinning");
    if (trace_metrics && (backend != PL || !trace || limit != SANM_LAYER_COUNT || runs != 1))
        die("SANM_METRICS is restricted to a single full PL trace");
    if (backend == PL) open_pl(id);
    if (pl_ctc && !(pl_info.flags & SANM_INFO_CTC)) die("SANM_CTC unavailable on this device");
    if (inplace_tail) ctc_bias_start(&bias_pool, tail_threads);
    const double banks_ready = now();
    SherpaOnnxOfflineRecognizerConfig config = {0};
    config.feat_config.sample_rate = 16000;
    config.feat_config.feature_dim = 80;
    char hybrid_model[PATH_MAX];
    if (backend != ORIGINAL) path_at(hybrid_model, package, "prefix.onnx");
    config.model_config.sense_voice.model = backend == ORIGINAL ? model_path : hybrid_model;
    config.model_config.sense_voice.language = "auto";
    config.model_config.sense_voice.use_itn = 1;
    config.model_config.tokens = argv[3];
    config.model_config.provider = "cpu";
    config.model_config.num_threads = (int)threads;
    config.decoding_method = "greedy_search";
    const SherpaOnnxOfflineRecognizer *recognizer = SherpaOnnxCreateOfflineRecognizer(&config);
    if (!recognizer || create_calls != 1) {
        fprintf(stderr, "sherpa recognizer or ORT hook unavailable (observed session creations: %u)\n", create_calls);
        return 3;
    }
    printf("{\"event\":\"ready\",\"backend\":\"%s\",\"ort\":\"%s\",\"threads\":%u,"
           "\"layers\":%u,\"device_flags\":%u,\"tail_threads\":%u,\"no_spin\":%u,\"request_usage\":%u,"
           "\"serve_wav\":%u,\"framed_wav\":%u,\"inplace_tail\":%u,\"bound_norm\":%u,\"trace_metrics\":%u,"
           "%s\"fast_greedy\":%u,\"replay_rows\":%u,\"bank_prepare_ms\":%.3f,\"recognizer_load_ms\":%.3f}\n",
           argv[1], capture_version(), threads, limit, pl_info.flags, tail_threads, no_spin, measure_request_usage, serve_wav, framed_mode, inplace_tail, bound_norm, trace_metrics,
           pl_ctc ? "\"pl_ctc\":true," : "", fast_greedy, replay_rows, 1000 * (banks_ready - started),
           1000 * (now() - banks_ready));
    for (request_id = 1; serve_wav || request_id <= runs; ++request_id) {
        memset(&request, 0, sizeof(request));
        if (stdin_mode) receive_fixture(argv[4]);
        uint32_t framed_bytes = 0;
        unsigned char *framed = framed_mode ? receive_framed_wav(&framed_bytes) : NULL;
        if (serve_wav && !framed) break;
        struct rusage before, before_main, after, after_main;
        double usage_overhead = 0;
        if (measure_request_usage) usage_overhead = read_usage(&before, &before_main);
        const double reading = now();
        SherpaOnnxWave decoded_wav = {0};
        float *decoded_samples = NULL;
        const SherpaOnnxWave *wav;
        if (framed_mode) {
            decoded_samples = decode_pcm16(framed, framed_bytes, &decoded_wav.num_samples);
            free(framed);
            if (!decoded_samples) die("framed WAV must be mono 16 kHz PCM16 RIFF");
            decoded_wav.samples = decoded_samples;
            decoded_wav.sample_rate = 16000;
            wav = &decoded_wav;
        } else {
            wav = SherpaOnnxReadWave(argv[4]);
        }
        const double preparing = now();
        if (!wav || wav->sample_rate != 16000 || wav->num_samples < 1 ||
            (stdin_mode && wav->num_samples != 160850)) die("unexpected WAV samples or sample rate");
        const SherpaOnnxOfflineStream *stream = SherpaOnnxCreateOfflineStream(recognizer);
        if (!stream) die("cannot create sherpa stream");
        SherpaOnnxAcceptWaveformOffline(stream, wav->sample_rate, wav->samples, wav->num_samples);
        const double decoding = now();
        SherpaOnnxDecodeOfflineStream(recognizer, stream);
        const double decoded = now();
        const SherpaOnnxOfflineRecognizerResult *result = fast_greedy ? NULL : SherpaOnnxGetOfflineStreamResult(stream);
        char *fast_json = fast_greedy ? greedy_result(greedy_tokens, greedy_winners, request.valid) : NULL;
        const double ready = now();
        if (measure_request_usage) usage_overhead += read_usage(&after, &after_main);
        if ((fast_greedy ? !fast_json : (!result || !result->text || !result->json)) || run_calls != request_id)
            die("missing report from sherpa");
        const double log_start = now();
        if (!brief) print_layers();
        const double log_wall = now() - log_start;
        printf("{\"event\":\"result\",\"request\":%u,\"backend\":\"%s\",\"samples\":%d,"
               "\"rows\":%u,\"valid_rows\":%u,\"offloaded_layers\":%u,\"native_layers\":%u,"
               "\"wav_read_ms\":%.3f,\"fbank_ms\":%.3f,\"features_ms\":%.3f,\"model_ms\":%.3f,"
               "\"prefix_ms\":%.3f,\"after_norm_ms\":%.3f,\"suffix_ms\":%.3f,\"decode_ms\":%.3f,"
               "\"materialize_ms\":%.3f,\"wav_to_result_ms\":%.3f,\"begin_copy_ns\":%" PRIu64
               ",\"boundary_read_ns\":%" PRIu64 ",\"boundary_replace_ns\":%" PRIu64
               ",\"final_copy_ns\":%" PRIu64 ",\"wav_payload_bytes\":%" PRIu32 ",\"wav_receive_wait_ms\":%.6f,"
               "\"wav_stage_write_ms\":%.6f,"
               "\"after_norm_copy_wall_ms\":%.6f,\"layer_log_emit_ms\":%.6f",
               request_id, request.fell_back ? "cpu_fallback" : argv[1], wav->num_samples,
               request.rows, request.valid, backend == PL ? request.layers : 0,
               backend == NATIVE ? request.layers : 0, 1000 * (preparing - reading),
               1000 * (decoding - preparing), 1000 * (request.model_begin - decoding),
               1000 * (request.model_end - request.model_begin), 1000 * request.prefix_wall,
               1000 * request.mid_wall, 1000 * request.tail_wall, 1000 * (decoded - request.model_end),
               1000 * (ready - decoded), 1000 * (ready - reading), (uint64_t)request.begin_copy_ns,
               (uint64_t)request.boundary_read_ns, (uint64_t)request.boundary_write_ns,
               (uint64_t)request.final_copy_ns, framed_mode ? framed_bytes : stdin_mode ? FIXED_WAV_BYTES : 0,
               1000 * request.receive_wall, 1000 * request.receive_write_wall,
               1000 * request.mid_copy_wall, 1000 * log_wall);
        if (measure_request_usage)
            printf(",\"cpu_user_ms\":%.6f,\"cpu_system_ms\":%.6f,\"main_user_ms\":%.6f,"
                   "\"main_system_ms\":%.6f,\"process_peak_rss_kib_so_far\":%ld,\"rusage_probe_ms\":%.6f",
                   cpu_ms(before.ru_utime, after.ru_utime), cpu_ms(before.ru_stime, after.ru_stime),
                   cpu_ms(before_main.ru_utime, after_main.ru_utime), cpu_ms(before_main.ru_stime, after_main.ru_stime),
                   after.ru_maxrss, 1000 * usage_overhead);
        if (pl_ctc) print_ctc();
        printf(",\"ps_tail_bias_ms\":%.6f,\"greedy_scan_ms\":%.6f,\"result\":%s}\n",
               1000 * request.tail_bias_wall, 1000 * request.greedy_wall, fast_greedy ? fast_json : result->json);
        if (result) SherpaOnnxDestroyOfflineRecognizerResult(result);
        free(fast_json);
        SherpaOnnxDestroyOfflineStream(stream);
        if (framed_mode) free(decoded_samples);
        else SherpaOnnxFreeWave(wav);
    }
    if (profile_session) {
        OrtAllocator *allocator = NULL;
        char *saved_profile = NULL;
        checked(ort->GetAllocatorWithDefaultOptions(&allocator));
        checked(ort->SessionEndProfiling(profile_session, allocator, &saved_profile));
        allocator->Free(allocator, saved_profile);
    }
    SherpaOnnxDestroyOfflineRecognizer(recognizer);
    if (prefix) ort->ReleaseSession(prefix);
    if (inplace_tail) ctc_bias_stop(&bias_pool);
    if (pl_ctc)
        for (unsigned i = 0; i < 3; ++i) ctc_allocator->Free(ctc_allocator, ctc_output_names[i]);
    if (tail) ort->ReleaseSession(tail);
    if (mid) ort->ReleaseSession(mid);
    if (fallback) ort->ReleaseSession(fallback);
    if (memory) ort->ReleaseMemoryInfo(memory);
    if (fast_greedy) for (unsigned i = 0; i < CTC_CLASSES; ++i) free(greedy_tokens[i]);
    if (backend == NATIVE && !replay_path)
        for (unsigned i = 0; i < limit; ++i) munmap((void *)banks[i].mapping, banks[i].size);
    if (pl_fd >= 0) close(pl_fd);
    return 0;
}
