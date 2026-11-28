//=============================================================================
// tb_mem_if.cpp -- tpu_mem_if（WP4 4.1）验证
//
// 覆盖：读 outstanding（4 个 AR 在首笔数据返回前全部发出）、按序返回、
// rd_last；写突发 AW→W→B；读/写错误响应透传。
// 运行： scripts/v15_mem_if_test.sh
//=============================================================================
#include "Vtpu_mem_if_sim_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>

static Vtpu_mem_if_sim_top *dut;
static int g_fail = 0;

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->req_valid = 0; dut->req_write = 0;
  dut->req_addr = 0; dut->req_beats = 1;
  dut->rd_ready = 0;
  dut->wr_valid = 0; dut->wr_last = 0; dut->wr_strb = 0;
  dut->bb_we = 0; dut->bb_line = 0;
  for (int i = 0; i < 16; i++) { dut->wr_data[i] = 0; dut->bb_wdata[i] = 0; }
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static uint32_t pattern(uint32_t line, int i) {
  return 0xA5000000u | ((line & 0xFFFFu) << 8) | (uint32_t)i;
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

static void check_data(const char *name, int line, const uint32_t got[16],
                       const uint32_t exp[16]) {
  for (int i = 0; i < 16; i++) {
    if (got[i] != exp[i]) {
      printf("FAIL %-14s line=%d word=%d got=%08x exp=%08x\n",
             name, line, i, got[i], exp[i]);
      g_fail++;
      return;
    }
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got != exp) {
    printf("FAIL %-14s got=%d exp=%d\n", name, got, exp);
    g_fail++;
  }
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_mem_if_sim_top;
  reset_dut();

  uint32_t exp[16], got[16];

  // ---------------------------------------------------------------- 预置内存
  for (uint32_t l = 0; l < 16; l++) {
    fill_pat(l, exp);
    bb_write_line(l, exp);
  }

  // ---------------------------------------------------------------- 读 outstanding
  // 连续提交 4 个 4 拍读突发；rd_ready=0，验证 4 个 AR 在首笔数据前全部发出
  uint16_t ar0 = dut->ar_cnt;
  dut->req_write = 0;
  dut->rd_ready = 0;
  for (int i = 0; i < 4; i++) {
    dut->req_valid = 1;
    dut->req_addr = (uint32_t)i * 0x100u;
    dut->req_beats = 4;
    dut->eval();
    if (!dut->req_ready) {
      printf("FAIL issue[%d] not ready\n", i);
      g_fail++;
    }
    tick();
  }
  dut->req_valid = 0;
  tick();          // 让第 4 个 AR 完成握手
  dut->eval();
  check_int("ar outstanding", (int)(dut->ar_cnt - ar0), 4);
  check_int("no data yet", (int)dut->rd_valid, 0);

  // ---------------------------------------------------------------- 按序返回
  int recv = 0, guard = 0;
  while (recv < 16 && guard < 200) {
    dut->rd_ready = 1;
    dut->eval();
    if (dut->rd_valid) {
      fill_pat((uint32_t)recv, exp);
      for (int i = 0; i < 16; i++) got[i] = dut->rd_data[i];
      check_data("rd order", recv, got, exp);
      check_int("rd_last", (int)dut->rd_last, ((recv % 4) == 3) ? 1 : 0);
      recv++;
    }
    tick();
    guard++;
  }
  dut->rd_ready = 0;
  check_int("rd beats", recv, 16);

  // ---------------------------------------------------------------- 写突发
  // 0x800 >> 6 = 行 32
  uint16_t aw0 = dut->aw_cnt;
  dut->req_valid = 1; dut->req_write = 1;
  dut->req_addr = 0x800; dut->req_beats = 4;
  dut->eval();
  check_int("wr req ready", (int)dut->req_ready, 1);
  tick();
  dut->req_valid = 0;

  int b = 0; guard = 0;
  while (b < 4 && guard < 200) {
    fill_pat((uint32_t)(32 + b), exp);
    for (int i = 0; i < 16; i++) dut->wr_data[i] = exp[i];
    dut->wr_strb = 0xFFFFFFFFFFFFFFFFull;
    dut->wr_valid = 1;
    dut->wr_last = (b == 3) ? 1 : 0;
    dut->eval();
    if (dut->wr_ready) { tick(); b++; }
    else tick();
    guard++;
  }
  dut->wr_valid = 0; dut->wr_last = 0; dut->wr_strb = 0;
  check_int("wr beats sent", b, 4);

  int wdone = 0; guard = 0;
  while (!wdone && guard < 100) {
    tick();
    if (dut->wr_done) wdone = 1;
    guard++;
  }
  check_int("wr done", wdone, 1);
  check_int("wr resp", (int)dut->wr_resp, 0);
  check_int("aw bursts", (int)(dut->aw_cnt - aw0), 1);
  for (uint32_t k = 0; k < 4; k++) {
    fill_pat(32 + k, exp);
    bb_read_line(32 + k, got);
    check_data("wr mem", (int)(32 + k), got, exp);
  }

  // ---------------------------------------------------------------- 读错误
  dut->req_write = 0; dut->req_valid = 1;
  dut->req_addr = 0x40000; dut->req_beats = 1;   // 行 4096 越界
  dut->rd_ready = 1;
  dut->eval();
  check_int("err rd ready", (int)dut->req_ready, 1);
  tick();
  dut->req_valid = 0;

  int rerr = -1; guard = 0;
  while (rerr < 0 && guard < 100) {
    dut->eval();
    if (dut->rd_valid) { rerr = (int)dut->rd_resp; tick(); break; }
    tick();
    guard++;
  }
  check_int("rd slverr", (rerr != 0) ? 1 : 0, 1);
  dut->rd_ready = 0;

  // ---------------------------------------------------------------- 写错误
  dut->req_valid = 1; dut->req_write = 1;
  dut->req_addr = 0x40000; dut->req_beats = 1;   // 行 4096 越界
  dut->eval();
  check_int("err wr ready", (int)dut->req_ready, 1);
  tick();
  dut->req_valid = 0;

  fill_pat(0, exp);
  for (int i = 0; i < 16; i++) dut->wr_data[i] = exp[i];
  dut->wr_strb = 0xFFFFFFFFFFFFFFFFull;
  dut->wr_valid = 1; dut->wr_last = 1;
  guard = 0;
  while (guard < 100) {
    dut->eval();
    if (dut->wr_ready) { tick(); break; }
    tick();
    guard++;
  }
  dut->wr_valid = 0; dut->wr_last = 0; dut->wr_strb = 0;

  wdone = 0; guard = 0;
  while (!wdone && guard < 100) {
    tick();
    if (dut->wr_done) wdone = 1;
    guard++;
  }
  check_int("wr done2", wdone, 1);
  check_int("wr slverr", (dut->wr_resp != 0) ? 1 : 0, 1);

  dut->final();
  delete dut;

  if (g_fail) {
    printf("[mem_if] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  printf("[mem_if] PASS\n");
  return 0;
}
