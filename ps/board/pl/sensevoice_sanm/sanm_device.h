/* SPDX-License-Identifier: MIT */
#ifndef FZ_SENSEVOICE_SANM_DEVICE_H
#define FZ_SENSEVOICE_SANM_DEVICE_H

#include "driver/candidates/sensevoice_sanm/sanm_job.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Return an fd for open, 0 for the other calls, or negative errno on failure.
 * The caller owns the fd and closes it when the chain is no longer needed.
 */
int fz_sanm_open(const char *path);
int fz_sanm_info(int fd, struct sanm_info *info);
int fz_sanm_begin(int fd, const float *input, unsigned int rows, unsigned int valid_rows,
		  unsigned int first_layer, struct sanm_begin *receipt);
int fz_sanm_run(int fd, __u64 chain, unsigned int layer, struct sanm_run *receipt);
int fz_sanm_read(int fd, __u64 chain, float *output, unsigned int bytes, __u64 *copy_ns);
int fz_sanm_replace(int fd, __u64 chain, const float *input, unsigned int bytes, __u64 *copy_ns);

#ifdef __cplusplus
}
#endif

#endif
