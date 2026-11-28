//=============================================================================
// tb_sync.cpp -- WP5.4 多作业队列 + 跨 cluster 同步原语自检
//
// 覆盖：
//   1) 多作业队列：连续 push 两条 GEMM(64x64x64) 到深度 4 的队列，调度器依次
//      出队执行，两条 TMEM 结果各自逐位正确，jobs_done 计数 +2，队列清空；
//   2) 队列满：直提一条等待事件的 BAR 占住调度器，push 4 条作业填满队列，第 5
//      条 push 置 full_err；释放事件后 4 条依次执行完毕，队列清空；
//   3) 跨 cluster 同步原语：mask 把 4 tile 划分成两个逻辑簇 {0,1}/{2,3}，各自
//      arrive 到齐才 satisfied 并置对应事件；释放后 arrive/satisfied 清零。
//
// 运行：scripts/v2_sync_test.sh
//=============================================================================
#include "Vtpu_v2_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v2_top *dut;
static int failures = 0;

// ---------------------------------------------------------------- CSR
static const uint32_t R_SCH_ADDR   = 0x440;
static const uint32_t R_SCH_DATA   = 0x444;
static const uint32_t R_SCH_CMD    = 0x448;
static const uint32_t R_SCH_STATUS = 0x44C;
static const uint32_t R_SCH_ERR    = 0x450;
static const uint32_t R_EVENT      = 0x454;
static const uint32_t R_SCH_QSTAT  = 0x45C;
static const uint32_t R_SCH_PUSH   = 0x460;
static const uint32_t R_SYNC_CFG   = 0x464;
static const uint32_t R_SYNC_ARR   = 0x468;
static const uint32_t R_SYNC_STAT  = 0x46C;
static const uint32_t R_SYNC_REL   = 0x470;

// ---------------------------------------------------------------- 数据布局
static const uint32_t SRC = 0x1000;   // 权重：每列 64 字节，列距 64
static const uint32_t SCL = 0x8000;   // scale 表：每列 8 字节
static const uint32_t C_A = 0;        // 作业 A 的 TMEM 基址（字）
static const uint32_t C_B = 4096;     // 作业 B 的 TMEM 基址（字）
static const int      ACT_BLOCKS = 32;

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
  dut->cfg_we = 0;
  tick();
}

static uint32_t csr_read(uint32_t addr) {
  dut->cfg_we   = 0;
  dut->cfg_re   = 1;
  dut->cfg_addr = addr & 0xFFF;
  dut->eval();
  uint32_t v = (uint32_t)dut->cfg_rdata;
  dut->cfg_re = 0;
  return v;
}

// ---------------------------------------------------------------- 后门
static void bb_write_step(uint32_t addr, uint32_t data) {
  dut->bd_tile  = 0;
  dut->bb_we    = 1;
  dut->bb_re    = 0;
  dut->bb_addr  = addr;
  dut->bb_wdata = data;
  dut->bb_wstrb = 0xF;
  tick();
}

static void act_write_step(uint32_t idx, uint32_t off, uint64_t data) {
  dut->bd_tile    = 0;
  dut->act_h_we   = 1;
  dut->act_h_idx  = idx & 0x7FF;
  dut->act_h_off  = off & 0xF;
  dut->act_h_data = data;
  tick();
}

static uint32_t tm_read(uint32_t addr) {
  dut->bd_tile   = 0;
  dut->tm_h_we   = 0;
  dut->tm_h_addr = addr & 0x3FFF;
  dut->eval();
  return (uint32_t)dut->tm_h_rdata;
}

// ---------------------------------------------------------------- 断言
static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp) std::printf("  PASS %-36s = 0x%08x\n", name, got);
  else { std::printf("  FAIL %-36s got=0x%08x exp=0x%08x\n", name, got, exp); failures++; }
}
static void check_int(const char *name, int got, int exp) {
  if (got == exp) std::printf("  PASS %-36s = %d\n", name, got);
  else { std::printf("  FAIL %-36s got=%d exp=%d\n", name, got, exp); failures++; }
}

static uint32_t fbits(float f) { uint32_t u; std::memcpy(&u, &f, sizeof(u)); return u; }
static uint32_t c_of(uint32_t n) { return (n >> 3) + 1; }

// ---------------------------------------------------------------- 预装载（tile0, 64 列）
static void preload_tile0(void) {
  for (uint32_t n = 0; n < 64; n++) {
    uint8_t c = (uint8_t)c_of(n);
    uint32_t word = (uint32_t)c | ((uint32_t)c << 8) |
                    ((uint32_t)c << 16) | ((uint32_t)c << 24);
    for (uint32_t w = 0; w < 16; w++) bb_write_step(SRC + n * 64 + w * 4, word);
    bb_write_step(SCL + n * 8,     0x3F800000u);   // Sw = 1.0
    bb_write_step(SCL + n * 8 + 4, 0u);            // dw = 0
  }
  for (uint32_t r = 0; r < 64; r++) {
    uint32_t idx = r * (uint32_t)ACT_BLOCKS;
    for (uint32_t off = 0; off < 8; off++)
      act_write_step(idx, off, 0x0101010101010101ULL);
    uint64_t sa = (r < 32) ? 0x000000003F800000ULL  // Sa=1.0
                           : 0x0000000040000000ULL; // Sa=2.0
    act_write_step(idx, 8, sa);
  }
  dut->bb_we = 0;
  dut->act_h_we = 0;
  tick();
}

// ---------------------------------------------------------------- 作业描述符
static void build_gemm(uint32_t *w, uint32_t cbase) {
  std::memset(w, 0, 16 * sizeof(uint32_t));
  w[0]  = 0x01;              // OP_GEMM
  w[1]  = 64; w[2] = 64; w[3] = 64;
  w[4]  = SRC; w[5] = 0; w[6] = cbase;
  w[7]  = 64;                // lda
  w[9]  = 256;               // ldc（TMEM 行距 = ldc>>2 = 64 字）
  w[10] = SCL;
  w[14] = 0xFFFF;            // wait=0xFF set=0xFF
  w[15] = 8;                 // srs
}

static void build_bar(uint32_t *w, uint8_t wait_ev) {
  std::memset(w, 0, 16 * sizeof(uint32_t));
  w[0]  = 0x04;              // OP_BAR
  w[14] = (uint32_t)wait_ev | (0xFFu << 8);
}

static void set_mailbox(const uint32_t *w) {
  for (int i = 0; i < 16; i++) {
    csr_write(R_SCH_ADDR, (uint32_t)i);
    csr_write(R_SCH_DATA, w[i]);
  }
}

static void push_job(const uint32_t *w) {
  set_mailbox(w);
  csr_write(R_SCH_PUSH, 1u);
}

// 队列为空且调度器空闲（QSTAT：count==0 且 busy==0）；需连续数拍稳定，
// 以便最后一条作业的完成脉冲（比 IDLE 晚一拍）被计入 jobs_done。
static int wait_queue_drain(int max_cycles) {
  int stable = 0;
  for (int c = 0; c < max_cycles; c++) {
    uint32_t q = csr_read(R_SCH_QSTAT);
    bool empty = (((q >> 0) & 0xFFu) == 0) && (((q >> 24) & 1u) == 0);
    if (empty) { if (++stable >= 4) return c; }
    else stable = 0;
    tick();
  }
  return -1;
}

static uint32_t qstat_count(void)   { return csr_read(R_SCH_QSTAT) & 0xFFu; }
static uint32_t qstat_full(void)    { return (csr_read(R_SCH_QSTAT) >> 8) & 1u; }
static uint32_t qstat_done(void)    { return (csr_read(R_SCH_QSTAT) >> 16) & 0xFFu; }
static uint32_t qstat_busy(void)    { return (csr_read(R_SCH_QSTAT) >> 24) & 1u; }

// 校验一个 64x64 列片：C 基址 cbase，行距 64 字
static int verify_gemm(uint32_t cbase) {
  int bad = 0;
  for (uint32_t m = 0; m < 64; m++) {
    uint32_t base = (m < 32) ? 64u : 128u;
    for (uint32_t col = 0; col < 64; col++) {
      uint32_t exp = fbits((float)(base * c_of(col)));
      if (tm_read(cbase + m * 64 + col) != exp) bad++;
    }
  }
  return bad;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  std::setvbuf(stdout, nullptr, _IONBF, 0);
  dut = new Vtpu_v2_top;

  reset_dut();
  std::printf("[sync] preload tile0...\n");
  preload_tile0();
  csr_write(R_EVENT, 0u);

  // ---------------------------------------------------------------- 1) 多作业队列
  std::printf("[sync] multi-job queue: push 2 GEMMs\n");
  {
    uint32_t job[16];
    build_gemm(job, C_A);
    push_job(job);
    build_gemm(job, C_B);
    push_job(job);

    int cyc = wait_queue_drain(400000);
    check_int("queue drained", cyc >= 0 ? 1 : 0, 1);
    check_u32("queue count=0", qstat_count(), 0u);
    check_u32("queue busy=0", qstat_busy(), 0u);
    check_u32("jobs_done=2", qstat_done(), 2u);
    check_u32("SCH err=0", csr_read(R_SCH_ERR), 0u);
    check_int("TMEM job A mismatches", verify_gemm(C_A), 0);
    check_int("TMEM job B mismatches", verify_gemm(C_B), 0);
  }

  // ---------------------------------------------------------------- 2) 队列满/背压
  std::printf("[sync] queue full / backpressure\n");
  {
    uint32_t job[16];
    uint32_t done0 = qstat_done();

    // 直提一条等待事件 9 的 BAR，占住调度器
    build_bar(job, 9);
    set_mailbox(job);
    csr_write(R_SCH_CMD, 1u);
    for (int i = 0; i < 40; i++) tick();
    check_u32("held: SCH busy=1", csr_read(R_SCH_STATUS) & 1u, 1u);

    // push 4 条 BAR 填满队列（调度器忙，不会出队）
    build_bar(job, 0xFF);
    for (int i = 0; i < 4; i++) push_job(job);
    check_u32("queue count=4", qstat_count(), 4u);
    check_u32("queue full_err=0", qstat_full(), 0u);

    // 第 5 条 push -> full_err
    push_job(job);
    check_u32("queue still 4", qstat_count(), 4u);
    check_u32("queue full_err=1", qstat_full(), 1u);

    // 释放事件 9，直提 BAR 完成后队列依次执行
    csr_write(R_EVENT, csr_read(R_EVENT) | (1u << 9));
    int cyc = wait_queue_drain(400000);
    check_int("queue drained after release", cyc >= 0 ? 1 : 0, 1);
    check_u32("queue count=0", qstat_count(), 0u);
    check_u32("jobs_done +5 (1 bar + 4 queued)", qstat_done() - done0, 5u);
  }

  // ---------------------------------------------------------------- 3) 跨 cluster 同步
  std::printf("[sync] cross-cluster barrier (clusters {0,1} / {2,3})\n");
  {
    // 簇 A = tile {0,1}，到齐置事件 20
    csr_write(R_SYNC_CFG, (20u << 8) | 0x3u);    // event_id=20, mask=0b0011
    check_u32("A cfg mask", csr_read(R_SYNC_CFG) & 0xFu, 0x3u);

    csr_write(R_SYNC_ARR, 0x1u);            // tile0 arrive
    uint32_t st = csr_read(R_SYNC_STAT);
    check_u32("A arrived=0b0001", st & 0xFu, 0x1u);
    check_u32("A not satisfied", (st >> 8) & 1u, 0u);
    check_u32("A event20 not set", (csr_read(R_EVENT) >> 20) & 1u, 0u);

    csr_write(R_SYNC_ARR, 0x2u);            // tile1 arrive -> 到齐
    st = csr_read(R_SYNC_STAT);
    check_u32("A arrived=0b0011", st & 0xFu, 0x3u);
    check_u32("A satisfied", (st >> 8) & 1u, 1u);
    check_u32("A event20 set", (csr_read(R_EVENT) >> 20) & 1u, 1u);

    // 簇 B = tile {2,3}，独立同步，到齐置事件 21
    csr_write(R_SYNC_CFG, (21u << 8) | 0xCu);    // event_id=21, mask=0b1100
    csr_write(R_SYNC_ARR, 0x4u);            // tile2 arrive
    st = csr_read(R_SYNC_STAT);
    check_u32("B arrived=0b0100", st & 0xFu, 0x4u);
    check_u32("B not satisfied", (st >> 8) & 1u, 0u);

    csr_write(R_SYNC_ARR, 0x8u);            // tile3 arrive -> 到齐
    st = csr_read(R_SYNC_STAT);
    check_u32("B arrived=0b1100", st & 0xFu, 0xCu);
    check_u32("B satisfied", (st >> 8) & 1u, 1u);
    check_u32("B event21 set", (csr_read(R_EVENT) >> 21) & 1u, 1u);

    // 释放：arrived/satisfied 清零，released=1
    csr_write(R_SYNC_REL, 1u);
    st = csr_read(R_SYNC_STAT);
    check_u32("rel arrived=0", st & 0xFu, 0u);
    check_u32("rel satisfied=0", (st >> 8) & 1u, 0u);
    check_u32("rel released=1", (st >> 9) & 1u, 1u);
  }

  std::printf("[sync] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
