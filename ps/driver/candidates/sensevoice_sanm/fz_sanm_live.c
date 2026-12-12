// SPDX-License-Identifier: GPL-2.0
#include <crypto/hash.h>
#include <linux/compat.h>
#include <linux/completion.h>
#include <linux/delay.h>
#include <linux/dma-mapping.h>
#include <linux/firmware.h>
#include <linux/fpga/fpga-mgr.h>
#include <linux/gpio/consumer.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/kthread.h>
#include <linux/miscdevice.h>
#include <linux/module.h>
#include <linux/of_address.h>
#include <linux/of_platform.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include "sanm_chain.h"
#include "vflow_next/sanm_ctc.h"
#include "sanm_metrics.h"
#include "sanm_regs.h"
#include "sanm_frozen.h"
#include "d4_qualify.h"

#define FZ_FABRIC_RESET_MASK (BIT(30) | BIT(31))
#define FZ_PS_GPIO_BASE 0xff0a0000U
#define FZ_GPIO_DATA_5 0x054U
#define FZ_GPIO_DIRM_5 0x344U
#define FZ_GPIO_OEN_5 0x348U
#define ASR_HP0_AFI 0xfd380000U
#define ASR_HP1_AFI 0xfd390000U
#define FZ_ASR_BOARD_CORE_MHZ 200U
#define FZ_ASR_D4_DSP_MHZ 200U
#define FZ_ASR_D4_PROFILE_ID SANM_D4_PROFILE
#define SANM_BUS_PATH "/fz-sanm-dma-bus"
#define SANM_NODE_PATH SANM_BUS_PATH "/sanm-core@a0010000"
#define SANM_GUARD 64U
#define SANM_POISON 0xa5U
#define SANM_TIMEOUT_MS 3000U
#define SANM_TENSOR_CAP (SANM_MAX_ROWS * SANM_ENTRY_WIDTH * SANM_FLOAT_BYTES)
#define SANM_WORK_BYTES (884736U * SANM_FLOAT_BYTES)
#define SANM_BRANCH_BYTES (196608U * SANM_FLOAT_BYTES)
#define SANM_PACKED_BYTES (98304U * SANM_FLOAT_BYTES)
#define SANM_ACC_BYTES (393216U * SANM_FLOAT_BYTES)

static atomic_t fz_of_tree_revision = ATOMIC_INIT(0);

struct fz_of_observer {
	struct device *dev;
	const char *failed_stage;
	bool removed;
	unsigned int d4_frames;
	struct d4_frame d4_frame[D4_CAPTURE_COUNT];
};

struct fz_of_lease {
	struct fz_of_observer *observer;
	struct fpga_manager *manager;
	struct gpio_desc *reset_guard, *control_reset_guard, *d4_req, *d4_ack, *d4_data;
	void __iomem *gpio, *afi[2];
	int tree_revision;
	bool d4_reset_claimed, board_ready;
	u64 d4_gate_deadline_ns, d4_admitted_ns;
};

/* These two includes are extracted from the board-tested single-lane D4 owner. */
#include "legacy_idle.inc"
#include "single_clock.inc"

struct sanm_slab {
	void *allocation;
	dma_addr_t dma;
	size_t capacity;
};

enum sanm_irq_state { IRQ_DISARMED, IRQ_ARMED, IRQ_SEEN };

static struct fz_of_observer observer;
static struct fz_of_lease lease = { .observer = &observer };
static struct platform_device *pdev;
static void __iomem *regs;
static struct sanm_slab tensor[2], work, branch, packed, accumulator;
static struct sanm_slab resident[SANM_LAYER_COUNT], staging;
static const struct firmware *cached[SANM_LAYER_COUNT];
static size_t dma_bytes, cached_bytes;
static struct sanm_chain chain;
static u64 chain_serial;
static u64 final_read_chain, ctc_consumed_chain;
static struct sanm_slab ctc_bank;
#define SANM_REG_CTC 0x134U
#define SANM_CTC_OPCODE 0x43544301U
static u32 last_sequence;
static int completion_irq;
static u64 irq_time;
static bool ready, fault, retained;
static bool request_resident;
static DEFINE_MUTEX(job_lock);
static DECLARE_COMPLETION(job_done);
static atomic64_t irq_state = ATOMIC64_INIT(IRQ_DISARMED);
static atomic64_t opened = ATOMIC64_INIT(0);

module_param_named(resident, request_resident, bool, 0400);
MODULE_PARM_DESC(resident, "Attempt all 70 banks in low coherent DDR, then fall back to single-bank staging");

static void *payload(const struct sanm_slab *slab)
{
	return slab->allocation + SANM_GUARD;
}

static dma_addr_t address(const struct sanm_slab *slab)
{
	return slab->dma + SANM_GUARD;
}

static void slab_free(struct sanm_slab *slab)
{
	size_t bytes = slab->capacity + 2 * SANM_GUARD;
	if (!slab->allocation)
		return;
	dma_free_coherent(&pdev->dev, bytes, slab->allocation, slab->dma);
	dma_bytes -= bytes;
	*slab = (struct sanm_slab){0};
}

static int slab_alloc(struct sanm_slab *slab, size_t capacity)
{
	const u64 limit = BIT_ULL(SANM_DMA_BITS);
	size_t bytes = capacity + 2 * SANM_GUARD;

	slab->allocation = dma_alloc_coherent(&pdev->dev, bytes, &slab->dma, GFP_KERNEL);
	if (!slab->allocation)
		return -ENOMEM;
	slab->capacity = capacity;
	dma_bytes += bytes;
	if (!IS_ALIGNED(slab->dma, SANM_GUARD) || slab->dma >= limit || bytes > limit - slab->dma) {
		slab_free(slab);
		return -ERANGE;
	}
	memset(slab->allocation, SANM_POISON, SANM_GUARD);
	memset(payload(slab) + capacity, SANM_POISON, SANM_GUARD);
	return 0;
}

static bool guards_intact(const struct sanm_slab *slab, size_t active_bytes)
{
	return !memchr_inv(slab->allocation, SANM_POISON, SANM_GUARD) &&
	       !memchr_inv(payload(slab) + active_bytes, SANM_POISON, SANM_GUARD) &&
	       !memchr_inv(payload(slab) + slab->capacity, SANM_POISON, SANM_GUARD);
}

#include "prefetch.inc"

static int verify_firmware(const struct firmware *fw, const struct sanm_asset *asset)
{
	struct crypto_shash *tfm;
	struct shash_desc *desc;
	u8 sum[SANM_SHA256_BYTES];
	int rc;

	if (fw->size != asset->bytes)
		return -EBADMSG;
	tfm = crypto_alloc_shash("sha256", 0, 0);
	if (IS_ERR(tfm))
		return PTR_ERR(tfm);
	desc = kzalloc(sizeof(*desc) + crypto_shash_descsize(tfm), GFP_KERNEL);
	if (!desc) {
		crypto_free_shash(tfm);
		return -ENOMEM;
	}
	desc->tfm = tfm;
	rc = crypto_shash_digest(desc, fw->data, fw->size, sum);
	kfree(desc);
	crypto_free_shash(tfm);
	return rc ?: (memcmp(sum, asset->sha, sizeof(sum)) ? -EBADMSG : 0);
}

static int load_firmware(const struct sanm_asset *asset, const struct firmware **fw)
{
	int rc = request_firmware_direct(fw, asset->name, &pdev->dev);

	if (rc)
		return rc;
	rc = verify_firmware(*fw, asset);
	if (rc) {
		release_firmware(*fw);
		*fw = NULL;
	}
	return rc;
}

static void release_storage(void)
{
	unsigned int i;

	for (i = 0; i < SANM_LAYER_COUNT; ++i) {
		if (cached[i]) {
			release_firmware(cached[i]);
			cached[i] = NULL;
		}
		slab_free(&resident[i]);
	}
	cached_bytes = 0;
	slab_free(&ctc_bank);
	slab_free(&alternate_stage);
	slab_free(&staging);
	slab_free(&accumulator);
	slab_free(&packed);
	slab_free(&branch);
	slab_free(&work);
	slab_free(&tensor[1]);
	slab_free(&tensor[0]);
}

static int prepare_storage(void)
{
	const struct firmware *image;
	size_t largest = 0;
	unsigned int i;
	int rc;

	/* Reserve the largest contiguous extent before fragmenting low CMA. */
	rc = slab_alloc(&ctc_bank, sanm_vocab.bytes);
	if (rc)
		return rc;
	rc = load_firmware(&sanm_vocab, &image);
	if (rc) {
		dev_err(&pdev->dev, "CTC vocabulary rejected: %d\n", rc);
		return rc;
	}
	memcpy(payload(&ctc_bank), image->data, image->size);
	release_firmware(image);
	rc = slab_alloc(&tensor[0], SANM_TENSOR_CAP);
	if (!rc)
		rc = slab_alloc(&tensor[1], SANM_TENSOR_CAP);
	if (!rc)
		rc = slab_alloc(&work, SANM_WORK_BYTES);
	if (!rc)
		rc = slab_alloc(&branch, SANM_BRANCH_BYTES);
	if (!rc)
		rc = slab_alloc(&packed, SANM_PACKED_BYTES);
	if (!rc)
		rc = slab_alloc(&accumulator, SANM_ACC_BYTES);
	if (rc)
		return rc;
	for (i = 0; i < SANM_LAYER_COUNT; ++i)
		largest = max(largest, sanm_banks[i].file.bytes);
	if (request_resident) {
		for (i = 0; i < SANM_LAYER_COUNT; ++i) {
			rc = slab_alloc(&resident[i], sanm_banks[i].file.bytes);
			if (rc)
				break;
		}
		if (rc) {
			dev_warn(&pdev->dev, "all-bank allocation stopped at layer %u (%d), using staged DMA\n", i, rc);
			while (i)
				slab_free(&resident[--i]);
		}
	}
	if (!resident[0].allocation) {
		rc = slab_alloc(&staging, largest);
		if (rc)
			return rc;
	}
	for (i = 0; i < SANM_LAYER_COUNT; ++i) {
		rc = load_firmware(&sanm_banks[i].file, &image);
		if (rc) {
			dev_err(&pdev->dev, "layer %u weight bank rejected: %d\n", i, rc);
			return rc;
		}
		if (staging.allocation) {
			cached[i] = image;
			cached_bytes += image->size;
		} else {
			memcpy(payload(&resident[i]), image->data, image->size);
			release_firmware(image);
		}
	}
	return 0;
}

static u32 sanm_mmio_read(unsigned int offset)
{
	return readl(regs + offset);
}

static void sanm_mmio_write(unsigned int offset, u32 value)
{
	writel(value, regs + offset);
}

static void set_pointer(unsigned int offset, dma_addr_t dma)
{
	sanm_mmio_write(offset, lower_32_bits(dma));
}

static void isolate(int rc, bool unknown)
{
	WRITE_ONCE(fault, true);
	if (unknown)
		retained = true;
	atomic64_set(&irq_state, IRQ_DISARMED);
	chain = (struct sanm_chain){0};
	disable_irq(completion_irq);
	dev_err(&pdev->dev, "stopped at sequence %u (%d), DMA ownership %s\n", last_sequence, rc,
		unknown ? "unknown; retaining buffers" : "drained");
}

static irqreturn_t on_irq(int number, void *unused)
{
	/* The GIC masks the physical line. Only process context touches AXI-Lite. */
	disable_irq_nosync(number);
	WRITE_ONCE(irq_time, ktime_get_raw_fast_ns());
	if (atomic64_cmpxchg(&irq_state, IRQ_ARMED, IRQ_SEEN) != IRQ_ARMED)
		WRITE_ONCE(fault, true);
	complete(&job_done);
	return IRQ_HANDLED;
}

static bool eligible(void)
{
	return READ_ONCE(ready) && !READ_ONCE(fault) && d4_lease_present(&lease);
}

static int execute_job(struct sanm_run *receipt, bool prepare_next,
                       u64 *prefetch_begin, u64 *prefetch_end)
{
	unsigned long deadline, remaining, current_tick;
	u32 status, seq;
	bool unknown = true;
	int rc;

	if (!eligible()) {
		rc = -ESTALE;
		unknown = false;
		goto failed;
	}
	/* A partial or missing native snapshot must never expose the previous job. */
	memset(payload(&work) + SANM_METRICS_SLOT, 0, sizeof(u32));
	memset(payload(&work) + SANM_METRICS_SLOT + 31 * sizeof(u32), 0, sizeof(u32));
	dma_wmb();
	reinit_completion(&job_done);
	atomic64_set(&irq_state, IRQ_ARMED);
	receipt->sequence = ++last_sequence;
	receipt->started_ns = ktime_get_raw_fast_ns();
	deadline = jiffies + msecs_to_jiffies(SANM_TIMEOUT_MS);
	sanm_mmio_write(SANM_REG_START, last_sequence);
	if (prepare_next) {
		/* The current job can only address its own immutable weight slot.
		 * Reserving the other slot needs no second doorbell or DMA engine. */
		*prefetch_begin = ktime_get_raw_fast_ns();
		fill_weight_slot(weight_slot(receipt->layer + 1), receipt->layer + 1);
		*prefetch_end = ktime_get_raw_fast_ns();
	}
	current_tick = jiffies;
	remaining = time_before(current_tick, deadline) ? deadline - current_tick : 0;
	if (!try_wait_for_completion(&job_done) &&
	    (!remaining || !wait_for_completion_timeout(&job_done, remaining))) {
		/* Lost IRQ or lost control. No further AXI read, ACK, cancel or reset. */
		rc = -ETIMEDOUT;
		goto failed;
	}
	receipt->irq_ns = READ_ONCE(irq_time);
	if (!eligible() || atomic64_read(&irq_state) != IRQ_SEEN || receipt->irq_ns < receipt->started_ns) {
		rc = -EIO;
		goto failed;
	}
	status = sanm_mmio_read(SANM_REG_STATUS);
	seq = sanm_mmio_read(SANM_REG_DONE_SEQ);
	receipt->status = status;
	receipt->result = sanm_mmio_read(SANM_REG_RESULT);
	if (!(status & SANM_ST_COMPLETE) || seq != last_sequence || status & SANM_ST_BUSY) {
		rc = -EPROTO;
		goto failed;
	}
	unknown = !(status & SANM_ST_DRAINED) || (status & SANM_ST_UNKNOWN);
	if (unknown) {
		rc = -EIO;
		goto failed;
	}
	dma_rmb();
	receipt->drained_ns = ktime_get_raw_fast_ns();
	sanm_mmio_write(SANM_REG_ACK, seq);
	if (sanm_mmio_read(SANM_REG_DONE_SEQ)) {
		rc = -EPROTO;
		goto failed;
	}
	if (status != (SANM_ST_COMPLETE | SANM_ST_DRAINED) || receipt->result ||
	    sanm_mmio_read(SANM_REG_STATUS) != SANM_ST_READY) {
		rc = -EIO;
		goto failed;
	}
	return 0;
failed:
	isolate(rc, unknown);
	return rc;
}

static int run_layer(struct sanm_run *receipt)
{
	const struct sanm_bank *bank = &sanm_banks[receipt->layer];
	struct sanm_slab *input = &tensor[chain.slot], *output = &tensor[chain.slot ^ 1];
	struct sanm_slab *weights = weight_slot(receipt->layer);
	size_t input_bytes = sanm_tensor_bytes(chain.rows, sanm_input_width(receipt->layer));
	size_t output_bytes = sanm_tensor_bytes(chain.rows, SANM_WIDTH);
	bool unknown = true;
	bool hit = chain_uses_prefetch && prepared_chain == chain.id && prepared_layer == receipt->layer;
	bool prepare_next = chain_uses_prefetch && receipt->layer + 1 < SANM_LAYER_COUNT;
	u64 prefetch_begin = 0, prefetch_end = 0, overlap_end;
	int rc;

	if (last_sequence == U32_MAX)
		return -EOVERFLOW;
	if (sanm_mmio_read(SANM_REG_STATUS) != SANM_ST_READY || sanm_mmio_read(SANM_REG_DONE_SEQ)) {
		rc = -EBUSY;
		goto failed;
	}
	if (hit && !guards_intact(weights, bank->file.bytes)) {
		rc = -EOVERFLOW;
		unknown = false;
		goto failed;
	}
	if (staging.allocation && !hit) {
		u64 begin = ktime_get_raw_fast_ns();

		fill_weight_slot(weights, receipt->layer);
		receipt->weights_copy_ns = ktime_get_raw_fast_ns() - begin;
	}
	memset(payload(output) + output_bytes, SANM_POISON, SANM_GUARD);
	set_pointer(SANM_REG_INPUT, address(input));
	set_pointer(SANM_REG_OUTPUT, address(output));
	set_pointer(SANM_REG_WEIGHTS, address(weights));
	set_pointer(SANM_REG_WEIGHT_SUMS, address(weights) + bank->sums_offset);
	set_pointer(SANM_REG_PARAMETERS, address(weights) + bank->params_offset);
	set_pointer(SANM_REG_WORKSPACE, address(&work));
	set_pointer(SANM_REG_BRANCH, address(&branch));
	set_pointer(SANM_REG_PACKED, address(&packed));
	set_pointer(SANM_REG_ACCUMULATOR, address(&accumulator));
	sanm_mmio_write(SANM_REG_ROWS, chain.rows);
	sanm_mmio_write(SANM_REG_VALID_ROWS, chain.valid_rows);
	sanm_mmio_write(SANM_REG_WIDTH, sanm_input_width(receipt->layer));
	rc = execute_job(receipt, prepare_next, &prefetch_begin, &prefetch_end);
	if (rc)
		return rc;
	unknown = false;
	if (!guards_intact(input, input_bytes) || !guards_intact(output, output_bytes) ||
	    !guards_intact(weights, bank->file.bytes) || !guards_intact(&work, work.capacity) ||
	    !guards_intact(&branch, branch.capacity) || !guards_intact(&packed, packed.capacity) ||
	    !guards_intact(&accumulator, accumulator.capacity)) {
		rc = -EOVERFLOW;
		goto failed;
	}
	atomic64_set(&irq_state, IRQ_DISARMED);
	enable_irq(completion_irq);
	if (hit)
		++prefetch_hits;
	prepared_chain = 0;
	if (prepare_next) {
		overlap_end = min(prefetch_end, receipt->irq_ns);
		prefetch_ns += prefetch_end - prefetch_begin;
		if (overlap_end > prefetch_begin)
			prefetch_overlap_ns += overlap_end - prefetch_begin;
		++prefetch_copies;
		prepared_chain = chain.id;
		prepared_layer = receipt->layer + 1;
	}
	sanm_commit_layer(&chain);
	return 0;

failed:
	isolate(rc, unknown);
	return rc;
}

static long read_info(void __user *arg)
{
	struct sanm_info info = { .abi_version = SANM_ABI_VERSION, .layers = SANM_LAYER_COUNT,
		.max_rows = SANM_MAX_ROWS, .chain = chain.id, .next_layer = chain.next_layer,
		.last_sequence = last_sequence, .dma_bytes = dma_bytes, .cached_bank_bytes = cached_bytes };

	if (eligible())
		info.flags |= SANM_INFO_READY | SANM_INFO_CTC;
	if (fault || !d4_lease_present(&lease))
		info.flags |= SANM_INFO_FAULT;
	if (retained)
		info.flags |= SANM_INFO_RETAINED;
	if (staging.allocation)
		info.flags |= SANM_INFO_STAGED;
	if (chain.needs_host)
		info.flags |= SANM_INFO_NEEDS_HOST;
	memcpy(info.model_sha256, sanm_model_sha, sizeof(info.model_sha256));
	memcpy(info.bank_manifest_sha256, sanm_bank_manifest, sizeof(info.bank_manifest_sha256));
	memcpy(info.build_id, d4_identity, sizeof(info.build_id));
	return copy_to_user(arg, &info, sizeof(info)) ? -EFAULT : 0;
}

static long begin_chain(void __user *arg)
{
	struct sanm_begin req;
	bool enable_prefetch;
	struct sanm_slab *slot = &tensor[chain.slot ^ 1];
	u64 begin;
	int rc;

	if (copy_from_user(&req, arg, sizeof(req)))
		return -EFAULT;
	if (req.chain || !req.input || req.copy_ns)
		return -EINVAL;
	rc = sanm_check_begin(req.rows, req.valid_rows, req.first_layer, req.bytes);
	if (rc)
		return rc;
	if (chain_serial == U64_MAX)
		return -EOVERFLOW;
	/* Allocate before publishing a new chain. A failed BEGIN must leave
	 * the existing chain's slot selection and prepared-bank tag intact. */
	enable_prefetch = READ_ONCE(request_prefetch) && staging.allocation;
	if (enable_prefetch && !alternate_stage.allocation) {
		rc = slab_alloc(&alternate_stage, staging.capacity);
		if (rc)
			return rc;
	}
	begin = ktime_get_raw_fast_ns();
	if (copy_from_user(payload(slot), u64_to_user_ptr(req.input), req.bytes))
		return -EFAULT;
	memset(payload(slot) + req.bytes, SANM_POISON, SANM_GUARD);
	req.copy_ns = ktime_get_raw_fast_ns() - begin;
	req.chain = chain_serial + 1;
	if (copy_to_user(arg, &req, sizeof(req)))
		return -EFAULT;
	++chain_serial;
	chain_uses_prefetch = enable_prefetch;
	prepared_chain = 0;
	sanm_set_begin(&chain, req.chain, req.rows, req.valid_rows, req.first_layer);
	return 0;
}

static long submit_layer(void __user *arg)
{
	struct sanm_run receipt;
	int rc;

	if (copy_from_user(&receipt, arg, sizeof(receipt)))
		return -EFAULT;
	if (receipt.sequence || receipt.status || receipt.result || receipt.entered_ns || receipt.weights_copy_ns ||
	    receipt.started_ns || receipt.irq_ns || receipt.drained_ns || receipt.returned_ns)
		return -EINVAL;
	rc = sanm_check_run(&chain, receipt.chain, receipt.layer);
	if (rc)
		return rc;
	receipt.entered_ns = ktime_get_raw_fast_ns();
	rc = run_layer(&receipt);
	receipt.returned_ns = ktime_get_raw_fast_ns();
	if (copy_to_user(arg, &receipt, sizeof(receipt)))
		return -EFAULT;
	return rc;
}

static long transfer_activation(void __user *arg, bool replace)
{
	struct sanm_transfer req;
	struct sanm_slab *slot = &tensor[chain.slot ^ replace];
	u64 begin;
	int rc;

	if (copy_from_user(&req, arg, sizeof(req)))
		return -EFAULT;
	if (!req.data || req.reserved || req.copy_ns)
		return -EINVAL;
	rc = sanm_check_transfer(&chain, req.chain, req.bytes, replace);
	if (rc)
		return rc;
	begin = ktime_get_raw_fast_ns();
	if (replace) {
		if (copy_from_user(payload(slot), u64_to_user_ptr(req.data), req.bytes))
			return -EFAULT;
		memset(payload(slot) + req.bytes, SANM_POISON, SANM_GUARD);
	} else if (copy_to_user(u64_to_user_ptr(req.data), payload(slot), req.bytes)) {
		return -EFAULT;
	}
	req.copy_ns = ktime_get_raw_fast_ns() - begin;
	if (copy_to_user(arg, &req, sizeof(req)))
		return -EFAULT;
	if (replace)
		sanm_accept_replacement(&chain);
	else {
		sanm_note_read(&chain);
		if (chain.next_layer == SANM_LAYER_COUNT)
			final_read_chain = chain.id;
	}
	return 0;
}

#include "ctc.inc"
#include "sanm_metrics.inc"

static long sanm_ioctl(struct file *file, unsigned int cmd, unsigned long user)
{
	void __user *arg = (void __user *)user;
	long rc;

	mutex_lock(&job_lock);
	if (cmd == SANM_INFO) {
		rc = read_info(arg);
	} else if (!eligible()) {
		rc = -EIO;
	} else {
		switch (cmd) {
		case SANM_BEGIN: rc = begin_chain(arg); break;
		case SANM_RUN: rc = submit_layer(arg); break;
		case SANM_CTC: rc = submit_ctc(arg); break;
		case SANM_METRICS:
			rc = chain.id && chain.id == ctc_consumed_chain ? -ESTALE : read_native_metrics(arg);
			break;
		case SANM_READ: rc = transfer_activation(arg, false); break;
		case SANM_REPLACE: rc = transfer_activation(arg, true); break;
		default: rc = -ENOTTY;
		}
	}
	mutex_unlock(&job_lock);
	return rc;
}

#ifdef CONFIG_COMPAT
static long sanm_compat_ioctl(struct file *file, unsigned int cmd, unsigned long user)
{
	return sanm_ioctl(file, cmd, (unsigned long)compat_ptr(user));
}
#endif

static int sanm_open(struct inode *inode, struct file *file)
{
	if (!eligible())
		return -ENODEV;
	return atomic64_cmpxchg(&opened, 0, 1) ? -EBUSY : nonseekable_open(inode, file);
}

static int sanm_close(struct inode *inode, struct file *file)
{
	mutex_lock(&job_lock);
	chain = (struct sanm_chain){0};
	atomic64_set(&opened, 0);
	mutex_unlock(&job_lock);
	return 0;
}

static const struct file_operations sanm_ops = {
	.owner = THIS_MODULE, .open = sanm_open, .release = sanm_close,
	.unlocked_ioctl = sanm_ioctl, .llseek = no_llseek,
#ifdef CONFIG_COMPAT
	.compat_ioctl = sanm_compat_ioctl,
#endif
};

static struct miscdevice sanm_node = {
	.minor = MISC_DYNAMIC_MINOR, .name = "fz-sanm-live", .fops = &sanm_ops, .mode = 0600,
};

static int configure_dma(struct device *dev)
{
	const u64 mask = DMA_BIT_MASK(SANM_DMA_BITS);
	u64 bus, cpu, size;
	int rc = of_dma_get_range(dev->of_node, &bus, &cpu, &size);

	if (rc)
		return rc;
	if (bus || cpu || size != mask + 1 || !dev->dma_mask || (*dev->dma_mask & mask) != mask ||
	    (dev->coherent_dma_mask & mask) != mask || dev->dma_pfn_offset || !get_dma_ops(dev) ||
	    of_dma_is_coherent(dev->of_node))
		return -ERANGE;
	rc = dma_set_mask_and_coherent(dev, mask);
	if (rc)
		return rc;
	return *dev->dma_mask == mask && dev->coherent_dma_mask == mask ? 0 : -ERANGE;
}

static int load_platform(struct device *dev)
{
	struct device_node *node;
	struct fpga_image_info config = {0};
	const struct firmware *image;
	int rc;

	if (!fz_of_legacy_idle())
		return -EBUSY;
	node = of_parse_phandle(dev->of_node, "fpga-mgr", 0);
	if (!node || !of_device_is_compatible(node, "xlnx,zynqmp-pcap-fpga")) {
		of_node_put(node);
		return -ENODEV;
	}
	lease.manager = of_fpga_mgr_get(node);
	of_node_put(node);
	if (IS_ERR_OR_NULL(lease.manager))
		return -EBUSY;
	lease.reset_guard = gpiod_get(dev, "fabric-reset-guard", GPIOD_ASIS);
	if (IS_ERR(lease.reset_guard))
		return PTR_ERR(lease.reset_guard);
	lease.control_reset_guard = gpiod_get(dev, "control-reset-guard", GPIOD_ASIS);
	if (IS_ERR(lease.control_reset_guard))
		return PTR_ERR(lease.control_reset_guard);
	rc = load_firmware(&sanm_pcap, &image);
	if (rc)
		return rc;
	rc = fz_of_board_map(&lease);
	if (!rc) {
		observer.failed_stage = "pcap";
		rc = fpga_mgr_buf_load(lease.manager, &config, (const char *)image->data, image->size);
	}
	release_firmware(image);
	return rc ?: fz_of_board_prepare(&lease);
}

static int check_overlay(struct device_node *node)
{
	const char *text;
	u32 bytes;
	if (of_property_read_u32(node, "edgespeech,pcap-bytes", &bytes) || bytes != sanm_pcap.bytes ||
	    of_property_read_string(node, "edgespeech,pcap-sha256", &text) || strcmp(text, SANM_PCAP_SHA_HEX) ||
	    of_property_read_string(node, "edgespeech,xsa-sha256", &text) || strcmp(text, SANM_XSA_SHA_HEX) ||
	    of_property_read_string(node, "edgespeech,build-id", &text) || strcmp(text, SANM_BUILD_ID_HEX))
		return -EBADMSG;
	return 0;
}

static int publish_device(void)
{
	unsigned int i;
	int irq, rc;

	if (!d4_first_hpm_ready(&lease))
		return -ESTALE;
	if (sanm_mmio_read(SANM_REG_ID) != SANM_CORE_ID || sanm_mmio_read(SANM_REG_ABI) != SANM_ABI_VERSION ||
	    sanm_mmio_read(SANM_REG_STATUS) != SANM_ST_READY || sanm_mmio_read(SANM_REG_DONE_SEQ) ||
	    sanm_mmio_read(SANM_REG_ACTIVE_SEQ) || sanm_mmio_read(SANM_REG_IRQ_ENABLE))
		return -EBADMSG;
	for (i = 0; i < sizeof(d4_identity); i += 4) {
		if (sanm_mmio_read(SANM_REG_BUILD_ID + i) != d4_get32(d4_identity + i))
			return -EBADMSG;
	}
	if (sanm_mmio_read(SANM_REG_CTC) != SANM_CTC_OPCODE)
		return -EBADMSG;
	observer.failed_stage = "irq";
	irq = platform_get_irq(pdev, 0);
	if (irq <= 0)
		return irq ?: -ENXIO;
	completion_irq = irq;
	rc = request_irq(irq, on_irq, IRQF_TRIGGER_HIGH, "fz-sanm-live", &lease);
	if (rc)
		return rc;
	sanm_mmio_write(SANM_REG_IRQ_ENABLE, 1);
	if (sanm_mmio_read(SANM_REG_IRQ_ENABLE) != 1 || fault) {
		rc = -EIO;
		goto free_interrupt;
	}
	WRITE_ONCE(ready, true);
	rc = misc_register(&sanm_node);
	if (!rc)
		return 0;
	WRITE_ONCE(ready, false);

free_interrupt:
	sanm_mmio_write(SANM_REG_IRQ_ENABLE, 0);
	free_irq(irq, &lease);
	return rc;
}

static int maintain(void *unused)
{
	struct device *dev = &pdev->dev;
	struct resource *resource;
	u64 began = ktime_get_raw_fast_ns();
	unsigned int i;
	int rc;

	observer.failed_stage = "sealed-overlay-identity";
	rc = check_overlay(dev->of_node);
	if (rc)
		goto failed;
	observer.failed_stage = "of-dma-range";
	rc = configure_dma(dev);
	if (rc)
		goto failed;
	observer.failed_stage = "sealed-model-banks";
	rc = prepare_storage();
	if (rc)
		goto failed;
	dev_info(dev, "prepared DMA bytes=%zu ordinary bank bytes=%zu elapsed_ns=%llu\n",
		 dma_bytes, cached_bytes, ktime_get_raw_fast_ns() - began);
	observer.failed_stage = "control-resource";
	resource = platform_get_resource(pdev, IORESOURCE_MEM, 0);
	if (!resource || resource->start != SANM_CTRL_BASE || resource_size(resource) != SANM_CTRL_SIZE) {
		rc = -EINVAL;
		goto failed;
	}
	if (!request_mem_region(resource->start, resource_size(resource), "fz-sanm-live")) {
		rc = -EBUSY;
		goto failed;
	}
	regs = ioremap(resource->start, resource_size(resource));
	if (!regs) {
		rc = -ENOMEM;
		goto failed;
	}
	observer.failed_stage = "manager";
	rc = load_platform(dev);
	if (rc)
		goto failed;
	observer.failed_stage = "first-hpm-identity";
	rc = publish_device();
	if (rc)
		goto failed;
	dev_info(dev, "200 MHz SANM ready, IRQ %d, staged=%u\n", completion_irq, !!staging.allocation);
	goto hold;

failed:
	WRITE_ONCE(fault, true);
	/* No doorbell can have been published before a successful misc registration. */
	release_storage();
	dev_err(dev, "preparation refused at %s (%d)\n", observer.failed_stage, rc);
hold:
	for (i = 0; i < observer.d4_frames; ++i)
		dev_info(dev, "D4 frame %u %llu %llu %*phN\n", i, observer.d4_frame[i].lo_ns,
			observer.d4_frame[i].hi_ns, D4_FRAME_LEN, observer.d4_frame[i].bytes);
	/* The factory FPGA manager and buffers are owned until supervised reboot. */
	while (!kthread_should_stop())
		schedule_timeout_interruptible(HZ * 30);
	return 0;
}

static int tree_changed(struct notifier_block *self, unsigned long action, void *event)
{
	struct of_reconfig_data *change = event;
	struct device_node *node = observer.dev ? observer.dev->of_node : NULL;

	if (node && (change->dn == node || change->dn == node->parent) &&
	    action != OF_RECONFIG_ATTACH_NODE) {
		bool first = !READ_ONCE(observer.removed);

		WRITE_ONCE(observer.removed, true);
		atomic_inc(&fz_of_tree_revision);
		complete(&job_done);
		if (first)
			dev_err(observer.dev, "SANM D4 DIAG OF revoke action=%lu node=%s property=%s revision=%d\n",
				action, change->dn->full_name, change->prop ? change->prop->name : "-",
				atomic_read(&fz_of_tree_revision));
	}
	return NOTIFY_OK;
}

static struct notifier_block tree_notifier = { .notifier_call = tree_changed };

static int core_probe(struct platform_device *platform)
{
	struct device_node *expected = of_find_node_by_path(SANM_NODE_PATH);
	bool match = expected && platform->dev.of_node == expected;
	struct task_struct *worker;
	int rc;

	of_node_put(expected);
	if (pdev || !match || !READ_ONCE(sanm_pcap.bytes))
		return -ENODEV;
	if (!get_device(&platform->dev))
		return -ENODEV;
	pdev = platform;
	observer.dev = &pdev->dev;
	lease.tree_revision = atomic_read(&fz_of_tree_revision);
	worker = kthread_run(maintain, NULL, "fz_sanm_owner");
	if (!IS_ERR(worker))
		return 0;
	rc = PTR_ERR(worker);
	observer.dev = NULL;
	pdev = NULL;
	put_device(&platform->dev);
	return rc;
}

static int bus_probe(struct platform_device *platform)
{
	struct device_node *expected = of_find_node_by_path(SANM_BUS_PATH);
	bool match = expected && platform->dev.of_node == expected;

	of_node_put(expected);
	if (!match || of_get_child_count(platform->dev.of_node) != 1)
		return -ENODEV;
	return of_platform_populate(platform->dev.of_node, NULL, NULL, &platform->dev);
}

static const struct of_device_id core_ids[] = { { .compatible = "edgespeech,sensevoice-sanm-v1" }, {} };
static const struct of_device_id bus_ids[] = { { .compatible = "edgespeech,sensevoice-sanm-dma-bus" }, {} };
static struct platform_driver core_driver = {
	.probe = core_probe,
	.driver = { .name = "fz-sanm-live", .of_match_table = core_ids, .suppress_bind_attrs = true },
};
static struct platform_driver bus_driver = {
	.probe = bus_probe,
	.driver = { .name = "fz-sanm-owner", .of_match_table = bus_ids, .suppress_bind_attrs = true },
};

static int __init sanm_init(void)
{
	int rc = of_reconfig_notifier_register(&tree_notifier);

	if (rc)
		return rc;
	rc = platform_driver_register(&core_driver);
	if (!rc) {
		rc = platform_driver_register(&bus_driver);
		if (!rc)
			return 0;
		platform_driver_unregister(&core_driver);
	}
	of_reconfig_notifier_unregister(&tree_notifier);
	return rc;
}

module_init(sanm_init);
/* The preparation owner and quarantined DMA mappings are boot-lifetime resources. */
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("FZ3B SenseVoice SANM fixed graph driver, platform ABI v1");
