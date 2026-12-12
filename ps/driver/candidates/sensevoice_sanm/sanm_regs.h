/* SPDX-License-Identifier: GPL-2.0 */
#ifndef FZ_SENSEVOICE_SANM_REGS_H
#define FZ_SENSEVOICE_SANM_REGS_H

#define SANM_CTRL_BASE  0xa0010000U
#define SANM_CTRL_SIZE  0x10000U
#define SANM_SPI        89U
#define SANM_DMA_BITS   30U
#define SANM_D4_PROFILE 18U

#define SANM_REG_INPUT        0x018
#define SANM_REG_OUTPUT       0x024
#define SANM_REG_WEIGHTS      0x030
#define SANM_REG_WEIGHT_SUMS  0x03c
#define SANM_REG_PARAMETERS   0x048
#define SANM_REG_WORKSPACE    0x054
#define SANM_REG_BRANCH       0x060
#define SANM_REG_PACKED       0x06c
#define SANM_REG_ACCUMULATOR  0x078
#define SANM_REG_ROWS         0x084
#define SANM_REG_VALID_ROWS   0x08c
#define SANM_REG_WIDTH        0x094
#define SANM_REG_ID           0x100
#define SANM_REG_ABI          0x104
#define SANM_REG_STATUS       0x108
#define SANM_REG_START        0x10c
#define SANM_REG_DONE_SEQ     0x110
#define SANM_REG_ACK          0x114
#define SANM_REG_RESULT       0x118
#define SANM_REG_IRQ_ENABLE   0x11c
#define SANM_REG_CANCEL       0x120
#define SANM_REG_ACTIVE_SEQ   0x124
#define SANM_REG_BUILD_ID     0x128

#define SANM_CORE_ID          0x53414e4dU
#define SANM_ST_READY         (1U << 0)
#define SANM_ST_BUSY          (1U << 1)
#define SANM_ST_COMPLETE      (1U << 2)
#define SANM_ST_DRAINED       (1U << 3)
#define SANM_ST_FAULT         (1U << 4)
#define SANM_ST_UNKNOWN       (1U << 5)

#endif
