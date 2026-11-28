//=============================================================================
// tpu_pci.c -- RiscvTpu V1.5 PCIe 加速卡内核驱动（骨架）
//
// 职责边界（WP7.1）：
//   * PCIe probe/remove：使能设备、映射 BAR0、校验 CSR ID；
//   * MSI-X/INTx 中断：读 IRQ_STATUS/IRQ_VEC、脉冲清中断、唤醒等待者；
//   * DMA 缓冲区：dma_alloc_coherent 一块 <4 GiB 的一致性内存（RTL 基址寄存器 32 bit），
//     供用户态 mmap 后作为 SQ/CQ/描述符/数据区，设备按 PA 直接访问；
//   * 字符设备 /dev/tpuN：ioctl 取信息/状态/清中断/复位，mmap 映射 BAR0 与 DMA 区。
//
// 用户态通过 drv/tpu_backend_pcie.c 把 BAR0 + DMA 区封装成 tpu_lib 的后端，
// 因此队列/描述符/中断语义只在 tpu_uapi.h/tpu_lib.c 维护一份。
//
// 说明：没有硬件时驱动无法 probe（probe 会读 CSR ID 失败并返回 -ENODEV），
// 本文不含任何"假装成功"的仿真分支；仿真路径仍走 sim/v15 的 Verilator 后端。
//=============================================================================
#include <linux/cdev.h>
#include <linux/dma-mapping.h>
#include <linux/fs.h>
#include <linux/idr.h>
#include <linux/interrupt.h>
#include <linux/io.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/pci.h>
#include <linux/slab.h>
#include <linux/uaccess.h>
#include <linux/wait.h>

#include "tpu_kdrv_uapi.h"

// ---------------------------------------------------------------- 设备实例
struct tpu_card {
  struct pci_dev       *pdev;
  void __iomem         *bar0;
  u32                   bar0_size;
  int                   irq;
  void                 *dma_cpu;
  dma_addr_t            dma_bus;
  u64                   dma_size;
  int                   minor;
  struct cdev           cdev;
  struct device        *dev;
  struct mutex          lock;
  wait_queue_head_t     wq;
  u64                   irq_count;
  u32                   last_irq_status;
  u32                   last_irq_vec;
};

static dev_t            tpu_devt_base;
static struct class    *tpu_class;
static DEFINE_IDA(tpu_minor_ida);

static unsigned int     dma_arena_mb = 4;   // 默认 4 MiB，与 V1.5 片上 L2 同量级
module_param(dma_arena_mb, uint, 0444);
MODULE_PARM_DESC(dma_arena_mb, "coherent DMA arena size in MiB (1..64)");

// ---------------------------------------------------------------- 中断清除
// IRQ_CFG[1] 为脉冲清：写 1 清所有队列/错误挂起位，再写回原值保持使能。
static void tpu_irq_ack(struct tpu_card *card) {
  u32 v = readl(card->bar0 + TPU_K_CSR_IRQ_CFG) & ~TPU_K_IRQCFG_CLEAR;

  writel(v | TPU_K_IRQCFG_CLEAR, card->bar0 + TPU_K_CSR_IRQ_CFG);
  writel(v, card->bar0 + TPU_K_CSR_IRQ_CFG);
}

static irqreturn_t tpu_irq(int irq, void *data) {
  struct tpu_card *card = data;
  u32 status = readl(card->bar0 + TPU_K_CSR_IRQ_STATUS);
  u32 vec    = readl(card->bar0 + TPU_K_CSR_IRQ_VEC);

  card->irq_count++;
  card->last_irq_status = status;
  card->last_irq_vec    = vec;

  tpu_irq_ack(card);
  wake_up_interruptible(&card->wq);
  return IRQ_HANDLED;
}

// ---------------------------------------------------------------- 字符设备
static int tpu_open(struct inode *inode, struct file *filp) {
  struct tpu_card *card = container_of(inode->i_cdev, struct tpu_card, cdev);

  filp->private_data = card;
  return 0;
}

static int tpu_release(struct inode *inode, struct file *filp) {
  (void)inode;
  (void)filp;
  return 0;
}

static int tpu_mmap(struct file *filp, struct vm_area_struct *vma) {
  struct tpu_card *card = filp->private_data;
  unsigned long size = vma->vm_end - vma->vm_start;
  u64 off = (u64)vma->vm_pgoff << PAGE_SHIFT;
  unsigned long pfn;

  if (off == TPU_K_MMAP_DMA_ARENA) {
    if (size > card->dma_size) return -EINVAL;
    vma->vm_pgoff = 0;   // dma_mmap_coherent 以 pgoff 作为缓冲区内偏移
    return dma_mmap_coherent(&card->pdev->dev, vma, card->dma_cpu,
                             card->dma_bus, card->dma_size);
  }

  if (off < card->bar0_size) {
    if (off + size > card->bar0_size) return -EINVAL;
    pfn = (pci_resource_start(card->pdev, 0) + off) >> PAGE_SHIFT;
    vma->vm_page_prot = pgprot_noncached(vma->vm_page_prot);
    // 6.12 起 vm_flags 只读，使用 vm_flags_set()
    vm_flags_set(vma, VM_IO | VM_DONTEXPAND | VM_DONTDUMP);
    return remap_pfn_range(vma, vma->vm_start, pfn, size, vma->vm_page_prot);
  }

  return -EINVAL;
}

static long tpu_ioctl(struct file *filp, unsigned int cmd, unsigned long arg) {
  struct tpu_card *card = filp->private_data;
  void __user *uarg = (void __user *)arg;

  switch (cmd) {
  case TPU_K_IOC_GET_INFO: {
    struct tpu_kdrv_info info = { 0 };
    u32 dma_cap;

    info.abi_version  = TPU_KDRV_ABI_VERSION;
    info.id           = readl(card->bar0 + TPU_K_CSR_ID);
    info.version      = readl(card->bar0 + 0x004u);
    info.caps         = readl(card->bar0 + 0x040u);
    info.pcie_cap     = readl(card->bar0 + 0x100u);
    dma_cap           = readl(card->bar0 + 0x110u);
    info.dma_cap      = dma_cap;
    info.desc_v2      = readl(card->bar0 + 0x240u);
    info.nqueues      = dma_cap & 0xFFu;
    info.addr_width   = (dma_cap >> 16) & 0xFFu;
    info.bar0_size    = card->bar0_size;
    info.dma_bus_addr = (u64)card->dma_bus;
    info.dma_size     = card->dma_size;

    if (copy_to_user(uarg, &info, sizeof(info))) return -EFAULT;
    return 0;
  }
  case TPU_K_IOC_GET_DMA: {
    struct tpu_kdrv_dma dma;

    dma.bus_addr = (u64)card->dma_bus;
    dma.size     = card->dma_size;
    if (copy_to_user(uarg, &dma, sizeof(dma))) return -EFAULT;
    return 0;
  }
  case TPU_K_IOC_GET_STATUS: {
    struct tpu_kdrv_status st;

    st.status      = readl(card->bar0 + TPU_K_CSR_STATUS);
    st.error       = readl(card->bar0 + TPU_K_CSR_ERROR) & 0xFFu;
    st.irq_status  = readl(card->bar0 + TPU_K_CSR_IRQ_STATUS);
    st.irq_vec     = readl(card->bar0 + TPU_K_CSR_IRQ_VEC);
    st.irq_count   = READ_ONCE(card->irq_count);
    if (copy_to_user(uarg, &st, sizeof(st))) return -EFAULT;
    return 0;
  }
  case TPU_K_IOC_IRQ_ACK:
    mutex_lock(&card->lock);
    tpu_irq_ack(card);
    mutex_unlock(&card->lock);
    return 0;
  case TPU_K_IOC_RESET:
    mutex_lock(&card->lock);
    writel(0, card->bar0 + TPU_K_CSR_CTRL);
    tpu_irq_ack(card);
    mutex_unlock(&card->lock);
    return 0;
  default:
    return -ENOTTY;
  }
}

static const struct file_operations tpu_fops = {
  .owner          = THIS_MODULE,
  .open           = tpu_open,
  .release        = tpu_release,
  .mmap           = tpu_mmap,
  .unlocked_ioctl = tpu_ioctl,
};

// ---------------------------------------------------------------- PCI 驱动
static int tpu_probe(struct pci_dev *pdev, const struct pci_device_id *id) {
  struct tpu_card *card;
  u32 idval;
  int ret, minor;

  (void)id;

  if (dma_arena_mb == 0 || dma_arena_mb > 64) {
    dev_err(&pdev->dev, "invalid dma_arena_mb=%u\n", dma_arena_mb);
    return -EINVAL;
  }

  card = kzalloc(sizeof(*card), GFP_KERNEL);
  if (!card) return -ENOMEM;

  card->pdev = pdev;
  mutex_init(&card->lock);
  init_waitqueue_head(&card->wq);

  ret = pci_enable_device_mem(pdev);
  if (ret) goto err_free;

  ret = pci_request_mem_regions(pdev, TPU_KDRV_NAME);
  if (ret) goto err_disable;

  pci_set_master(pdev);

  card->bar0_size = (u32)pci_resource_len(pdev, 0);
  if (card->bar0_size < 0x1000u) {
    dev_err(&pdev->dev, "BAR0 too small: %u bytes\n", card->bar0_size);
    ret = -ENODEV;
    goto err_regions;
  }

  card->bar0 = pci_iomap(pdev, 0, 0);
  if (!card->bar0) {
    ret = -ENOMEM;
    goto err_regions;
  }

  idval = readl(card->bar0 + TPU_K_CSR_ID);
  if (idval != TPU_K_ID_RVTP) {
    dev_err(&pdev->dev, "unexpected CSR ID 0x%08x (want 0x%08x)\n",
            idval, TPU_K_ID_RVTP);
    ret = -ENODEV;
    goto err_unmap;
  }

  // 先把设备置于静止状态，再打开中断聚合。
  writel(0, card->bar0 + TPU_K_CSR_CTRL);
  tpu_irq_ack(card);
  writel(TPU_K_IRQCFG_ENABLE | TPU_K_IRQCFG_ERR_VEC,
         card->bar0 + TPU_K_CSR_IRQ_CFG);

  // RTL 的 SQ/CQ 基址与 OP_DMA 主机地址均为 32 bit，DMA 区必须落在 4 GiB 内。
  ret = dma_set_mask_and_coherent(&pdev->dev, DMA_BIT_MASK(32));
  if (ret) {
    dev_err(&pdev->dev, "no 32-bit DMA mask: %d\n", ret);
    goto err_unmap;
  }

  card->dma_size = (u64)dma_arena_mb << 20;
  card->dma_cpu = dma_alloc_coherent(&pdev->dev, card->dma_size,
                                     &card->dma_bus, GFP_KERNEL);
  if (!card->dma_cpu) {
    ret = -ENOMEM;
    goto err_unmap;
  }
  if ((u64)card->dma_bus + card->dma_size > 0x100000000ull) {
    dev_err(&pdev->dev, "DMA arena above 4 GiB: bus=0x%llx size=0x%llx\n",
            (unsigned long long)card->dma_bus,
            (unsigned long long)card->dma_size);
    ret = -ERANGE;
    goto err_dma;
  }

  ret = pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_MSIX);
  if (ret < 0) ret = pci_alloc_irq_vectors(pdev, 1, 1, PCI_IRQ_INTX);
  if (ret < 0) {
    dev_err(&pdev->dev, "no usable IRQ vector: %d\n", ret);
    goto err_dma;
  }

  card->irq = pci_irq_vector(pdev, 0);
  ret = request_irq(card->irq, tpu_irq, 0, TPU_KDRV_NAME, card);
  if (ret) {
    dev_err(&pdev->dev, "request_irq(%d) failed: %d\n", card->irq, ret);
    goto err_vectors;
  }

  minor = ida_alloc_max(&tpu_minor_ida, TPU_KDRV_MAX_CARDS - 1, GFP_KERNEL);
  if (minor < 0) {
    ret = minor;
    goto err_irq;
  }
  card->minor = minor;

  cdev_init(&card->cdev, &tpu_fops);
  card->cdev.owner = THIS_MODULE;
  ret = cdev_add(&card->cdev, MKDEV(MAJOR(tpu_devt_base), minor), 1);
  if (ret) goto err_ida;

  card->dev = device_create(tpu_class, &pdev->dev,
                            MKDEV(MAJOR(tpu_devt_base), minor), card,
                            "tpu%d", minor);
  if (IS_ERR(card->dev)) {
    ret = PTR_ERR(card->dev);
    goto err_cdev;
  }

  pci_set_drvdata(pdev, card);
  dev_info(&pdev->dev,
           "RiscvTpu ready: /dev/tpu%d bar0=%u dma=0x%llx+0x%llx irq=%d\n",
           minor, card->bar0_size,
           (unsigned long long)card->dma_bus,
           (unsigned long long)card->dma_size, card->irq);
  return 0;

err_cdev:
  cdev_del(&card->cdev);
err_ida:
  ida_free(&tpu_minor_ida, card->minor);
err_irq:
  free_irq(card->irq, card);
err_vectors:
  pci_free_irq_vectors(pdev);
err_dma:
  dma_free_coherent(&pdev->dev, card->dma_size, card->dma_cpu, card->dma_bus);
err_unmap:
  pci_iounmap(pdev, card->bar0);
err_regions:
  pci_release_mem_regions(pdev);
err_disable:
  pci_disable_device(pdev);
err_free:
  kfree(card);
  return ret;
}

static void tpu_remove(struct pci_dev *pdev) {
  struct tpu_card *card = pci_get_drvdata(pdev);

  if (!card) return;

  writel(0, card->bar0 + TPU_K_CSR_CTRL);
  free_irq(card->irq, card);
  pci_free_irq_vectors(pdev);
  device_destroy(tpu_class, MKDEV(MAJOR(tpu_devt_base), card->minor));
  cdev_del(&card->cdev);
  ida_free(&tpu_minor_ida, card->minor);
  dma_free_coherent(&pdev->dev, card->dma_size, card->dma_cpu, card->dma_bus);
  pci_iounmap(pdev, card->bar0);
  pci_release_mem_regions(pdev);
  pci_disable_device(pdev);
  kfree(card);
}

static const struct pci_device_id tpu_pci_id_table[] = {
  { PCI_DEVICE(TPU_K_VENDOR_ID, TPU_K_DEVICE_ID) },
  { 0, }
};
MODULE_DEVICE_TABLE(pci, tpu_pci_id_table);

static struct pci_driver tpu_pci_driver = {
  .name     = TPU_KDRV_NAME,
  .id_table = tpu_pci_id_table,
  .probe    = tpu_probe,
  .remove   = tpu_remove,
};

static int __init tpu_init(void) {
  int ret;

  ret = alloc_chrdev_region(&tpu_devt_base, 0, TPU_KDRV_MAX_CARDS,
                            TPU_KDRV_NAME);
  if (ret) return ret;

  tpu_class = class_create(TPU_KDRV_NAME);
  if (IS_ERR(tpu_class)) {
    ret = PTR_ERR(tpu_class);
    goto err_chrdev;
  }

  ret = pci_register_driver(&tpu_pci_driver);
  if (ret) goto err_class;

  return 0;

err_class:
  class_destroy(tpu_class);
err_chrdev:
  unregister_chrdev_region(tpu_devt_base, TPU_KDRV_MAX_CARDS);
  return ret;
}

static void __exit tpu_exit(void) {
  pci_unregister_driver(&tpu_pci_driver);
  class_destroy(tpu_class);
  unregister_chrdev_region(tpu_devt_base, TPU_KDRV_MAX_CARDS);
  ida_destroy(&tpu_minor_ida);
}

module_init(tpu_init);
module_exit(tpu_exit);

MODULE_AUTHOR("RiscvTpu");
MODULE_DESCRIPTION("RiscvTpu V1.5 PCIe accelerator driver (skeleton)");
MODULE_LICENSE("GPL");
