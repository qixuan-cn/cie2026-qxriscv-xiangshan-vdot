//=============================================================================
// tb_axil_tile.cpp -- 经 AXI4-Lite BAR0 驱动真实 tile 的端到端验证
//
// 链路：AXI4-Lite 写 CSR（队列/使能/门铃）→ cmd_proc → tile → CQ。
// 覆盖：BAR0 读身份、q0 配置、NOP 正常完成、非法 op 错误、错误清除、ICOUNT。
// 运行： scripts/v15_axil_tile_test.sh
//=============================================================================
#include "Vtpu_v15_axil_sim_top.h"
#include "verilated.h"

#include "tpu_uapi.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v15_axil_sim_top *dut;
static int g_fail = 0;

static const int RESP_OKAY   = 0;
static const int RESP_SLVERR = 2;

static const uint32_t SQ_HOST   = 0x00004000;
static const uint32_t CQ_HOST   = 0x00005000;
static const uint32_t DESC_HOST = 0x00003000;
static const uint32_t QDEPTH    = 16;

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->s_awaddr = 0; dut->s_awvalid = 0;
  dut->s_wdata = 0;  dut->s_wstrb = 0; dut->s_wvalid = 0;
  dut->s_bready = 0;
  dut->s_araddr = 0; dut->s_arvalid = 0;
  dut->s_rready = 0;
  dut->bb_we = 0; dut->bb_addr = 0; dut->bb_wdata = 0; dut->bb_wstrb = 0;
  dut->bb_re = 0;
  dut->act_h_we = 0; dut->act_h_idx = 0; dut->act_h_off = 0; dut->act_h_data = 0;
  dut->tm_h_we = 0; dut->tm_h_addr = 0; dut->tm_h_data = 0;
  dut->dram_we = 0; dut->dram_re = 0; dut->dram_addr = 0;
  dut->dram_wdata = 0; dut->dram_wstrb = 0;
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    std::printf("FAIL %-28s got=0x%08x exp=0x%08x\n", name, got, exp);
    g_fail++;
  }
}

// ---------------------------------------------------------------- 后门（队列内存）
static void bb_write32(uint32_t addr, uint32_t val) {
  dut->bb_addr = addr; dut->bb_wdata = val; dut->bb_wstrb = 0xF; dut->bb_we = 1;
  tick();
  dut->bb_we = 0;
  tick();
}

static uint32_t bb_read32(uint32_t addr) {
  dut->bb_addr = addr; dut->bb_re = 1;
  dut->eval();
  uint32_t v = dut->bb_rdata;
  tick();
  dut->bb_re = 0;
  tick();
  return v;
}

// ---------------------------------------------------------------- AXI4-Lite
static int axi_write(uint32_t addr, uint32_t data) {
  dut->s_awaddr = addr; dut->s_awvalid = 1;
  dut->s_wdata  = data; dut->s_wstrb = 0xF; dut->s_wvalid = 1;
  bool aw_ok = false, w_ok = false;
  for (int i = 0; i < 100 && !(aw_ok && w_ok); i++) {
    dut->eval();
    if (dut->s_awvalid && dut->s_awready) aw_ok = true;
    if (dut->s_wvalid && dut->s_wready) w_ok = true;
    tick();
  }
  dut->s_awvalid = 0;
  dut->s_wvalid  = 0;
  for (int i = 0; i < 100 && !dut->s_bvalid; i++) tick();
  int resp = dut->s_bvalid ? (int)dut->s_bresp : -1;
  dut->s_bready = 1;
  tick();
  dut->s_bready = 0;
  tick();
  return resp;
}

static int axi_read(uint32_t addr, uint32_t *data) {
  dut->s_araddr = addr; dut->s_arvalid = 1;
  dut->eval();
  tick();
  dut->s_arvalid = 0;
  for (int i = 0; i < 100 && !dut->s_rvalid; i++) tick();
  int resp = -1;
  if (dut->s_rvalid) {
    resp = (int)dut->s_rresp;
    *data = dut->s_rdata;
  }
  dut->s_rready = 1;
  tick();
  dut->s_rready = 0;
  tick();
  return resp;
}

static uint32_t read_reg(uint32_t addr) {
  uint32_t v = 0xDEADBEEF;
  if (axi_read(addr, &v) != RESP_OKAY) {
    std::printf("FAIL axi_read 0x%03x\n", addr);
    g_fail++;
    return 0;
  }
  return v;
}

// ---------------------------------------------------------------- 队列操作
static void put_desc(uint32_t addr, uint32_t op) {
  for (int i = 0; i < 16; i++) bb_write32(addr + (uint32_t)i * 4, 0);
  bb_write32(addr, op);
}

static void put_sq(uint32_t q, uint32_t idx, uint32_t desc_addr, uint32_t size,
                   uint32_t cookie, uint32_t seq) {
  uint32_t base = SQ_HOST + q * 0x1000 + idx * TPU_SQ_ENTRY_BYTES;
  for (int i = 0; i < 8; i++) bb_write32(base + (uint32_t)i * 4, 0);
  bb_write32(base + 0,  0);                 // op/flags/qid：0 = 指针模式
  bb_write32(base + 4,  desc_addr);         // desc_lo
  bb_write32(base + 8,  0);                 // desc_hi
  bb_write32(base + 12, size);              // 64/128
  bb_write32(base + 16, cookie);
  bb_write32(base + 20, seq);
}

struct CqEntry {
  uint32_t cookie;
  uint32_t status;
  uint32_t seq;
  uint32_t qid;
};

static CqEntry get_cq(uint32_t q, uint32_t idx) {
  uint32_t base = CQ_HOST + q * 0x1000 + idx * TPU_CQ_ENTRY_BYTES;
  // 布局：cookie[31:0] | status[39:32] | cycles[71:40] | seq[95:72] | qid[103:96]
  uint32_t w0 = bb_read32(base + 0);
  uint32_t w1 = bb_read32(base + 4);
  uint32_t w2 = bb_read32(base + 8);
  uint32_t w3 = bb_read32(base + 12);
  CqEntry e;
  e.cookie = w0;
  e.status = w1 & 0xFFu;
  e.seq    = (w2 >> 8) & 0x00FFFFFFu;   // seq 位于 bit[95:72] = w2[31:8]
  e.qid    = w3 & 0xFFu;
  return e;
}

// 轮询 CQ_TAIL[q] 直到达到 expect（或超时），返回最终值
static uint32_t wait_cq(uint32_t q, uint32_t expect, int max_polls) {
  for (int i = 0; i < max_polls; i++) {
    uint32_t t = read_reg(TPU_CQ_REG(q, TPU_Q_TAIL));
    if (t >= expect) return t;
    tick();
  }
  return read_reg(TPU_CQ_REG(q, TPU_Q_TAIL));
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_axil_sim_top;
  reset_dut();

  // ---------------------------------------------------------------- 身份
  check_u32("ID", read_reg(TPU_CSR_ID), TPU_ID_RVTP);
  check_u32("VERSION", read_reg(TPU_CSR_VERSION), TPU_VERSION_V15);

  // ---------------------------------------------------------------- 队列配置
  check_u32("cfg SQ_BASE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_BASE), SQ_HOST), RESP_OKAY);
  check_u32("cfg SQ_SIZE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_SIZE), QDEPTH), RESP_OKAY);
  check_u32("cfg CQ_BASE", (uint32_t)axi_write(TPU_CQ_REG(0, TPU_Q_BASE), CQ_HOST), RESP_OKAY);
  check_u32("cfg CQ_SIZE", (uint32_t)axi_write(TPU_CQ_REG(0, TPU_Q_SIZE), QDEPTH), RESP_OKAY);
  check_u32("enable", (uint32_t)axi_write(TPU_CSR_CTRL, TPU_CTRL_ENABLE), RESP_OKAY);

  // ---------------------------------------------------------------- 正常 NOP
  put_desc(DESC_HOST, TPU_OP_NOP);
  put_sq(0, 0, DESC_HOST, 64, 0xA55A0001u, 1);
  check_u32("ring SQ_TAIL", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_TAIL), 1), RESP_OKAY);
  check_u32("cq tail=1", wait_cq(0, 1, 4000), 1);
  {
    CqEntry e = get_cq(0, 0);
    check_u32("nop cookie", e.cookie, 0xA55A0001u);
    check_u32("nop status", e.status, TPU_E_NONE);
    check_u32("nop seq", e.seq, 1);
    check_u32("nop qid", e.qid, 0);
  }

  // ---------------------------------------------------------------- 非法 op
  put_desc(DESC_HOST + 0x100, 0x77);
  put_sq(0, 1, DESC_HOST + 0x100, 64, 0xA55A0002u, 2);
  check_u32("ring SQ_TAIL=2", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_TAIL), 2), RESP_OKAY);
  check_u32("cq tail=2", wait_cq(0, 2, 4000), 2);
  {
    CqEntry e = get_cq(0, 1);
    check_u32("badop cookie", e.cookie, 0xA55A0002u);
    check_u32("badop status", e.status, TPU_E_DESC_OP);
    check_u32("badop qid", e.qid, 0);
  }
  check_u32("ERROR reg", read_reg(TPU_CSR_ERROR), TPU_E_DESC_OP);
  check_u32("clear error", (uint32_t)axi_write(TPU_CSR_ERROR, TPU_ERR_CLEAR), RESP_OKAY);
  check_u32("ERROR cleared", read_reg(TPU_CSR_ERROR), 0);
  check_u32("ICOUNT", read_reg(TPU_CSR_ICOUNT), 2);

  // A29：L2_CTRL 反映结构分区数；ECC_STATUS 无事件时为 0，写入保持 0。
  check_u32("L2_CTRL partitions", read_reg(TPU_CSR_L2_CTRL) & 0xFFu, 4);
  check_u32("ECC_STATUS clean", read_reg(TPU_CSR_ECC_STATUS), 0);
  check_u32("ECC clear", (uint32_t)axi_write(TPU_CSR_ECC_STATUS, TPU_ECC_CLR_ALL), RESP_OKAY);
  check_u32("ECC_STATUS after clear", read_reg(TPU_CSR_ECC_STATUS), 0);

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[axil-tile] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[axil-tile] PASS\n");
  return 0;
}
