//=============================================================================
// tb_axil.cpp -- AXI4-Lite → CSR 桥验证
//
// 覆盖：身份/能力寄存器读、CSR 读写回、队列基址/门铃回读、越界 SLVERR、
// 非整字写拒绝（SLVERR 且不落地）。
// 运行： scripts/v15_axil_test.sh
//=============================================================================
#include "Vtpu_axil_sim_top.h"
#include "verilated.h"

#include "tpu_uapi.h"

#include <cstdio>
#include <cstdint>
#include <cstring>

static Vtpu_axil_sim_top *dut;
static int g_fail = 0;

static const int RESP_OKAY   = 0;
static const int RESP_SLVERR = 2;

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
  for (int i = 0; i < 4; i++) tick();
  dut->rst_n = 1;
  for (int i = 0; i < 2; i++) tick();
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    std::printf("FAIL %-24s got=0x%08x exp=0x%08x\n", name, got, exp);
    g_fail++;
  }
}

// 返回 B 响应；-1 表示超时
static int axi_write(uint32_t addr, uint32_t data, uint32_t strb) {
  dut->s_awaddr = addr; dut->s_awvalid = 1;
  dut->s_wdata  = data; dut->s_wstrb = (uint8_t)strb; dut->s_wvalid = 1;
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

// 返回 R 响应并通过 data 带回读值；-1 表示超时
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
  int resp = axi_read(addr, &v);
  if (resp != RESP_OKAY) {
    std::printf("FAIL read 0x%03x resp=%d\n", addr, resp);
    g_fail++;
    return 0;
  }
  return v;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_axil_sim_top;
  reset_dut();

  // ---------------------------------------------------------------- 身份
  check_u32("ID", read_reg(TPU_CSR_ID), TPU_ID_RVTP);
  check_u32("VERSION", read_reg(TPU_CSR_VERSION), TPU_VERSION_V15);
  check_u32("CAPS", read_reg(TPU_CSR_CAPS), TPU_CAPS_V15);
  check_u32("DESC_V2", read_reg(TPU_CSR_DESC_V2), TPU_DESC_V2_V15);
  check_u32("PCIE_CAP", read_reg(TPU_CSR_PCIE_CAP), TPU_PCIE_CAP_V15);
  check_u32("DMA_CAP", read_reg(TPU_CSR_DMA_CAP), TPU_DMA_CAP_V15);

  // ---------------------------------------------------------------- 读写回
  check_u32("wr SQ_BASE", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_BASE), 0x4000, 0xF), RESP_OKAY);
  check_u32("rd SQ_BASE", read_reg(TPU_SQ_REG(0, TPU_Q_BASE)), 0x4000);

  check_u32("wr SQ_TAIL", (uint32_t)axi_write(TPU_SQ_REG(0, TPU_Q_TAIL), 7, 0xF), RESP_OKAY);
  check_u32("rd SQ_TAIL", read_reg(TPU_SQ_REG(0, TPU_Q_TAIL)), 7);

  check_u32("wr IRQ_MASK", (uint32_t)axi_write(TPU_CSR_IRQ_MASK, 0x5, 0xF), RESP_OKAY);
  check_u32("rd IRQ_MASK", read_reg(TPU_CSR_IRQ_MASK), 0x5);

  check_u32("wr CTRL", (uint32_t)axi_write(TPU_CSR_CTRL, 0x3, 0xF), RESP_OKAY);
  check_u32("rd CTRL", read_reg(TPU_CSR_CTRL), 0x3);
  check_u32("rd STATUS ready", read_reg(TPU_CSR_STATUS) & TPU_STATUS_READY, TPU_STATUS_READY);

  // ---------------------------------------------------------------- 越界 / 非法写
  check_u32("wr OOB resp", (uint32_t)axi_write(0x800, 0x11223344, 0xF), RESP_SLVERR);
  {
    uint32_t v = 0xFFFFFFFFu;
    int resp = axi_read(0x800, &v);
    check_u32("rd OOB resp", (uint32_t)resp, RESP_SLVERR);
    check_u32("rd OOB data", v, 0);
  }
  check_u32("wr partial resp", (uint32_t)axi_write(TPU_CSR_CTRL, 0x1, 0x3), RESP_SLVERR);
  check_u32("rd CTRL unchanged", read_reg(TPU_CSR_CTRL), 0x3);

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[axil] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[axil] PASS\n");
  return 0;
}
