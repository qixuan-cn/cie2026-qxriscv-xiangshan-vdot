//=============================================================================
// tpu_pcie_selftest.c -- V1.5 真卡用户态后端自检
//
// 两个目的：
//   1) 编译期校验内核 UAPI 与 tpu_uapi.h 的 CSR 偏移/身份常量一致（防止两边漂移）；
//   2) 运行期：若 /dev/tpu0 不存在则诚实 SKIP（本机无卡），存在则走
//      tpu_pcie_open -> tpu_open -> 读身份/状态 -> tpu_close 完整链路。
//
// 不做任何伪造：没有硬件就只报告 SKIP，不假装 DMA/加载成功。
//=============================================================================
#define _GNU_SOURCE
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#include "tpu_backend_pcie.h"
#include "tpu_lib.h"

// ------------------------------------------------------- 编译期一致性检查
_Static_assert(TPU_K_CSR_ID         == TPU_CSR_ID,         "CSR_ID drift");
_Static_assert(TPU_K_CSR_CTRL       == TPU_CSR_CTRL,       "CSR_CTRL drift");
_Static_assert(TPU_K_CSR_STATUS     == TPU_CSR_STATUS,     "CSR_STATUS drift");
_Static_assert(TPU_K_CSR_ERROR      == TPU_CSR_ERROR,      "CSR_ERROR drift");
_Static_assert(TPU_K_CSR_IRQ_CFG    == TPU_CSR_IRQ_CFG,    "IRQ_CFG drift");
_Static_assert(TPU_K_CSR_IRQ_STATUS == TPU_CSR_IRQ_STATUS, "IRQ_STATUS drift");
_Static_assert(TPU_K_CSR_IRQ_VEC    == TPU_CSR_IRQ_VEC,    "IRQ_VEC drift");
_Static_assert(TPU_K_ID_RVTP        == TPU_ID_RVTP,        "ID drift");
_Static_assert(TPU_K_VENDOR_ID      == 0x5254u,            "vendor id");
_Static_assert(TPU_K_DEVICE_ID      == 0x0001u,            "device id");

int main(int argc, char **argv) {
  const char *path = (argc > 1) ? argv[1] : "/dev/tpu0";
  tpu_pcie_t pcie;
  tpu_dev_t  dev;
  struct tpu_kdrv_status st;
  int rc;

  if (access(path, F_OK) != 0) {
    printf("SKIP: %s 不存在（本机未插卡或驱动未加载），"
           "仅完成 UAPI/用户态后端编译期校验\n", path);
    return 0;
  }

  if (tpu_pcie_open(&pcie, path) != 0) {
    fprintf(stderr, "FAIL: tpu_pcie_open(%s) 失败\n", path);
    return 1;
  }

  printf("设备节点 %s：id=0x%08x ver=0x%08x caps=0x%08x\n",
         path, pcie.info.id, pcie.info.version, pcie.info.caps);
  printf("  BAR0=%u 字节, DMA=0x%llx+0x%llx, nqueues=%u addr_w=%u\n",
         pcie.info.bar0_size,
         (unsigned long long)pcie.info.dma_bus_addr,
         (unsigned long long)pcie.info.dma_size,
         pcie.info.nqueues, pcie.info.addr_width);

  rc = tpu_open(&dev, &pcie.be);
  if (rc != TPU_OK) {
    fprintf(stderr, "FAIL: tpu_open rc=%d\n", rc);
    tpu_pcie_close(&pcie);
    return 1;
  }
  if (dev.info.id != TPU_ID_RVTP) {
    fprintf(stderr, "FAIL: 设备身份不符 0x%08x\n", dev.info.id);
    tpu_close(&dev);
    tpu_pcie_close(&pcie);
    return 1;
  }

  st.status = 0;
  if (ioctl(pcie.fd, TPU_K_IOC_GET_STATUS, &st) < 0) {
    fprintf(stderr, "FAIL: ioctl(GET_STATUS) 失败\n");
    tpu_close(&dev);
    tpu_pcie_close(&pcie);
    return 1;
  }
  printf("  驱动状态：status=0x%08x error=0x%02x irq_status=0x%02x "
         "irq_vec=0x%x irq_count=%llu\n",
         st.status, st.error, st.irq_status, st.irq_vec,
         (unsigned long long)st.irq_count);

  if (pcie.fault) {
    fprintf(stderr, "FAIL: DMA 区地址越界 %u 次\n", pcie.fault);
    tpu_close(&dev);
    tpu_pcie_close(&pcie);
    return 1;
  }

  tpu_close(&dev);
  tpu_pcie_close(&pcie);
  printf("PASS: 真卡用户态链路（open/身份/状态）\n");
  return 0;
}
