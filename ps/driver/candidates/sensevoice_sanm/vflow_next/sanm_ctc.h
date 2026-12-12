/* SPDX-License-Identifier: (GPL-2.0 WITH Linux-syscall-note) */
#ifndef FZ_SENSEVOICE_SANM_CTC_H
#define FZ_SENSEVOICE_SANM_CTC_H

#include "../sanm_job.h"

#define SANM_INFO_CTC       (1U << 5)
#define SANM_CTC_LAYER      SANM_LAYER_COUNT
#define SANM_CTC_CLASSES    25055U
#define SANM_CTC_WEIGHT_ZERO 136U

/* On the same exclusive fd, READ the final encoder state, then normalize
 * and quantize all rows including prompts. Supply exactly rows*512 U8 bytes
 * and space for rows little-endian u32 indices. The driver selects the
 * sealed bank and all DMA addresses. Zero all output and reserved fields.
 *
 * Each chain admits one CTC job. Receipt layer 70 follows encoder layer 69.
 * On any ioctl failure discard the output. A failed copy back to userspace
 * after a successful job still consumes the chain's one admission.
 */
struct sanm_ctc {
	__aligned_u64 chain;
	__aligned_u64 input;
	__aligned_u64 winners;
	__u32 rows;
	__u32 scale_bits;       /* FP32 activation scale times weight scale. */
	__u32 activation_zero;
	__u32 reserved;
	struct sanm_run receipt;
	__aligned_u64 input_copy_ns;
	__aligned_u64 output_copy_ns;
};

#define SANM_CTC _IOWR('S', 0x45, struct sanm_ctc)

#endif
