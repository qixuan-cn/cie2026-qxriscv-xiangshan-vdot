//=============================================================================
// tb_dma4.cpp -- 多队列 SG-DMA（4 通道）验证
//
// 覆盖：4 通道并发主机→L2（各自写入不同 L2 分区）、4 通道并发 L2→主机、
// 单通道错误隔离、跨 256 拍多突发的并发搬运。
// 运行： scripts/v15_dma4_test.sh
//=============================================================================
#include "Vtpu_dma4_sim_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>

static Vtpu_dma4_sim_top *dut;
static int g_fail = 0;
static uint32_t g_done = 0;   // 累计捕获的 done 脉冲（按通道位）
static uint32_t g_err  = 0;   // 累计捕获的 err 脉冲（按通道位）

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

// done/err 均为单拍脉冲，需在每次时钟沿后立即累积
static void sample() {
  g_done |= (uint32_t)dut->done;
  g_err  |= (uint32_t)dut->err;
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->cmd_start = 0; dut->cmd_dir = 0;
  dut->cmd_host0 = 0; dut->cmd_host1 = 0; dut->cmd_host2 = 0; dut->cmd_host3 = 0;
  dut->cmd_line0 = 0; dut->cmd_line1 = 0; dut->cmd_line2 = 0; dut->cmd_line3 = 0;
  dut->cmd_len0 = 0;  dut->cmd_len1 = 0;  dut->cmd_len2 = 0;  dut->cmd_len3 = 0;
  dut->bb_we = 0; dut->bb_line = 0;
  dut->chk_en = 0; dut->chk_qid = 0; dut->chk_line = 0;
  for (int i = 0; i < 16; i++) dut->bb_wdata[i] = 0;
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
  g_done = 0; g_err = 0;
}

static uint32_t pattern(uint32_t q, uint32_t line, int i) {
  return 0xC0000000u | ((q & 0xFu) << 20) | ((line & 0xFFFu) << 8) | (uint32_t)i;
}

static void fill_pat(uint32_t q, uint32_t line, uint32_t w[16]) {
  for (int i = 0; i < 16; i++) w[i] = pattern(q, line, i);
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

// 预置某通道命令字段（不触发）
static void prep_cmd(int c, uint32_t dir, uint32_t host, uint32_t line, uint32_t len) {
  switch (c) {
    case 0: dut->cmd_host0 = host; dut->cmd_line0 = line; dut->cmd_len0 = len; break;
    case 1: dut->cmd_host1 = host; dut->cmd_line1 = line; dut->cmd_len1 = len; break;
    case 2: dut->cmd_host2 = host; dut->cmd_line2 = line; dut->cmd_len2 = len; break;
    default:dut->cmd_host3 = host; dut->cmd_line3 = line; dut->cmd_len3 = len; break;
  }
  dut->cmd_dir = (uint8_t)((dut->cmd_dir & ~(1u << c)) | ((dir & 1u) << c));
}

// 同一拍触发掩码内的通道；清空累计状态并在启动拍后立即采样
static void fire(uint32_t mask) {
  g_done = 0; g_err = 0;
  dut->cmd_start = (uint8_t)mask;
  tick();
  sample();
  dut->cmd_start = 0;
}

// 等待掩码内所有通道完成或出错；返回 1 全部结束，0 超时
static int wait_mask(uint32_t mask) {
  for (int t = 0; t < 200000; t++) {
    tick();
    sample();
    if (((g_done | g_err) & mask) == mask) return 1;
  }
  return 0;
}

static void check_data(const char *name, const uint32_t got[16],
                       const uint32_t exp[16]) {
  for (int i = 0; i < 16; i++) {
    if (got[i] != exp[i]) {
      std::printf("FAIL %-18s word=%d got=%08x exp=%08x\n",
                  name, i, got[i], exp[i]);
      g_fail++;
      return;
    }
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got != exp) {
    std::printf("FAIL %-18s got=%d exp=%d\n", name, got, exp);
    g_fail++;
  }
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_dma4_sim_top;
  reset_dut();

  uint32_t exp[16], got[16];
  const int NL = 32;                 // 每通道搬运行数
  const uint32_t LEN = NL * 64;

  // ------------------------------------------------------- 阶段 1：4 通道 H2L
  // 各通道主机区间：[c*32, c*32+32) 行
  for (int c = 0; c < 4; c++) {
    for (int k = 0; k < NL; k++) {
      fill_pat((uint32_t)c, (uint32_t)k, exp);
      bb_write_line((uint32_t)(c * NL + k), exp);
    }
  }
  for (int c = 0; c < 4; c++)
    prep_cmd(c, 0, (uint32_t)(c * NL * 64), 0, LEN);
  fire(0xF);

  check_int("4ch h2l finish", wait_mask(0xF), 1);
  check_int("4ch h2l all done", (int)((g_done & 0xF) == 0xF), 1);
  check_int("4ch h2l no err", (int)g_err, 0);

  for (int c = 0; c < 4; c++) {
    for (int k = 0; k < NL; k++) {
      fill_pat((uint32_t)c, (uint32_t)k, exp);
      chk_read((uint32_t)c, (uint32_t)k, got);
      char nm[32];
      std::snprintf(nm, sizeof(nm), "h2l q%d k%d", c, k);
      if (k == 0 || k == NL - 1) check_data(nm, got, exp);
    }
  }

  // ------------------------------------------------------- 阶段 2：4 通道 L2H
  // 主机目标区间：行 [256 + c*32, +32)
  for (int c = 0; c < 4; c++)
    prep_cmd(c, 1, (uint32_t)(256 + c * NL) * 64u, 0, LEN);
  fire(0xF);
  check_int("4ch l2h finish", wait_mask(0xF), 1);
  check_int("4ch l2h all done", (int)((g_done & 0xF) == 0xF), 1);
  check_int("4ch l2h no err", (int)g_err, 0);

  for (int c = 0; c < 4; c++) {
    for (int k = 0; k < NL; k++) {
      fill_pat((uint32_t)c, (uint32_t)k, exp);
      bb_read_line((uint32_t)(256 + c * NL + k), got);
      char nm[32];
      std::snprintf(nm, sizeof(nm), "l2h q%d k%d", c, k);
      if (k == 0 || k == NL - 1) check_data(nm, got, exp);
    }
  }

  // ------------------------------------------------------- 阶段 3：错误隔离
  // 只触发通道 1，非法长度（96 B）→ 仅通道 1 报错
  prep_cmd(1, 1, (uint32_t)(256 * 64), 0, 96);
  fire(0x2);
  check_int("err iso finish", wait_mask(0x2), 1);
  check_int("err iso only err", (int)((g_err & 0x2) != 0), 1);
  check_int("err iso no done", (int)(g_done & 0x2), 0);
  check_int("err iso code", (int)dut->ec1, 0x0D);
  check_int("err iso others idle", (int)dut->busy, 0);

  // ------------------------------------------------- 阶段 4：单通道多突发 H2L
  const int NL2 = 300;
  for (int k = 0; k < NL2; k++) {
    fill_pat((uint32_t)0, (uint32_t)k, exp);
    bb_write_line((uint32_t)(512 + k), exp);
  }
  uint16_t ar0 = dut->ar_burst_cnt;
  prep_cmd(0, 0, (uint32_t)512 * 64u, 0, (uint32_t)NL2 * 64u);
  fire(0x1);
  check_int("multi h2l finish", wait_mask(0x1), 1);
  check_int("multi h2l done", (int)((g_done & 0x1) != 0), 1);
  check_int("multi h2l ar bursts", (int)(dut->ar_burst_cnt - ar0), 2);
  for (int k = 0; k < NL2; k++) {
    fill_pat((uint32_t)0, (uint32_t)k, exp);
    chk_read(0, (uint32_t)k, got);
    char nm[32];
    std::snprintf(nm, sizeof(nm), "multi h2l k%d", k);
    if (k == 0 || k == NL2 - 1) check_data(nm, got, exp);
  }

  // ------------------------------------------------- 阶段 5：单通道多突发 L2H
  // 先清零主机目标区间，确认搬运确实写入
  for (int k = 0; k < NL2; k++) {
    uint32_t z[16];
    for (int i = 0; i < 16; i++) z[i] = 0;
    bb_write_line((uint32_t)(512 + k), z);
  }
  uint16_t aw0 = dut->aw_burst_cnt;
  prep_cmd(0, 1, (uint32_t)512 * 64u, 0, (uint32_t)NL2 * 64u);
  fire(0x1);
  check_int("multi l2h finish", wait_mask(0x1), 1);
  check_int("multi l2h done", (int)((g_done & 0x1) != 0), 1);
  check_int("multi l2h aw bursts", (int)(dut->aw_burst_cnt - aw0), 2);
  for (int k = 0; k < NL2; k++) {
    fill_pat((uint32_t)0, (uint32_t)k, exp);
    bb_read_line((uint32_t)(512 + k), got);
    char nm[32];
    std::snprintf(nm, sizeof(nm), "multi l2h k%d", k);
    if (k == 0 || k == NL2 - 1) check_data(nm, got, exp);
  }

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[dma4] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[dma4] PASS\n");
  return 0;
}
