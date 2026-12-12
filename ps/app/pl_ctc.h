/* Included by the isolated, opt-in VFlow application after the frozen ORT helpers. */
#include "driver/candidates/sensevoice_sanm/vflow_next/sanm_ctc.h"
#include "ctc_prefix_data.h"

_Static_assert(sizeof(struct sanm_ctc) == 128, "SANM_CTC layout");
_Static_assert(CTC_CLASSES == SANM_CTC_CLASSES && SANM_WIDTH == 512, "CTC model geometry");

static unsigned pl_ctc;
static char *ctc_output_names[3];
static OrtAllocator *ctc_allocator;
static struct sanm_ctc ctc_job;
static double ctc_prepare_wall, ctc_ioctl_wall;

static OrtSession *open_ctc_prefix(unsigned workers) {
    OrtSessionOptions *opts = NULL;
    OrtSession *session = NULL;
    checked(ort->CreateSessionOptions(&opts));
    checked(ort->SetIntraOpNumThreads(opts, (int)workers));
    stop_spinning(opts);
    checked(ort->CreateSessionFromArray(ort_env, ctc_prefix_data, sizeof(ctc_prefix_data), opts, &session));
    ort->ReleaseSessionOptions(opts);
    size_t count;
    checked(ort->SessionGetOutputCount(session, &count));
    if (count != 3) die("invalid CTC prefix outputs");
    checked(ort->GetAllocatorWithDefaultOptions(&ctc_allocator));
    for (unsigned i = 0; i < 3; ++i)
        checked(ort->SessionGetOutputName(session, i, ctc_allocator, &ctc_output_names[i]));
    return session;
}

static void submit_ctc(const uint8_t *codes, uint8_t zero, uint32_t scale_bits) {
    const struct sanm_run *last = &request.runs[SANM_LAYER_COUNT - 1];
    if (request.layers != SANM_LAYER_COUNT || request.chain == 0 || last->chain != request.chain ||
        !last->sequence || last->sequence == UINT32_MAX || !request.rows || request.rows > SANM_MAX_ROWS ||
        (scale_bits >> 31) || !(scale_bits >> 23) || (scale_bits >> 23) == 255)
        die("invalid CTC request");
    // A short copy from the device cannot accidentally reuse a previous word ID.
    memset(greedy_winners, 0xff, request.rows * sizeof(*greedy_winners));
    ctc_job = (struct sanm_ctc){
        .chain = request.chain, .input = (uintptr_t)codes, .winners = (uintptr_t)greedy_winners,
        .rows = request.rows, .activation_zero = zero, .scale_bits = scale_bits
    };
    const double start = now();
    const int rc = ioctl(pl_fd, SANM_CTC, &ctc_job);
    const int error = errno;
    ctc_ioctl_wall = now() - start;
    const struct sanm_run *r = &ctc_job.receipt;
    if (rc != 0) {
        fprintf(stderr, "SANM_CTC failed chain=%" PRIu64 " sequence=%u result=%d status=%u errno=%d\n",
                (uint64_t)request.chain, r->sequence, r->result, r->status, error);
        exit(5);
    }
    if (ctc_job.chain != request.chain || ctc_job.rows != request.rows || ctc_job.reserved ||
        ctc_job.input != (uintptr_t)codes || ctc_job.winners != (uintptr_t)greedy_winners ||
        ctc_job.activation_zero != zero || ctc_job.scale_bits != scale_bits ||
        r->chain != request.chain || r->layer != SANM_CTC_LAYER || r->sequence != last->sequence + 1 ||
        r->status != 12 || r->result || r->weights_copy_ns || !r->entered_ns ||
        last->returned_ns > r->entered_ns || r->entered_ns > r->started_ns ||
        r->started_ns > r->irq_ns || r->irq_ns > r->drained_ns || r->drained_ns > r->returned_ns)
        die("invalid SANM_CTC completion");
    for (unsigned i = 0; i < request.rows; ++i)
        if (greedy_winners[i] >= SANM_CTC_CLASSES) die("invalid SANM_CTC word index");
}

static OrtStatus *run_ctc(const OrtRunOptions *opts, const char *const *names, const OrtValue *const *inputs) {
    const char *outputs[3] = {ctc_output_names[0], ctc_output_names[1], ctc_output_names[2]};
    OrtValue *values[3] = {NULL};
    const double start = now();
    checked(ort->Run(tail, opts, names, inputs, 1, outputs, 3, values));
    int64_t dims[3];
    shape(values[0], ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT8, 3, dims);
    if (dims[0] != 1 || dims[1] != request.rows || dims[2] != SANM_WIDTH)
        die("invalid CTC prefix shape");
    shape(values[1], ONNX_TENSOR_ELEMENT_DATA_TYPE_UINT8, 0, dims);
    shape(values[2], ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, 0, dims);
    uint32_t scale;
    memcpy(&scale, data(values[2]), sizeof(scale));
    const uint8_t *codes = data(values[0]);
    const uint8_t zero = *(const uint8_t *)data(values[1]);
    ctc_prepare_wall = now() - start;
    trace_buffer("ctc-u8", 70, codes, request.rows * SANM_WIDTH);
    submit_ctc(codes, zero, scale);
    for (unsigned i = 0; i < 3; ++i) ort->ReleaseValue(values[i]);
    return NULL;
}

static void print_ctc(void) {
    const struct sanm_run *r = &ctc_job.receipt;
    printf(",\"pl_ctc\":{\"classes\":%u,\"rows\":%u,\"chain\":%" PRIu64
           ",\"layer\":%u,\"sequence\":%u,\"status\":%u,\"result\":%d,"
           "\"activation_zero\":%u,\"scale_bits\":%u,\"prepare_ms\":%.6f,\"ioctl_ms\":%.6f,"
           "\"input_copy_ns\":%" PRIu64 ",\"output_copy_ns\":%" PRIu64
           ",\"entered_ns\":%" PRIu64 ",\"started_ns\":%" PRIu64 ",\"irq_ns\":%" PRIu64
           ",\"drained_ns\":%" PRIu64 ",\"returned_ns\":%" PRIu64 "}",
           SANM_CTC_CLASSES, ctc_job.rows, (uint64_t)r->chain, r->layer, r->sequence, r->status, r->result,
           ctc_job.activation_zero, ctc_job.scale_bits, ctc_prepare_wall * 1000, ctc_ioctl_wall * 1000,
           (uint64_t)ctc_job.input_copy_ns, (uint64_t)ctc_job.output_copy_ns, (uint64_t)r->entered_ns,
           (uint64_t)r->started_ns, (uint64_t)r->irq_ns, (uint64_t)r->drained_ns, (uint64_t)r->returned_ns);
}
