//=============================================================================
// tb_noc.cpp -- V2 简化 NoC + 共享 L2 测试
//
// 覆盖：
//   1) 空闲态 NOC_STATUS/DONE/ERR 为 0；
//   2) tile0 私有 L2 → 共享 L2（4 行）并逐字比对；
//   3) 共享 L2 → tile2 私有 L2，邻 tile1 目标区保持为 0（跨 tile 隔离）；
//   4) tile0 → tile3 直接跨 tile 搬运；
//   5) 4 槽位并发搬运到共享 L2 的不同区段：验证轮转仲裁交错与全部完成；
//   6) 非法参数（越界/非 64 B 对齐）：置 NOC_ERR 且不搬数据。
//
// 节点号：0..3 = tile0..3 私有 L2，4 = 共享 L2。
// 运行：scripts/v2_noc_test.sh
//=============================================================================
#include "Vtpu_v2_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>

static Vtpu_v2_top *dut;
static int failures = 0;

static const uint32_t R_NOC_STATUS = 0x320;
static const uint32_t R_NOC_CFG    = 0x420;
static const uint32_t R_NOC_SRC    = 0x424;
static const uint32_t R_NOC_DST    = 0x428;
static const uint32_t R_NOC_GO     = 0x42C;
static const uint32_t R_NOC_DONE   = 0x430;
static const uint32_t R_NOC_ERR    = 0x434;

static const int TILES  = 4;
static const int SHARED = 4;      // 共享 L2 节点号

// ---------------------------------------------------------------- 基础时序
static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void reset_dut() {
  dut->rst_n      = 0;
  dut->cfg_we     = 0;
  dut->cfg_re     = 0;
  dut->cfg_addr   = 0;
  dut->cfg_wdata  = 0;
  dut->act_h_we   = 0;
  dut->act_h_idx  = 0;
  dut->act_h_off  = 0;
  dut->act_h_data = 0;
  dut->tm_h_we    = 0;
  dut->tm_h_addr  = 0;
  dut->tm_h_data  = 0;
  dut->bb_we      = 0;
  dut->bb_re      = 0;
  dut->bb_addr    = 0;
  dut->bb_wdata   = 0;
  dut->bb_wstrb   = 0;
  dut->sh_we      = 0;
  dut->sh_re      = 0;
  dut->sh_addr    = 0;
  dut->sh_wdata   = 0;
  dut->sh_wstrb   = 0;
  dut->bd_tile    = 0;
  for (int i = 0; i < 8; i++) tick();
  dut->rst_n = 1;
  tick();
}

static void csr_write(uint32_t addr, uint32_t data) {
  dut->cfg_we    = 1;
  dut->cfg_re    = 0;
  dut->cfg_addr  = addr & 0xFFF;
  dut->cfg_wdata = data;
  tick();
  dut->cfg_we    = 0;
  tick();
}

static uint32_t csr_read(uint32_t addr) {
  uint32_t v;
  dut->cfg_we   = 0;
  dut->cfg_re   = 1;
  dut->cfg_addr = addr & 0xFFF;
  dut->eval();
  v = (uint32_t)dut->cfg_rdata;
  dut->cfg_re = 0;
  return v;
}

// ---------------------------------------------------------------- tile L2 后门
static void bb_write(int tile, uint32_t addr, uint32_t data) {
  dut->bd_tile  = (uint8_t)tile;
  dut->bb_we    = 1;
  dut->bb_re    = 0;
  dut->bb_addr  = addr;
  dut->bb_wdata = data;
  dut->bb_wstrb = 0xF;
  tick();
  dut->bb_we = 0;
  tick();
}

static uint32_t bb_read(int tile, uint32_t addr) {
  uint32_t v;
  dut->bd_tile = (uint8_t)tile;
  dut->bb_we   = 0;
  dut->bb_re   = 1;
  dut->bb_addr = addr;
  dut->eval();
  v = (uint32_t)dut->bb_rdata;
  dut->bb_re = 0;
  return v;
}

// ---------------------------------------------------------------- 共享 L2 后门
static void sh_write(uint32_t addr, uint32_t data) {
  dut->sh_we    = 1;
  dut->sh_re    = 0;
  dut->sh_addr  = addr;
  dut->sh_wdata = data;
  dut->sh_wstrb = 0xF;
  tick();
  dut->sh_we = 0;
  tick();
}

static uint32_t sh_read(uint32_t addr) {
  uint32_t v;
  dut->sh_we   = 0;
  dut->sh_re   = 1;
  dut->sh_addr = addr;
  dut->eval();
  v = (uint32_t)dut->sh_rdata;
  dut->sh_re = 0;
  return v;
}

// ---------------------------------------------------------------- NoC 命令
static void noc_config(int slot, int src_node, int dst_node,
                       uint32_t src_addr, uint32_t dst_addr, uint32_t lines) {
  csr_write(R_NOC_CFG, ((uint32_t)slot & 3) |
                       (((uint32_t)src_node & 7) << 4) |
                       (((uint32_t)dst_node & 7) << 8) |
                       ((lines & 0xFFFF) << 16));
  csr_write(R_NOC_SRC, src_addr);
  csr_write(R_NOC_DST, dst_addr);
}

static void noc_go(uint32_t mask) {
  csr_write(R_NOC_GO, mask & 0xFu);
}

static void noc_launch(int slot, int src_node, int dst_node,
                       uint32_t src_addr, uint32_t dst_addr, uint32_t lines) {
  noc_config(slot, src_node, dst_node, src_addr, dst_addr, lines);
  noc_go(1u << slot);
}

// 等待 mask 内槽位完成；返回最大并发 active 数（观察仲裁交错）
static int noc_wait(uint32_t mask, int max_cycles, int *peak_active) {
  int peak = 0;
  for (int c = 0; c < max_cycles; c++) {
    uint32_t act = csr_read(R_NOC_STATUS) & 0xF;
    int n = __builtin_popcount((unsigned)act);
    if (n > peak) peak = n;
    if ((csr_read(R_NOC_DONE) & mask) == mask) {
      if (peak_active) *peak_active = peak;
      return c;
    }
    tick();
  }
  if (peak_active) *peak_active = peak;
  return -1;
}

// ---------------------------------------------------------------- 断言
static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp) {
    std::printf("  PASS %-34s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-34s got=0x%08x exp=0x%08x\n", name, got, exp);
    failures++;
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got == exp) {
    std::printf("  PASS %-34s = %d\n", name, got);
  } else {
    std::printf("  FAIL %-34s got=%d exp=%d\n", name, got, exp);
    failures++;
  }
}

// 行内容：tag 区分来源/轮次，line/word 便于定位
static uint32_t pat(uint32_t tag, uint32_t line, uint32_t word) {
  return ((tag & 0xFFu) << 24) | ((line & 0xFFu) << 8) | (word & 0xFu);
}

// 用后门把 tag 模式写入某 tile 的连续 lines 行
static void fill_tile(int tile, uint32_t base, uint32_t lines, uint32_t tag) {
  for (uint32_t l = 0; l < lines; l++)
    for (uint32_t w = 0; w < 16; w++)
      bb_write(tile, base + l * 64 + w * 4, pat(tag, l, w));
}

static void fill_shared(uint32_t base, uint32_t lines, uint32_t tag) {
  for (uint32_t l = 0; l < lines; l++)
    for (uint32_t w = 0; w < 16; w++)
      sh_write(base + l * 64 + w * 4, pat(tag, l, w));
}

// 校验某 tile 的连续 lines 行；返回不一致字数
static int check_tile(int tile, uint32_t base, uint32_t lines, uint32_t tag) {
  int bad = 0;
  for (uint32_t l = 0; l < lines; l++)
    for (uint32_t w = 0; w < 16; w++)
      if (bb_read(tile, base + l * 64 + w * 4) != pat(tag, l, w)) bad++;
  return bad;
}

static int check_tile_zero(int tile, uint32_t base, uint32_t lines) {
  int bad = 0;
  for (uint32_t l = 0; l < lines; l++)
    for (uint32_t w = 0; w < 16; w++)
      if (bb_read(tile, base + l * 64 + w * 4) != 0) bad++;
  return bad;
}

static int check_shared(uint32_t base, uint32_t lines, uint32_t tag) {
  int bad = 0;
  for (uint32_t l = 0; l < lines; l++)
    for (uint32_t w = 0; w < 16; w++)
      if (sh_read(base + l * 64 + w * 4) != pat(tag, l, w)) bad++;
  return bad;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v2_top;

  reset_dut();

  // ---------------------------------------------------------------- 空闲态
  std::printf("[noc] idle state\n");
  check_u32("NOC_STATUS idle", csr_read(R_NOC_STATUS), 0u);
  check_u32("NOC_DONE idle",   csr_read(R_NOC_DONE),   0u);
  check_u32("NOC_ERR idle",    csr_read(R_NOC_ERR),    0u);

  // ---------------------------------------------------------------- tile0 → 共享 L2
  std::printf("[noc] tile0 private L2 -> shared L2 (4 lines)\n");
  fill_tile(0, 0x4000, 4, 0x11);
  noc_launch(0, 0, SHARED, 0x4000, 0x8000, 4);
  int peak = 0;
  int cyc = noc_wait(0x1, 2000, &peak);
  check_int("transfer done", cyc >= 0 ? 1 : 0, 1);
  check_u32("done bit0", csr_read(R_NOC_DONE) & 1u, 1u);
  check_u32("err bit0", csr_read(R_NOC_ERR) & 1u, 0u);
  check_int("shared payload mismatches", check_shared(0x8000, 4, 0x11), 0);
  check_u32("shared beyond range untouched", sh_read(0x8000 + 4 * 64), 0u);

  // ---------------------------------------------------------------- 共享 L2 → tile2
  std::printf("[noc] shared L2 -> tile2 private L2\n");
  fill_shared(0xC000, 4, 0x22);
  noc_launch(1, SHARED, 2, 0xC000, 0x4000, 4);
  cyc = noc_wait(0x2, 2000, &peak);
  check_int("transfer done", cyc >= 0 ? 1 : 0, 1);
  check_u32("done bit1", csr_read(R_NOC_DONE) & 2u, 2u);
  check_int("tile2 payload mismatches", check_tile(2, 0x4000, 4, 0x22), 0);
  check_int("tile1 isolated", check_tile_zero(1, 0x4000, 4), 0);

  // ---------------------------------------------------------------- tile0 → tile3 直连
  std::printf("[noc] tile0 -> tile3 direct (3 lines)\n");
  fill_tile(0, 0x6000, 3, 0x33);
  noc_launch(2, 0, 3, 0x6000, 0x6000, 3);
  cyc = noc_wait(0x4, 2000, &peak);
  check_int("transfer done", cyc >= 0 ? 1 : 0, 1);
  check_u32("done bit2", csr_read(R_NOC_DONE) & 4u, 4u);
  check_int("tile3 payload mismatches", check_tile(3, 0x6000, 3, 0x33), 0);
  check_int("tile0 source kept", check_tile(0, 0x6000, 3, 0x33), 0);

  // ---------------------------------------------------------------- 4 槽位并发
  // 先配置 4 个槽位，再用一次 GO(0xF) 同时启动，才能真正观察到并发仲裁。
  // 每 tile i 各搬 3 行到共享 L2 的 0x1000 + i*0x100（互不重叠）。
  std::printf("[noc] 4-slot concurrent arbitration\n");
  for (int t = 0; t < TILES; t++) fill_tile(t, 0x7000, 3, 0x40u + (uint32_t)t);
  for (int t = 0; t < TILES; t++)
    noc_config(t, t, SHARED, 0x7000, 0x1000 + (uint32_t)t * 0x100, 3);
  noc_go(0xF);
  peak = 0;
  cyc = noc_wait(0xF, 4000, &peak);
  check_int("all 4 done", cyc >= 0 ? 1 : 0, 1);
  check_u32("done mask", csr_read(R_NOC_DONE) & 0xFu, 0xFu);
  check_int("arbitration interleaved (peak active>=2)", peak >= 2 ? 1 : 0, 1);
  for (int t = 0; t < TILES; t++) {
    char name[48];
    std::snprintf(name, sizeof(name), "shared seg%d mismatches", t);
    check_int(name, check_shared(0x1000 + (uint32_t)t * 0x100, 3,
                                 0x40u + (uint32_t)t), 0);
  }

  // ---------------------------------------------------------------- 非法参数
  std::printf("[noc] illegal command (out of range / unaligned)\n");
  noc_launch(0, 0, SHARED, 0x4000, 0x400000, 2);       // 目的越界（>1 MiB）
  cyc = noc_wait(0x1, 2000, &peak);
  check_int("bad cmd reported done", cyc >= 0 ? 1 : 0, 1);
  check_u32("err bit0 set", csr_read(R_NOC_ERR) & 1u, 1u);
  check_u32("done bit0 set", csr_read(R_NOC_DONE) & 1u, 1u);
  check_u32("no write in unused region", sh_read(0xD000), 0u);

  noc_launch(1, SHARED, 1, 0xC001, 0x4000, 1);         // 源未 64 B 对齐
  cyc = noc_wait(0x2, 2000, &peak);
  check_int("unaligned reported done", cyc >= 0 ? 1 : 0, 1);
  check_u32("err bit1 set", csr_read(R_NOC_ERR) & 2u, 2u);

  std::printf("[noc] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
