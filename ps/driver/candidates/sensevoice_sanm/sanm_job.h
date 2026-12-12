/* SPDX-License-Identifier: (GPL-2.0 WITH Linux-syscall-note) */
#ifndef FZ_SENSEVOICE_SANM_JOB_H
#define FZ_SENSEVOICE_SANM_JOB_H

#include <linux/ioctl.h>
#include <linux/types.h>
#include "sanm_limits.h"

#define SANM_ABI_VERSION 1U
#define SANM_DEVICE "/dev/fz-sanm-live"
#define SANM_SHA256_BYTES 32U

#define SANM_INFO_READY       (1U << 0)
#define SANM_INFO_FAULT       (1U << 1)
#define SANM_INFO_RETAINED    (1U << 2)
#define SANM_INFO_STAGED      (1U << 3)
#define SANM_INFO_NEEDS_HOST  (1U << 4)

struct sanm_info {
	__u32 abi_version;
	__u32 flags;
	__u32 layers;
	__u32 max_rows;
	__aligned_u64 chain;
	__u32 next_layer;
	__u32 last_sequence;
	__u8 model_sha256[SANM_SHA256_BYTES];
	__u8 bank_manifest_sha256[SANM_SHA256_BYTES];
	__u8 build_id[12];           /* Little-endian, low MMIO word first. */
	__u32 reserved;
	__aligned_u64 dma_bytes;
	__aligned_u64 cached_bank_bytes;
};

/* An exclusive fd owns one chain. BEGIN supersedes any drained earlier chain,
 * including an early stop. Start at 0 for graph entry or 1..69 for replay.
 * `bytes` is the exact row-major little-endian float32 input length.
 */
struct sanm_begin {
	__aligned_u64 input;
	__aligned_u64 chain;          /* Output, must be zero on input. */
	__u32 bytes;
	__u32 rows;
	__u32 valid_rows;
	__u32 first_layer;
	__aligned_u64 copy_ns;
};

/* Counters are monotonic for the device lifetime. Timestamps are board-local
 * CLOCK_MONOTONIC_RAW nanoseconds. A drained failed job can fill this receipt
 * even when the ioctl returns an error. A failed chain cannot publish output.
 */
struct sanm_run {
	__aligned_u64 chain;
	__u32 layer;
	__u32 sequence;
	__u32 status;
	__s32 result;
	__aligned_u64 entered_ns;
	__aligned_u64 weights_copy_ns;
	__aligned_u64 started_ns;
	__aligned_u64 irq_ns;
	__aligned_u64 drained_ns;
	__aligned_u64 returned_ns;
};

/* READ copies the latest committed float32 [rows,512]. REPLACE accepts that same
 * size once, after READ at the graph's 49→50 software-normalization boundary.
 */
struct sanm_transfer {
	__aligned_u64 chain;
	__aligned_u64 data;
	__u32 bytes;
	__u32 reserved;
	__aligned_u64 copy_ns;
};

#define SANM_INFO    _IOR('S', 0x40, struct sanm_info)
#define SANM_BEGIN   _IOWR('S', 0x41, struct sanm_begin)
#define SANM_RUN     _IOWR('S', 0x42, struct sanm_run)
#define SANM_READ    _IOWR('S', 0x43, struct sanm_transfer)
#define SANM_REPLACE _IOWR('S', 0x44, struct sanm_transfer)

#endif
