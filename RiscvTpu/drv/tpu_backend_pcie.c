//=============================================================================
// tpu_backend_pcie.c -- 真实 PCIe 卡上的 tpu_lib 后端实现
//
// 依赖内核驱动（drv/kernel/tpu_pci.c）：
//   * mmap(offset=TPU_K_MMAP_BAR0)      -> CSR 寄存器窗口
//   * mmap(offset=TPU_K_MMAP_DMA_ARENA) -> 设备可见的一致性 DMA 区
//   * ioctl(TPU_K_IOC_GET_INFO)          -> BAR0/DMA 区地址与尺寸
//=============================================================================
#define _GNU_SOURCE
#include "tpu_backend_pcie.h"

#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

// ---------------------------------------------------------------- 内存换算
void *tpu_pcie_bus_to_ptr(tpu_pcie_t *p, uint64_t addr, size_t len) {
  if (!p || !p->dma) {
    if (p) p->fault++;
    return NULL;
  }
  if (addr < p->dma_bus || addr + len > p->dma_bus + p->dma_size ||
      addr + len < addr) {
    p->fault++;
    return NULL;
  }
  return p->dma + (addr - p->dma_bus);
}

// ---------------------------------------------------------------- 后端回调
static uint32_t be_rd32(void *ctx, uint32_t off) {
  tpu_pcie_t *p = ctx;
  return p->bar0[off >> 2];
}

static void be_wr32(void *ctx, uint32_t off, uint32_t val) {
  tpu_pcie_t *p = ctx;
  p->bar0[off >> 2] = val;
}

static void be_mem_write(void *ctx, uint64_t addr, const void *buf, size_t len) {
  tpu_pcie_t *p = ctx;
  void *dst = tpu_pcie_bus_to_ptr(p, addr, len);
  if (dst) memcpy(dst, buf, len);
}

static void be_mem_read(void *ctx, uint64_t addr, void *buf, size_t len) {
  tpu_pcie_t *p = ctx;
  const void *src = tpu_pcie_bus_to_ptr(p, addr, len);
  if (src) memcpy(buf, src, len);
  else     memset(buf, 0, len);   // 越界读取返回 0，并计入 fault
}

// ---------------------------------------------------------------- 生命周期
int tpu_pcie_open(tpu_pcie_t *p, const char *path) {
  if (!p || !path) {
    errno = EINVAL;
    return -1;
  }
  memset(p, 0, sizeof(*p));
  p->fd = -1;

  p->fd = open(path, O_RDWR | O_CLOEXEC);
  if (p->fd < 0) return -1;

  if (ioctl(p->fd, TPU_K_IOC_GET_INFO, &p->info) < 0) goto fail;

  if (p->info.abi_version != TPU_KDRV_ABI_VERSION) {
    errno = EPROTO;
    goto fail;
  }
  if (p->info.bar0_size == 0) {
    errno = ENODEV;
    goto fail;
  }

  p->bar0_size = p->info.bar0_size;
  p->bar0 = mmap(NULL, p->bar0_size, PROT_READ | PROT_WRITE, MAP_SHARED,
                 p->fd, (off_t)TPU_K_MMAP_BAR0);
  if (p->bar0 == MAP_FAILED) {
    p->bar0 = NULL;
    goto fail;
  }

  p->dma_bus  = p->info.dma_bus_addr;
  p->dma_size = p->info.dma_size;
  if (p->dma_size) {
    p->dma = mmap(NULL, p->dma_size, PROT_READ | PROT_WRITE, MAP_SHARED,
                  p->fd, (off_t)TPU_K_MMAP_DMA_ARENA);
    if (p->dma == MAP_FAILED) {
      p->dma = NULL;
      goto fail;
    }
  }

  p->be.ctx       = p;
  p->be.rd32      = be_rd32;
  p->be.wr32      = be_wr32;
  p->be.mem_write = be_mem_write;
  p->be.mem_read  = be_mem_read;
  p->be.step      = NULL;        // 真卡无需推进仿真时间
  return 0;

fail:
  {
    int saved = errno;
    tpu_pcie_close(p);
    errno = saved;
  }
  return -1;
}

void tpu_pcie_close(tpu_pcie_t *p) {
  if (!p) return;
  if (p->dma && p->dma_size) munmap(p->dma, p->dma_size);
  if (p->bar0 && p->bar0_size) munmap((void *)p->bar0, p->bar0_size);
  if (p->fd >= 0) close(p->fd);
  memset(p, 0, sizeof(*p));
  p->fd = -1;
}
