/* SPDX-License-Identifier: MIT */
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "sanm_device.h"

static int number(const char *text, unsigned int maximum, unsigned int *out)
{
	char *end;
	unsigned long value;
	errno = 0;
	value = strtoul(text, &end, 10);
	if (errno || end == text || *end || value > maximum)
		return -EINVAL;
	*out = (unsigned int)value;
	return 0;
}

static int read_input(const char *name, float *input, size_t elements)
{
	FILE *file = fopen(name, "rb");
	int good;
	if (!file)
		return -errno;
	good = fread(input, sizeof(*input), elements, file) == elements && fgetc(file) == EOF && !ferror(file);
	fclose(file);
	return good ? 0 : -EBADMSG;
}

static int write_output(const char *name, const float *output, size_t elements)
{
	FILE *file = fopen(name, "wb");
	int good;
	if (!file)
		return -errno;
	good = fwrite(output, sizeof(*output), elements, file) == elements;
	return fclose(file) == 0 && good ? 0 : -EIO;
}

static void hex_bytes(const __u8 *bytes, size_t size)
{
	size_t i;
	for (i = 0; i < size; ++i)
		printf("%02x", (unsigned int)bytes[i]);
}

static void print_info(const struct sanm_info *info)
{
	printf("{\"abi\":%u,\"flags\":%u,\"layers\":%u,\"max_rows\":%u,\"chain\":%" PRIu64
	       ",\"next_layer\":%u,\"last_sequence\":%u,\"dma_bytes\":%" PRIu64
	       ",\"cached_bank_bytes\":%" PRIu64 ",\"model_sha256\":\"", info->abi_version, info->flags, info->layers,
	       info->max_rows, (uint64_t)info->chain, info->next_layer, info->last_sequence,
	       (uint64_t)info->dma_bytes, (uint64_t)info->cached_bank_bytes);
	hex_bytes(info->model_sha256, sizeof(info->model_sha256));
	printf("\",\"bank_manifest_sha256\":\"");
	hex_bytes(info->bank_manifest_sha256, sizeof(info->bank_manifest_sha256));
	printf("\",\"build_id_le\":\"");
	hex_bytes(info->build_id, sizeof(info->build_id));
	puts("\"}");
}

static void print_run(const struct sanm_run *run, int rc, __u64 copy_in, __u64 copy_out)
{
	printf("{\"layer\":%u,\"sequence\":%u,\"status\":%u,\"result\":%d,\"rc\":%d,"
	       "\"copy_in_ns\":%" PRIu64 ",\"weights_copy_ns\":%" PRIu64 ",\"entered_ns\":%" PRIu64
	       ",\"started_ns\":%" PRIu64 ",\"irq_ns\":%" PRIu64 ",\"drained_ns\":%" PRIu64
	       ",\"returned_ns\":%" PRIu64 ",\"copy_out_ns\":%" PRIu64 "}\n", run->layer, run->sequence, run->status,
	       run->result, rc, (uint64_t)copy_in, (uint64_t)run->weights_copy_ns, (uint64_t)run->entered_ns,
	       (uint64_t)run->started_ns, (uint64_t)run->irq_ns, (uint64_t)run->drained_ns,
	       (uint64_t)run->returned_ns, (uint64_t)copy_out);
}

static int run_sample(int fd, char **argv)
{
	struct sanm_begin begin = {0};
	struct sanm_run run = {0};
	unsigned int layer, rows, valid, width, input_count, output_count;
	float *input, *output;
	__u64 copied = 0;
	int rc;
	if (number(argv[0], SANM_LAYER_COUNT - 1, &layer) || number(argv[1], SANM_MAX_ROWS, &rows) ||
	    number(argv[2], rows, &valid) || !rows || !valid)
		return -EINVAL;
	width = layer ? SANM_WIDTH : SANM_ENTRY_WIDTH;
	input_count = rows * width;
	output_count = rows * SANM_WIDTH;
	input = malloc(input_count * sizeof(*input));
	output = malloc(output_count * sizeof(*output));
	if (!input || !output) {
		rc = -ENOMEM;
		goto out;
	}
	rc = read_input(argv[3], input, input_count);
	if (!rc)
		rc = fz_sanm_begin(fd, input, rows, valid, layer, &begin);
	if (rc)
		goto out;
	rc = fz_sanm_run(fd, begin.chain, layer, &run);
	if (!rc)
		rc = fz_sanm_read(fd, begin.chain, output, output_count * sizeof(*output), &copied);
	if (!rc)
		rc = write_output(argv[4], output, output_count);
	print_run(&run, rc, begin.copy_ns, copied);
out:
	free(output);
	free(input);
	return rc;
}

int main(int argc, char **argv)
{
	struct sanm_info info;
	int fd, rc;
	if (!(argc == 2 && !strcmp(argv[1], "info")) && !(argc == 7 && !strcmp(argv[1], "run"))) {
		fputs("Usage: sanm_probe info | sanm_probe run LAYER ROWS VALID INPUT.f32 OUTPUT.f32\n", stderr);
		return 2;
	}
	fd = fz_sanm_open(NULL);
	if (fd < 0) {
		rc = fd;
		goto fail;
	}
	rc = fz_sanm_info(fd, &info);
	if (!rc && (info.abi_version != SANM_ABI_VERSION || !(info.flags & SANM_INFO_READY)))
		rc = -EPROTO;
	if (!rc) {
		if (argc == 2)
			print_info(&info);
		else
			rc = run_sample(fd, argv + 2);
	}
	close(fd);
	if (!rc)
		return 0;
fail:
	fprintf(stderr, "SANM probe failed (%d) %s\n", -rc, strerror(-rc));
	return 1;
}
