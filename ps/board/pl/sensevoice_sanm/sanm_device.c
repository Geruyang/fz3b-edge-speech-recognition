/* SPDX-License-Identifier: MIT */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include "sanm_device.h"
#include "driver/candidates/sensevoice_sanm/sanm_chain.h"

_Static_assert(sizeof(struct sanm_info) == 128, "SANM_INFO v1 layout");
_Static_assert(sizeof(struct sanm_begin) == 40, "SANM_BEGIN v1 layout");
_Static_assert(sizeof(struct sanm_run) == 72, "SANM_RUN v1 layout");
_Static_assert(sizeof(struct sanm_transfer) == 32, "SANM_READ and SANM_REPLACE v1 layout");

static int receive(int fd, unsigned long op, void *arg)
{
	return ioctl(fd, op, arg) == 0 ? 0 : -errno;
}

int fz_sanm_open(const char *path)
{
	int fd = open(path ? path : SANM_DEVICE, O_RDWR | O_CLOEXEC);

	return fd < 0 ? -errno : fd;
}

int fz_sanm_info(int fd, struct sanm_info *info)
{
	return receive(fd, SANM_INFO, info);
}

int fz_sanm_begin(int fd, const float *input, unsigned int rows, unsigned int valid_rows,
		  unsigned int first_layer, struct sanm_begin *receipt)
{
	unsigned int bytes;

	if (!receipt || !input || rows > SANM_MAX_ROWS || first_layer >= SANM_LAYER_COUNT)
		return -EINVAL;
	bytes = sanm_tensor_bytes(rows, sanm_input_width(first_layer));
	*receipt = (struct sanm_begin){ .input = (uintptr_t)input, .bytes = bytes,
		.rows = rows, .valid_rows = valid_rows, .first_layer = first_layer };
	return receive(fd, SANM_BEGIN, receipt);
}

int fz_sanm_run(int fd, __u64 chain, unsigned int layer, struct sanm_run *receipt)
{
	if (!receipt)
		return -EINVAL;
	*receipt = (struct sanm_run){ .chain = chain, .layer = layer };
	return receive(fd, SANM_RUN, receipt);
}

static int transfer(int fd, unsigned long op, __u64 chain, const float *data,
		    unsigned int bytes, __u64 *copy_ns)
{
	struct sanm_transfer request = { .chain = chain, .data = (uintptr_t)data, .bytes = bytes };
	int rc = receive(fd, op, &request);

	if (copy_ns)
		*copy_ns = request.copy_ns;
	return rc;
}

int fz_sanm_read(int fd, __u64 chain, float *output, unsigned int bytes, __u64 *copy_ns)
{
	return transfer(fd, SANM_READ, chain, output, bytes, copy_ns);
}

int fz_sanm_replace(int fd, __u64 chain, const float *input, unsigned int bytes, __u64 *copy_ns)
{
	return transfer(fd, SANM_REPLACE, chain, input, bytes, copy_ns);
}
