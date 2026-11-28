//=============================================================================
// tb_v15.cpp -- V1.5 冒烟：SQ 入队 → 读描述符 → 真实 tile 执行 → CQ 完成
//
// 覆盖：
//   1) 正常 GEMM 描述符：CQ status=0、cookie 回传、ICOUNT=1、IRQ=1
//   2) 非法 op 描述符：CQ status=E_DESC_OP、ERROR=0x03
// 运行： scripts/v15_smoke.sh
//=============================================================================
#include "Vtpu_v15_tile_sim_top.h"
#include "verilated.h"

#include <cstdio>
#include <cstdint>
#include <cstdlib>

static Vtpu_v15_tile_sim_top* dut;
static int failures = 0;

// CSR 偏移（与 tpu_v15_pkg 保持一致）
enum : uint16_t {
  CS_ID        = 0x000,
  CS_VERSION   = 0x004,
  CS_CTRL      = 0x008,
  CS_STATUS    = 0x00C,
  CS_CYCLES_LO = 0x01C,
  CS_ICOUNT    = 0x024,
  CS_CAPS      = 0x040,
  CS_ERROR     = 0x044,
  CS_PCIE_CAP  = 0x100,
  CS_DMA_CAP   = 0x110,
  CS_SQ_BASE   = 0x130,
  CS_CQ_BASE   = 0x1B0,
  CS_IRQ_CFG   = 0x200,
  CS_IRQ_MASK  = 0x204,
  CS_DESC_V2   = 0x240
};

static void tick() {
  dut->clk = 0;
  dut->eval();
  dut->clk = 1;
  dut->eval();
}

static void reset_dut() {
  dut->rst_n    = 0;
  dut->cfg_we   = 0;
  dut->cfg_re   = 0;
  dut->cfg_addr = 0;
  dut->cfg_wdata= 0;
  dut->bb_we    = 0;
  dut->bb_re    = 0;
  dut->bb_addr  = 0;
  dut->bb_wdata = 0;
  dut->bb_wstrb = 0;
  dut->act_h_we   = 0;
  dut->act_h_idx  = 0;
  dut->act_h_off  = 0;
  dut->act_h_data = 0;
  dut->tm_h_we    = 0;
  dut->tm_h_addr  = 0;
  dut->tm_h_data  = 0;
  dut->dram_we    = 0;
  dut->dram_re    = 0;
  dut->dram_addr  = 0;
  dut->dram_wdata = 0;
  dut->dram_wstrb = 0;
  for (int i = 0; i < 8; i++) tick();
  dut->rst_n = 1;
  tick();
}

static void cfg_write(uint16_t addr, uint32_t data) {
  dut->cfg_we    = 1;
  dut->cfg_re    = 0;
  dut->cfg_addr  = addr & 0xFFF;
  dut->cfg_wdata = data;
  tick();
  dut->cfg_we = 0;
  tick();
}

static uint32_t cfg_read(uint16_t addr) {
  dut->cfg_we   = 0;
  dut->cfg_re   = 1;
  dut->cfg_addr = addr & 0xFFF;
  dut->eval();
  uint32_t v = dut->cfg_rdata;
  dut->cfg_re = 0;
  dut->eval();
  return v;
}

static void bb_write(uint32_t addr, uint32_t data, uint8_t strb = 0xF) {
  dut->bb_we    = 1;
  dut->bb_re    = 0;
  dut->bb_addr  = addr & 0xFFFFF;
  dut->bb_wdata = data;
  dut->bb_wstrb = strb & 0xF;
  tick();
  dut->bb_we = 0;
  tick();
}

static uint32_t bb_read(uint32_t addr) {
  dut->bb_we   = 0;
  dut->bb_re   = 1;
  dut->bb_addr = addr & 0xFFFFF;
  dut->eval();
  uint32_t v = dut->bb_rdata;
  dut->bb_re = 0;
  dut->eval();
  return v;
}

static void check(const char* name, uint32_t got, uint32_t exp) {
  if (got == exp) {
    std::printf("  PASS %-28s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-28s got=0x%08x exp=0x%08x\n", name, got, exp);
    failures++;
  }
}

static bool wait_cq_tail(uint32_t exp_tail, int max_ticks) {
  for (int i = 0; i < max_ticks; i++) {
    if (cfg_read(CS_CQ_BASE + 0x8) >= exp_tail) return true;
    tick();
  }
  return false;
}

// 写一条 SQ 条目（32 B）到 host_addr
static void write_sq(uint32_t host_addr, uint32_t desc_lo, uint32_t desc_hi,
                     uint32_t size, uint32_t cookie, uint32_t seq) {
  bb_write(host_addr + 0x00, 0x00000000);   // op=0 指针模式, qid=0
  bb_write(host_addr + 0x04, desc_lo);
  bb_write(host_addr + 0x08, desc_hi);
  bb_write(host_addr + 0x0C, size);
  bb_write(host_addr + 0x10, cookie);
  bb_write(host_addr + 0x14, seq);
  bb_write(host_addr + 0x18, 0);
  bb_write(host_addr + 0x1C, 0);
}

// 写 128 B 描述符：前 64 B 为 V1 格式，后 64 B 的 x0 给 tile_mask
static void write_desc(uint32_t host_addr, uint32_t op,
                       uint32_t m, uint32_t n, uint32_t k, uint32_t tile_mask) {
  uint32_t d[32] = {0};
  d[0]  = op;              // op | flags | sbuf | prec
  d[1]  = m;
  d[2]  = n;
  d[3]  = k;
  d[4]  = 0x00004000;      // A（权重 DRAM 地址）
  d[5]  = 0x0;             // B（ACT 基址块号，需 < ACT_NBLK）
  d[6]  = 0x00000100;      // C（TMEM 字地址，需 < TMEM_WORDS）
  d[7]  = 64;              // lda
  d[8]  = 64;              // ldb
  d[9]  = 64;              // ldc
  d[10] = 0;               // scale
  d[11] = 0;               // next
  d[12] = 0;               // k0/srs
  d[13] = 0;               // timeout
  d[14] = 0;               // seq
  d[15] = 0;               // srs
  d[16] = tile_mask;       // x0
  d[17] = 0;               // x1.fmt/group
  d[18] = 0;               // x2.sparse
  for (int i = 0; i < 32; i++) bb_write(host_addr + (uint32_t)i * 4, d[i]);
}

int main(int argc, char** argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_tile_sim_top;

  std::printf("[V1.5 smoke] reset\n");
  reset_dut();

  // ---------------------------------------------------------------- 基本 CSR
  std::printf("[V1.5 smoke] CSR identity\n");
  check("ID",        cfg_read(CS_ID),        0x52545650);
  check("VERSION",   cfg_read(CS_VERSION),   0x01510840);
  check("CAPS",      cfg_read(CS_CAPS),      0x00000827);
  check("PCIE_CAP",  cfg_read(CS_PCIE_CAP),  0x00000101);
  check("DMA_CAP",   cfg_read(CS_DMA_CAP),   0x00300004);
  check("DESC_V2",   cfg_read(CS_DESC_V2),   0x00000001);

  // ---------------------------------------------------------------- 正常 GEMM
  std::printf("[V1.5 smoke] queue/descriptor setup\n");
  cfg_write(CS_SQ_BASE + 0x0, 0x00001000);
  cfg_write(CS_SQ_BASE + 0xC, 16);
  cfg_write(CS_CQ_BASE + 0x0, 0x00002000);
  cfg_write(CS_CQ_BASE + 0xC, 16);
  cfg_write(CS_IRQ_CFG, 0x1);
  cfg_write(CS_IRQ_MASK, 0x0);

  write_desc(0x3000, 0x01, 4, 4, 64, 0x1);
  write_sq(0x1000, 0x00003000, 0x0, 64, 0xCAFE, 1);

  cfg_write(CS_CTRL, 0x1);
  cfg_write(CS_SQ_BASE + 0x8, 1);          // doorbell: SQ_TAIL[0]=1

  if (!wait_cq_tail(1, 20000)) {
    std::printf("  FAIL timeout waiting CQ_TAIL\n");
    failures++;
  } else {
    std::printf("  PASS CQ completion observed\n");
  }

  check("CQ.cookie", bb_read(0x2000), 0x0000CAFE);
  check("CQ.status", bb_read(0x2004), 0x00000000);
  check("CQ.qid",    (bb_read(0x200C) >> 0) & 0xFF, 0x00);
  check("CQ.tail",   cfg_read(CS_CQ_BASE + 0x8), 1);
  check("SQ.head",   cfg_read(CS_SQ_BASE + 0x4), 1);
  check("ICOUNT",    cfg_read(CS_ICOUNT), 1);
  check("ERROR",     cfg_read(CS_ERROR),  0);
  check("IRQ",       dut->irq, 1);
  check("STATUS.busy", cfg_read(CS_STATUS) & 0x1, 0);

  // ---------------------------------------------------------------- 非法 op
  std::printf("[V1.5 smoke] error path (bad op)\n");
  write_desc(0x3800, 0x77, 4, 4, 64, 0x1);
  write_sq(0x1020, 0x00003800, 0x0, 64, 0xBEEF, 2);
  cfg_write(CS_SQ_BASE + 0x8, 2);          // SQ_TAIL[0]=2

  if (!wait_cq_tail(2, 20000)) {
    std::printf("  FAIL timeout waiting second CQ\n");
    failures++;
  } else {
    std::printf("  PASS second CQ observed\n");
  }

  check("CQ2.cookie", bb_read(0x2010), 0x0000BEEF);
  check("CQ2.status", bb_read(0x2014), 0x00000003);   // E_DESC_OP
  check("ICOUNT2",    cfg_read(CS_ICOUNT), 2);
  check("ERROR2",     cfg_read(CS_ERROR) & 0xFF, 0x03);

  // 清错误
  cfg_write(CS_ERROR, 0x1);
  check("ERROR.clr",  cfg_read(CS_ERROR) & 0xFF, 0x00);

  std::printf("[V1.5 smoke] %s (%d failures)\n",
              failures == 0 ? "PASS" : "FAIL", failures);
  dut->final();
  delete dut;
  return failures == 0 ? 0 : 1;
}
