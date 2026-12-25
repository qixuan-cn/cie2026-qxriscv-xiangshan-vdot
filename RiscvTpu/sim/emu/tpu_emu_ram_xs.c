//=============================================================================
// tpu_emu_ram_xs.c -- T3a：把模型 DMA 接到香山 emu 的 RAM
//
// emu 的物理内存以 64 位字数组保存（difftest_ram_read/write，索引 = 地址/8）。
// 这里按 8 字节窗口做读改写，保留模型传入的字节掩码。
//
// 编译：随 emu 一起编译时加 -DTPU_EMU_XIANGSHAN（见 docs/08 §9）。
//=============================================================================
#ifdef TPU_EMU_XIANGSHAN

#include <stdint.h>
#include <string.h>

#include "tpu_emu.h"
#ifdef __cplusplus
#include "difftest.h"
#endif

#ifdef __cplusplus
extern "C" {
#endif
extern uint64_t difftest_ram_read(uint64_t rIdx);
extern void     difftest_ram_write(uint64_t wIdx, uint64_t wdata, uint64_t wmask);
// goldenmem = 架构视图（含 CPU 已提交但可能还在 cache 里的 store）
extern void     update_goldenmem(uint64_t addr, void *data, uint64_t mask, int len);
extern void     read_goldenmem(uint64_t addr, void *data, uint64_t len);
#ifdef __cplusplus
}
#endif

static void xs_read(void *ctx, uint32_t addr, void *buf, uint32_t n) {
  (void)ctx;
  uint8_t *out = (uint8_t *)buf;
  uint32_t i = 0;
  while (i < n) {
    uint32_t k = n - i;
    if (k > 8u) k = 8u;
    read_goldenmem(addr + i, out + i, k);
    i += k;
  }
}

static void xs_write(void *ctx, uint32_t addr, const void *buf, uint32_t n,
                     uint64_t strb) {
  (void)ctx;
  const uint8_t *in = (const uint8_t *)buf;
  uint32_t i = 0;
  while (i < n) {
    uint32_t a = addr + i;
    uint32_t off = a & 7u;
    uint32_t k = 8u - off;
    if (k > n - i) k = n - i;
    uint64_t mask = 0, val = 0;
    for (uint32_t b = 0; b < k; b++) {
      if (strb & (1ull << (i + b))) {
        mask |= 0xFFull << (8 * (off + b));
        val  |= (uint64_t)in[i + b] << (8 * (off + b));
      }
    }
    if (mask) { difftest_ram_write((a - 0x80000000u) >> 3, val, mask); }
    i += k;
  }
  // 同步架构视图（goldenmem）
  update_goldenmem(addr, (void *)buf, strb, (int)n);
#ifdef __cplusplus
  // 同步参考模型（NEMU）的内存，避免 difftest 比对失败
  if (difftest && difftest[0] && difftest[0]->proxy)
    difftest[0]->proxy->ref_memcpy(addr, (void *)buf, n, DUT_TO_REF);
#endif
}

static const tpu_mem_ops xs_ops = { xs_read, xs_write };

// 供 RTL 桥（tpu_rtl_device.cpp）复用的内存访问
extern "C" void tpu_xs_mem_read(uint32_t addr, void *buf, uint32_t n) { xs_read(NULL, addr, buf, n); }
extern "C" void tpu_xs_mem_write(uint32_t addr, const void *buf, uint32_t n, uint64_t strb) { xs_write(NULL, addr, buf, n, strb); }

void tpu_emu_attach_xiangshan_ram(void) {
  tpu_emu_init(&xs_ops, NULL);
}

#endif // TPU_EMU_XIANGSHAN
