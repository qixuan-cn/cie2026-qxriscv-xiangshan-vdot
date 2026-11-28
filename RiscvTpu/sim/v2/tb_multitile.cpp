//=============================================================================
// tb_multitile.cpp -- V2 多 tile 阵列骨架测试（4 tile 并发）
//
// 覆盖：
//   1) 4 tile 同时执行 GEMM（同 A、不同权重）：验证并发与每 tile 私有 L2；
//   2) 4 tile 同时 COPY：验证 L2 写通路与跨 tile 隔离（邻 tile 目的区为 0）；
//   3) 单 tile 错误隔离：tile1 报 DESCR_RANGE 时其余 tile 不受影响；
//   4) TILE_NUM/TILE_STATUS/TILE_PERF/CS2_DONE 等 V2 CSR。
//
// 运行：scripts/v2_multitile_test.sh
//=============================================================================
#include "Vtpu_v2_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v2_top *dut;
static int failures = 0;

// ---------------------------------------------------------------- 地址/寄存器
static const uint32_t SRC   = 0x1000;   // 权重/源数据（每 tile 私有 L2 内同址）
static const uint32_t DST   = 0x2000;   // COPY 目的
static const uint32_t SCL   = 0x8000;   // scale 表
static const uint32_t TMT_C = 0x0100;   // TMEM 结果起始

static const uint32_t R_ID         = 0x000;
static const uint32_t R_VERSION    = 0x004;
static const uint32_t R_TILE_NUM   = 0x300;
static const uint32_t R_TILE_STAT  = 0x304;
static const uint32_t R_TILE_PERF  = 0x310;
static const uint32_t R_NOC_STATUS = 0x320;
static const uint32_t R_DESC_ADDR  = 0x400;
static const uint32_t R_DESC_DATA  = 0x404;
static const uint32_t R_CMD        = 0x408;
static const uint32_t R_DONE       = 0x40C;
static const uint32_t R_TILE_ERR   = 0x410;

static const int TILES = 4;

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
static void bb_write(int tile, uint32_t addr, uint32_t data, uint8_t strb = 0xF) {
  dut->bd_tile   = (uint8_t)tile;
  dut->bb_we     = 1;
  dut->bb_re     = 0;
  dut->bb_addr   = addr;
  dut->bb_wdata  = data;
  dut->bb_wstrb  = strb & 0xF;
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

static void act_write(int tile, uint32_t idx, uint32_t off, uint64_t data) {
  dut->bd_tile    = (uint8_t)tile;
  dut->act_h_we   = 1;
  dut->act_h_idx  = idx & 0x7FF;
  dut->act_h_off  = off & 0xF;
  dut->act_h_data = data;
  tick();
  dut->act_h_we = 0;
  tick();
}

static uint32_t tm_read(int tile, uint32_t addr) {
  uint32_t v;
  dut->bd_tile   = (uint8_t)tile;
  dut->tm_h_we   = 0;
  dut->tm_h_addr = addr & 0x3FFF;
  dut->eval();
  v = (uint32_t)dut->tm_h_rdata;
  return v;
}

// ---------------------------------------------------------------- 命令邮箱
static void stage_desc(int tile, const uint32_t *w) {
  for (int i = 0; i < 16; i++) {
    csr_write(R_DESC_ADDR, ((uint32_t)(tile & 3) << 4) | (uint32_t)i);
    csr_write(R_DESC_DATA, w[i]);
  }
}

static void start_tiles(uint32_t mask) {
  csr_write(R_CMD, mask & 0xF);
}

// 轮询完成位；同时统计并发 busy 峰值
static int wait_done(uint32_t mask, int max_cycles, int *max_busy) {
  int peak = 0;
  for (int c = 0; c < max_cycles; c++) {
    if ((csr_read(R_DONE) & mask) == mask) {
      if (max_busy) *max_busy = peak;
      return c;
    }
    int b = __builtin_popcount((unsigned)dut->dbg_busy);
    if (b > peak) peak = b;
    tick();
  }
  if (max_busy) *max_busy = peak;
  return -1;
}

// ---------------------------------------------------------------- 断言
static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp) {
    std::printf("  PASS %-30s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-30s got=0x%08x exp=0x%08x\n", name, got, exp);
    failures++;
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got == exp) {
    std::printf("  PASS %-30s = %d\n", name, got);
  } else {
    std::printf("  FAIL %-30s got=%d exp=%d\n", name, got, exp);
    failures++;
  }
}

// 构造 V1 兼容 64 B 描述符（16 个 32-bit 字）
static void build_desc(uint32_t *w, uint32_t op, uint32_t m, uint32_t n,
                       uint32_t k, uint32_t a, uint32_t b, uint32_t c,
                       uint32_t lda, uint32_t ldb, uint32_t ldc) {
  std::memset(w, 0, 16 * sizeof(uint32_t));
  w[0]  = op;
  w[1]  = m;
  w[2]  = n;
  w[3]  = k;
  w[4]  = a;
  w[5]  = b;
  w[6]  = c;
  w[7]  = lda;
  w[8]  = ldb;
  w[9]  = ldc;
}

// fp32 位模式：64.0 / 128.0 / 192.0 / 256.0
static uint32_t exp_gemm(int tile) {
  static const uint32_t v[TILES] = {0x42800000u, 0x43000000u,
                                    0x43400000u, 0x43800000u};
  return v[tile];
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v2_top;

  reset_dut();

  // ---------------------------------------------------------------- 识别
  std::printf("[v2] identity / tile count\n");
  check_u32("ID",       csr_read(R_ID),        0x52545650u);
  check_u32("VERSION",  csr_read(R_VERSION),   0x02000440u);
  check_u32("TILE_NUM", csr_read(R_TILE_NUM),  (uint32_t)TILES);
  check_u32("NOC_STATUS", csr_read(R_NOC_STATUS), 0u);
  check_u32("TILE_STATUS idle", csr_read(R_TILE_STAT), 0u);
  check_u32("CS2_DONE idle", csr_read(R_DONE), 0u);

  // ---------------------------------------------------------------- 4 tile 并发 GEMM
  // 每个 tile：A 全 1（2 行），权重字节 = tile+1，Sa=Sw=1.0。
  // 期望每输出 = 64 × (tile+1)。
  std::printf("[v2] 4-tile concurrent GEMM 2x2x64\n");
  uint32_t desc[16];
  for (int t = 0; t < TILES; t++) {
    uint8_t wv = (uint8_t)(t + 1);
    uint32_t word = (uint32_t)wv | ((uint32_t)wv << 8) |
                    ((uint32_t)wv << 16) | ((uint32_t)wv << 24);
    for (uint32_t col = 0; col < 2; col++) {
      for (uint32_t i = 0; i < 16; i++)
        bb_write(t, SRC + col * 64 + 4 * i, word);
      bb_write(t, SCL + col * 8, 0x3F800000u);        // Sw=1.0, dw=0
    }
    for (uint32_t row = 0; row < 2; row++) {
      uint32_t idx = row * 32;                        // ACT_BLOCKS=32
      for (uint32_t off = 0; off < 8; off++)
        act_write(t, idx, off, 0x0101010101010101ULL);
      act_write(t, idx, 8, 0x000000003F800000ULL);    // Sa=1.0, da=0
    }
    build_desc(desc, 0x01 /*GEMM*/, 2, 2, 64, SRC, 0, TMT_C, 64, 0, 8);
    desc[10] = SCL;                                   // scale 表基址
    desc[15] = 8;                                     // srs
    stage_desc(t, desc);
  }

  int peak = 0;
  start_tiles(0xF);
  int cyc = wait_done(0xF, 200000, &peak);
  check_int("gemm done", cyc >= 0 ? 1 : 0, 1);
  check_int("gemm max concurrent busy", peak, TILES);
  check_u32("TILE_STATUS after gemm", csr_read(R_TILE_STAT), 0u);

  for (int t = 0; t < TILES; t++) {
    for (uint32_t j = 0; j < 2; j++)
      for (uint32_t c = 0; c < 2; c++)
        check_u32("TMEM gemm", tm_read(t, TMT_C + j * 2 + c), exp_gemm(t));
    check_u32("TILE_PERF mac", csr_read(R_TILE_PERF + 4u * (uint32_t)t), 256u);
    check_u32("TILE_ERR", csr_read(R_TILE_ERR + 4u * (uint32_t)t), 0u);
  }

  // ---------------------------------------------------------------- 4 tile 并发 COPY
  // 每 tile 写到自己的目的区 DST + t*0x100；在本 tile 分片内检查邻 tile 的
  // 目的区仍为 0，证明 L2 写通路按 tile 隔离。
  std::printf("[v2] 4-tile concurrent COPY 64B (isolation)\n");
  for (int t = 0; t < TILES; t++) {
    for (uint32_t i = 0; i < 16; i++) {
      uint32_t v = ((uint32_t)(t + 1) << 24) | (0x100u + i);
      bb_write(t, SRC + 4 * i, v);
    }
    build_desc(desc, 0x02 /*COPY*/, 1, 1, 1, SRC, 0,
               DST + (uint32_t)t * 0x100u, 64, 64, 64);
    stage_desc(t, desc);
  }
  start_tiles(0xF);
  cyc = wait_done(0xF, 200000, &peak);
  check_int("copy done", cyc >= 0 ? 1 : 0, 1);

  int mismatch = 0;
  for (int t = 0; t < TILES; t++) {
    for (uint32_t i = 0; i < 16; i++) {
      uint32_t exp = ((uint32_t)(t + 1) << 24) | (0x100u + i);
      if (bb_read(t, DST + (uint32_t)t * 0x100u + 4 * i) != exp) mismatch++;
    }
    int nb = (t + 1) % TILES;                 // 邻 tile 的目的区在本分片内必须仍为 0
    for (uint32_t i = 0; i < 16; i++)
      if (bb_read(t, DST + (uint32_t)nb * 0x100u + 4 * i) != 0) mismatch++;
  }
  check_int("copy + isolation mismatches", mismatch, 0);

  // ---------------------------------------------------------------- 错误隔离
  std::printf("[v2] single-tile error isolation (tile1 DESCR_RANGE)\n");
  build_desc(desc, 0x01 /*GEMM*/, 1, 1, 1, 0, 2100, 0, 0, 0, 0);
  stage_desc(1, desc);
  start_tiles(0x2);
  cyc = wait_done(0x2, 200000, &peak);
  check_int("bad desc done", cyc >= 0 ? 1 : 0, 1);
  check_u32("tile1 error code", csr_read(R_TILE_ERR + 4u * 1u), 0x02u);
  for (int t = 0; t < TILES; t++) {
    if (t == 1) continue;
    check_u32("neighbor still clean", csr_read(R_TILE_ERR + 4u * (uint32_t)t), 0u);
  }
  check_u32("TILE_STATUS err bit tile1", (csr_read(R_TILE_STAT) >> 9) & 1u, 1u);

  std::printf("[v2] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
