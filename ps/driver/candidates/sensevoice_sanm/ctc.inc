/* SPDX-License-Identifier: GPL-2.0 */
/* job_lock is held from request validation through the last user copy.
 * The inactive tensor and the retired encoder branch scratch belong to us
 * only after layer 69 has completely drained. Keep the final FP32 tensor
 * intact for READ, including on a userspace copy fault.
 */
static int check_ctc(const struct sanm_ctc *req)
{
	u32 exponent = (req->scale_bits >> 23) & 0xff;

	if (!req->chain || req->chain != chain.id)
		return -ESTALE;
	if (ctc_consumed_chain == req->chain)
		return -EALREADY;
	if (chain.next_layer != SANM_LAYER_COUNT || !chain.has_output ||
	    chain.needs_host || final_read_chain != req->chain)
		return -EPROTO;
	if (!req->rows || req->rows != chain.rows || req->rows > SANM_MAX_ROWS ||
	    req->activation_zero > 255 || (req->scale_bits >> 31) || !exponent || exponent == 255 ||
	    req->reserved || req->input_copy_ns || req->output_copy_ns ||
	    memchr_inv(&req->receipt, 0, sizeof(req->receipt)))
		return -EINVAL;
	if (!req->input || !req->winners ||
	    !access_ok(VERIFY_WRITE, u64_to_user_ptr(req->winners), req->rows * sizeof(u32)))
		return -EFAULT;
	if (last_sequence == U32_MAX)
		return -EOVERFLOW;
	return 0;
}

static int run_ctc(struct sanm_ctc *req)
{
	struct sanm_slab *input = &tensor[chain.slot ^ 1];
	struct sanm_slab *output = &branch;
	const size_t input_bytes = req->rows * SANM_WIDTH;
	const size_t output_bytes = req->rows * sizeof(u32);
	u32 *ids = payload(output);
	u64 begin;
	unsigned int row;
	int rc;

	begin = ktime_get_raw_fast_ns();
	if (copy_from_user(payload(input), u64_to_user_ptr(req->input), input_bytes))
		return -EFAULT;
	memset(payload(input) + input_bytes, SANM_POISON, SANM_GUARD);
	memset(ids, 0xff, output_bytes);
	memset(payload(output) + output_bytes, SANM_POISON, SANM_GUARD);
	req->input_copy_ns = ktime_get_raw_fast_ns() - begin;
	if (!eligible())
		return -ESTALE;
	if (sanm_mmio_read(SANM_REG_STATUS) != SANM_ST_READY || sanm_mmio_read(SANM_REG_DONE_SEQ)) {
		isolate(-EBUSY, true);
		return -EBUSY;
	}
	set_pointer(SANM_REG_INPUT, address(input));
	set_pointer(SANM_REG_OUTPUT, address(output));
	set_pointer(SANM_REG_WEIGHTS, address(&ctc_bank));
	set_pointer(SANM_REG_WEIGHT_SUMS, req->scale_bits);
	set_pointer(SANM_REG_PARAMETERS, req->activation_zero | (SANM_CTC_WEIGHT_ZERO << 8));
	set_pointer(SANM_REG_WORKSPACE, 0);
	set_pointer(SANM_REG_BRANCH, 0);
	set_pointer(SANM_REG_PACKED, 0);
	set_pointer(SANM_REG_ACCUMULATOR, 0);
	sanm_mmio_write(SANM_REG_ROWS, req->rows);
	sanm_mmio_write(SANM_REG_VALID_ROWS, SANM_CTC_CLASSES);
	sanm_mmio_write(SANM_REG_WIDTH, SANM_CTC_OPCODE);
	ctc_consumed_chain = req->chain;
	rc = execute_job(&req->receipt, false, NULL, NULL);
	if (rc)
		return rc;
	if (!guards_intact(input, input_bytes) || !guards_intact(output, output_bytes) ||
	    !guards_intact(&ctc_bank, ctc_bank.capacity)) {
		isolate(-EOVERFLOW, false);
		return -EOVERFLOW;
	}
	for (row = 0; row < req->rows; ++row) {
		if (ids[row] >= SANM_CTC_CLASSES) {
			isolate(-EBADMSG, false);
			return -EBADMSG;
		}
	}
	atomic64_set(&irq_state, IRQ_DISARMED);
	enable_irq(completion_irq);
	begin = ktime_get_raw_fast_ns();
	rc = copy_to_user(u64_to_user_ptr(req->winners), ids, output_bytes) ? -EFAULT : 0;
	req->output_copy_ns = ktime_get_raw_fast_ns() - begin;
	return rc;
}

static long submit_ctc(void __user *arg)
{
	struct sanm_ctc req;
	int rc;

	if (copy_from_user(&req, arg, sizeof(req)))
		return -EFAULT;
	rc = check_ctc(&req);
	if (rc)
		return rc;
	req.receipt.chain = req.chain;
	req.receipt.layer = SANM_CTC_LAYER;
	req.receipt.entered_ns = ktime_get_raw_fast_ns();
	rc = run_ctc(&req);
	req.receipt.returned_ns = ktime_get_raw_fast_ns();
	if (copy_to_user(arg, &req, sizeof(req)))
		return -EFAULT;
	return rc;
}
