//=============================================================================
// tb_dma.cpp -- DMA 引擎（AXI4 主口，多 beat 突发）验证
//
// 覆盖：主机→L2、L2→主机、跨 256 拍的多突发搬运、越界主机地址返回错误、
// 非法长度报错。
// 运行： scripts/v15_dma_test.sh
//=============================================================================
#include "Vtpu_dma_sim_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>

static Vtpu_dma_sim_top *dut;
static int g_fail = 0;

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->start = 0; dut->dir = 0; dut->host_addr = 0;
  dut->qid = 0; dut->l2_line = 0; dut->len_bytes = 0;
  dut->bb_we = 0; dut->bb_line = 0;
  dut->chk_en = 0; dut->chk_qid = 0; dut->chk_line = 0;
  for (int i = 0; i < 16; i++) dut->bb_wdata[i] = 0;
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static uint32_t pattern(uint32_t line, int i) {
  return 0xD0000000u | ((line & 0xFFFFu) << 8) | (uint32_t)i;
}

static void fill_pat(uint32_t line, uint32_t w[16]) {
  for (int i = 0; i < 16; i++) w[i] = pattern(line, i);
}

static void bb_write_line(uint32_t line, const uint32_t w[16]) {
  dut->bb_line = (uint16_t)line;
  for (int i = 0; i < 16; i++) dut->bb_wdata[i] = w[i];
  dut->bb_we = 1;
  tick();
  dut->bb_we = 0;
  tick();
}

static void bb_read_line(uint32_t line, uint32_t w[16]) {
  dut->bb_line = (uint16_t)line;
  dut->eval();
  for (int i = 0; i < 16; i++) w[i] = dut->bb_rdata[i];
}

static void chk_read(uint32_t q, uint32_t line, uint32_t w[16]) {
  dut->chk_en = 1; dut->chk_qid = (uint8_t)q; dut->chk_line = line;
  dut->eval();
  for (int i = 0; i < 16; i++) w[i] = dut->chk_data[i];
  tick();
  dut->chk_en = 0;
  tick();
}

// 返回 0 超时 / 1 完成 / -1 错误
static int run_dma(uint32_t dir, uint32_t host_addr, uint32_t qid,
                   uint32_t l2_line, uint32_t len) {
  dut->dir = (uint8_t)dir; dut->host_addr = host_addr; dut->qid = (uint8_t)qid;
  dut->l2_line = l2_line; dut->len_bytes = len;
  dut->start = 1;
  tick();
  dut->start = 0;
  if (dut->err) return -1;      // 非法长度在启动拍即报错
  if (dut->done) return 1;
  for (int i = 0; i < 20000; i++) {
    tick();
    if (dut->err) return -1;
    if (dut->done) return 1;
  }
  return 0;
}

static void check_data(const char *name, const uint32_t got[16],
                       const uint32_t exp[16]) {
  for (int i = 0; i < 16; i++) {
    if (got[i] != exp[i]) {
      std::printf("FAIL %-16s word=%d got=%08x exp=%08x\n",
                  name, i, got[i], exp[i]);
      g_fail++;
      return;
    }
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got != exp) {
    std::printf("FAIL %-16s got=%d exp=%d\n", name, got, exp);
    g_fail++;
  }
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_dma_sim_top;
  reset_dut();

  uint32_t exp[16], got[16];

  // ---------------------------------------------------------------- 主机→L2
  for (uint32_t k = 0; k < 4; k++) {
    fill_pat(0x40 + k, exp);
    bb_write_line(0x40 + k, exp);
  }
  uint16_t ar_small = dut->ar_burst_cnt;
  check_int("h2l done", run_dma(0, 0x1000, 1, 0, 4 * 64), 1);
  check_int("h2l ar bursts", (int)(dut->ar_burst_cnt - ar_small), 1);
  for (uint32_t k = 0; k < 4; k++) {
    fill_pat(0x40 + k, exp);
    chk_read(1, k, got);
    check_data("h2l l2", got, exp);
  }

  // ---------------------------------------------------------------- L2→主机
  uint16_t aw_small = dut->aw_burst_cnt;
  check_int("l2h done", run_dma(1, 0x8000, 1, 0, 4 * 64), 1);
  check_int("l2h aw bursts", (int)(dut->aw_burst_cnt - aw_small), 1);
  for (uint32_t k = 0; k < 4; k++) {
    fill_pat(0x40 + k, exp);
    bb_read_line(0x200 + k, got);
    check_data("l2h host", got, exp);
  }

  // ---------------------------------------------------------------- 错误
  check_int("h2l oob err", run_dma(0, 0x20000, 1, 0, 64), -1);
  check_int("l2h oob err", run_dma(1, 0x1FC00, 0, 0, 64), -1);
  check_int("bad len err", run_dma(1, 0x8000, 1, 0, 96), -1);

  // ---------------------------------------------------- 多突发：300 行（>256）
  for (uint32_t k = 0; k < 300; k++) {
    fill_pat(k, exp);
    bb_write_line(k, exp);
  }
  uint16_t ar0 = dut->ar_burst_cnt;
  check_int("h2l300 done", run_dma(0, 0x0, 0, 0, 300 * 64), 1);
  check_int("h2l300 ar bursts", (int)(dut->ar_burst_cnt - ar0), 2);
  for (uint32_t k = 0; k < 300; k++) {
    fill_pat(k, exp);
    chk_read(0, k, got);
    check_data("h2l300 l2", got, exp);
  }

  uint16_t aw0 = dut->aw_burst_cnt;
  check_int("l2h300 done", run_dma(1, 0x8000, 0, 0, 300 * 64), 1);
  check_int("l2h300 aw bursts", (int)(dut->aw_burst_cnt - aw0), 2);
  for (uint32_t k = 0; k < 300; k++) {
    fill_pat(k, exp);
    bb_read_line(0x200 + k, got);
    check_data("l2h300 host", got, exp);
  }

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[dma] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[dma] PASS\n");
  return 0;
}
