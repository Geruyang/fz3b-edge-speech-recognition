/* Called with job_lock held, after IRQ/ACK/drain and all guard checks. */
static long read_native_metrics(void __user *arg)
{
	struct sanm_metrics req;
	u32 geometry, header;

	if (copy_from_user(&req, arg, sizeof(req)))
		return -EFAULT;
	if (!req.chain || req.chain != chain.id || !req.sequence ||
	    req.sequence != last_sequence || req.layer >= SANM_LAYER_COUNT ||
	    req.layer + 1 != chain.next_layer)
		return -ESTALE;
	if (!chain.has_output || fault || retained || !work.allocation ||
	    work.capacity < SANM_METRICS_SLOT + sizeof(req.words))
		return -ENODATA;

	dma_rmb();
	memcpy(req.words, payload(&work) + SANM_METRICS_SLOT, sizeof(req.words));
	geometry = sanm_input_width(req.layer) << 16 | chain.valid_rows << 8 | chain.rows;
	header = req.words[1];
	if (req.words[0] != SANM_METRICS_MAGIC ||
	    req.words[31] != ~SANM_METRICS_MAGIC ||
	    (header >> 16) != 1 || ((header >> 8) & 255U) > 2 ||
	    (header & 255U) != 32 || !req.words[2] || req.words[3] != geometry)
		return -EBADMSG;
	return copy_to_user(arg, &req, sizeof(req)) ? -EFAULT : 0;
}
