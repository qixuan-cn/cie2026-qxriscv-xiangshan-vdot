//=============================================================================
// tb_l2_cache.cpp -- WP4.4 L2 缓存层（分区 / 预取 / 写回）自检
//
// 校验 tpu_l2_cache：
//   1) 分区地址映射：4 分区各访问 2 次，part_acc 每分区 = 2；冷读未命中后
//      重读命中，数据等于后备存储；
//   2) 写回：同一 {part,set} 不同 tag 冲突时，淘汰 dirty 行写回其后备行；
//   3) flush：写回全部 dirty 并失效，flush 后回读数据 == 刚写回值；
//   4) 顺序预取（mode=1）：读 X 后预热 X+64/X+128，随后两者直接命中；
//   5) 步长预取（mode=2，stride=256）：读 Y 后预热 Y+256/Y+512，随后命中。
//=============================================================================
#include "Vtpu_l2_cache.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_l2_cache *dut;
static int failures = 0;

static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void check(const char *name, uint64_t got, uint64_t exp) {
  if (got == exp)
    std::printf("  PASS %-36s = 0x%llx\n", name, (unsigned long long)got);
  else {
    std::printf("  FAIL %-36s got=0x%llx exp=0x%llx\n", name,
                (unsigned long long)got, (unsigned long long)exp);
    failures++;
  }
}

// 512-bit 行图案：由后备行号派生，逐 64-bit 字混入不同 salt
static void gen_pat(uint32_t *dst, int bl) {
  for (int i = 0; i < 8; i++) {
    uint64_t v = 0x9E3779B97F4A7C15ULL ^ ((uint64_t)(uint32_t)bl << 24) ^
                 ((uint64_t)i * 0x01000193ULL) ^ 0xABCDEFULL;
    dst[2 * i]     = (uint32_t)v;
    dst[2 * i + 1] = (uint32_t)(v >> 32);
  }
}

static bool is_pat(const uint32_t *d, int bl) {
  uint32_t e[16];
  gen_pat(e, bl);
  return std::memcmp(d, e, sizeof(e)) == 0;
}

static void copy_wide(const VlWide<16> &src, uint32_t *dst) {
  for (int i = 0; i < 16; i++) dst[i] = src[i];
}

static void set_idle() {
  dut->req_valid  = 0;
  dut->req_write  = 0;
  dut->req_addr   = 0;
  dut->pf_mode    = 0;
  dut->pf_depth   = 0;
  dut->pf_stride  = 0;
  dut->flush      = 0;
  dut->bb_we      = 0;
  dut->bb_line    = 0;
  for (int i = 0; i < 16; i++) dut->req_wdata[i] = 0;
}

static void reset_dut() {
  set_idle();
  dut->rst_n = 0;
  for (int i = 0; i < 6; i++) tick();
  dut->rst_n = 1;
  tick();
}

// 后门预装载整块后备存储：bdata[bl] = pat(bl)
static void preload_backing() {
  dut->bb_we = 1;
  for (int bl = 0; bl < 1024; bl++) {
    uint32_t p[16];
    gen_pat(p, bl);
    for (int i = 0; i < 16; i++) dut->bb_wdata[i] = p[i];
    dut->bb_line = (uint16_t)bl;
    tick();
  }
  dut->bb_we = 0;
  tick();
}

static void bb_read(int bl, uint32_t *out) {
  dut->bb_line = (uint16_t)bl;
  dut->eval();
  copy_wide(dut->bb_rdata, out);
}

// 发起一次请求：等待 req_ready 后在时钟沿接收
static void start_req(bool wr, uint32_t addr, int wbl) {
  dut->req_valid = 1;
  dut->req_write = wr ? 1 : 0;
  dut->req_addr  = addr;
  if (wr) {
    uint32_t p[16];
    gen_pat(p, wbl);
    for (int i = 0; i < 16; i++) dut->req_wdata[i] = p[i];
  }
  for (;;) {
    dut->eval();
    if (dut->req_ready) break;
    tick();
  }
  tick();               // 时钟沿接收
  dut->req_valid = 0;
  dut->eval();
}

// 等待读返回，返回 true 并填充 out
static bool wait_rd(uint32_t *out) {
  for (int g = 0; g < 400; g++) {
    dut->eval();
    if (dut->rd_valid) {
      copy_wide(dut->rd_data, out);
      tick();
      return true;
    }
    tick();
  }
  return false;
}

static void wait_idle() {
  for (int g = 0; g < 800; g++) {
    dut->eval();
    if (dut->req_ready) return;
    tick();
  }
  std::printf("  FAIL wait_idle timeout\n");
  failures++;
}

static void do_write(uint32_t addr, int wbl) {
  start_req(true, addr, wbl);
  wait_idle();
}

static void do_read(uint32_t addr, uint32_t *out, const char *name) {
  start_req(false, addr, 0);
  if (!wait_rd(out)) {
    std::printf("  FAIL %s: read timeout\n", name);
    failures++;
    return;
  }
  wait_idle();
}

static void do_flush() {
  dut->flush = 1;
  dut->eval();
  tick();               // S_IDLE -> S_FLUSH
  dut->flush = 0;
  for (int g = 0; g < 400; g++) {
    dut->eval();
    if (dut->req_ready) { tick(); return; }
    tick();
  }
  std::printf("  FAIL flush timeout\n");
  failures++;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  std::setvbuf(stdout, nullptr, _IONBF, 0);
  dut = new Vtpu_l2_cache;
  reset_dut();
  preload_backing();

  uint32_t d[16];

  // ---------------------------------------------------------------- 1) 分区/命中
  std::printf("[l2] phase 1: partition / miss / hit\n");
  {
    uint64_t miss0 = dut->miss_cnt, hit0 = dut->hit_cnt;
    for (int p = 0; p < 4; p++) {
      uint32_t addr = 0x700u + (uint32_t)p * 0x40u;   // part=p, set=7
      int bl = 28 + p;
      do_read(addr, d, "p1 cold");
      check("p1 cold data", is_pat(d, bl) ? 1u : 0u, 1u);
    }
    check("p1 miss delta = 4", dut->miss_cnt - miss0, 4);
    check("p1 hit delta = 0", dut->hit_cnt - hit0, 0);
    for (int p = 0; p < 4; p++) {
      uint32_t addr = 0x700u + (uint32_t)p * 0x40u;
      int bl = 28 + p;
      do_read(addr, d, "p1 warm");
      check("p1 warm data", is_pat(d, bl) ? 1u : 0u, 1u);
    }
    check("p1 hit delta = 4", dut->hit_cnt - hit0, 4);
    check("p1 part_acc", dut->part_acc, 0x0002000200020002ULL);
  }

  // ---------------------------------------------------------------- 2) 写回
  std::printf("[l2] phase 2: dirty eviction write-back\n");
  {
    uint32_t addr_a = 0x500u;    // part0,set5,tag0 -> bl 20
    uint32_t addr_b = 0x4500u;   // part0,set5,tag1 -> bl 276
    int wbl_a = 900;             // 写入 A 的数据图案
    uint64_t wb0 = dut->wb_cnt, miss0 = dut->miss_cnt;

    do_write(addr_a, wbl_a);     // miss -> fill(bl20) -> write dirty
    check("p2 miss after write A", dut->miss_cnt - miss0, 1);

    do_read(addr_b, d, "p2 read B");   // miss -> 淘汰 A(dirty) 写回 bl20 -> fill bl276
    check("p2 read B data", is_pat(d, 276) ? 1u : 0u, 1u);
    check("p2 wb delta = 1", dut->wb_cnt - wb0, 1);
    check("p2 miss delta = 2", dut->miss_cnt - miss0, 2);

    bb_read(20, d);
    check("p2 backing[20] = written A", is_pat(d, wbl_a) ? 1u : 0u, 1u);
  }

  // ---------------------------------------------------------------- 3) flush
  std::printf("[l2] phase 3: flush write-back + invalidate\n");
  {
    uint32_t addr_a = 0x500u;
    int wbl_a2 = 901;
    do_write(addr_a, wbl_a2);    // 再次写 A（dirty），A 的 slot 之前被 B 占用 -> miss
    uint64_t wb0 = dut->wb_cnt, miss0 = dut->miss_cnt;

    do_flush();
    check("p3 wb delta = 1", dut->wb_cnt - wb0, 1);

    bb_read(20, d);
    check("p3 backing[20] = written A2", is_pat(d, wbl_a2) ? 1u : 0u, 1u);

    do_read(addr_a, d, "p3 read A after flush");   // 已失效 -> miss，取回写回值
    check("p3 post-flush data", is_pat(d, wbl_a2) ? 1u : 0u, 1u);
    check("p3 miss delta = 1", dut->miss_cnt - miss0, 1);
  }

  // ---------------------------------------------------------------- 4) 顺序预取
  std::printf("[l2] phase 4: sequential prefetch\n");
  {
    uint32_t x0 = 0xA00u;   // bl 40
    uint32_t x1 = 0xA40u;   // bl 41 (part1,set10)
    uint32_t x2 = 0xA80u;   // bl 42 (part2,set10)
    uint64_t pf0 = dut->pf_cnt, hit0 = dut->hit_cnt;

    dut->pf_mode = 1;
    dut->pf_depth = 2;
    do_read(x0, d, "p4 read X");           // miss -> 预取 x1,x2
    check("p4 read X data", is_pat(d, 40) ? 1u : 0u, 1u);
    check("p4 pf delta = 2", dut->pf_cnt - pf0, 2);

    dut->pf_mode = 0;
    do_read(x1, d, "p4 read X+64");
    check("p4 X+64 data", is_pat(d, 41) ? 1u : 0u, 1u);
    do_read(x2, d, "p4 read X+128");
    check("p4 X+128 data", is_pat(d, 42) ? 1u : 0u, 1u);
    check("p4 hit delta = 2", dut->hit_cnt - hit0, 2);
  }

  // ---------------------------------------------------------------- 5) 步长预取
  std::printf("[l2] phase 5: stride prefetch\n");
  {
    uint32_t y0 = 0x1400u;  // bl 80 (set20)
    uint32_t y1 = 0x1500u;  // bl 84 (set21)
    uint32_t y2 = 0x1600u;  // bl 88 (set22)
    uint64_t pf0 = dut->pf_cnt, hit0 = dut->hit_cnt;

    dut->pf_mode = 2;
    dut->pf_stride = 0x100;
    dut->pf_depth = 2;
    do_read(y0, d, "p5 read Y");
    check("p5 read Y data", is_pat(d, 80) ? 1u : 0u, 1u);
    check("p5 pf delta = 2", dut->pf_cnt - pf0, 2);

    dut->pf_mode = 0;
    do_read(y1, d, "p5 read Y+256");
    check("p5 Y+256 data", is_pat(d, 84) ? 1u : 0u, 1u);
    do_read(y2, d, "p5 read Y+512");
    check("p5 Y+512 data", is_pat(d, 88) ? 1u : 0u, 1u);
    check("p5 hit delta = 2", dut->hit_cnt - hit0, 2);
  }

  std::printf("[l2] %s (%d failures)\n", failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
