//=============================================================================
// tb_pcie.cpp -- PCIe 端点顶层端到端验证
//
// 链路：配置空间桩（VID/DID、BAR0 尺寸、MSI-X 能力/表）→ BAR0 AXI4-Lite
//       → CSR → cmd_proc → tile → CQ → MSI-X 向量。
// 覆盖：配置空间身份/能力、BAR0 尺寸探测、MSI-X 表读写与向量屏蔽、
//       NOP 正常完成、错误向量优先级与清错回落。
// 运行： scripts/v15_pcie_test.sh
//=============================================================================
#include "Vtpu_v15_pcie_sim_top.h"
#include "verilated.h"

#include "tpu_uapi.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_v15_pcie_sim_top *dut;
static int g_fail = 0;

static const int RESP_OKAY = 0;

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
  dut->cfg_we = 0; dut->cfg_addr = 0; dut->cfg_wdata = 0;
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
  dut->hb_we = 0; dut->hb_line = 0;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = 0;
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

// ---------------------------------------------------------------- 配置访问
static uint32_t cfg_read(uint32_t addr) {
  dut->cfg_addr = addr & 0xFFFu; dut->cfg_we = 0;
  dut->eval();
  return dut->cfg_rdata;
}

static void cfg_write(uint32_t addr, uint32_t data) {
  dut->cfg_addr = addr & 0xFFFu; dut->cfg_wdata = data; dut->cfg_we = 1;
  tick();
  dut->cfg_we = 0;
  tick();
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

// ---------------------------------------------------------------- AXI4-Lite BAR0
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
  bb_write32(base + 0,  0);                 // 指针模式
  bb_write32(base + 4,  desc_addr);
  bb_write32(base + 8,  0);
  bb_write32(base + 12, size);
  bb_write32(base + 16, cookie);
  bb_write32(base + 20, seq);
}

static uint32_t cq_status(uint32_t q, uint32_t idx) {
  uint32_t base = CQ_HOST + q * 0x1000 + idx * TPU_CQ_ENTRY_BYTES;
  return bb_read32(base + 4) & 0xFFu;
}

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
  dut = new Vtpu_v15_pcie_sim_top;
  reset_dut();

  // ---------------------------------------------------------------- 配置空间身份
  check_u32("cfg VID/DID", cfg_read(0x000), 0x00015254u);
  check_u32("cfg CLASS/REV", cfg_read(0x008), 0x0B400001u);
  check_u32("cfg HEADER", cfg_read(0x00C), 0x00000000u);
  {
    uint32_t cap = cfg_read(0x034);
    check_u32("cfg CAP_PTR", cap & 0xFFu, 0x40u);
    uint32_t mx = cfg_read(0x040);
    check_u32("cfg MSIX cap id", (mx >> 16) & 0xFFu, 0x11u);
    check_u32("cfg MSIX tbl size", mx & 0x7FFu, 4u);        // N-1 = 4 → 5 向量
    check_u32("cfg MSIX table off", cfg_read(0x044) & ~7u, 0x50u);
    check_u32("cfg MSIX pba off", cfg_read(0x048) & ~7u, 0xA0u);
  }

  // ---------------------------------------------------------------- BAR0 尺寸探测
  cfg_write(0x010, 0xFFFFFFFFu);
  check_u32("cfg BAR0 size", cfg_read(0x010), 0xFFFFF000u);   // 4 KB
  cfg_write(0x010, 0x00000000u);
  check_u32("cfg BAR0 base", cfg_read(0x010), 0x00000000u);

  // ---------------------------------------------------------------- MSI-X 表读写
  cfg_write(0x050, 0x12340000u);
  check_u32("msix tbl addr_lo", cfg_read(0x050), 0x12340000u);
  cfg_write(0x05C, 0x00000001u);                              // 屏蔽向量 0
  check_u32("msix tbl vc", cfg_read(0x05C), 0x00000001u);
  cfg_write(0x05C, 0x00000000u);                              // 解除屏蔽

  // 使能 MSI-X（bit15），表大小保持 4
  cfg_write(0x040, 0x00008004u);
  check_u32("msix enable", (cfg_read(0x040) >> 15) & 1u, 1u);

  // ---------------------------------------------------------------- BAR0 链路
  check_u32("BAR0 ID", read_reg(TPU_CSR_ID), TPU_ID_RVTP);
  check_u32("BAR0 VERSION", read_reg(TPU_CSR_VERSION), TPU_VERSION_V15);
  check_u32("cfg SQ_BASE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_BASE), SQ_HOST), RESP_OKAY);
  check_u32("cfg SQ_SIZE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_SIZE), QDEPTH), RESP_OKAY);
  check_u32("cfg CQ_BASE", (uint32_t)axi_write(TPU_CQ_REG(0, TPU_Q_BASE), CQ_HOST), RESP_OKAY);
  check_u32("cfg CQ_SIZE", (uint32_t)axi_write(TPU_CQ_REG(0, TPU_Q_SIZE), QDEPTH), RESP_OKAY);
  check_u32("irq enable", (uint32_t)axi_write(TPU_CSR_IRQ_CFG, TPU_IRQCFG_ENABLE), RESP_OKAY);
  check_u32("enable", (uint32_t)axi_write(TPU_CSR_CTRL, TPU_CTRL_ENABLE), RESP_OKAY);

  // ---------------------------------------------------------------- NOP + MSI-X 向量 0
  put_desc(DESC_HOST, TPU_OP_NOP);
  put_sq(0, 0, DESC_HOST, 64, 0x0C1E0001u, 1);
  check_u32("ring SQ_TAIL", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_TAIL), 1), RESP_OKAY);
  check_u32("cq tail=1", wait_cq(0, 1, 4000), 1);
  check_u32("nop status", cq_status(0, 0), TPU_E_NONE);

  dut->eval();
  check_u32("msix valid", dut->msix_valid, 1u);
  check_u32("msix vec", dut->msix_vec, 0u);
  check_u32("msix irq", dut->msix_irq, 1u);

  // 屏蔽向量 0 → MSI-X 撤销
  cfg_write(0x05C, 0x00000001u);
  dut->eval();
  check_u32("msix masked", dut->msix_irq, 0u);
  cfg_write(0x05C, 0x00000000u);

  // ---------------------------------------------------------------- 错误向量优先
  check_u32("irq err vec on", (uint32_t)axi_write(TPU_CSR_IRQ_CFG,
            TPU_IRQCFG_ENABLE | TPU_IRQCFG_ERR_VEC), RESP_OKAY);
  put_desc(DESC_HOST + 0x100, 0x77);          // 非法 op
  put_sq(0, 1, DESC_HOST + 0x100, 64, 0x0C1E0002u, 2);
  check_u32("ring SQ_TAIL=2", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_TAIL), 2), RESP_OKAY);
  check_u32("cq tail=2", wait_cq(0, 2, 4000), 2);
  check_u32("badop status", cq_status(0, 1), TPU_E_DESC_OP);

  dut->eval();
  check_u32("msix err valid", dut->msix_valid, 1u);
  check_u32("msix err vec", dut->msix_vec, TPU_IRQ_VEC_ERR);

  // 清错后回落到队列 0 向量
  check_u32("clear error", (uint32_t)axi_write(TPU_CSR_ERROR, TPU_ERR_CLEAR), RESP_OKAY);
  dut->eval();
  check_u32("msix fallback vec", dut->msix_vec, 0u);
  check_u32("msix fallback irq", dut->msix_irq, 1u);

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[pcie] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[pcie] PASS\n");
  return 0;
}
