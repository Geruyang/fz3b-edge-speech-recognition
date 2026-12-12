/* SPDX-License-Identifier: GPL-2.0 */
#ifndef FZ_SENSEVOICE_SANM_CHAIN_H
#define FZ_SENSEVOICE_SANM_CHAIN_H

#ifdef __KERNEL__
#include <linux/errno.h>
#else
#include <errno.h>
#endif
#include "sanm_limits.h"

struct sanm_chain {
	unsigned long long id;
	unsigned int rows, valid_rows, next_layer, slot;
	int has_output, needs_host, boundary_read;
};

static inline unsigned int sanm_input_width(unsigned int layer)
{
	return layer == 0 ? SANM_ENTRY_WIDTH : SANM_WIDTH;
}

static inline unsigned int sanm_tensor_bytes(unsigned int rows, unsigned int width)
{
	return rows * width * SANM_FLOAT_BYTES;
}

static inline int sanm_check_begin(unsigned int rows, unsigned int valid_rows,
				   unsigned int layer, unsigned int bytes)
{
	if (!rows || rows > SANM_MAX_ROWS || !valid_rows || valid_rows > rows ||
	    layer >= SANM_LAYER_COUNT || bytes != sanm_tensor_bytes(rows, sanm_input_width(layer)))
		return -EINVAL;
	return 0;
}

static inline void sanm_set_begin(struct sanm_chain *chain, unsigned long long id,
				  unsigned int rows, unsigned int valid_rows, unsigned int layer)
{
	*chain = (struct sanm_chain){ .id = id, .rows = rows, .valid_rows = valid_rows,
		.next_layer = layer, .slot = chain->slot ^ 1 };
}

static inline int sanm_check_run(const struct sanm_chain *chain, unsigned long long id,
				 unsigned int layer)
{
	if (!id || id != chain->id)
		return -ESTALE;
	if (layer >= SANM_LAYER_COUNT || layer != chain->next_layer)
		return -EINVAL;
	if (chain->needs_host)
		return -EAGAIN;
	return 0;
}

static inline void sanm_commit_layer(struct sanm_chain *chain)
{
	chain->slot ^= 1;
	chain->has_output = 1;
	chain->needs_host = ++chain->next_layer == SANM_HOST_BOUNDARY;
}

static inline int sanm_check_transfer(const struct sanm_chain *chain, unsigned long long id,
				      unsigned int bytes, int replace)
{
	if (!id || id != chain->id)
		return -ESTALE;
	if (bytes != sanm_tensor_bytes(chain->rows, SANM_WIDTH))
		return -EINVAL;
	if (replace && (!chain->needs_host || !chain->boundary_read))
		return -EPROTO;
	if (!chain->has_output)
		return -ENODATA;
	return 0;
}

static inline void sanm_note_read(struct sanm_chain *chain)
{
	if (chain->needs_host)
		chain->boundary_read = 1;
}

static inline void sanm_accept_replacement(struct sanm_chain *chain)
{
	chain->slot ^= 1;
	chain->needs_host = 0;
	chain->boundary_read = 0;
}

#endif
