/* SPDX-License-Identifier: GPL-2.0 */
/* Included after slab_alloc/guards_intact. The exclusive file and job_lock
 * serialize BEGIN, RUN and release. The IRQ handler never accesses these slots.
 */
static struct sanm_slab alternate_stage;
static bool request_prefetch;
static bool chain_uses_prefetch;
static u64 prepared_chain;
static u32 prepared_layer;
static u64 prefetch_hits, prefetch_copies, prefetch_ns, prefetch_overlap_ns;

module_param_named(prefetch, request_prefetch, bool, 0600);
MODULE_PARM_DESC(prefetch, "Overlap the next immutable weight bank with the current job, starting at the next BEGIN");

static int print_prefetch_stats(char *buf, const struct kernel_param *parameter)
{
	int written;

	mutex_lock(&job_lock);
	written = scnprintf(buf, PAGE_SIZE, "%llu %llu %llu %llu\n",
			    prefetch_hits, prefetch_copies, prefetch_ns, prefetch_overlap_ns);
	mutex_unlock(&job_lock);
	return written;
}

static const struct kernel_param_ops stats_ops = { .get = print_prefetch_stats };
module_param_cb(prefetch_stats, &stats_ops, NULL, 0400);

static struct sanm_slab *weight_slot(unsigned int layer)
{
	if (!staging.allocation)
		return &resident[layer];
	return chain_uses_prefetch && (layer & 1) ? &alternate_stage : &staging;
}

static void fill_weight_slot(struct sanm_slab *slot, unsigned int layer)
{
	size_t bytes = sanm_banks[layer].file.bytes;

	memcpy(payload(slot), cached[layer]->data, bytes);
	memset(payload(slot) + bytes, SANM_POISON, SANM_GUARD);
}
