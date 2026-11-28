//=============================================================================
// tpu_kdrv_uapi.h -- V1.5 PCIe 内核驱动与用户态共享 ABI
//
// 与 drv/tpu_uapi.h 的分工：
//   * tpu_uapi.h   描述"设备寄存器/队列/描述符"语义（RTL 视角，纯 C，可被仿真引用）；
//   * 本文件描述"驱动 ioctl / mmap"语义（Linux 视角，内核与用户态共同包含）。
//
// 约束：本文件必须能被内核（<linux/types.h>）和用户态（linux-libc-dev）同时编译，
// 因此只用 __u8/__u32/__u64 与 linux/ioctl.h，不引入 stdint.h。
// 任何 CSR 偏移改动都要同步 tpu_uapi.h 与 rtl/v15/tpu_v15_pkg.sv。
//=============================================================================
#ifndef TPU_KDRV_UAPI_H
#define TPU_KDRV_UAPI_H

#include <linux/types.h>
#include <linux/ioctl.h>

// ---------------------------------------------------------------- 驱动版本
#define TPU_KDRV_ABI_VERSION  1u
#define TPU_KDRV_NAME         "tpu_pci"
#define TPU_KDRV_MAX_CARDS    8

// ---------------------------------------------------------------- 设备身份
#define TPU_K_VENDOR_ID       0x5254u   // "RT"
#define TPU_K_DEVICE_ID       0x0001u
#define TPU_K_ID_RVTP         0x52545650u

// ---------------------------------------------------------------- 驱动自用 CSR
// 仅列出驱动内核态直接访问的寄存器；其余访问由用户态经 BAR0 mmap 完成。
#define TPU_K_CSR_ID          0x000u
#define TPU_K_CSR_CTRL        0x008u
#define TPU_K_CSR_STATUS      0x00Cu
#define TPU_K_CSR_ERROR       0x044u
#define TPU_K_CSR_IRQ_CFG     0x200u
#define TPU_K_CSR_IRQ_STATUS  0x208u
#define TPU_K_CSR_IRQ_VEC     0x20Cu

#define TPU_K_IRQCFG_ENABLE   (1u << 0)
#define TPU_K_IRQCFG_CLEAR    (1u << 1)
#define TPU_K_IRQCFG_ERR_VEC  (1u << 2)

// ---------------------------------------------------------------- mmap 偏移
// /dev/tpuN 的 mmap：
//   offset == TPU_K_MMAP_BAR0      -> BAR0 CSR 窗口（4 KiB）
//   offset == TPU_K_MMAP_DMA_ARENA -> 内核分配的一致性 DMA 区（见 TPU_IOC_GET_INFO）
#define TPU_K_MMAP_BAR0       0x00000000ull
#define TPU_K_MMAP_DMA_ARENA  0x10000000ull   // 256 MiB，避开 BAR0

// ---------------------------------------------------------------- 设备信息
// 与 tpu_uapi.h 的 tpu_info_t 字段一一对应；额外给出 BAR0/DMA 区描述。
struct tpu_kdrv_info {
  __u32 abi_version;
  __u32 id;
  __u32 version;
  __u32 caps;
  __u32 pcie_cap;
  __u32 dma_cap;
  __u32 desc_v2;
  __u32 nqueues;
  __u32 addr_width;
  __u32 bar0_size;      // BAR0 字节数（通常 4096）
  __u32 rsvd;
  __u64 dma_bus_addr;   // DMA 区设备侧地址（32 bit RTL 要求 < 4 GiB）
  __u64 dma_size;       // DMA 区字节数
};

struct tpu_kdrv_dma {
  __u64 bus_addr;
  __u64 size;
};

struct tpu_kdrv_status {
  __u32 status;
  __u32 error;
  __u32 irq_status;
  __u32 irq_vec;
  __u64 irq_count;      // 驱动累计中断次数（调试/遥测）
};

// ---------------------------------------------------------------- ioctl
#define TPU_K_IOC_MAGIC  'T'

#define TPU_K_IOC_GET_INFO    _IOR(TPU_K_IOC_MAGIC, 0, struct tpu_kdrv_info)
#define TPU_K_IOC_GET_DMA     _IOR(TPU_K_IOC_MAGIC, 1, struct tpu_kdrv_dma)
#define TPU_K_IOC_GET_STATUS  _IOR(TPU_K_IOC_MAGIC, 2, struct tpu_kdrv_status)
#define TPU_K_IOC_IRQ_ACK     _IO (TPU_K_IOC_MAGIC, 3)
#define TPU_K_IOC_RESET       _IO (TPU_K_IOC_MAGIC, 4)
#define TPU_K_IOC_MAXNR       5

#endif // TPU_KDRV_UAPI_H
