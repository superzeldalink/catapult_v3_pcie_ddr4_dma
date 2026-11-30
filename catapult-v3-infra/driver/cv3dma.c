// SPDX-License-Identifier: GPL-2.0
/*
 * cv3dma: Linux driver for the Catapult v3 shell (catapult-v3-infra, docs/socket.md).
 *
 *   /dev/cv3dma0  ioctl CV3_READ_REG / CV3_WRITE_REG   32-bit access to BAR4 (accelerator csr at BAR4 + 0x80000)
 *                 pwrite(fd, buf, n, addr)             host -> card DMA to Avalon address addr
 *                 pread(fd, buf, n, addr)              card -> host DMA from Avalon address addr
 *   DDR4 channel A is at Avalon address 0x2_0000_0000, channel B at 0x4_0000_0000 (2 GiB each). addr and n must be
 *   multiples of 64. MSIs (accelerator interrupt and DMA completions) are counted in /proc/interrupts ("cv3dma").
 *                 ioctl CV3_WAIT_IRQ                   sleep until the MSI count differs from `count` or `timeout_ms`
 *                                                      passes; returns the count (the host then reads its status)
 *
 * DMA: the PCIe hard IP's descriptor controller (BAR0), programmed as in the repository's linux/driver/altera_dma.c
 * (Intel's example driver): a table of 128 descriptors in host memory; writing a descriptor's index to the last
 * pointer register starts the descriptors up to it, and each one sets its done flag in the table header.
 * One descriptor per chunk of at most CHUNK bytes through a coherent bounce buffer; completion is polled.
 */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/miscdevice.h>
#include <linux/fs.h>
#include <linux/uaccess.h>
#include <linux/wait.h>
#include <linux/atomic.h>
#include <linux/dma-mapping.h>
#include <linux/interrupt.h>
#include <linux/mutex.h>
#include <linux/delay.h>
#include <linux/jiffies.h>

#define DRV_NAME   "cv3dma"
#define PCI_VID    0x1172
#define PCI_DID    0xE003

/* descriptor controller registers (BAR0) */
#define RD_SRC_LOW   0x0000   /* read DMA (host -> card): descriptor table address in host memory */
#define RD_SRC_HIGH  0x0004
#define RD_DST_LOW   0x0008   /* the controller's descriptor FIFO (Avalon address) */
#define RD_DST_HIGH  0x000C
#define RD_LAST_PTR  0x0010
#define WR_OFFSET    0x0100   /* write DMA (card -> host): same registers + 0x100 */
#define RD_FIFO      0x80000000u
#define WR_FIFO      0x80002000u

#define NDESC        128
#define CHUNK        (512u * 1024)   /* bytes per descriptor (length field: dwords, 18 bits) */
#define TIMEOUT_MS   2000

#define CSR_WINDOW   0x00100000u     /* BAR4 bytes the register ioctls may touch */

struct cv3_reg {
	__u32 offset;
	__u32 value;
};
#define CV3_READ_REG  _IOWR('a', 1, struct cv3_reg)
#define CV3_WRITE_REG _IOW('a', 2, struct cv3_reg)

struct cv3_wait {
	__u32 count;              /* in: the MSI count the caller has seen; out: the count now */
	__u32 timeout_ms;         /* in: 0 = return at once */
};
#define CV3_WAIT_IRQ  _IOWR('a', 3, struct cv3_wait)

struct desc {
	__le32 src_low, src_high, dst_low, dst_high, ctl_len;
	__le32 reserved[3];
} __packed;

struct table {
	__le32 flags[NDESC];
	struct desc d[NDESC];
} __packed;

struct engine {               /* one direction: read DMA (host -> card) or write DMA (card -> host) */
	u32 regs;                 /* register offset in BAR0 */
	u32 fifo;
	struct table *t;
	dma_addr_t t_bus;
	u32 last;                 /* last descriptor index given to the controller (0xFF: none yet) */
};

struct cv3 {
	struct pci_dev *pdev;
	void __iomem *bar0, *bar4;
	resource_size_t bar4_len;
	struct engine rd, wr;
	void *buf;
	dma_addr_t buf_bus;
	struct mutex lock;
	struct miscdevice misc;
	bool irq;
	atomic_t n_irq;           /* MSIs received */
	wait_queue_head_t irq_wq;
};

static struct cv3 *card;

static irqreturn_t cv3_isr(int irq, void *data)
{
	struct cv3 *c = data;

	atomic_inc(&c->n_irq);   /* also counted by the kernel in /proc/interrupts */
	wake_up_interruptible(&c->irq_wq);
	return IRQ_HANDLED;
}

/* one descriptor: n bytes between host bus address `host` and Avalon address `avl` */
static int run_desc(struct cv3 *c, struct engine *e, u64 src, u64 dst, u32 n)
{
	u32 id = (e->last == 0xFF) ? 0 : (e->last + 1) % NDESC;
	struct desc *d = &e->t->d[id];
	unsigned long end;

	d->src_low = cpu_to_le32(lower_32_bits(src));
	d->src_high = cpu_to_le32(upper_32_bits(src));
	d->dst_low = cpu_to_le32(lower_32_bits(dst));
	d->dst_high = cpu_to_le32(upper_32_bits(dst));
	d->ctl_len = cpu_to_le32((n / 4) | (id << 18));
	WRITE_ONCE(e->t->flags[id], 0);
	wmb();
	iowrite32(lower_32_bits(e->t_bus), c->bar0 + e->regs + RD_SRC_LOW);
	iowrite32(upper_32_bits(e->t_bus), c->bar0 + e->regs + RD_SRC_HIGH);
	if (e->last == 0xFF) {
		iowrite32(e->fifo, c->bar0 + e->regs + RD_DST_LOW);
		iowrite32(0, c->bar0 + e->regs + RD_DST_HIGH);
	}
	wmb();
	iowrite32(id, c->bar0 + e->regs + RD_LAST_PTR);
	e->last = id;
	end = jiffies + msecs_to_jiffies(TIMEOUT_MS);
	while (!READ_ONCE(e->t->flags[id])) {
		if (time_after(jiffies, end)) {
			dev_err(&c->pdev->dev, "%s DMA timeout: %u bytes, descriptor %u\n",
				e == &c->rd ? "read" : "write", n, id);
			return -ETIMEDOUT;
		}
		cpu_relax();
	}
	rmb();
	return 0;
}

static ssize_t cv3_write(struct file *f, const char __user *ubuf, size_t len, loff_t *ppos)
{
	struct cv3 *c = card;
	u64 addr = *ppos;
	size_t done = 0;
	int ret = 0;

	if ((addr | len) & 63)
		return -EINVAL;
	mutex_lock(&c->lock);
	while (done < len) {
		u32 n = min_t(size_t, len - done, CHUNK);

		if (copy_from_user(c->buf, ubuf + done, n)) { ret = -EFAULT; break; }
		ret = run_desc(c, &c->rd, c->buf_bus, addr + done, n);
		if (ret)
			break;
		done += n;
	}
	mutex_unlock(&c->lock);
	*ppos += done;
	return done ? done : ret;
}

static ssize_t cv3_read(struct file *f, char __user *ubuf, size_t len, loff_t *ppos)
{
	struct cv3 *c = card;
	u64 addr = *ppos;
	size_t done = 0;
	int ret = 0;

	if ((addr | len) & 63)
		return -EINVAL;
	mutex_lock(&c->lock);
	while (done < len) {
		u32 n = min_t(size_t, len - done, CHUNK);

		ret = run_desc(c, &c->wr, addr + done, c->buf_bus, n);
		if (ret)
			break;
		if (copy_to_user(ubuf + done, c->buf, n)) { ret = -EFAULT; break; }
		done += n;
	}
	mutex_unlock(&c->lock);
	*ppos += done;
	return done ? done : ret;
}

static long cv3_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	struct cv3 *c = card;
	struct cv3_reg r;

	if (cmd == CV3_WAIT_IRQ) {
		struct cv3_wait w;
		long t;

		if (copy_from_user(&w, (void __user *)arg, sizeof(w)))
			return -EFAULT;
		if (!c->irq)
			return -ENODEV;
		t = wait_event_interruptible_timeout(c->irq_wq, (u32)atomic_read(&c->n_irq) != w.count,
						     msecs_to_jiffies(w.timeout_ms));
		if (t < 0)
			return t;    /* a signal */
		w.count = atomic_read(&c->n_irq);
		return copy_to_user((void __user *)arg, &w, sizeof(w)) ? -EFAULT : 0;
	}
	if (cmd != CV3_READ_REG && cmd != CV3_WRITE_REG)
		return -ENOTTY;
	if (copy_from_user(&r, (void __user *)arg, sizeof(r)))
		return -EFAULT;
	if ((r.offset & 3) || r.offset >= min_t(resource_size_t, c->bar4_len, CSR_WINDOW))
		return -EINVAL;
	if (cmd == CV3_WRITE_REG) {
		iowrite32(r.value, c->bar4 + r.offset);
		return 0;
	}
	r.value = ioread32(c->bar4 + r.offset);
	return copy_to_user((void __user *)arg, &r, sizeof(r)) ? -EFAULT : 0;
}

static const struct file_operations cv3_fops = {
	.owner = THIS_MODULE,
	.read = cv3_read,
	.write = cv3_write,
	.unlocked_ioctl = cv3_ioctl,
	.llseek = default_llseek,
};

static int engine_init(struct cv3 *c, struct engine *e, u32 regs, u32 fifo)
{
	e->regs = regs;
	e->fifo = fifo;
	e->last = ioread32(c->bar0 + regs + RD_LAST_PTR) & 0xFF;   /* 0xFF after reset */
	e->t = dma_alloc_coherent(&c->pdev->dev, sizeof(struct table), &e->t_bus, GFP_KERNEL);
	return e->t ? 0 : -ENOMEM;
}

static int cv3_probe(struct pci_dev *pdev, const struct pci_device_id *id)
{
	struct cv3 *c;
	int ret;

	if (card)
		return -EBUSY;                     /* one card per host */
	c = devm_kzalloc(&pdev->dev, sizeof(*c), GFP_KERNEL);
	if (!c)
		return -ENOMEM;
	c->pdev = pdev;
	mutex_init(&c->lock);
	init_waitqueue_head(&c->irq_wq);
	ret = pcim_enable_device(pdev);
	if (ret)
		return ret;
	pci_set_master(pdev);
	c->bar0 = pcim_iomap(pdev, 0, 0);
	c->bar4 = pcim_iomap(pdev, 4, 0);
	if (!c->bar0 || !c->bar4)
		return -ENOMEM;
	c->bar4_len = pci_resource_len(pdev, 4);
	ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(64));
	if (ret)
		ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
	if (ret)
		return ret;
	ret = engine_init(c, &c->rd, 0, RD_FIFO);
	if (!ret)
		ret = engine_init(c, &c->wr, WR_OFFSET, WR_FIFO);
	c->buf = ret ? NULL : dma_alloc_coherent(&pdev->dev, CHUNK, &c->buf_bus, GFP_KERNEL);
	if (!c->buf) {
		ret = -ENOMEM;
		goto free;
	}
	if (pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_MSI) == 1 &&
	    request_irq(pci_irq_vector(pdev, 0), cv3_isr, 0, DRV_NAME, c) == 0)
		c->irq = true;
	else
		dev_warn(&pdev->dev, "no MSI: interrupts are not counted\n");
	c->misc.minor = MISC_DYNAMIC_MINOR;
	c->misc.name = "cv3dma0";
	c->misc.fops = &cv3_fops;
	c->misc.mode = 0666;
	ret = misc_register(&c->misc);
	if (ret)
		goto free;
	pci_set_drvdata(pdev, c);
	card = c;
	dev_info(&pdev->dev, "cv3dma0: BAR4 %llu KiB, MSI %s\n", (u64)c->bar4_len >> 10, c->irq ? "on" : "off");
	return 0;
free:
	if (c->irq) {
		free_irq(pci_irq_vector(pdev, 0), c);
		pci_free_irq_vectors(pdev);
	}
	if (c->buf)
		dma_free_coherent(&pdev->dev, CHUNK, c->buf, c->buf_bus);
	if (c->wr.t)
		dma_free_coherent(&pdev->dev, sizeof(struct table), c->wr.t, c->wr.t_bus);
	if (c->rd.t)
		dma_free_coherent(&pdev->dev, sizeof(struct table), c->rd.t, c->rd.t_bus);
	return ret;
}

static void cv3_remove(struct pci_dev *pdev)
{
	struct cv3 *c = pci_get_drvdata(pdev);

	misc_deregister(&c->misc);
	if (c->irq) {
		free_irq(pci_irq_vector(pdev, 0), c);
		pci_free_irq_vectors(pdev);
	}
	dma_free_coherent(&pdev->dev, CHUNK, c->buf, c->buf_bus);
	dma_free_coherent(&pdev->dev, sizeof(struct table), c->wr.t, c->wr.t_bus);
	dma_free_coherent(&pdev->dev, sizeof(struct table), c->rd.t, c->rd.t_bus);
	card = NULL;
}

static const struct pci_device_id cv3_ids[] = {
	{ PCI_DEVICE(PCI_VID, PCI_DID) },
	{ 0 }
};
MODULE_DEVICE_TABLE(pci, cv3_ids);

static struct pci_driver cv3_driver = {
	.name = DRV_NAME,
	.id_table = cv3_ids,
	.probe = cv3_probe,
	.remove = cv3_remove,
};
module_pci_driver(cv3_driver);

MODULE_DESCRIPTION("Catapult v3 shell: BAR4 register access, DMA to the DDR4 channels, MSI");
MODULE_LICENSE("GPL");
