//=============================================================================
// tb_pcie_tlp.cpp -- openCologne 风格 TLP 流 → V1.5 PCIe 端点端到端验证
//
// 链路：64-bit AXI-Stream TLP（主机侧）→ tpu_pcie_tlp_bridge
//       → cfg_* / BAR0 AXI4-Lite → tpu_pcie_top → CSR → cmd_proc → tile
//       → CQ → MSI-X。
// 覆盖：CfgRd0/CfgWr0（VID/DID、BAR0 尺寸、MSI-X 使能）、
//       MRd/MWr（3DW 与 4DW 头）、NOP 命令全链路、MSI-X 向量与屏蔽。
// 运行： scripts/integ_phy_test.sh
//=============================================================================
#include "Vtpu_pcie_tlp_sim_top.h"
#include "verilated.h"

#include "tpu_uapi.h"

#include <cstdio>
#include <cstdint>
#include <cstring>
#include <vector>

static Vtpu_pcie_tlp_sim_top *dut;
static int g_fail = 0;

static const uint32_t SQ_HOST   = 0x00004000;
static const uint32_t CQ_HOST   = 0x00005000;
static const uint32_t DESC_HOST = 0x00003000;
static const uint32_t QDEPTH    = 16;
static const uint32_t REQ_ID    = 0x0100;   // bus1/dev0/fn0 的简化 requester ID

static void tick() {
  dut->clk = 0; dut->eval();
  dut->clk = 1; dut->eval();
}

static void check_u32(const char *name, uint32_t got, uint32_t exp) {
  if (got != exp) {
    std::printf("FAIL %-28s got=0x%08x exp=0x%08x\n", name, got, exp);
    g_fail++;
  }
}

static void reset_dut() {
  dut->rst_n = 0;
  dut->m_axis_rx_tdata  = 0;
  dut->m_axis_rx_tkeep  = 0;
  dut->m_axis_rx_tlast  = 0;
  dut->m_axis_rx_tvalid = 0;
  dut->m_axis_rx_tuser  = 0;
  dut->s_axis_tx_tready = 0;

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
  for (int i = 0; i < 4; i++) tick();
}

// ---------------------------------------------------------------- TLP 流
static uint64_t mk(uint32_t lo, uint32_t hi) {
  return ((uint64_t)hi << 32) | lo;
}

static void stream_send(const std::vector<uint64_t> &beats) {
  for (size_t i = 0; i < beats.size(); i++) {
    dut->m_axis_rx_tdata  = beats[i];
    dut->m_axis_rx_tkeep  = 0xFF;
    dut->m_axis_rx_tlast  = (i + 1 == beats.size()) ? 1 : 0;
    dut->m_axis_rx_tvalid = 1;
    int guard = 0;
    dut->eval();
    while (!dut->m_axis_rx_tready && guard++ < 2000) { tick(); dut->eval(); }
    tick();
  }
  dut->m_axis_rx_tvalid = 0;
  dut->m_axis_rx_tlast  = 0;
  tick();
}

static std::vector<uint64_t> stream_recv(int max_beats = 4) {
  std::vector<uint64_t> beats;
  dut->s_axis_tx_tready = 1;
  int guard = 0;
  while (guard++ < 4000) {
    dut->eval();
    if (dut->s_axis_tx_tvalid) {
      beats.push_back((uint64_t)dut->s_axis_tx_tdata);
      bool last = dut->s_axis_tx_tlast;
      tick();
      if (last) break;
    } else {
      tick();
    }
    if ((int)beats.size() >= max_beats) break;
  }
  dut->s_axis_tx_tready = 0;
  return beats;
}

struct Cpl {
  bool     ok;
  uint32_t status;
  uint32_t rid;
  uint32_t tag;
  uint32_t data;
  bool     has_data;
};

static Cpl parse_cpl(const std::vector<uint64_t> &b) {
  Cpl c = {false, 0xFF, 0, 0, 0, false};
  if (b.size() < 2) return c;
  uint32_t d0 = (uint32_t)(b[0] & 0xFFFFFFFFu);
  uint32_t d1 = (uint32_t)(b[0] >> 32);
  uint32_t d2 = (uint32_t)(b[1] & 0xFFFFFFFFu);
  uint32_t d3 = (uint32_t)(b[1] >> 32);
  uint32_t fmt = (d0 >> 29) & 0x3u;
  uint32_t typ = (d0 >> 24) & 0x1Fu;
  uint32_t len = d0 & 0x3FFu;
  if (typ != 10u) return c;
  c.ok       = true;
  c.status   = (d1 >> 13) & 0x7u;
  c.rid      = (d2 >> 16) & 0xFFFFu;
  c.tag      = (d2 >> 8) & 0xFFu;
  c.has_data = (len != 0u) && fmt >= 2u;
  c.data     = c.has_data ? d3 : 0u;
  return c;
}

// ---------------------------------------------------------------- TLP 构造
static uint32_t hdr0(uint32_t fmt, uint32_t type, uint32_t len) {
  return (fmt << 29) | (type << 24) | (len & 0x3FFu);
}

// 3DW MRd/MWr（32-bit 地址）
static Cpl tlp_mem32(bool write, uint32_t addr, uint32_t data = 0) {
  uint32_t d0 = hdr0(write ? 2u : 0u, 0u, 1u);
  uint32_t d1 = (REQ_ID << 16) | (0x2Au << 8) | 0xFFu;   // LBE=F, FBE=F
  uint32_t d2 = addr & ~3u;
  std::vector<uint64_t> beats;
  beats.push_back(mk(d0, d1));
  beats.push_back(mk(d2, write ? data : 0u));
  stream_send(beats);
  if (write) return Cpl{false, 0, 0, 0, 0, false};
  return parse_cpl(stream_recv());
}

// 4DW MRd/MWr（64-bit 地址，高 32-bit 置 0，验证 4DW 头解析）
static Cpl tlp_mem64(bool write, uint32_t addr, uint32_t data = 0) {
  uint32_t d0 = hdr0(write ? 3u : 1u, 0u, 1u);
  uint32_t d1 = (REQ_ID << 16) | (0x3Bu << 8) | 0xFFu;   // LBE=F, FBE=F
  std::vector<uint64_t> beats;
  beats.push_back(mk(d0, d1));
  beats.push_back(mk(0u, addr & ~3u));           // DW2=addr[63:32], DW3=addr[31:2]
  if (write) beats.push_back(mk(data, 0u));
  stream_send(beats);
  if (write) return Cpl{false, 0, 0, 0, 0, false};
  return parse_cpl(stream_recv());
}

// CfgRd0 / CfgWr0（Type-0）
static Cpl tlp_cfg(bool write, uint32_t reg, uint32_t data = 0) {
  uint32_t d0 = hdr0(write ? 2u : 0u, 4u, 1u);
  uint32_t d1 = (REQ_ID << 16) | (0x4Cu << 8) | 0xFFu;   // LBE=F, FBE=F
  uint32_t d2 = (0u << 16) | (reg & 0xFFCu);     // bus/dev/fn=0，ext_reg=0
  std::vector<uint64_t> beats;
  beats.push_back(mk(d0, d1));
  beats.push_back(mk(d2, write ? data : 0u));
  stream_send(beats);
  if (write) return Cpl{false, 0, 0, 0, 0, false};
  return parse_cpl(stream_recv());
}

static void wait_quiet(int n = 6) {
  for (int i = 0; i < n; i++) tick();
}

static uint32_t read_reg(uint32_t addr) {
  Cpl c = tlp_mem32(false, addr);
  if (!c.ok || c.status != 0 || !c.has_data) {
    std::printf("FAIL MRd 0x%03x status=%u ok=%d\n", addr, c.status, (int)c.ok);
    g_fail++;
    return 0;
  }
  return c.data;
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

static void put_desc(uint32_t addr, uint32_t op) {
  for (int i = 0; i < 16; i++) bb_write32(addr + (uint32_t)i * 4, 0);
  bb_write32(addr, op);
}

static void put_sq(uint32_t q, uint32_t idx, uint32_t desc_addr, uint32_t size,
                   uint32_t cookie, uint32_t seq) {
  uint32_t base = SQ_HOST + q * 0x1000 + idx * TPU_SQ_ENTRY_BYTES;
  for (int i = 0; i < 8; i++) bb_write32(base + (uint32_t)i * 4, 0);
  bb_write32(base + 0,  0);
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
  uint32_t t = 0;
  for (int i = 0; i < max_polls; i++) {
    t = read_reg(TPU_CQ_REG(q, TPU_Q_TAIL));
    if (t >= expect) return t;
  }
  return t;
}

int main(int argc, char **argv) {
  Verilated::commandArgs(argc, argv);
  dut = new Vtpu_pcie_tlp_sim_top;
  reset_dut();

  // ---------------------------------------------------------------- 配置空间
  Cpl c = tlp_cfg(false, 0x000);
  check_u32("cfg VID/DID", c.data, 0x00015254u);
  check_u32("cfg cpl status", c.status, 0u);
  check_u32("cfg cpl rid", c.rid, REQ_ID);
  check_u32("cfg cpl tag", c.tag, 0x4Cu);

  check_u32("cfg CLASS/REV", tlp_cfg(false, 0x008).data, 0x0B400001u);

  tlp_cfg(true, 0x010, 0xFFFFFFFFu);
  check_u32("cfg BAR0 size", tlp_cfg(false, 0x010).data, 0xFFFFF000u);
  tlp_cfg(true, 0x010, 0x00000000u);
  check_u32("cfg BAR0 base", tlp_cfg(false, 0x010).data, 0x00000000u);

  // MSI-X 使能（表大小 4 只读）
  tlp_cfg(true, 0x040, 0x00008004u);
  check_u32("msix enable", (tlp_cfg(false, 0x040).data >> 15) & 1u, 1u);

  // ---------------------------------------------------------------- BAR0 MRd
  check_u32("BAR0 ID", read_reg(TPU_CSR_ID), TPU_ID_RVTP);
  check_u32("BAR0 VERSION", read_reg(TPU_CSR_VERSION), TPU_VERSION_V15);
  check_u32("BAR0 ID (4DW)", tlp_mem64(false, TPU_CSR_ID).data, TPU_ID_RVTP);

  // ---------------------------------------------------------------- 队列配置（MWr）
  tlp_mem32(true, TPU_SQ_REG(0, TPU_Q_BASE), SQ_HOST);
  tlp_mem32(true, TPU_SQ_REG(0, TPU_Q_SIZE), QDEPTH);
  tlp_mem32(true, TPU_CQ_REG(0, TPU_Q_BASE), CQ_HOST);
  tlp_mem32(true, TPU_CQ_REG(0, TPU_Q_SIZE), QDEPTH);
  tlp_mem32(true, TPU_CSR_IRQ_CFG, TPU_IRQCFG_ENABLE);
  tlp_mem32(true, TPU_CSR_CTRL, TPU_CTRL_ENABLE);
  wait_quiet();

  check_u32("SQ_BASE readback", read_reg(TPU_SQ_REG(0, TPU_Q_BASE)), SQ_HOST);
  check_u32("CQ_SIZE readback", read_reg(TPU_CQ_REG(0, TPU_Q_SIZE)), QDEPTH);
  check_u32("CTRL enable", read_reg(TPU_CSR_CTRL) & TPU_CTRL_ENABLE, TPU_CTRL_ENABLE);

  // ---------------------------------------------------------------- NOP 全链路
  put_desc(DESC_HOST, TPU_OP_NOP);
  put_sq(0, 0, DESC_HOST, 64, 0x0C1E0001u, 1);
  tlp_mem32(true, TPU_SQ_REG(0, TPU_Q_TAIL), 1);
  wait_quiet();

  check_u32("cq tail=1", wait_cq(0, 1, 3000), 1);
  check_u32("nop status", cq_status(0, 0), TPU_E_NONE);

  dut->eval();
  check_u32("msix valid", dut->msix_valid, 1u);
  check_u32("msix vec", dut->msix_vec, 0u);
  check_u32("msix irq", dut->msix_irq, 1u);

  // 屏蔽向量 0 → MSI-X 撤销
  tlp_cfg(true, 0x05C, 0x00000001u);
  wait_quiet();                 // 等 cfg 写落到 EP 再观察
  dut->eval();
  check_u32("msix masked", dut->msix_irq, 0u);
  tlp_cfg(true, 0x05C, 0x00000000u);

  // ---------------------------------------------------------------- 统计
  dut->eval();
  check_u32("tlp req > 0", (dut->tlp_req_cnt > 0), 1u);
  check_u32("tlp cpl > 0", (dut->tlp_cpl_cnt > 0), 1u);
  check_u32("tlp err == 0", dut->tlp_err_cnt, 0u);

  dut->final();
  delete dut;

  if (g_fail) {
    std::printf("[pcie-tlp] FAILED: %d check(s)\n", g_fail);
    return 1;
  }
  std::printf("[pcie-tlp] PASS\n");
  return 0;
}
