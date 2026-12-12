/* SPDX-License-Identifier: (GPL-2.0 WITH Linux-syscall-note) */
#ifndef FZ_SANM_NATIVE_METRICS_H
#define FZ_SANM_NATIVE_METRICS_H
#include <linux/ioctl.h>
#include <linux/types.h>

struct sanm_metrics {
	__aligned_u64 chain;
	__u32 sequence;
	__u32 layer;
	__u32 words[32];
};
#define SANM_METRICS _IOWR('S', 0x49, struct sanm_metrics)
#define SANM_METRICS_MAGIC 0x31504d53U
#define SANM_METRICS_SLOT ((884736U - 64U) * 4U)
#endif
