//=============================================================================
// tpu_backend_pcie.h -- 真实 PCIe 卡上的 tpu_lib 后端
//
// 把内核驱动暴露的 /dev/tpuN（BAR0 mmap + 一致性 DMA 区 mmap）封装成
// tpu_backend_t，使 tpu_lib.c 的队列/提交/轮询逻辑在仿真与真卡上完全一致。
//
// 地址约定：mem_write/mem_read 的 addr 是"设备侧总线地址"（PA），
// 必须落在 [dma_bus, dma_bus + dma_size) 内；该区间即 tpu_lib 使用的
// SQ/CQ/描述符/数据宿主内存。
//=============================================================================
#ifndef TPU_BACKEND_PCIE_H
#define TPU_BACKEND_PCIE_H

#include <stddef.h>
#include <stdint.h>

#include "tpu_lib.h"
#include "kernel/tpu_kdrv_uapi.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
  int                     fd;
  volatile uint32_t      *bar0;
  size_t                  bar0_size;
  uint8_t                *dma;
  uint64_t                dma_bus;
  uint64_t                dma_size;
  struct tpu_kdrv_info    info;
  uint32_t                fault;     // mem_* 越界次数（非零说明调用方地址错误）
  tpu_backend_t           be;
} tpu_pcie_t;

// 打开 /dev/tpuN 并建立后端；成功返回 0，失败返回 -1（errno 有效）。
int  tpu_pcie_open(tpu_pcie_t *p, const char *path);
void tpu_pcie_close(tpu_pcie_t *p);

// 把设备侧总线地址换算成用户态指针；越界返回 NULL 并置 fault。
void *tpu_pcie_bus_to_ptr(tpu_pcie_t *p, uint64_t addr, size_t len);

#ifdef __cplusplus
}
#endif

#endif // TPU_BACKEND_PCIE_H
