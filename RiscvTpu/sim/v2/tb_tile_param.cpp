//=============================================================================
// tb_tile_param.cpp -- WP2.4 tile 阵列参数化测试（32×64 / 64×64）
//
// 同一份 RTL 以不同 TILE_M/TILE_N/TILE_NUM 参数构建，本 tb 由命令行
//   +tm=<M> +tn=<N> +tiles=<TILE_NUM>
// 得知当前配置，做三类校验：
//   1) CS2_TILE_SHAPE 反映实际阵列维度；
//   2) 一条 GEMM(64×128×64) 的 work item 数 = ceil(M/TM)*ceil(N/TN)；
//   3) 结果逐位与软件参考一致（每 item 写入对应 tile 的 TMEM 全局坐标）。
//
// 单 tile（TILE_NUM=1）时全部 item 顺序落到 tile0；多 tile 时第 i 个 item
// 落到 tile i（轮转派发、4 item 恰好一一对应）。两者结果应与同一参考逐位相等，
// 即"单 tile/多 tile 一致"。
//
// 数值设计（与 tb_sched 同口径）：
//   权重第 n 列字节 = c(n) = (n>>3)+1；ACT 全 1；Sw=1.0；
//   第 m 行 Sa = (m<32)?1.0:2.0。故输出 = c(n) * 64 * Sa(m)。
//=============================================================================
#include "Vtpu_v2_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstring>
#include <cstdlib>

static Vtpu_v2_top *dut;
static int failures = 0;

// ---------------------------------------------------------------- CSR
static const uint32_t R_VERSION    = 0x004;
static const uint32_t R_TILE_NUM   = 0x300;
static const uint32_t R_TILE_SHAPE = 0x308;
static const uint32_t R_TILE_PERF  = 0x310;
static const uint32_t R_TILE_ERR   = 0x410;
static const uint32_t R_SCH_ADDR   = 0x440;
static const uint32_t R_SCH_DATA   = 0x444;
static const uint32_t R_SCH_CMD    = 0x448;
static const uint32_t R_SCH_STATUS = 0x44C;
static const uint32_t R_SCH_ERR    = 0x450;
static const uint32_t R_SCH_ITEM   = 0x458;

// ---------------------------------------------------------------- 数据布局
static const uint32_t SRC   = 0x1000;   // 权重：每列 64 B，列距 64
static const uint32_t SCL   = 0x8000;   // scale：每列 8 B（Sw, dw）
static const int      ACT_BLOCKS = 32;  // ACT 每行 32 块

static const uint32_t GM = 64;          // 作业 M
static const uint32_t GN = 128;         // 作业 N
static const uint32_t GK = 64;          // 作业 K
static const uint32_t LDW = GN;         // TMEM 每行字数（ldc>>2）

// ---------------------------------------------------------------- 配置（命令行）
static int cfg_tm = 64;
static int cfg_tn = 64;
static int cfg_tiles = 4;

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
  dut->bd_tile   = (uint8_t)tile;
  dut->tm_h_we   = 0;
  dut->tm_h_addr = addr & 0x3FFF;
  dut->eval();
  return (uint32_t)dut->tm_h_rdata;
}

// ---------------------------------------------------------------- 断言
static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got == exp)
    std::printf("  PASS %-30s = 0x%08x\n", name, got);
  else {
    std::printf("  FAIL %-30s got=0x%08x exp=0x%08x\n", name, got, exp);
    failures++;
  }
}

static void check_int(const char *name, int got, int exp) {
  if (got == exp)
    std::printf("  PASS %-30s = %d\n", name, got);
  else {
    std::printf("  FAIL %-30s got=%d exp=%d\n", name, got, exp);
    failures++;
  }
}

static uint32_t fbits(float f) {
  uint32_t u;
  std::memcpy(&u, &f, sizeof(u));
  return u;
}

static uint32_t c_of(uint32_t n) { return (n >> 3) + 1; }

// ---------------------------------------------------------------- 预装载
// 所有 tile 都装载全部 128 列的权重/scale 与 64 行 ACT，这样无论调度器把哪个
// (mt,nt) 分给哪个 tile，数据都就绪（列片隔离不影响正确性）。
static void preload_all(void) {
  for (int t = 0; t < cfg_tiles; t++) {
    for (uint32_t n = 0; n < GN; n++) {
      uint8_t c = (uint8_t)c_of(n);
      uint32_t word = (uint32_t)c | ((uint32_t)c << 8) |
                      ((uint32_t)c << 16) | ((uint32_t)c << 24);
      for (uint32_t w = 0; w < 16; w++)
        bb_write(t, SRC + n * 64 + w * 4, word);
      bb_write(t, SCL + n * 8,     0x3F800000u);   // Sw = 1.0
      bb_write(t, SCL + n * 8 + 4, 0u);            // dw = 0
    }
    for (uint32_t r = 0; r < 64; r++) {
      uint32_t idx = r * (uint32_t)ACT_BLOCKS;
      for (uint32_t off = 0; off < 8; off++)
        act_write(t, idx, off, 0x0101010101010101ULL);
      uint64_t sa = (r < 32) ? 0x000000003F800000ULL   // Sa = 1.0
                             : 0x0000000040000000ULL;  // Sa = 2.0
      act_write(t, idx, 8, sa);
    }
  }
}

// ---------------------------------------------------------------- 作业提交
static void submit_job(void) {
  uint32_t w[16];
  std::memset(w, 0, sizeof(w));
  w[0]  = 0x01;          // GEMM
  w[1]  = GM;
  w[2]  = GN;
  w[3]  = GK;
  w[4]  = SRC;
  w[5]  = 0;             // ACT 基址
  w[6]  = 0;             // TMEM 基址
  w[7]  = 64;            // lda（列距字节）
  w[9]  = GN * 4;        // ldc（行距字节）
  w[10] = SCL;           // scale 基址
  w[14] = 0xFFFF;        // 无等待/不置事件
  w[15] = 8;             // srs（int8：Sw + dw）
  for (int i = 0; i < 16; i++) {
    csr_write(R_SCH_ADDR, (uint32_t)i);
    csr_write(R_SCH_DATA, w[i]);
  }
  csr_write(R_SCH_CMD, 1u);
}

static int wait_sched(int max_cycles) {
  for (int c = 0; c < max_cycles; c++) {
    if (csr_read(R_SCH_STATUS) & 2u) return c;
    tick();
  }
  return -1;
}

// ---------------------------------------------------------------- 结果校验
static int verify_all(int items) {
  int bad = 0;
  int nt_cnt = (int)((GN + (uint32_t)cfg_tn - 1) / (uint32_t)cfg_tn);
  for (int i = 0; i < items; i++) {
    int mt = i / nt_cnt;
    int nt = i % nt_cnt;
    int tile = (cfg_tiles == 1) ? 0 : i;
    uint32_t m0 = (uint32_t)mt * (uint32_t)cfg_tm;
    uint32_t n0 = (uint32_t)nt * (uint32_t)cfg_tn;
    uint32_t m1 = m0 + (uint32_t)cfg_tm; if (m1 > GM) m1 = GM;
    uint32_t n1 = n0 + (uint32_t)cfg_tn; if (n1 > GN) n1 = GN;
    uint32_t base = (uint32_t)mt * (uint32_t)cfg_tm * LDW + n0;
    for (uint32_t m = m0; m < m1; m++) {
      uint32_t base_m = (m < 32) ? 64u : 128u;
      for (uint32_t n = n0; n < n1; n++) {
        uint32_t addr = base + (m - m0) * LDW + (n - n0);
        uint32_t exp  = fbits((float)(base_m * c_of(n)));
        if (tm_read(tile, addr) != exp) bad++;
      }
    }
  }
  return bad;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  for (int i = 1; i < argc; i++) {
    if (std::strncmp(argv[i], "+tm=", 4) == 0)    cfg_tm    = std::atoi(argv[i] + 4);
    if (std::strncmp(argv[i], "+tn=", 4) == 0)    cfg_tn    = std::atoi(argv[i] + 4);
    if (std::strncmp(argv[i], "+tiles=", 7) == 0) cfg_tiles = std::atoi(argv[i] + 7);
  }
  std::setvbuf(stdout, nullptr, _IONBF, 0);
  dut = new Vtpu_v2_top;

  int mt_cnt = (int)((GM + (uint32_t)cfg_tm - 1) / (uint32_t)cfg_tm);
  int nt_cnt = (int)((GN + (uint32_t)cfg_tn - 1) / (uint32_t)cfg_tn);
  int items  = mt_cnt * nt_cnt;
  std::printf("[param] TILE_M=%d TILE_N=%d TILE_NUM=%d -> %d work items\n",
              cfg_tm, cfg_tn, cfg_tiles, items);

  reset_dut();

  // ---------------------------------------------------------------- 配置自检
  check_u32("TILE_NUM", csr_read(R_TILE_NUM), (uint32_t)cfg_tiles);
  check_u32("TILE_SHAPE (M,N)", csr_read(R_TILE_SHAPE),
            ((uint32_t)cfg_tn << 16) | (uint32_t)cfg_tm);
  check_u32("VERSION tile field", (csr_read(R_VERSION) >> 8) & 0xFFu,
            (uint32_t)cfg_tiles);

  preload_all();
  submit_job();
  int cyc = wait_sched(800000);
  check_int("job done", cyc >= 0 ? 1 : 0, 1);

  uint32_t st = csr_read(R_SCH_STATUS);
  check_u32("SCH busy=0", st & 1u, 0u);
  check_u32("SCH err=0", (st >> 2) & 1u, 0u);
  check_u32("items_total", (csr_read(R_SCH_ITEM) >> 16) & 0xFFFFu, (uint32_t)items);
  check_u32("items_done",  (csr_read(R_SCH_ITEM)) & 0xFFFFu, (uint32_t)items);
  check_u32("SCH_ERR code", csr_read(R_SCH_ERR), 0u);

  check_int("TMEM mismatches", verify_all(items), 0);

  // TILE_PERF 是累计 MAC 计数：每个 item = TM*TN*K；单 tile 顺序执行全部 item，
  // 多 tile 时每个被派发的 tile 恰好 1 个 item。
  uint32_t item_mac = (uint32_t)cfg_tm * (uint32_t)cfg_tn * GK;
  for (int t = 0; t < cfg_tiles; t++) {
    int cnt = (cfg_tiles == 1) ? items : ((t < items) ? 1 : 0);
    if (cnt == 0) continue;
    check_u32("TILE_PERF", csr_read(R_TILE_PERF + 4u * (uint32_t)t),
              (uint32_t)cnt * item_mac);
    check_u32("TILE_ERR",  csr_read(R_TILE_ERR + 4u * (uint32_t)t), 0u);
  }

  std::printf("[param] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
