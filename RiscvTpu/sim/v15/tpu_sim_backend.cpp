//=============================================================================
// tpu_sim_backend.cpp -- tpu_backend_t 的 Verilator 仿真实现
//
// CSR：cfg_* 组合读、单拍写（写后 2 拍等待）。
// 主机内存：bb_* 后门按 4 B 粒度访问，与 tb_v15.cpp 的约定一致。
// step：推进 n 个时钟，供驱动轮询时使用（真实硬件靠时间自然推进）。
//=============================================================================
#include "tpu_sim_backend.h"

// 后端绑定真实 tile 仿真外壳（stub 顶层已删除）。
#include "Vtpu_v15_tile_sim_top.h"
typedef Vtpu_v15_tile_sim_top SimTop;
#include "verilated.h"

#include <cstddef>
#include <cstdint>
#include <cstring>

namespace {

inline SimTop *dut_of(void *ctx) {
  return static_cast<SimTop *>(ctx);
}

inline void tick(SimTop *d) {
  d->clk = 0;
  d->eval();
  d->clk = 1;
  d->eval();
}

uint32_t bb_read(SimTop *d, uint32_t addr) {
  uint32_t v;
  d->bb_we   = 0;
  d->bb_re   = 1;
  d->bb_addr = addr & 0xFFFFFu;
  d->eval();
  v = (uint32_t)d->bb_rdata;
  d->bb_re = 0;
  d->eval();
  return v;
}

void bb_write(SimTop *d, uint32_t addr, uint32_t data, uint8_t strb) {
  d->bb_we    = 1;
  d->bb_re    = 0;
  d->bb_addr  = addr & 0xFFFFFu;
  d->bb_wdata = data;
  d->bb_wstrb = strb & 0xFu;
  tick(d);
  d->bb_we = 0;
  tick(d);
}

// ---------------------------------------------------------------- CSR 回调
uint32_t be_rd32(void *ctx, uint32_t off) {
  SimTop *d = dut_of(ctx);
  uint32_t v;
  d->cfg_we   = 0;
  d->cfg_re   = 1;
  d->cfg_addr = off & 0xFFFu;
  d->eval();
  v = (uint32_t)d->cfg_rdata;
  d->cfg_re = 0;
  d->eval();
  return v;
}

void be_wr32(void *ctx, uint32_t off, uint32_t val) {
  SimTop *d = dut_of(ctx);
  d->cfg_re    = 0;
  d->cfg_we    = 1;
  d->cfg_addr  = off & 0xFFFu;
  d->cfg_wdata = val;
  tick(d);
  d->cfg_we = 0;
  tick(d);
}

// ---------------------------------------------------------------- 主机内存
void be_mem_write(void *ctx, uint64_t addr, const void *buf, size_t len) {
  SimTop *d = dut_of(ctx);
  const uint8_t *src = static_cast<const uint8_t *>(buf);
  size_t i;

  for (i = 0; i < len; i += 4) {
    size_t n = len - i;
    uint8_t strb = 0;
    uint32_t word = 0;
    if (n > 4) n = 4;
    if (n == 4) {
      std::memcpy(&word, src + i, 4);
      strb = 0xF;
    } else {
      uint8_t tmp[4];
      word = bb_read(d, (uint32_t)(addr + i));
      std::memcpy(tmp, &word, 4);
      std::memcpy(tmp, src + i, n);
      std::memcpy(&word, tmp, 4);
      strb = (uint8_t)((1u << n) - 1u);
    }
    bb_write(d, (uint32_t)(addr + i), word, strb);
  }
}

void be_mem_read(void *ctx, uint64_t addr, void *buf, size_t len) {
  SimTop *d = dut_of(ctx);
  uint8_t *dst = static_cast<uint8_t *>(buf);
  size_t i;

  for (i = 0; i < len; i += 4) {
    size_t n = len - i;
    uint32_t word = bb_read(d, (uint32_t)(addr + i));
    if (n > 4) n = 4;
    std::memcpy(dst + i, &word, n);
  }
}

void be_step(void *ctx, uint32_t n) {
  SimTop *d = dut_of(ctx);
  uint32_t i;
  for (i = 0; i < n; i++) tick(d);
}

}  // namespace

void tpu_sim_backend_init(tpu_backend_t *be, void *dut) {
  if (!be) return;
  be->ctx       = dut;
  be->rd32      = be_rd32;
  be->wr32      = be_wr32;
  be->mem_write = be_mem_write;
  be->mem_read  = be_mem_read;
  be->step      = be_step;
}
