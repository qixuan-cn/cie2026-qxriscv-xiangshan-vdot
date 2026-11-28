//=============================================================================
// tb_system.cpp -- L5 系统级集成验证（G6 桩级）
//
// 在 tpu_v15_pcie_sim_top 上把 V1.5 全部系统能力串成一条用例：
//   配置空间枚举 → BAR0 尺寸/基址 → 4 队列配置 → 每队列 NOP 与 MSI-X 向量
//   → OP_DMA 主机→L2 → COPY L2→L2 → OP_DMA L2→主机 → 错误向量 4 与清错回落
//   → 越界 BAR0 SLVERR → ICOUNT/ECC 计数。
// 运行： scripts/v15_system_test.sh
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
static const int RESP_SLVERR = 2;

static const uint32_t SQ_HOST   = 0x00004000;   // 每队列 0x200
static const uint32_t CQ_HOST   = 0x00008000;   // 每队列 0x100
static const uint32_t DESC_HOST = 0x0000C000;   // 每队列 0x400，每描述符 0x100
static const uint32_t QDEPTH    = 16;
static const uint32_t L2_A      = 0x00001000;
static const uint32_t L2_B      = 0x00002000;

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
  if (got == exp) {
    std::printf("  PASS %-26s = 0x%08x\n", name, got);
  } else {
    std::printf("  FAIL %-26s got=0x%08x exp=0x%08x\n", name, got, exp);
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

// ---------------------------------------------------------------- 队列后门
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

// ---------------------------------------------------------------- BAR0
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
    std::printf("  FAIL axi_read 0x%03x\n", addr);
    g_fail++;
    return 0;
  }
  return v;
}

static int write_reg(uint32_t addr, uint32_t val) {
  int rc = axi_write(addr, val);
  if (rc != RESP_OKAY) {
    std::printf("  FAIL axi_write 0x%03x rc=%d\n", addr, rc);
    g_fail++;
  }
  return rc;
}

// ---------------------------------------------------------------- 描述符/SQ
static void put_desc(uint32_t addr, const tpu_desc_v2_t *d) {
  for (int i = 0; i < 16; i++) bb_write32(addr + (uint32_t)i * 4, d->w[i]);
}

static void put_sq(uint32_t q, uint32_t idx, uint32_t desc_addr, uint32_t size,
                   uint32_t cookie, uint32_t seq) {
  uint32_t base = SQ_HOST + q * 0x200u + idx * TPU_SQ_ENTRY_BYTES;
  for (int i = 0; i < 8; i++) bb_write32(base + (uint32_t)i * 4, 0);
  bb_write32(base + 4,  desc_addr);
  bb_write32(base + 12, size);
  bb_write32(base + 16, cookie);
  bb_write32(base + 20, seq);
}

static uint32_t cq_base(uint32_t q) { return CQ_HOST + q * 0x100u; }

static uint32_t wait_cq(uint32_t q, uint32_t expect, int max_polls) {
  for (int i = 0; i < max_polls; i++) {
    if (read_reg(TPU_CQ_REG(q, TPU_Q_TAIL)) >= expect) break;
    tick();
  }
  return read_reg(TPU_CQ_REG(q, TPU_Q_TAIL));
}

static uint32_t desc_addr(uint32_t q, uint32_t idx) {
  return DESC_HOST + q * 0x400u + idx * 0x100u;
}

// 提交一条描述符并等待完成，返回 CQ 状态码。
static uint32_t submit(uint32_t q, uint32_t idx, const tpu_desc_v2_t *d,
                       uint32_t size, uint32_t cookie, uint32_t seq) {
  put_desc(desc_addr(q, idx), d);
  put_sq(q, idx, desc_addr(q, idx), size, cookie, seq);
  write_reg(TPU_SQ_REG(q, TPU_Q_TAIL), idx + 1);
  uint32_t tail = wait_cq(q, idx + 1, 5000);
  check_u32("cq tail", tail, idx + 1);
  return bb_read32(cq_base(q) + idx * TPU_CQ_ENTRY_BYTES + 4) & 0xFFu;
}

static uint32_t cq_qid(uint32_t q, uint32_t idx) {
  return bb_read32(cq_base(q) + idx * TPU_CQ_ENTRY_BYTES + 12) & 0x3u;
}

static void irq_ack_all() {
  write_reg(TPU_CSR_IRQ_CFG, TPU_IRQCFG_ENABLE | TPU_IRQCFG_CLEAR);
  write_reg(TPU_CSR_IRQ_CFG, TPU_IRQCFG_ENABLE);
  dut->eval();
}

// ---------------------------------------------------------------- L2/主机后门
static void dram_write(uint32_t addr, uint32_t data) {
  dut->dram_we = 1; dut->dram_re = 0; dut->dram_addr = addr;
  dut->dram_wdata = data; dut->dram_wstrb = 0xF;
  tick();
  dut->dram_we = 0;
  tick();
}

static uint32_t dram_read(uint32_t addr) {
  dut->dram_we = 0; dut->dram_re = 1; dut->dram_addr = addr;
  dut->eval();
  uint32_t v = dut->dram_rdata;
  dut->dram_re = 0;
  dut->eval();
  return v;
}

static void hb_write_line(uint32_t line, const uint32_t w[16]) {
  dut->hb_we = 1; dut->hb_line = line & 0x3FFu;
  for (int i = 0; i < 16; i++) dut->hb_wdata[i] = w[i];
  tick();
  dut->hb_we = 0;
  tick();
}

static void hb_read_line(uint32_t line, uint32_t w[16]) {
  dut->hb_we = 0; dut->hb_line = line & 0x3FFu;
  dut->eval();
  for (int i = 0; i < 16; i++) w[i] = (uint32_t)dut->hb_rdata[i];
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_v15_pcie_sim_top;
  reset_dut();

  // ---------------------------------------------------------------- 1) 配置枚举
  std::printf("[system] PCIe enumeration\n");
  check_u32("cfg VID/DID", cfg_read(0x000), 0x00015254u);
  check_u32("cfg CLASS/REV", cfg_read(0x008), 0x0B400001u);
  cfg_write(0x010, 0xFFFFFFFFu);
  check_u32("cfg BAR0 size", cfg_read(0x010), 0xFFFFF000u);
  cfg_write(0x010, 0x00000000u);
  check_u32("cfg BAR0 base", cfg_read(0x010), 0x00000000u);
  check_u32("cfg MSIX tbl size", cfg_read(0x040) & 0x7FFu, 4u);
  for (uint32_t i = 0; i < 5; i++) {
    cfg_write(0x050 + i * 16 + 8, 0x40u + i);        // MSI-X data
    cfg_write(0x050 + i * 16 + 12, 0x00000000u);     // 解除屏蔽
  }
  cfg_write(0x040, 0x00008004u);                     // 使能 MSI-X
  check_u32("msix enable", (cfg_read(0x040) >> 15) & 1u, 1u);

  // ---------------------------------------------------------------- 2) 队列配置
  std::printf("[system] 4 queues + enable\n");
  for (uint32_t q = 0; q < TPU_NQUEUES; q++) {
    write_reg(TPU_SQ_REG(q, TPU_Q_BASE), SQ_HOST + q * 0x200u);
    write_reg(TPU_SQ_REG(q, TPU_Q_SIZE), QDEPTH);
    write_reg(TPU_CQ_REG(q, TPU_Q_BASE), cq_base(q));
    write_reg(TPU_CQ_REG(q, TPU_Q_SIZE), QDEPTH);
  }
  write_reg(TPU_CSR_IRQ_CFG, TPU_IRQCFG_ENABLE);
  write_reg(TPU_CSR_CTRL, TPU_CTRL_ENABLE);

  // ---------------------------------------------------------------- 3) 每队列 NOP + 向量
  std::printf("[system] per-queue NOP + MSI-X vector\n");
  tpu_desc_v2_t d;
  for (uint32_t q = 0; q < TPU_NQUEUES; q++) {
    tpu_desc_v2_nop(&d);
    check_u32("nop status", submit(q, 0, &d, 64, 0x100u + q, 1u), TPU_E_NONE);
    check_u32("nop qid", cq_qid(q, 0), q);
    dut->eval();
    check_u32("irq status", read_reg(TPU_CSR_IRQ_STATUS) & (1u << q), 1u << q);
    check_u32("msix valid", dut->msix_valid, 1u);
    check_u32("msix vec", dut->msix_vec, q);
    check_u32("irq vec reg", read_reg(TPU_CSR_IRQ_VEC) & 0x7u, q);
    irq_ack_all();
    check_u32("irq status clr", read_reg(TPU_CSR_IRQ_STATUS) & 0xFu, 0u);
  }

  // ---------------------------------------------------------------- 4) DMA 主机→L2
  // 数据面统一走 q0：tile 口与后门都映射 q0 分区，便于逐字校验。
  std::printf("[system] DMA host->L2 (q0)\n");
  uint32_t line[16];
  for (uint32_t i = 0; i < 16; i++) line[i] = 0x11110000u + i;
  hb_write_line(16, line);                            // 主机地址 0x400
  tpu_desc_v2_dma(&d, 0, 0x400, L2_A, 64);
  check_u32("dma h2l status", submit(0, 1, &d, 64, 0x201u, 2u), TPU_E_NONE);
  {
    int bad = 0;
    for (uint32_t i = 0; i < 16; i++)
      if (dram_read(L2_A + 4 * i) != line[i]) bad++;
    check_u32("dma h2l data", (uint32_t)bad, 0u);
  }

  // ---------------------------------------------------------------- 5) COPY L2→L2
  std::printf("[system] COPY L2->L2 (q0)\n");
  tpu_desc_v2_copy(&d, 1, L2_A, L2_B, 64, 64, 64, 0);
  check_u32("copy status", submit(0, 2, &d, 64, 0x202u, 3u), TPU_E_NONE);
  {
    int bad = 0;
    for (uint32_t i = 0; i < 16; i++)
      if (dram_read(L2_B + 4 * i) != line[i]) bad++;
    check_u32("copy data", (uint32_t)bad, 0u);
  }

  // ---------------------------------------------------------------- 6) DMA L2→主机
  std::printf("[system] DMA L2->host (q0)\n");
  tpu_desc_v2_dma(&d, 1, 0x800, L2_B, 64);
  check_u32("dma l2h status", submit(0, 3, &d, 64, 0x203u, 4u), TPU_E_NONE);
  {
    uint32_t got[16];
    int bad = 0;
    hb_read_line(32, got);                            // 主机地址 0x800
    for (uint32_t i = 0; i < 16; i++)
      if (got[i] != line[i]) bad++;
    check_u32("dma l2h data", (uint32_t)bad, 0u);
  }
  irq_ack_all();

  // ---------------------------------------------------------------- 7) 错误向量
  std::printf("[system] error vector 4 + clear\n");
  write_reg(TPU_CSR_IRQ_CFG, TPU_IRQCFG_ENABLE | TPU_IRQCFG_ERR_VEC);
  tpu_desc_v2_nop(&d);
  d.w[0] = 0x77u;                                     // 非法 op
  check_u32("badop status", submit(0, 4, &d, 64, 0x300u, 5u), TPU_E_DESC_OP);
  dut->eval();
  check_u32("err irq status", read_reg(TPU_CSR_IRQ_STATUS) & (1u << 4), 1u << 4);
  check_u32("err msix vec", dut->msix_vec, 4u);
  check_u32("err msix valid", dut->msix_valid, 1u);
  check_u32("ERROR reg", read_reg(TPU_CSR_ERROR), TPU_E_DESC_OP);
  write_reg(TPU_CSR_ERROR, 1u);                       // 写 1 清错
  dut->eval();
  check_u32("ERROR cleared", read_reg(TPU_CSR_ERROR), 0u);
  // 错误挂起撤销后回落队列 0 向量（q0 完成尚未 ack）
  check_u32("fallback vec", dut->msix_vec, 0u);
  irq_ack_all();

  // ---------------------------------------------------------------- 8) 越界 SLVERR
  std::printf("[system] BAR0 out-of-range\n");
  {
    uint32_t v = 0;
    check_u32("slverr resp", (uint32_t)axi_read(0x0F00u, &v), RESP_SLVERR);
    check_u32("slverr data", v, 0u);
  }

  // ---------------------------------------------------------------- 9) 计数
  std::printf("[system] counters\n");
  check_u32("icount", read_reg(TPU_CSR_ICOUNT), 8u);
  check_u32("ecc 1bit", dut->ecc_1bit_cnt, 0u);
  check_u32("ecc 2bit", dut->ecc_2bit_cnt, 0u);
  check_u32("ecc status reg", read_reg(TPU_CSR_ECC_STATUS), 0u);
  check_u32("l2 ctrl partitions", read_reg(TPU_CSR_L2_CTRL) & 0xFFu, 4u);

  std::printf("[system] %s (%d failures)\n",
              g_fail == 0 ? "PASS" : "FAIL", g_fail);
  dut->final();
  delete dut;
  return g_fail == 0 ? 0 : 1;
}
