//=============================================================================
// tb_sched.cpp -- V2 tile 调度器测试（GEMM M/N 切分 + 事件依赖 + barrier）
//
// 覆盖：
//   1) GEMM M=64,N=256,K=64 切 4 个 64×64 work item，4 tile 并发执行；
//      逐字校验 TMEM（列切/行切地址 + per-row Sa），TILE_PERF 与 items_done；
//   2) 事件依赖：作业等待 wait_event，事件置位后才派发；
//   3) barrier：OP_BAR 等待事件 + 全 tile 空闲，完成后置事件；
//   4) 忙时重复提交被拒（E_SCH_BUSY），不打断原作业；
//   5) 非法操作码（E_SCH_OP）与 M 超 ACT 容量（E_SCH_ACT）显式报错不挂死。
//
// 运行：scripts/v2_sched_test.sh
//=============================================================================
#include "Vtpu_v2_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v2_top *dut;
static int failures = 0;

// ---------------------------------------------------------------- CSR
static const uint32_t R_TILE_STAT  = 0x304;
static const uint32_t R_TILE_PERF  = 0x310;
static const uint32_t R_TILE_ERR   = 0x410;
static const uint32_t R_SCH_ADDR   = 0x440;
static const uint32_t R_SCH_DATA   = 0x444;
static const uint32_t R_SCH_CMD    = 0x448;
static const uint32_t R_SCH_STATUS = 0x44C;
static const uint32_t R_SCH_ERR    = 0x450;
static const uint32_t R_EVENT      = 0x454;
static const uint32_t R_SCH_ITEM   = 0x458;

// ---------------------------------------------------------------- 数据布局
static const uint32_t SRC   = 0x1000;   // 权重：每列 64 字节，列距 64
static const uint32_t SCL   = 0x8000;   // scale 表：每列 8 字节
static const int      TILES = 4;
static const int      ACT_BLOCKS = 32;  // ACT 每行占 32 块

static const uint8_t E_SCH_OP   = 0x90;
static const uint8_t E_SCH_BUSY = 0x92;
static const uint8_t E_SCH_ACT  = 0x93;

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

// ---------------------------------------------------------------- 后门
// 连续写可保持 we 为高、每拍换地址/数据（一拍一字），最后统一撤销。
static void bb_write_step(int tile, uint32_t addr, uint32_t data) {
  dut->bd_tile  = (uint8_t)tile;
  dut->bb_we    = 1;
  dut->bb_re    = 0;
  dut->bb_addr  = addr;
  dut->bb_wdata = data;
  dut->bb_wstrb = 0xF;
  tick();
}

static void act_write_step(int tile, uint32_t idx, uint32_t off, uint64_t data) {
  dut->bd_tile    = (uint8_t)tile;
  dut->act_h_we   = 1;
  dut->act_h_idx  = idx & 0x7FF;
  dut->act_h_off  = off & 0xF;
  dut->act_h_data = data;
  tick();
}

static uint32_t tm_read(int tile, uint32_t addr) {
  dut->bd_tile   = (uint8_t)tile;
  dut->tm_h_we   = 0;
  dut->tm_h_addr = addr & 0x3FFF;
  dut->eval();
  return (uint32_t)dut->tm_h_rdata;
}

// ---------------------------------------------------------------- 断言
static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp) {
    std::printf("  PASS %-36s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-36s got=0x%08x exp=0x%08x\n", name, got, exp);
    failures++;
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got == exp) {
    std::printf("  PASS %-36s = %d\n", name, got);
  } else {
    std::printf("  FAIL %-36s got=%d exp=%d\n", name, got, exp);
    failures++;
  }
}

static uint32_t fbits(float f) {
  uint32_t u;
  std::memcpy(&u, &f, sizeof(u));
  return u;
}

// ---------------------------------------------------------------- 预装载
// 每 tile 只预装载它会被分到的列片（tile t 负责 nt=t 的 64 列），
// 权重/scale 按全局地址写入；ACT 全 64 行都要（行切地址验证）。
static void preload_all(uint32_t ncols) {
  for (int t = 0; t < TILES; t++) {
    uint32_t n0 = (uint32_t)t * 64;
    uint32_t n1 = n0 + 64;
    if (n1 > ncols) n1 = ncols;
    for (uint32_t n = n0; n < n1; n++) {
      uint8_t c = (uint8_t)((n >> 3) + 1);
      uint32_t word = (uint32_t)c | ((uint32_t)c << 8) |
                      ((uint32_t)c << 16) | ((uint32_t)c << 24);
      for (uint32_t w = 0; w < 16; w++)
        bb_write_step(t, SRC + n * 64 + w * 4, word);
      bb_write_step(t, SCL + n * 8,     0x3F800000u);   // Sw = 1.0
      bb_write_step(t, SCL + n * 8 + 4, 0u);            // dw = 0
    }
    for (uint32_t r = 0; r < 64; r++) {
      uint32_t idx = r * (uint32_t)ACT_BLOCKS;
      for (uint32_t off = 0; off < 8; off++)
        act_write_step(t, idx, off, 0x0101010101010101ULL);
      uint64_t sa = (r < 32) ? 0x000000003F800000ULL  // 1.0
                             : 0x0000000040000000ULL; // 2.0
      act_write_step(t, idx, 8, sa);
    }
  }
  dut->bb_we    = 0;
  dut->act_h_we = 0;
  tick();
}

// ---------------------------------------------------------------- 作业提交
static void build_job(uint32_t *w, uint32_t op, uint32_t m, uint32_t n,
                      uint32_t k, uint32_t a, uint32_t b, uint32_t c,
                      uint32_t lda, uint32_t ldc, uint32_t scale, uint32_t srs,
                      uint8_t wait_ev, uint8_t set_ev) {
  std::memset(w, 0, 16 * sizeof(uint32_t));
  w[0]  = op;
  w[1]  = m;
  w[2]  = n;
  w[3]  = k;
  w[4]  = a;
  w[5]  = b;
  w[6]  = c;
  w[7]  = lda;
  w[8]  = 0;
  w[9]  = ldc;
  w[10] = scale;
  w[14] = (uint32_t)wait_ev | ((uint32_t)set_ev << 8);
  w[15] = srs;
}

static void submit_job(const uint32_t *w) {
  for (int i = 0; i < 16; i++) {
    csr_write(R_SCH_ADDR, (uint32_t)i);
    csr_write(R_SCH_DATA, w[i]);
  }
  csr_write(R_SCH_CMD, 1u);
}

// 轮询完成位（STATUS[1]）；返回周期数，*peak_busy 记录期间最大并发 tile 数
static int wait_sched(int max_cycles, int *peak_busy) {
  int peak = 0;
  for (int c = 0; c < max_cycles; c++) {
    int b = __builtin_popcount((unsigned)dut->dbg_busy);
    if (b > peak) peak = b;
    if (csr_read(R_SCH_STATUS) & 2u) {
      if (peak_busy) *peak_busy = peak;
      return c;
    }
    tick();
  }
  if (peak_busy) *peak_busy = peak;
  return -1;
}

static uint32_t sch_field(uint32_t status, int shift) {
  return (status >> shift) & 0xFFu;
}

static uint32_t c_of(uint32_t n) { return (n >> 3) + 1; }

// 校验 job1：tile t 处理第 t 个列片（nt=t），C 行距 N=256 字
static int verify_job1(void) {
  int bad = 0;
  for (int t = 0; t < TILES; t++) {
    for (uint32_t m = 0; m < 64; m++) {
      uint32_t base = (m < 32) ? 64u : 128u;
      for (uint32_t col = 0; col < 64; col++) {
        uint32_t n   = (uint32_t)t * 64 + col;
        uint32_t exp = fbits((float)(base * c_of(n)));
        if (tm_read(t, (uint32_t)t * 64 + m * 256 + col) != exp) bad++;
      }
    }
  }
  return bad;
}

// 校验 job2：单列片 N=64，C 行距 64 字
static int verify_job2(void) {
  int bad = 0;
  for (uint32_t m = 0; m < 64; m++) {
    uint32_t base = (m < 32) ? 64u : 128u;
    for (uint32_t col = 0; col < 64; col++) {
      uint32_t exp = fbits((float)(base * c_of(col)));
      if (tm_read(0, m * 64 + col) != exp) bad++;
    }
  }
  return bad;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  std::setvbuf(stdout, nullptr, _IONBF, 0);
  dut = new Vtpu_v2_top;

  reset_dut();
  std::printf("[sched] preload 256 cols x 4 tiles...\n");
  preload_all(256);
  std::printf("[sched] preload done\n");
  csr_write(R_EVENT, 0u);

  // ---------------------------------------------------------------- 1) 4 项并发 GEMM
  std::printf("[sched] GEMM 64x256x64 -> 4 work items\n");
  uint32_t job[16];
  build_job(job, 0x01 /*GEMM*/, 64, 256, 64, SRC, 0, 0, 64, 1024, SCL, 8,
            0xFF, 0xFF);
  submit_job(job);

  int peak = 0;
  int cyc = wait_sched(400000, &peak);
  check_int("job done", cyc >= 0 ? 1 : 0, 1);
  check_int("all 4 tiles busy concurrently", peak, TILES);
  uint32_t st = csr_read(R_SCH_STATUS);
  check_u32("SCH busy=0", st & 1u, 0u);
  check_u32("SCH err=0", (st >> 2) & 1u, 0u);
  check_u32("items_done", sch_field(st, 8), 4u);
  check_u32("items_total", sch_field(st, 16), 4u);
  check_u32("SCH_ITEM counts", csr_read(R_SCH_ITEM), 0x00040004u);
  check_u32("SCH_ERR code", csr_read(R_SCH_ERR), 0u);

  check_int("TMEM job1 mismatches", verify_job1(), 0);
  for (int t = 0; t < TILES; t++) {
    check_u32("TILE_PERF per item", csr_read(R_TILE_PERF + 4u * (uint32_t)t),
              64u * 64u * 64u);
    check_u32("TILE_ERR clean", csr_read(R_TILE_ERR + 4u * (uint32_t)t), 0u);
  }

  // ---------------------------------------------------------------- 2) 事件依赖
  std::printf("[sched] event dependency (wait=5, set=6)\n");
  build_job(job, 0x01, 64, 64, 64, SRC, 0, 0, 64, 256, SCL, 8, 5, 6);
  submit_job(job);
  for (int i = 0; i < 200; i++) tick();
  st = csr_read(R_SCH_STATUS);
  check_u32("held: busy=1", st & 1u, 1u);
  check_u32("held: done=0", (st >> 1) & 1u, 0u);
  check_u32("held: items_done=0", sch_field(st, 8), 0u);
  check_u32("held: no tile busy", (uint32_t)dut->dbg_busy, 0u);

  csr_write(R_EVENT, 1u << 5);                 // 释放依赖
  cyc = wait_sched(200000, &peak);
  check_int("job done after event", cyc >= 0 ? 1 : 0, 1);
  check_u32("EVENT bit6 set by sched", (csr_read(R_EVENT) >> 6) & 1u, 1u);
  check_u32("EVENT bit5 kept", (csr_read(R_EVENT) >> 5) & 1u, 1u);
  check_int("TMEM job2 mismatches", verify_job2(), 0);

  // ---------------------------------------------------------------- 3) barrier
  std::printf("[sched] barrier (wait=7, set=8)\n");
  build_job(job, 0x04 /*BAR*/, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7, 8);
  submit_job(job);
  for (int i = 0; i < 100; i++) tick();
  check_u32("barrier held", csr_read(R_SCH_STATUS) & 1u, 1u);
  csr_write(R_EVENT, csr_read(R_EVENT) | (1u << 7));
  cyc = wait_sched(2000, &peak);
  check_int("barrier done", cyc >= 0 ? 1 : 0, 1);
  check_u32("EVENT bit8 set by sched", (csr_read(R_EVENT) >> 8) & 1u, 1u);

  // ---------------------------------------------------------------- 4) 忙时重复提交
  std::printf("[sched] re-submit while busy\n");
  build_job(job, 0x04, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9, 0xFF);
  submit_job(job);
  for (int i = 0; i < 50; i++) tick();
  submit_job(job);                             // 应被拒
  check_u32("SCH_ERR busy", csr_read(R_SCH_ERR), 0x92u);
  csr_write(R_EVENT, csr_read(R_EVENT) | (1u << 9));
  cyc = wait_sched(2000, &peak);
  check_int("original job still completes", cyc >= 0 ? 1 : 0, 1);

  // ---------------------------------------------------------------- 5) 非法作业
  std::printf("[sched] illegal jobs\n");
  build_job(job, 0x05 /*NOP*/, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF);
  submit_job(job);
  cyc = wait_sched(2000, &peak);
  check_int("bad op completes", cyc >= 0 ? 1 : 0, 1);
  check_u32("bad op err", csr_read(R_SCH_ERR), (uint32_t)E_SCH_OP);

  build_job(job, 0x01, 128, 64, 64, SRC, 0, 0, 64, 256, SCL, 8, 0xFF, 0xFF);
  submit_job(job);
  cyc = wait_sched(2000, &peak);
  check_int("M>ACT completes", cyc >= 0 ? 1 : 0, 1);
  check_u32("M>ACT err", csr_read(R_SCH_ERR), (uint32_t)E_SCH_ACT);
  check_u32("M>ACT items_total=0", sch_field(csr_read(R_SCH_STATUS), 16), 0u);

  std::printf("[sched] %s (%d failures)\n",
              failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
